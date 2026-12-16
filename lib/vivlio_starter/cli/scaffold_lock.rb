# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/scaffold_lock.rb
# ================================================================
# 責務:
#   雛形マニフェスト `config/scaffold.lock` の生成・読み書きと、
#   著者データ領域（upgrade が絶対に触れない範囲）の判定を提供する。
#
# 背景（project-upgrade-command-spec.md §2.1）:
#   lock は「展開時点の雛形原本ハッシュ」を記録する。これにより
#   雛形の旧版 / 新版 / プロジェクト現物 の三者比較が可能になり、
#   「雛形が変わった」と「著者が変えた」を区別できる。
#
# 利用者:
#   - NewCommands#expand_scaffold（vs new）: 展開末尾で生成
#   - UpgradeCommands（vs upgrade）: 分類・適用後の更新
#   - ScaffoldUpdates（vs build・vs preflight の知らせ）: 分類
# ================================================================

require 'date'
require 'digest'
require 'yaml'

require_relative 'scaffold_types'

module VivlioStarter
  module CLI
    module ScaffoldLock
      extend self

      LOCK_RELATIVE = File.join('config', 'scaffold.lock')

      # 雛形の中の book.yml
      BOOK_RELATIVE = File.join('config', 'book.yml')

      # 著者データ領域（§1.3）: ハッシュ判定以前に一律で upgrade 対象外。
      # ディレクトリは最上位名で判定する。
      AUTHOR_DATA_DIRS = %w[contents images videos covers codes data].freeze

      # 著者データ領域の中にある同梱素材。著者が編集する前提のファイルではないので雛形が管理し、
      # 新しく足した表紙のデザイン（covers/bundled/floral.svg など）も vs upgrade で既存の本へ届ける。
      # 著者が手を入れていれば、他の雛形ファイルと同じく三者比較で確認を求める。
      # テーマ色の stylesheets/tokens.css は著者データ領域の外にあるので、ここに書かなくても届く。
      # 同梱のテーマ（扉絵・装飾画像を持つ themes/standard/ など）は、本にあって lock に記録があるものだけを
      # vs upgrade が更新する。著者が自分で置いたテーマは lock に記録が無いので触らない。vs theme:add で入れた
      # 同梱のテーマは record_theme! が記録する（theme-contract-spec.md §7.3。振り分けは UpgradeCommands）。
      SCAFFOLD_MANAGED_DIRS = %w[covers/bundled/ covers/templates/].freeze

      # 著者データ領域のうち個別ファイル指定分。
      # 辞書系 4 点は index:apply / vs lint --register が書き込む「著者の辞書」
      # であり、雛形サンプルで上書きすると著者データを破壊するため一律保護する。
      # README.md は著者が本の紹介や執筆の計画を書くファイルで、雛形の README は
      # vs new の時点の手引きにすぎない。雛形が改まっても、著者の README へは届けない。
      AUTHOR_DATA_FILES = [
        'README.md',
        File.join('config', 'book.yml'),
        File.join('config', 'catalog.yml'),
        File.join('config', 'talk.yml'),
        File.join('config', 'index_glossary_terms.yml'),
        File.join('config', 'index_glossary_rejected.yml'),
        File.join('config', 'spellcheck_user_dictionary.yml'),
        File.join('config', 'textlint_allowlist.yml')
      ].freeze

      # 著者が編集しない同梱物（改善案.md #150）。書体とその許諾・注記、同梱の絵、辞書、
      # 表紙の見本は、手を加えるなら別の名前で写して使う（43 章・covers/_README.md）。
      # 中身が lock の記録と違っても、競合として尋ねず、退避してから雛形の版に置き換える。
      # 尋ねても、著者には何を答えればよいか判断できない（haruka_mirai で、開発中に直接写した
      # 書体の注記 MODIFICATION-NOTICE.md を「どうしますか」と尋ねた）。
      BUNDLED_ASSET_DIRS = %w[
        stylesheets/fonts/ stylesheets/images/bundled/ stylesheets/twemoji/
        config/spellcheck_dictionaries/ config/textlint_dictionaries/
        covers/bundled/ covers/templates/
      ].freeze

      # 雛形から外したファイル（改善案.md #149）。`vs upgrade` は雛形に無いファイルを本から
      # 消さないので、ここに載せたものだけを整理の段で消す。消すのは、中身が雛形の配った版の
      # どれかと同じとき（著者が手を加えていないとき）だけ。雛形からファイルを外したら、
      # 理由と、配った版の sha256（`git log` でたどる）をここへ足す。
      RetiredFile = Data.define(:reason, :digests)
      RETIRED_FILES = {
        'config/spellcheck_dictionaries/english-words-10.txt' => RetiredFile.new(
          reason: 'english-words-40.txt に含まれる', # 改善案.md #147
          digests: %w[sha256:108251985a4ae80bd64861b5ffa8e96cbbf4c1b19a1c216f58ae923284c1c776]
        ),
        'config/spellcheck_dictionaries/english-words-20.txt' => RetiredFile.new(
          reason: 'english-words-40.txt に含まれる', # 改善案.md #147
          digests: %w[sha256:81e3554e71857b22ede83d0bb6378657f8419b57e5ceeb53c43c0818d36db465]
        )
      }.freeze

      # 展開・比較の対象にしない雛形内ファイル
      IGNORED_BASENAMES = %w[.DS_Store].freeze

      # 著者が編集しない同梱物か
      def bundled_asset?(relative) = relative.start_with?(*BUNDLED_ASSET_DIRS)

      # 雛形から外したファイルのうち、本にあるもの。手を加えていないものと、いるものに分ける
      # @return [Array(Array<String>, Array<String>)] [消すもの, 手を加えてあるので残すもの]
      def retired_files_in_project
        present = RETIRED_FILES.keys.select { File.file?(it) }
        present.partition { RETIRED_FILES.fetch(it).digests.include?(file_digest(it)) }
      end

      # 著者データ領域（一律 upgrade 対象外）かどうか
      # @param relative [String] プロジェクトルートからの相対パス
      def author_data?(relative)
        return false if relative.start_with?(*SCAFFOLD_MANAGED_DIRS)

        top = relative.split('/').first
        AUTHOR_DATA_DIRS.include?(top) || AUTHOR_DATA_FILES.include?(relative)
      end

      # lock に記録するハッシュ表記（アルゴリズムを明示する prefix 付き）
      # @return [String] 例: "sha256:ab12…"
      def file_digest(path) = "sha256:#{Digest::SHA256.file(path).hexdigest}"

      # 雛形ディレクトリ内の全ファイルの相対パスを列挙する（lock 対象外の残骸は除外）
      # @param scaffold_source [String] 雛形ルートの絶対パス
      # @return [Array<String>]
      def scaffold_files(scaffold_source)
        Dir.glob('**/*', File::FNM_DOTMATCH, base: scaffold_source)
           .reject { IGNORED_BASENAMES.include?(File.basename(it)) }
           .select { File.file?(File.join(scaffold_source, it)) }
           .sort
      end

      # 雛形全ファイルのハッシュ表を作る（lock の files 節）。
      # book.yml もプレースホルダー書き換え「前」の雛形原本ハッシュで記録する
      # （比較対象は常に雛形原本。§2.1）。
      # @return [Hash{String => String}] relative → "sha256:…"
      def digest_scaffold(scaffold_source)
        scaffold_files(scaffold_source).to_h do |relative|
          [relative, file_digest(File.join(scaffold_source, relative))]
        end
      end

      # 雛形が管理するファイル（著者データ以外）を三者比較で分類する。
      # vs upgrade の計画と vs build の知らせが同じ判定を見るよう、ここに置く
      # （project-upgrade-command-spec.md §1.2）。
      # @param relative [String] プロジェクトルートからの相対パス
      # @param scaffold_digest [String] 今の雛形のハッシュ
      # @param lock_files [Hash{String => String}] lock の files 節
      # @return [Symbol] :add / :update / :replace / :conflict / :latest
      #   :replace は、競合になる同梱物（BUNDLED_ASSET_DIRS）。尋ねずに退避して置き換える
      def classify(relative, scaffold_digest, lock_files)
        return :add unless File.exist?(relative)

        current_digest = file_digest(relative)
        lock_digest = lock_files[relative]

        status =
          if lock_digest.nil?
            # lock なし（旧プロジェクト or 追跡外ファイル）: 一致なら最新、不一致は安全側で競合
            current_digest == scaffold_digest ? :latest : :conflict
          elsif scaffold_digest == lock_digest  then :latest
          elsif current_digest == lock_digest   then :update
          # 双方が別経路で同じ内容に到達した（著者が手で新版を当てた等）。lock だけが
          # 取り残されている状態で、diff は空になる。ここを競合にすると、y/n の
          # どちらを選んでも結果が変わらない問いを著者に投げることになる
          elsif current_digest == scaffold_digest then :latest
          else                                        :conflict
          end
        status == :conflict && bundled_asset?(relative) ? :replace : status
      end

      # book.yml のキー（親も含む）をドットでつないで返す。
      # 日付を引用符なしで書いた book.yml も読めるよう、Date・Time を許す。
      # @param text [String] book.yml の中身
      # @return [Array<String>] 例: ["theme", "theme.lead_size"]
      def book_keys(text)
        key_paths(YAML.safe_load(text, permitted_classes: [Date, Time], aliases: true))
      end

      # 雛形の book.yml のキー（並べ替え済み）。lock の book_keys 節に書く。
      # 種類ごとの雛形の本は、その種類の雛形の book.yml を読む（ScaffoldTypes）
      # @param type [Symbol, nil] 省略時は作業ディレクトリの本の種類（vs new は作る本の種類を渡す）
      def scaffold_book_keys(scaffold_source, type: nil)
        book_keys(File.read(ScaffoldTypes.book_yml(scaffold_source:, type:), encoding: 'utf-8')).sort
      end

      # lock を読み込む。存在しない・壊れている場合は nil（呼び出し側で lock なしフォールバック）
      # @param project_root [String]
      # @return [Hash{Symbol => Object}, nil]
      #   { version: String|nil, files: Hash, book_keys: Array|nil, declined: Hash }
      #   book_keys が nil なら、キーの一覧を記録する前の版の lock
      def read(project_root = '.')
        path = File.join(project_root, LOCK_RELATIVE)
        return nil unless File.file?(path)

        data = YAML.safe_load(File.read(path, encoding: 'utf-8'))
        return nil unless data.is_a?(Hash) && data['files'].is_a?(Hash)

        { version: data['scaffold_version'], files: data['files'],
          book_keys: data['book_keys'], declined: data['declined'] || {} }
      rescue StandardError
        nil
      end

      # lock を書き出す（自動生成ファイルである旨のヘッダ付き）
      # @param files [Hash{String => String}] relative → "sha256:…"
      # @param book_keys [Array<String>, nil] 雛形の book.yml のキー
      # @param declined [Hash{String => String}] vs upgrade で断ったファイル → そのときの雛形のハッシュ
      def write(project_root, version:, files:, book_keys: nil, declined: {})
        data = { 'scaffold_version' => version }
        data['book_keys'] = book_keys if book_keys
        data['declined'] = declined.sort.to_h if declined.any?
        data['files'] = files.sort.to_h

        content = +"# vs new / vs upgrade が管理する自動生成ファイル。手動編集しない。\n"
        content << YAML.dump(data)
        File.write(File.join(project_root, LOCK_RELATIVE), content, encoding: 'utf-8')
      end

      # `vs new` の展開末尾から呼ぶ生成処理。
      # 既存の lock があれば既存エントリを優先して残す（重ね展開が起きても、
      # 著者の手元ファイルの「展開時点ハッシュ」という意味を壊さないため）。
      # @param type [Symbol, nil] 作る本の種類（book_keys を、その種類の雛形の book.yml から取る）
      def generate!(project_root, scaffold_source:, version:, type: nil)
        files = digest_scaffold(scaffold_source)
        existing = read(project_root)
        files = files.merge(existing[:files]) if existing
        write(project_root, version:, files:,
                            book_keys: existing&.dig(:book_keys) || scaffold_book_keys(scaffold_source, type:),
                            declined: existing&.dig(:declined) || {})
      end

      # vs theme:add で入れたテーマを lock に記録し直す（theme-contract-spec.md §7.3）。
      # 同梱のテーマは、入れたファイルのハッシュを記録する。雛形から来たテーマと同じに、vs upgrade が更新する。
      # 同梱でないテーマは記録を消す。同梱と同じ名前のテーマ（standard の手直し）を入れた本で、
      # vs upgrade がそれを競合として雛形の版へ戻すよう尋ねないように、著者のテーマとして扱う。
      # lock の無い本では何もしない（lock の無い本の vs upgrade は、themes/ の記録が無いので触らない）
      # @param dir [String] themes/<名前>（本のルートからの相対パス）
      # @return [Hash{String => String}, nil] 書いた後の files 節（lock が無ければ nil）
      def record_theme!(project_root, dir, bundled:)
        lock = read(project_root) or return nil

        prefix = "#{dir}/"
        files = lock[:files].reject { |relative, _| relative.start_with?(prefix) }
        files.merge!(digest_scaffold(File.join(project_root, dir)).transform_keys { "#{prefix}#{it}" }) if bundled
        write(project_root, version: lock[:version], files:, book_keys: lock[:book_keys],
                            declined: lock[:declined].reject { |relative, _| relative.start_with?(prefix) })
        files
      end

      private

      def key_paths(node, prefix = nil)
        return [] unless node.is_a?(Hash)

        node.flat_map do |key, value|
          path = [prefix, key].compact.join('.')
          [path, *key_paths(value, path)]
        end
      end
    end
  end
end
