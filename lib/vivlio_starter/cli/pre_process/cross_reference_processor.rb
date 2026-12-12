# frozen_string_literal: true

# ================================================================
# クロスリファレンス（相互参照）機能の部品を提供する。
#
# 機能:
#   - ラベル定義の収集（** タイトル @id ** 形式）
#   - キャプション付きブロック（図・表・コード）の HTML 変換
#   - 本文中の @id 参照をリンクに置換
#   - ラベルマップ構築と重複チェック
#
# ここにあるのは部品だけで、章をまたぐ全体の段取り（ラベル収集 → マップ構築 →
# HTML 化 → 参照置換 → 孤立ラベル検出）は
# PreProcessCommands.process_cross_references_for_files（pre_process.rb）が持つ。
# 実ビルドが通るのもそちらの 1 経路のみである。
# ================================================================

require 'cgi'
require_relative '../common'
require_relative '../masking'
require_relative '../token_resolver'
require_relative '../post_process/heading_processor'
require_relative 'issue_registry'
require_relative 'markdown_utils'
require_relative 'showcase_transformer'

module VivlioStarter
  module CLI
    module PreProcessCommands
      # クロスリファレンス処理モジュール
      # rubocop:disable Metrics/ModuleLength
      module CrossReferenceProcessor
        # ラベル種別の日本語名（sec は見出しラベル・at-directive-tier1-spec.md §2.4.1、
        # chap はファイル名から付く暗黙の章ラベル・chapter-reference-spec.md §1.1）
        # video は図とは別に数える（video-spec.md §2.4 の 1）
        LABEL_TYPE_NAMES = { list: 'リスト', table: '表', fig: '図', video: '動画', sec: '節', chap: '章' }.freeze
        CAPTION_PATTERN = /^\*\*\s*(.+?)\s+@([-\w]+)\s*\*\*\s*$/

        # 見出し行末の ` @id`（見出しラベル）。紙面には出さずアンカーだけを残す。
        HEADING_LABEL_PATTERN = /^(\#{1,6})\s+(.+?)\s+@([-\w]+)\s*$/

        # キャプション・見出しの末尾に書いた ` @…` のうち、ラベル ID に使えない文字を含むもの
        # （`** 写真 @図の例 **`・`## 導入 @はじめに`）。CAPTION_PATTERN・HEADING_LABEL_PATTERN に
        # 当たらないので、ラベルにならず `@図の例` が紙面に文字のまま出る。ここで拾って警告する。
        # `@` の直前は空白に限る（メールアドレスや `` `@pageref:` `` のようなコードは対象外）。
        LABEL_LIKE_CAPTION = /^\*\*\s*.+?\s@(\S+?)\s*\*\*\s*$/
        LABEL_LIKE_HEADING = /^\#{1,6}\s+.+?\s@(\S+)\s*$/
        VALID_LABEL_ID = /\A[-\w]+\z/

        # 章題（第 1 レベルの見出し）。暗黙の章ラベルの飛び先と表示文字列になる。
        CHAPTER_HEADING_PATTERN = /^#[ \t]+(.+?)\s*$/

        # 暗黙の章ラベルの接頭辞。著者が手で付けるラベルと名前がぶつからないよう、
        # この接頭辞は予約にする（chapter-reference-spec.md §2.1・§2.5）。
        CHAPTER_LABEL_PREFIX = 'ch-'

        # 自動採番用の予約ID（キャプションで @auto / @id と書くと type-chapter-N 形式に採番される）
        RESERVED_IDS = %w[auto id].freeze

        # 組み込み置換ルール（ReplacementRules）・ビルド生成物（QrTransformer）の
        # マクロ名（完全一致で予約）。これは @ID 参照ではなくシステム予約のマクロなので、
        # 未定義のラベルIDとして警告せず後段（post_process / pre_process）へ素通しする。
        # （@nega/@posi の後方互換別名・@comment/@commend の編集者コメントは廃止済み）
        RESERVED_MACRO_IDS = %w[vspace hspace pagebreak pageref chapref version today title qr].freeze

        # 予約IDの判定を一元化する。
        # RESERVED_IDS: auto / id
        # RESERVED_MACRO_IDS: vspace / hspace / pagebreak / …（完全一致）
        def self.reserved_id?(label_id)
          return true if RESERVED_IDS.include?(label_id)

          RESERVED_MACRO_IDS.include?(label_id)
        end
        IMAGE_PATTERN = /^!\[[^\]]*\]\([^)]+\)(?:\{[^}]+\})?$/
        # showcase（図解注釈）が前処理で組んだ図の開始行（ShowcaseTransformer#figure の出力）。
        # 図番号を振るのは全章の前処理の後なので、この時点で showcase はすでに HTML になっている。
        # 画像の行の代わりにこれを図として扱い、キャプションと図番号を差し込む（改善案.md #58）。
        SHOWCASE_FIGURE_OPEN = /\A<figure class="vs-showcase"/
        # 動画の図。ラベルは原稿（`![…](clip.mp4)` の行）から集め、キャプションは前処理が組んだ図
        # （VideoTransformer の出力）へ showcase と同じく差し込む（video-spec.md §3）
        VIDEO_FIGURE_OPEN = /\A<figure class="vs-video[\s"]/
        VIDEO_SOURCE_LINE = /\A!\[[^\]]*\]\([^)\s]+\.mp4\)/i
        # 前処理が HTML に組んだ図（キャプションを差し込むもの）
        BUILT_FIGURE_OPEN = Regexp.union(SHOWCASE_FIGURE_OPEN, VIDEO_FIGURE_OPEN)
        # 画像の幅（`{width=30%}` / `{width=2em}` / `{width=48}`）。CSS の長さか割合で、
        # 単位のない整数は px とみなす。文中の画像（post_process の apply_inline_image_widths!）と
        # 書ける値をそろえる（改善案.md #55）。
        IMAGE_WIDTH = /(?<![\w-])width=["']?(\d+(?:\.\d+)?(?:%|mm|cm|Q|in|pt|px|em|rem)?)(?=["'\s]|\z)/

        # ラベル定義情報を保持する構造体
        Label = Struct.new(:id, :type, :chapter, :number, :title, :source_file, :line, :auto) do
          def display_name
            LABEL_TYPE_NAMES.fetch(type, '要素')
          end

          def full_number
            "#{display_name} #{number}"
          end
        end

        module_function

        # === Public API ===

        def extract_caption_label(line)
          match = line.match(CAPTION_PATTERN)
          return nil unless match

          { title: match[1].strip, id: match[2].strip,
            auto: RESERVED_IDS.include?(match[2].strip) }
        end

        # 見出し行末の ` @id` を取り出す（`## インストール @install`）。
        # 見出しラベルは @pageref / @id 参照の飛び先になる（at-directive-tier1-spec.md §1.1）。
        def extract_heading_label(line)
          match = line.match(HEADING_LABEL_PATTERN)
          return nil unless match

          { level: match[1].length, title: match[2].strip, id: match[3].strip }
        end

        def detect_block_type(lines, idx)
          ((idx + 1)...lines.size).each do |index|
            line = lines[index].strip
            next if line.empty? || line.start_with?(':::{')

            return detect_type_from_line(line)
          end
          nil
        end

        def detect_type_from_line(line)
          return :list if line.start_with?('```')
          return :table if line.start_with?('|') && line.count('|') > 1
          return :video if line.match?(VIDEO_FIGURE_OPEN) || line.match?(VIDEO_SOURCE_LINE)
          return :fig if line.start_with?('![') || line.match?(SHOWCASE_FIGURE_OPEN)

          nil
        end
        private_class_method :detect_type_from_line

        # 章番号関連
        def extract_chapter_number(filename)
          match = File.basename(filename, '.*').match(/^(\d+)/)
          match ? match[1] : '0'
        end

        def display_chapter_number_for_filename(filename)
          num = extract_chapter_number(filename).to_i
          token = File.basename(filename, File.extname(filename))
          return num.to_s unless PostProcessCommands::HeadingProcessor.main_chapter_token?(token)

          idx = main_chapter_order.index(token)
          idx ? (idx + 1 + PostProcessCommands::HeadingProcessor.chapter_number_offset).to_s : (num - 10).to_s
        end

        # 付録の原稿の図表番号プレフィックスに使う付録レター（"A"〜）を返す。
        # 付録の見出し（付録 D）・節番号（D-1）と図表番号（表 D-1）を一致させるため、
        # 付録では章番号ではなくレターを用いる。本文章・前後付では nil を返し、
        # 各呼び出し元の既存挙動（章番号 / 表示番号）を維持する。
        def appendix_letter_for(filename)
          entry = TokenResolver::Resolver.new.resolve_file(File.basename(filename.to_s))
          return nil unless entry.kind == :appendix

          Common.appendix_number_to_letter(entry.number)&.upcase
        end

        # --- 暗黙の章ラベル（chapter-reference-spec.md） ---

        # 章ファイルの暗黙のラベル ID（`44-build.md` → `ch-build`）。スラッグのない章
        # （`11.md`）には付けない。番号でラベルを作ると改番のたびに参照が切れるため（§2.4）。
        def chapter_label_id_for(filename)
          slug = File.basename(filename.to_s, '.*')[/\A\d+-(.+)\z/, 1]
          slug && "#{CHAPTER_LABEL_PREFIX}#{slug}"
        end

        # `@chapref:` が章題の前に置く章番号の文字（「第7章」「付録 A」）。前書き・後書きは nil。
        #
        # 文字の形は章扉と同じ build_h1_number_text に任せる。番号は単章ビルドの絞り込みを見ず、
        # 常に catalog.yml の全体から数える。参照先の章は単章ビルドの対象に入っていないので、
        # 絞り込みで数えると全章ビルドと違う番号になる（§2.11）。
        def chapter_number_text_for(filename)
          PostProcessCommands::HeadingProcessor.build_h1_number_text(heading_number_context_for(filename))
        end

        # 章扉の番号を組み立てる材料（HeadingProcessor.build_h1_number_text・build_h2_number_text に渡す）。
        # 目次から数えるので、組んでいない巻の章にも使える（全巻目次の節の番号「13-2」）
        # @return [Hash] { file_type:, chapter_display_number:, appendix_letter: }
        def heading_number_context_for(filename)
          basename = File.basename(filename.to_s, '.*')
          entry = TokenResolver::Resolver.new.resolve_file(basename)
          context = { file_type: nil, chapter_display_number: nil, appendix_letter: nil }
          if entry.kind == :chapter && PostProcessCommands::HeadingProcessor.chapter_numbering?
            index = main_chapters_from_catalog.index(basename)
            context[:chapter_display_number] = index && (index + 1 + Build::Volumes.chapter_offset)
          elsif entry.kind == :appendix
            context[:file_type] = 'appendix'
            # 章番号を振らない本では「付録 A」も出さない（heading-numbering-spec.md R2）
            if PostProcessCommands::HeadingProcessor.chapter_numbering?
              context[:appendix_letter] = Common.appendix_number_to_letter(entry.number)&.upcase
            end
          end
          context
        end

        # 目次（いま選んでいる範囲）での章番号の文字（図表番号の頭「8」）。本文の章でなければ番号そのもの。
        # 分冊の別の巻の原稿のラベルを、その巻を選んだ状態で数えるときに使う（multivolume-spec.md §8）。
        # display_chapter_number_for_filename は組んでいる巻の章の並びで数えるので、別の巻の章を数えられない
        def catalog_chapter_number_for(filename)
          basename = File.basename(filename.to_s, '.*')
          index = main_chapters_from_catalog.index(basename)
          index ? (index + 1 + Build::Volumes.chapter_offset).to_s : extract_chapter_number(basename).to_i.to_s
        end

        # 章題・見出しの表示文字列。タグ（97 章の `<br>`・折り返す位置の `<wbr>`）と強調・コードの記号、
        # 手書きの見出しラベルを除き、目次に出る文字とそろえる（§2.8）。見出しのラベル（:sec）の参照の
        # 文字にも使う（改善案 #191。`@pageref:` が「ビャーネ・<br>ストロヴストルップ」とタグを出していた）
        def plain_chapter_title(heading_text)
          heading_text.to_s
                      .sub(/\s+@[-\w]+\s*\z/, '')
                      .gsub(/<[^>]+>/, '')
                      .gsub(/\*\*|__|`/, '')
                      .strip
        end

        # ラベル収集
        # @param chapter_number_text [String, nil] 章ラベルの章番号の文字（chapter_number_text_for の値）
        def collect_labels(content, source_file, chapter_number, chapter_number_text: nil)
          collector = LabelCollectorContext.new(source_file, chapter_number, chapter_number_text)
          collector.collect(content)
        end

        # ラベル収集用コンテキスト
        class LabelCollectorContext
          def initialize(source_file, chapter_number, chapter_number_text = nil)
            @source_file = source_file
            @chapter_number = chapter_number
            @chapter_number_text = chapter_number_text
            @chapter_label_id = CrossReferenceProcessor.chapter_label_id_for(source_file)
            @labels = []
            @errors = []
            @invalid_ids = []
            @counters = Hash.new(0)
          end

          # @return [Hash] { labels:, errors:, invalid_ids: [{ line:, id: }] }
          #   invalid_ids は使えない文字を含むラベル ID。警告は対象章だけに出すので、呼び出し側が出す
          def collect(content)
            lines = content.lines
            # コードブロックの除外は Masking（唯一の実装）へ委ねる。
            code_lines = Masking.code_lines(content)
            lines.each_with_index { |line, idx| process_line(line, idx, lines, code_lines) }
            { labels: @labels, errors: @errors, invalid_ids: @invalid_ids }
          end

          private

          def process_line(line, idx, lines, code_lines)
            return if code_lines.include?(idx + 1)

            add_chapter_label(line, idx) if @chapter_label_id

            if (heading = CrossReferenceProcessor.extract_heading_label(line))
              add_heading_label(heading, idx)
              return
            end

            info = CrossReferenceProcessor.extract_caption_label(line)
            return add_label(info, idx, lines) if info

            invalid_id = line[LABEL_LIKE_CAPTION, 1] || line[LABEL_LIKE_HEADING, 1]
            @invalid_ids << { line: idx + 1, id: invalid_id } if invalid_id && !invalid_id.match?(VALID_LABEL_ID)
          end

          # 最初の章題に暗黙の章ラベル（type :chap）を 1 つだけ付ける。number には
          # `@chapref:` が使う章番号の文字（「第7章」）を持たせる。
          def add_chapter_label(line, idx)
            match = line.match(CHAPTER_HEADING_PATTERN)
            return unless match

            @labels << Label.new(@chapter_label_id, :chap, @chapter_number, @chapter_number_text,
                                 CrossReferenceProcessor.plain_chapter_title(match[1]), @source_file, idx + 1, false)
            @chapter_label_id = nil
          end

          def add_label(info, idx, lines)
            return if reserved_macro_id?(info[:id], idx + 1)
            return if reserved_chapter_prefix?(info[:id], idx + 1)

            type = CrossReferenceProcessor.detect_block_type(lines, idx)
            unless type
              @errors << "#{@source_file}:#{idx + 1} - ブロック種別を判定できません"
              return
            end

            @counters[type] += 1
            @labels << create_label(info, type, idx + 1)
          end

          # 見出しラベル（type :sec）を登録する。番号は付けず、参照文言は
          # 「見出しテキスト」をかぎ括弧で括る（at-directive-tier1-spec.md §2.4.2）。
          def add_heading_label(heading, idx)
            return if reserved_macro_id?(heading[:id], idx + 1)
            return if reserved_chapter_prefix?(heading[:id], idx + 1)

            @labels << Label.new(heading[:id], :sec, @chapter_number, @chapter_number,
                                 CrossReferenceProcessor.plain_chapter_title(heading[:title]), @source_file, idx + 1, false)
          end

          # 予約マクロ名（@version 等）は ラベルID に使えない。使うと本文のマクロ展開と
          # ラベル参照が衝突して解決不能になるため、収集時に 🔴 で弾く
          # （at-directive-tier1-spec.md §2.1）。自動採番の @auto / @id は
          # 予約 *ID* であって予約マクロではないので、ここでは弾かない。
          def reserved_macro_id?(label_id, line_number)
            return false unless CrossReferenceProcessor::RESERVED_MACRO_IDS.include?(label_id)

            Common.log_error(
              "#{@source_file}:#{line_number} - '#{label_id}' は予約語のため ラベルID に使えません",
              detail: "予約語: #{CrossReferenceProcessor::RESERVED_MACRO_IDS.join(', ')}\n" \
                      "→ 別の ID に変更してください（例: @#{label_id} → @#{label_id}-detail）。"
            )
            IssueRegistry.record(
              chapter: @source_file, line: line_number, severity: :error,
              category: :cross_reference, message: "予約語 '@#{label_id}' は ラベルID に使えません"
            )
            @errors << "#{@source_file}:#{line_number} - 予約語をラベルIDに使用: @#{label_id}"
            true
          end

          # `ch-` で始まるラベルは暗黙の章ラベルの予約。手で付けると暗黙のラベルとぶつかり、
          # どちらが参照されるかが章の並び順で決まって気づけないため、🔴 で弾く（§2.5）。
          def reserved_chapter_prefix?(label_id, line_number)
            return false unless label_id.start_with?(CHAPTER_LABEL_PREFIX)

            Common.log_error(
              "#{@source_file}:#{line_number} - '@#{label_id}' の '#{CHAPTER_LABEL_PREFIX}' は章のラベル用の予約です",
              detail: "章にはファイル名から @#{CHAPTER_LABEL_PREFIX}<スラッグ> のラベルが自動で付きます。\n" \
                      "→ 別の ID に変更してください（例: @#{label_id} → @#{label_id.delete_prefix(CHAPTER_LABEL_PREFIX)}）。"
            )
            IssueRegistry.record(
              chapter: @source_file, line: line_number, severity: :error,
              category: :cross_reference, message: "'@#{label_id}' の '#{CHAPTER_LABEL_PREFIX}' は章のラベル用の予約です"
            )
            @errors << "#{@source_file}:#{line_number} - 章ラベルの予約をラベルIDに使用: @#{label_id}"
            true
          end

          def create_label(info, type, line_number)
            count = @counters[type]
            # 付録は章番号ではなく付録レター（A..I）を番号プレフィックスに使う。
            # 本文章・前後付では nil となり従来どおり章番号を用いる。
            chapter_label = CrossReferenceProcessor.appendix_letter_for(@source_file) || @chapter_number
            label_id = info[:auto] ? "#{type}-#{chapter_label}-#{count}" : info[:id]
            # 章番号を振らない本では「図 1」（HeadingProcessor.chapter_numbering?・改善案 #84・
            # heading-numbering-spec.md）。付録の記号（表 A-1）も外す
            number = PostProcessCommands::HeadingProcessor.chapter_numbering? ? "#{chapter_label}-#{count}" : count.to_s
            Label.new(label_id, type, @chapter_number, number, info[:title], @source_file, line_number, info[:auto])
          end
        end

        # キャプション付きブロック変換
        def transform_captioned_blocks(content, filename, labels_map)
          CaptionedBlockTransformer.new(content, filename, labels_map).transform
        end

        # 参照置換
        # @param chapter_order [Array<String>, nil] catalog.yml の章の basename の並び。
        #   渡したときだけ「前の章 @ch-x」の x が隣の章かを確かめる（chapter-reference-spec.md §2.10）
        # @param other_volumes [Hash{String => String}] 分冊の別の巻の原稿（ファイル名 => 巻の名前）。
        #   そこで定義したラベルへの参照は、巻の名前を添えた文字にし、リンクにしない（multivolume-spec.md §8）
        def replace_references(content, labels_map, filename = nil, chapter_order: nil, other_volumes: {})
          ReferenceReplacer.new(content, labels_map, filename, chapter_order:, other_volumes:).replace
        end

        # ラベルマップ構築（重複チェック付き）
        # @return [Hash] labels_map と duplicates_by_id を含む
        #   duplicates_by_id: { id => [Label, ...] }（先勝ちで labels_map に載る）
        def build_labels_map_with_duplicates_check(all_labels)
          map = {}
          # IDごとに全ラベルを蓄積する（先勝ちで map に登録）
          all_occurrences = Hash.new { |h, k| h[k] = [] }

          all_labels.each do |label|
            all_occurrences[label.id] << label
            map[label.id] ||= label
          end

          duplicates_by_id = all_occurrences.select { |_, labels| labels.size > 1 }
          { labels_map: map, duplicates_by_id: }
        end

        # === Private Helpers ===

        # 前処理の時点ではまだ HTML が並んでいないので、HeadingProcessor の
        # discovered_main_chapter_tokens（html/ を舐める）は使えない。
        # 単章/選択ビルドの override があればそれを、無ければ catalog.yml から起こす。
        def main_chapter_order
          hp = PostProcessCommands::HeadingProcessor
          override = hp.chapter_tokens_override
          return Build::CatalogLoader.in_book_order(hp.normalize_and_filter_tokens(override)) if override&.any?

          main_chapters_from_catalog
        end
        private_class_method :main_chapter_order

        # 章立ての正典は catalog.yml なので、そこから本文章の並びを起こす。
        #
        # **contents/ を舐めてはいけない。** `vs create 15-draft` したあと
        # catalog.yml から外した草稿まで数に入り、**図表番号の章プレフィックスだけが
        # 後続の章でずれる**——後処理側の並び（`discovered_main_chapter_tokens`）は
        # 組み上がった html/ を見るので、組まれなかった草稿は入らないためである。
        # 「章扉は第 4 章なのに図は 5-1」という食い違いは、出来上がった PDF を
        # 眺めていても原因に辿り着けない類の壊れ方になる。
        def main_chapters_from_catalog
          hp = PostProcessCommands::HeadingProcessor
          TokenResolver::Resolver.new.resolve
                                 .select { it.in_catalog? && it.exists? }
                                 .map(&:basename)
                                 .select { hp.main_chapter_token?(it) }
                                 .uniq
                                 .then { Build::CatalogLoader.in_book_order(it) }
        end
        private_class_method :main_chapters_from_catalog

        # キャプション付きブロック変換クラス
        # rubocop:disable Metrics/ClassLength
        class CaptionedBlockTransformer
          def initialize(content, filename, labels_map)
            @lines = content.lines
            @filename = filename
            @labels_map = labels_map
            @counters = Hash.new(0)
            # 章ラベルを集めた章（catalog.yml に載った章）だけ、章題にアンカーを置く
            chapter_id = CrossReferenceProcessor.chapter_label_id_for(filename)
            @pending_chapter_anchor = chapter_id if labels_map[chapter_id]&.type == :chap
          end

          def transform
            output = []
            idx = 0
            # コードブロックの除外は Masking（唯一の実装）へ委ねる。
            code_lines = Masking.code_lines(@lines.join)
            while idx < @lines.size
              idx = if code_lines.include?(idx + 1)
                      passthrough(output, idx)
                    else
                      process_line(output, idx)
                    end
            end
            output.join
          end

          private

          def passthrough(output, idx)
            output << @lines[idx]
            idx + 1
          end

          def process_line(output, idx)
            info = CrossReferenceProcessor.extract_caption_label(@lines[idx])
            return handle_non_caption(output, idx) unless info

            type = CrossReferenceProcessor.detect_block_type(@lines, idx)
            return passthrough(output, idx) unless type

            @counters[type] += 1
            transform_block(output, idx, info, type)
          end

          def handle_non_caption(output, idx)
            result = try_chapter_heading(output, idx)
            return result if result

            result = try_heading_label(output, idx)
            return result if result

            result = try_plain_image(output, idx)
            return result if result

            output << @lines[idx]
            output << "\n" if caption_touching_block?(idx)
            idx + 1
          end

          # ラベルのないキャプション（`**タイトル**`）の次の行に、空行を挟まずコードや表を書いた形。
          # VFM ではコードの柵も表もキャプションの段落の続きとして読まれ、コードは 1 行のインライン
          # コードに、表は `|` の並んだ文字になる。空行を 1 つ補ってキャプションと切り離す
          # （ラベル付きのキャプションは transform_block が HTML にするので、この形にならない）。
          def caption_touching_block?(idx)
            return false unless @lines[idx].match?(/^\s*\*\*.+\*\*\s*$/)

            next_line = @lines[idx + 1].to_s.strip
            !next_line.empty? && !next_line.start_with?(':::{') &&
              %i[list table].include?(CrossReferenceProcessor.detect_block_type(@lines, idx))
          end

          # 見出し行末の ` @id` を除去し、アンカー span を見出しの「内側」へ移す。
          # 見出しの前の行に置くと、h2 の break-before: page によってアンカーだけが
          # 前ページ末尾に落ち、@pageref のページ番号が 1 ずれる
          # （at-directive-tier1-spec.md §2.4.1）。
          def try_heading_label(output, idx)
            heading = CrossReferenceProcessor.extract_heading_label(@lines[idx])
            return nil unless heading

            marks = '#' * heading[:level]
            output << %(#{marks} #{heading[:title]} <span id="#{heading[:id]}" class="vs-sec-anchor"></span>\n)
            idx + 1
          end

          # 最初の章題の内側に暗黙の章ラベルのアンカーを置く（chapter-reference-spec.md §3.2）。
          # 見出しラベルと同じく内側に置くのは、改ページでアンカーだけが前のページに落ちないため。
          # 章題に手書きの見出しラベルもあれば、両方のアンカーを並べる。
          def try_chapter_heading(output, idx)
            return nil unless @pending_chapter_anchor

            match = @lines[idx].match(CHAPTER_HEADING_PATTERN)
            return nil unless match

            title = match[1]
            anchors = []
            if (heading = CrossReferenceProcessor.extract_heading_label(@lines[idx]))
              title = heading[:title]
              anchors << heading[:id]
            end
            anchors << @pending_chapter_anchor
            @pending_chapter_anchor = nil
            spans = anchors.map { %(<span id="#{it}" class="vs-sec-anchor"></span>) }.join
            output << "# #{title} #{spans}\n"
            idx + 1
          end

          def try_plain_image(output, idx)
            line = @lines[idx]
            result = try_caption_with_image(output, line, idx)
            return result if result

            try_standalone_image(output, line, idx)
          end

          def try_caption_with_image(output, line, idx)
            match = line.match(/^\s*\*\*(.+?)\*\*\s*$/)
            return nil unless match

            next_idx = skip_empty_lines(idx + 1)
            return nil unless next_idx < @lines.size

            if showcase_figure?(next_idx)
              output << showcase_figure_html(next_idx, match[1].strip, label: nil)
              return separate_from_next(output, showcase_figure_end(next_idx) + 1)
            end
            return nil unless @lines[next_idx].strip.match?(IMAGE_PATTERN)

            output << build_figure_html(parse_image(@lines[next_idx].strip), match[1].strip)
            separate_from_next(output, next_idx + 1)
          end

          def try_standalone_image(output, line, idx)
            return nil unless line.strip.match?(IMAGE_PATTERN)

            output << build_figure_html(parse_image(line.strip), nil)
            separate_from_next(output, idx + 1)
          end

          # 図・表を HTML にしたあと、次の行が空行でなければ空行を 1 つ補う（改善案.md #68）。
          # `<figure>` や `<div>` で始まる HTML のかたまりは、Markdown では空行まで続く。
          # `![図](a.webp)` の直後の行に本文を続けて書くと（`:::{.img-text}` でよく書く形）、
          # 本文まで HTML のかたまりに入り、`**太字**` などの記法が記号のまま紙面に出ていた。
          def separate_from_next(output, next_idx)
            output << "\n" if next_idx < @lines.size && !@lines[next_idx].strip.empty?
            next_idx
          end

          def transform_block(output, idx, info, type)
            label = resolve_label(info, type)
            block_start = find_block_start(idx)
            wrapper = detect_wrapper(block_start)

            html = render_block(type, block_start, info, label, wrapper)
            output << html
            separate_from_next(output, find_block_end(block_start, type, wrapper) + 1)
          end

          def render_block(type, block_start, info, label, wrapper)
            case type
            when :fig, :video then figure_html(block_start, info, label)
            when :table then table_html(block_start, info, label, wrapper)
            when :list then list_markdown(block_start, info, label)
            end
          end

          def resolve_label(info, type)
            if info[:auto]
              # 付録はレター、本文章は表示番号で照合（create_label の採番規則と一致させる）
              chapter = CrossReferenceProcessor.appendix_letter_for(@filename) ||
                        CrossReferenceProcessor.display_chapter_number_for_filename(@filename)
              @labels_map["#{type}-#{chapter}-#{@counters[type]}"]
            else
              @labels_map[info[:id]]
            end
          end

          def skip_empty_lines(idx)
            idx += 1 while idx < @lines.size && @lines[idx].strip.empty?
            idx
          end

          def find_block_start(caption_idx)
            idx = caption_idx + 1
            idx += 1 while idx < @lines.size && (@lines[idx].strip.empty? || @lines[idx].strip.start_with?(':::{'))
            idx
          end

          def detect_wrapper(block_start)
            (block_start - 1).downto(0) do |idx|
              stripped = @lines[idx].strip
              break unless stripped.empty? || stripped.start_with?(':::{')

              return Regexp.last_match(1) if stripped.match(/^:::\{\.([a-z-]+)\}/)
            end
            nil
          end

          def find_block_end(start_idx, type, wrapper)
            end_idx = compute_block_end(start_idx, type)
            wrapper ? find_wrapper_end(end_idx) : end_idx
          end

          def compute_block_end(start_idx, type)
            case type
            when :table then find_table_end(start_idx)
            when :list then find_code_end(start_idx)
            when :fig, :video then showcase_figure?(start_idx) ? showcase_figure_end(start_idx) : start_idx
            else start_idx # unknown types
            end
          end

          def find_table_end(idx)
            idx += 1 while idx < @lines.size && @lines[idx].include?('|')
            idx - 1
          end

          def find_code_end(idx)
            idx += 1
            idx += 1 until idx >= @lines.size || @lines[idx].strip.start_with?('```')
            idx
          end

          def find_wrapper_end(end_idx)
            idx = end_idx + 1
            idx += 1 until idx >= @lines.size || @lines[idx].strip == ':::'
            idx < @lines.size ? idx : end_idx
          end

          def parse_image(line)
            return nil unless line =~ /!\[(.*?)\]\((.*?)\)(?:\{([^}]+)\})?/

            attrs = Regexp.last_match(3)
            { alt: Regexp.last_match(1), src: Regexp.last_match(2),
              align: extract_attr(attrs, /align=["']?(left|center|right)/),
              width: image_width(attrs),
              framed: attrs&.match?(/(?<![\w-])(?:crop=|trim=on(?!\S)|flip=)/), line:,
              classes: extract_classes(attrs) }
          end

          def image_width(attrs)
            width = extract_attr(attrs, IMAGE_WIDTH)
            width&.match?(/\A[\d.]+\z/) ? "#{width}px" : width
          end

          def extract_attr(attrs, pattern)
            attrs&.match(pattern)&.[](1)
          end

          def extract_classes(attrs)
            return [] unless attrs

            attrs.scan(/\.([a-z-]+)/).flatten
          end

          def build_figure_html(img, caption, label: nil)
            return '' unless img

            parts = ["<figure#{id_attr(label)}#{class_attr(img)}#{style_attr(img[:width])}>"]
            parts << "  #{img_tag(img)}"
            parts << "  <figcaption>#{caption}</figcaption>" if caption
            parts << '</figure>'
            "#{parts.join("\n")}\n"
          end

          # crop・trim=on・flip のある画像は、切り抜いた（反転した）画像へ差し替える（image-trim-spec.md・改善案 #163）。
          # - SVG: viewBox を書き換えた写し。data-vs-source は PDF の差し替えが書体を抱かせる入口
          #   （生成物の参照は asset_prefix を持たず、無いと図の文字が Type 3 になる）。
          # - ラスター: 切り抜いた SVG（PDF 用）とラスター（EPUB 用・data-vs-raster）。
          # 切り抜かない・切り抜けないときは元の画像のまま出す（警告は ImageTrimmer / ShowcaseTransformer が出す）。
          #
          # 代替テキストは逃がしてから属性へ入れる。原稿の代替テキストには画面の文言を写した `"` が
          # 入ることがあり（「Your repository "…/practice" was deleted.」）、素のまま入れると属性が
          # そこで切れ、残りが別の属性になる。EPUB では XHTML として読めなくなる（EPUBCheck の致命）。
          def img_tag(img)
            alt = CGI.escapeHTML(img[:alt])
            case img[:framed] && framed_sources(img)
            in { svg:, source: }
              %(<img src="#{svg}" data-vs-source="#{source}" alt="#{alt}">)
            in { svg:, raster: }
              %(<img class="vs-cropped" src="#{svg}" data-vs-raster="#{raster}" alt="#{alt}">)
            else
              %(<img src="#{img[:src]}" alt="#{alt}">)
            end
          end

          def framed_sources(img)
            ImageTrimmer.framed_image(img[:line], chapter_slug: File.basename(@filename.to_s, '.*'),
                                                  source_filename: File.basename(@filename.to_s))
          end

          def figure_html(block_start, info, label)
            caption = label ? "#{label.full_number}: #{info[:title]}" : info[:title]
            return showcase_figure_html(block_start, caption, label:) if showcase_figure?(block_start)

            img = parse_image(@lines[block_start].strip) || { src: '', alt: '' }
            build_figure_html(img, caption, label: label)
          end

          # 前処理が HTML に組んだ図（showcase・動画）の開始行か
          def showcase_figure?(idx) = @lines[idx].to_s.strip.match?(BUILT_FIGURE_OPEN)

          # showcase の図の閉じ（</figure>）の行。見つからなければ開始行（図を 1 行とみなす）。
          def showcase_figure_end(start_idx)
            end_idx = (start_idx...@lines.size).find { @lines[it].strip == '</figure>' }
            end_idx || start_idx
          end

          # showcase・動画が組んだ図へ、ラベルの id とキャプションを差し込む。図の中身（合成画像・動画）は変えない。
          def showcase_figure_html(start_idx, caption, label:)
            lines = @lines[start_idx..showcase_figure_end(start_idx)].map(&:dup)
            lines[0] = lines[0].sub('<figure', "<figure#{id_attr(label)}")
            lines.insert(lines.size > 1 ? -2 : -1, "<figcaption>#{caption}</figcaption>\n")
            lines.join
          end

          def table_html(block_start, info, label, wrapper)
            table_lines = collect_table_lines(block_start)
            html = MarkdownUtils.render_markdown_to_html(table_lines.join).strip
            caption = label ? "#{label.full_number}: #{info[:title]}" : info[:title]
            long = wrapper == 'long-table' || table_lines.first.to_s.count('|') >= 8
            build_table_div(label, caption, html, long)
          end

          def build_table_div(label, caption, html, long)
            classes = ['cross-ref-table']
            classes << 'long-table' if long
            [
              "<div#{id_attr(label)} class=\"#{classes.join(' ')}\">",
              "  <p class=\"table-caption\">#{caption}</p>",
              "  #{html}",
              '</div>', ''
            ].join("\n")
          end

          def collect_table_lines(idx)
            lines = []
            while idx < @lines.size && @lines[idx].include?('|') && !@lines[idx].strip.empty?
              lines << @lines[idx]
              idx += 1
            end
            lines
          end

          def list_markdown(block_start, info, label)
            caption = label ? "#{label.full_number}: #{info[:title]}" : info[:title]
            data_id = label&.id || info[:id]
            # キャプション（<p>）→ <!--xref--> マーカー → コードブロック本体、の順で出力する。
            # 本体を出さないと post_process の wrap_cross_ref_code_blocks! が参照する <pre> が
            # 生成されず、リスト番号（キャプション）だけ残ってコードブロックが消える。
            code = @lines[block_start..find_code_end(block_start)].join
            "**#{caption}**\n<!--xref:#{data_id}-->\n\n#{code}"
          end

          def id_attr(label)
            label ? " id=\"#{label.id}\"" : ''
          end

          # 配置（align-*）と著者が書いたクラス（`{.bordered}` など）をまとめて出す
          def class_attr(img)
            classes = []
            classes << "align-#{img[:align]}" if img[:align]
            classes.concat(img[:classes])
            classes.empty? ? '' : " class=\"#{classes.join(' ')}\""
          end

          def style_attr(width)
            width ? " style=\"width: #{width}\"" : ''
          end
        end
        # rubocop:enable Metrics/ClassLength

        # 参照置換クラス
        # rubocop:disable Metrics/ClassLength
        class ReferenceReplacer
          REFERENCE_PATTERN = /(?<![a-zA-Z0-9_.])@([\w-]+)/

          # ページ番号つき参照。`@pageref:id`（at-directive-tier1-spec.md §2.4.2）と、章番号も添える
          # `@chapref:ch-slug`（chapter-reference-spec.md §2.11）。
          # generic の REFERENCE_PATTERN はコロンの手前までしか見ない（= `@pageref` だけを拾う）ため、
          # 必ず generic より先に処理する。
          PAGED_REFERENCE_PATTERN = /@(pageref|chapref):([\w-]+)/
          # 引数を書き忘れた裸の @pageref / @chapref。generic 側では予約語として黙って素通しされるので、
          # ここで捕まえて書式を案内する。
          BARE_PAGED_REFERENCE_PATTERN = /@(pageref|chapref)\b(?!:)/
          BARE_EXAMPLES = { 'pageref' => '@pageref:install', 'chapref' => '@chapref:ch-build' }.freeze

          # 前後の半角空白ごと捕まえる形（join_spaces が和文と接する側の空白を取り除く）。
          # 番号つきの捕獲: PAGED は 1=前の空白 2=種別 3=ID 4=後の空白、REFERENCE は 1=前 2=ID 3=後。
          PAGED_WITH_SPACES = /([ \t]*)#{PAGED_REFERENCE_PATTERN}([ \t]*)/
          REFERENCE_WITH_SPACES = /([ \t]*)#{REFERENCE_PATTERN}([ \t]*)/

          # ページ番号を添えるリンクの開始タグ（class の値の閉じの " の手前まで）と、括弧を数えないコード
          # （mark_paged_links_in_parens）。コードはこの段ではまだ `…` のまま、HTML で書いたものは <code>
          PAGED_LINK_CLASS = /<a href="[^"]*" class="cross-ref-link pageref[^"]*/
          CODE_SPAN = %r{`+[^`]*`+|<code[^>]*>.*?</code>}

          # 「前の章 @ch-x」のように、隣の章を指す言葉の直後の参照（chapter-reference-spec.md §2.10）
          ADJACENT_CHAPTER_WORD = /(前の章|前章|次の章|次章)\s*\z/

          # 端末の枠の開始・終了の行。MarkdownTransformer::TERMINAL_BLOCK_PATTERN と同じ形
          # （開始行は改行で終わる。最後の行に開始だけがある枠は書き換えない）。
          TERMINAL_OPEN = /\A:{3,}[ \t]*\{\.terminal\}[ \t]*\n\z/
          TERMINAL_CLOSE = /\A:{3,}[ \t]*\n?\z/

          # 段落の区切りとみなす行（chapter-reference-spec.md §2.9）。空行のほか、箇条書きの項目と
          # 表の行は読者が一つずつ読むので、それぞれを別のまとまりとして扱う。前処理で HTML に
          # なった箇条書き・表（fancy list など）も同じに扱う。
          PARAGRAPH_START = /\A\s*(?:\z|[-*+]\s|\d+[.)]\s|\||#+\s|<(?:li|tr|td|th|dt|dd|p)[\s>])/

          # 参照走査から除外するスパン（インライン code 以外の正当な @ 出現箇所）:
          # - Markdown リンク/画像 [text](url): リンクテキスト・URL とも @ は正当な表現
          #   （npm スコープ名 [npmjs.com/@vivliostyle/cli](https://…/@vivliostyle/cli) 等）
          # - 単独の角括弧 [ … ]: 索引・用語集の手動登録（[用語|読み]・[@用語]）や脚注参照 [^url1]
          # - 裸 URL: リンク脚注化が追記する脚注定義行（[^url1]: https://…/@scope/pkg）など、
          #   角括弧の外に現れる URL 内の @
          MASKED_SPAN_PATTERN = %r{`+[^`]*`+|!?\[[^\]]*\](?:\([^)]*\))?|#{Masking::URL}}

          def initialize(content, labels_map, filename, chapter_order: nil, other_volumes: {})
            @content = content
            @labels_map = labels_map
            @filename = filename
            @chapter_order = chapter_order
            @other_volumes = other_volumes
            @errors = []
            @used_ids = Set.new
            @paged_in_paragraph = Set.new
          end

          def replace
            # コードブロックの除外は Masking（唯一の実装）へ委ねる。端末の枠も読まない（改善案 #155）。
            code_lines = Masking.code_lines(@content)
            code_lines |= terminal_block_lines(code_lines)
            result = @content.lines.map.with_index(1) do |line, num|
              in_code = code_lines.include?(num)
              @paged_in_paragraph.clear if in_code || line.match?(PARAGRAPH_START)
              # 定義行（キャプション `** タイトル @id **` / 見出し `## タイトル @id`）は
              # 参照としてカウントしない（孤立ラベル検出が定義行を「使用済み」と誤認するため）
              next line if !in_code && definition_line?(line)

              in_code ? line : replace_in_line(line, num)
            end
            { content: result.join, errors: @errors, used_ids: @used_ids }
          end

          private

          # 端末の枠（`:::{.terminal}` … `:::`）の行番号。
          #
          # 前処理は端末の枠を `~~~vs-terminal` のフェンスへ書き換える
          # （MarkdownTransformer::TERMINAL_BLOCK_PATTERN）ので、作業用の原稿への置き換えでは
          # 中身がコードとして飛ばされる。ところが警告を集める呼び出しは `contents/` の原稿を
          # 読むため、`:::` のままの枠の中の irb の出力 `@hp=80` を参照と取っていた。
          # 書き換えと同じ範囲（コードの外で開き、コードの外の最初の `:::` で閉じる）を
          # ここでもコードと見て、2 つの呼び出しの答えをそろえる。閉じない枠は書き換えも
          # しないので、ここでも外さない。
          def terminal_block_lines(code_lines)
            lines = Set.new
            pending = nil
            @content.each_line.with_index(1) do |line, num|
              next if code_lines.include?(num)

              if pending
                pending << num
                if line.match?(TERMINAL_CLOSE)
                  lines.merge(pending)
                  pending = nil
                end
              elsif line.match?(TERMINAL_OPEN)
                pending = [num]
              end
            end
            lines
          end

          def definition_line?(line)
            !CrossReferenceProcessor.extract_caption_label(line).nil? ||
              !CrossReferenceProcessor.extract_heading_label(line).nil?
          end

          def replace_in_line(line, line_num)
            replaced = line.split(%r{(<code[^>]*>.*?</code>)}).map do |part|
              part.start_with?('<code') ? part : replace_outside_code(part, line_num)
            end.join
            mark_paged_links_in_parens(replaced)
          end

          # 全角の括弧の中に置いた @pageref・@chapref のリンクに in-parens を足す（改善案 #226）。
          # CSS はページ番号を「（p.N）」で添えるので、括弧の中では「（第7章「ビルド」（p.N））」と
          # 二重になる。in-parens のときは括弧で包まずに添える（parts/reference.css）。
          # 括弧で参照を添えるのは自然な書き方なので、原稿を書き直させず組む側で直す。
          # 括弧の中かは、参照より前に開いて閉じていない「（」があるかで決める。原稿の段落は 1 行なので、
          # 行の頭から数えれば段落の中の括弧になる。リンクの置き換えはコードと除外スパンで行を切って行うので、
          # 置き換えた後の行で数える（括弧を開いた後にコードがあっても、括弧の中と読める）。
          # コードの中の字は数えない。半角の ( は英字の補足やコードの引数に使うので数えない。
          def mark_paged_links_in_parens(line)
            line.gsub(PAGED_LINK_CLASS) do
              match = Regexp.last_match
              prose = match.pre_match.gsub(CODE_SPAN, '')
              prose.count('（') > prose.count('）') ? "#{match[0]} in-parens" : match[0]
            end
          end

          # 除外スパン（インライン code・リンク/角括弧・裸 URL）は素通しし、
          # 残りの平文だけを参照置換にかける
          def replace_outside_code(text, line_num)
            result = +''
            pos = 0
            text.scan(MASKED_SPAN_PATTERN) do
              match = Regexp.last_match
              result << replace_refs(text[pos...match.begin(0)], line_num) << match[0]
              pos = match.end(0)
            end
            result << replace_refs(text[pos..], line_num)
          end

          def replace_refs(text, line_num)
            text = text.gsub(PAGED_WITH_SPACES) do
              match = Regexp.last_match
              html = replace_paged(match[2], match[3], match.pre_match, line_num)
              join_spaces(match, match[1], html, match[4], @labels_map[match[3]])
            end
            text = text.gsub(BARE_PAGED_REFERENCE_PATTERN) { report_bare_paged(Regexp.last_match(1), line_num) }
            text.gsub(REFERENCE_WITH_SPACES) do
              match = Regexp.last_match
              html = replace_single_ref(match[2], match.pre_match, line_num)
              join_spaces(match, match[1], html, match[3], @labels_map[match[2]])
            end
          end

          # 章題・見出しを鉤括弧で出す参照（:chap・:sec）は、和文と接する側の半角空白を取り除く
          # （chapter-reference-spec.md §1.2）。原稿は `次の章 @ch-new では` と区切って書くほうが
          # 読みやすいが、鉤括弧にはもともとアキがあるので、空白が残ると「「新規」 では」と間延びする。
          # 別の巻への参照（リンクにしない span、other_volume_text）も同じに扱う（改善案 #178）。
          # 図表の参照（「図 4-1 を」）と、置き換えなかった参照（未定義など）は書いたとおりに残す。
          def join_spaces(match, lead, html, trail, label)
            replaced = html.start_with?('<a', '<span class="cross-ref-other-volume"')
            return "#{lead}#{html}#{trail}" unless replaced && %i[sec chap].include?(label&.type)

            lead = '' if japanese_char?(match.pre_match[-1])
            trail = '' if japanese_char?(match.post_match[0])
            "#{lead}#{html}#{trail}"
          end

          def japanese_char?(char) = !char.nil? && !char.ascii_only?

          # @pageref:id / @chapref:ch-slug → ページ番号つきリンク。ページ番号自体は CSS の
          # target-counter が組版時に注入するため（parts/reference.css の a.pageref::after）、
          # ここでは class="pageref" を付けたリンクを置くだけでよい。EPUB/Kindle は target-counter を
          # 解さず宣言ごと破棄するので、自動的にタイトルのみのリンクへ劣化する。
          #
          # 同じ段落で同じラベルを二度引いたら、二度目以降は pageref クラスを付けない
          # （chapter-reference-spec.md §2.9）。著者が段落の組み立てを気にせずに済むよう、
          # 省くかどうかは書き手ではなくこちらで決める。
          def replace_paged(kind, label_id, pre_text, line_num)
            raw = "@#{kind}:#{label_id}"
            label = @labels_map[label_id]
            return report_undefined(raw, label_id, line_num) unless label
            return report_chapref_to_non_chapter(raw, line_num) if kind == 'chapref' && label.type != :chap

            check_adjacent_chapter(label, pre_text, line_num)
            @used_ids << label_id
            if (volume = @other_volumes[label.source_file])
              # 別の巻のページ番号はわからないので、@pageref も章を指すなら章番号と章題にする
              return other_volume_text(volume, kind == 'chapref' || label.type == :chap ? chapref_text(label) : link_text(label))
            end

            text = kind == 'chapref' ? chapref_text(label) : link_text(label)
            %(<a href="#{build_href(label)}" class="#{with_number_class(paged_classes(label), label)}">#{text}</a>)
          end

          # 別の巻のラベルへの参照。巻の名前を添え、リンクにしない（PDF・EPUB とも、別の巻へは飛べない）。
          # 「上巻 第8章「…」」「上巻 図 8-2」「上巻「節題」」
          def other_volume_text(volume, text)
            separator = text.start_with?('「') ? '' : ' '
            %(<span class="cross-ref-other-volume">#{CGI.escapeHTML(volume)}#{separator}#{text}</span>)
          end

          # 二度目以降は pageref を付けない。前書きへの参照には frontmatter を付け、
          # 前付けのローマ数字のノンブル（p.iii）で出す（索引の frontmatter と同じ扱い）。
          def paged_classes(label)
            return 'cross-ref-link' unless @paged_in_paragraph.add?(label.id)

            front = preface_basenames.include?(File.basename(label.source_file.to_s, '.*'))
            front ? 'cross-ref-link pageref frontmatter' : 'cross-ref-link pageref'
          end

          # 前書きの原稿。catalog.yml の PREFACE で決まり、`00-` に限らない（catalog-section-kind-spec.md §2.1）
          def preface_basenames
            @preface_basenames ||= TokenResolver::Resolver.new.resolve.select { it.kind == :preface }.map(&:basename)
          end

          # 引数を書き忘れた裸の @pageref / @chapref。そのままでは紙面に生テキストが出るため書式を案内する。
          def report_bare_paged(kind, line_num)
            @errors << "#{@filename}:#{line_num} - @#{kind} には参照先が必要です（書式例: #{BARE_EXAMPLES[kind]}）"
            "@#{kind}"
          end

          def report_chapref_to_non_chapter(raw, line_num)
            @errors << "#{@filename}:#{line_num} - #{raw}: @chapref: には章のラベル" \
                       "（#{CHAPTER_LABEL_PREFIX}…）を指定してください。見出しや図表には @pageref: を使います"
            raw
          end

          def replace_single_ref(label_id, pre_text, line_num)
            return "@#{label_id}" if CrossReferenceProcessor.reserved_id?(label_id)

            label = @labels_map[label_id]
            return report_undefined("@#{label_id}", label_id, line_num) unless label

            check_adjacent_chapter(label, pre_text, line_num)
            @used_ids << label_id
            render_link(label)
          end

          # 未定義のラベルは文字のまま残し、直し方の手がかりを 1 つ添える（chapter-reference-spec.md
          # §2.4・§2.7）。候補を 1 件に絞る理由は ChapterTargetCheck#suggestion_for と同じ。
          def report_undefined(raw, label_id, line_num)
            @errors << "#{@filename}:#{line_num} - 未定義のラベルID: #{raw}#{undefined_hint(raw, label_id)}"
            raw
          end

          def undefined_hint(raw, label_id)
            if (number = label_id[/\A#{CHAPTER_LABEL_PREFIX}(\d+)\z/o, 1])
              return "（スラッグのない章には章ラベルが付きません。" \
                     "vs rename #{number} #{number}-<スラッグ> で名前を付けられます）"
            end

            near = DidYouMean::SpellChecker.new(dictionary: @labels_map.keys).correct(label_id).first
            near ? "（もしかして: #{raw.delete_suffix(label_id)}#{near}）" : ''
          end

          # 「前の章 @ch-x」の x が本当に前の章か（「次の章」なら次の章か）を catalog.yml の並びで
          # 確かめる（chapter-reference-spec.md §2.10）。章を入れ替えると章題は参照から差し替わるが、
          # 「前の」は著者が書いた文字なので追随せず、読み返しても食い違いに気づきにくい。
          def check_adjacent_chapter(label, pre_text, line_num)
            return unless @chapter_order && @filename && label.type == :chap

            word = pre_text[ADJACENT_CHAPTER_WORD, 1]
            return unless word

            # 分冊で二つ以上の巻に載る章は、並びに何度か現れる。どれか一つの載り方で隣なら正しい
            # （multivolume-spec.md §3.6）。知らせるときは最初の載り方の隣の章を示す
            basename = File.basename(@filename, '.*')
            indexes = @chapter_order.each_index.select { @chapter_order[it] == basename }
            return if indexes.empty?

            direction = word.start_with?('前') ? '前' : '次'
            neighbors = indexes.map do |index|
              neighbor_index = index + (direction == '前' ? -1 : 1)
              @chapter_order[neighbor_index] if neighbor_index >= 0
            end
            return if neighbors.include?(File.basename(label.source_file.to_s, '.*'))

            expected = neighbors.first

            @errors << "#{@filename}:#{line_num} - 「#{word}」の参照先 @#{label.id}（「#{label.title}」）は、" \
                       "この章の#{direction}の章ではありません#{adjacent_hint(direction, expected)}"
          end

          def adjacent_hint(direction, expected)
            return "（この章の#{direction}に章はありません）" unless expected

            expected_id = CrossReferenceProcessor.chapter_label_id_for(expected)
            expected_id ? "（#{direction}の章は #{expected}。→ @#{expected_id}）" : "（#{direction}の章は #{expected}）"
          end

          def render_link(label)
            volume = @other_volumes[label.source_file]
            return other_volume_text(volume, link_text(label)) if volume

            href = build_href(label)
            %(<a href="#{href}" class="#{with_number_class('cross-ref-link', label)}">#{link_text(label)}</a>)
          end

          # 図表番号の参照（「図 1-1」）には cross-ref-number を足す。CSS で行の途中で分けないようにし、
          # 「図 1-」と「1」が別の行に分かれるのを防ぐ。見出し・章の参照は題が長いので対象にしない
          def with_number_class(classes, label)
            %i[sec chap].include?(label.type) ? classes : "#{classes} cross-ref-number"
          end

          # 参照リンクの文言。見出しラベル（:sec）と章ラベル（:chap）は「タイトル」をかぎ括弧で括り、
          # 図・表・リストは従来どおり「図 3」形式にする（:sec・:chap に full_number は使わない）。
          def link_text(label)
            return "「#{CGI.escapeHTML(label.title.to_s)}」" if %i[sec chap].include?(label.type)

            CGI.escapeHTML(label.full_number)
          end

          # `@chapref:` の文言。章扉と同じ章番号の文字を「章題」の前に置く（前書き・後書きは章題だけ）。
          def chapref_text(label)
            "#{CGI.escapeHTML(label.number.to_s)}#{link_text(label)}"
          end

          def build_href(label)
            return "##{label.id}" if label.source_file.to_s.empty?

            "#{File.basename(label.source_file, '.*')}.html##{label.id}"
          end
        end
        # rubocop:enable Metrics/ClassLength
      end
      # rubocop:enable Metrics/ModuleLength
    end
  end
end
