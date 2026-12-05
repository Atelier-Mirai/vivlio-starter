# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/upgrade.rb
# ================================================================
# 責務:
#   執筆環境をまとめて最新化する（`vs upgrade` のドメイン層）。三段構成:
#   ① vivlio-starter 本体の gem 更新（新版があれば確認のうえ gem update →
#      新しい版の vs で自分を再起動して続きを実行）
#   ② プロジェクトの雛形追従（project-upgrade-command-spec.md）と、仕上げの
#      Gemfile.lock 追随（lock が古い版を指したままだと bundler 経由の実行が止まる）。
#      雛形の前に、Acrobat で字が抜ける字の組を抱いた作り置きの図を消す（BrokenSubsetCache・改善案 #227）
#   ③ 外部ツールの一括更新（DoctorCommands::ToolUpgrader へ委譲）
#   ①を最初に行うのは、古い gem の雛形で②を済ませると本体更新後にもう一度
#   upgrade が必要になるため。②を③より先に行うのは、対話（競合確認）を
#   前半へ集め、時間のかかる brew/npm 更新を無人で流せるようにするため
#   （upgrade-unification-spec.md）。
#
# 雛形追従の仕組み（三者比較）:
#   config/scaffold.lock（展開時の雛形ハッシュ）・現在の雛形・プロジェクト現物の
#   3 点から各ファイルを 追加/更新/競合/最新 に分類する。
#   - 追加: 雛形の新規ファイル → コピー
#   - 更新: 雛形が改良・著者は未変更 → 自動適用可（--yes で無確認）
#   - 合流: 雛形も著者も変更したが**別の場所** → 3-way マージで両立（尋ねない）
#   - 競合: 雛形も著者も**同じ場所**を変更 → diff 提示・個別確認（y/n/d）
#   - 著者データ領域（ScaffoldLock::AUTHOR_DATA_*）は分類しない。雛形で上書きせず、計画にも載せない
#
#   - テーマ（themes/<名前>/）は、雛形から来たもの（lock に記録がある）だけを更新し、著者が入れたものは
#     触らない（契約の版が合わなければ 🟡 で知らせるだけ）。theme-contract-spec.md §7.3・managed_theme_digests
#
#   合流の共通祖先は ScaffoldBase が調達する（upgrade-three-way-merge-spec.md）。
#   祖先が得られないファイルは従来どおり競合として著者に尋ねる。
#
# 1.x の配置からの移行（v2-migration-plan.md §5.3。V1Migration）:
#   1.x の雛形の CSS と画像は、著者が変えていなければ削除し、変えていれば stylesheets/_v1/ へ移す。
#   2.0 の配置（stylesheets/ の新しい分け方と themes/standard/）は、ほかの雛形のファイルと同じに追加する。
#   移す前に Git の作業ツリーがきれいかを確かめ、--yes でも全体の確認を尋ねる。
#
# custom.css の 1.x の変数の名前（css-layer-restructure-spec.md §7.2）:
#   雛形追従の後で、置き換える行を全部見せてから尋ねる（--yes でも尋ねる）。いいえなら何も変えない。
#
# 安全策:
#   - 上書き前に必ず .vs-backup/upgrade/<timestamp>/ へ元ファイルを退避
#     （.cache/ の外に置く。vs clean でキャッシュと一緒に消えないように）
#   - --dry-run はファイルシステムに一切書き込まない（lock 含む）
#   - プロジェクト外（config/book.yml なし）では雛形追従だけをスキップし、
#     本体更新・ツール更新は実行できる
# ================================================================

require 'date'
require 'fileutils'
require 'yaml'
require 'json'

require_relative 'css/legacy_tokens'
require_relative 'scaffold_lock'
require_relative 'scaffold_base'
require_relative 'scaffold_updates'
require_relative 'config_keys'
require_relative 'retired_key_remover'
require_relative 'book_comment_fixer'
require_relative 'broken_subset_cache'
require_relative 'token_resolver'
require_relative 'index/unified_terms_manager'
require_relative 'new'
require_relative 'theme'
require_relative 'v1_migration'
require_relative 'doctor'
require_relative '../version'

module VivlioStarter
  module CLI
    module UpgradeCommands
      extend self

      # 計画表の 1 行。status: :add / :add_empty / :update / :merge / :conflict / :tidy
      #
      # merged      … :merge のときだけ入る、3-way マージ後の中身
      # overlapping … :conflict のうち「祖先が取れたうえで衝突した」＝双方が
      #               本当に同じ場所を変えたもの。適用すれば著者の変更が消えるので、
      #               そう名指しできる（祖先が取れなかった競合では断定できない）
      # 改名した設定ファイル（旧名 → 新名）と、中の参照を書き換えた設定ファイル
      Renames = Data.define(:moved, :rewritten) do
        def initialize(moved: {}, rewritten: {}) = super
        def empty? = moved.empty? && rewritten.empty?
      end

      # 雛形追従の結果。aborted は全体の確認で「いいえ」と答えたとき（以後の書き換えもしない）。
      # summary は最後のまとめの行に載せる一言（例: "追加 6・更新 30"）。雛形の段を飛ばしたときは nil
      # kept_theme_files は、雛形から無くなったが著者が変えたので残したテーマのファイル（最後に 🟡 で示す）
      # retired は 1.x の配置から移したときに stylesheets/_v1/ へ移した CSS、retired_diff はその差分を見るコマンド、
      # inline_hits は 2.0 で行内の属性として読まれる原稿の箇所（どれも最後に 🟡 で示す）
      SyncResult = Data.define(:code, :new_keys, :aborted, :renames, :summary, :kept_theme_files,
                               :retired, :retired_diff, :inline_hits) do
        def initialize(code: 0, new_keys: nil, aborted: false, renames: Renames.new, summary: nil, kept_theme_files: [],
                       retired: [], retired_diff: nil, inline_hits: []) = super
      end

      # 著者データの整理の計画。book_text は計画を立てたときの book.yml の中身、
      # comments・catalog_comments は直す古い説明コメント（BookCommentFixer・改善案 #187・#202）、
      # catalog_note は分冊の本の catalog.yml の末尾に足す巻ごとの theme: の説明（改善案 #203）
      TidyPlan = Data.define(:book_text, :retired, :orphans, :pages, :dropped, :new_keys, :comments,
                             :catalog_comments, :catalog_note) do
        def book_yml? = retired.any? || new_keys&.added&.any? || comments.any?
        def empty? = paths.empty?

        # 整理で書き換えるファイル
        def paths
          [(File.join('config', 'book.yml') if book_yml?),
           (BookCommentFixer::CATALOG_YML if catalog_comments.any? || catalog_note),
           (UnifiedTermsManager::UNIFIED_FILE if orphans.any?),
           *pages, *dropped].compact
        end
      end

      PlanItem = Data.define(:relative, :status, :merged, :overlapping) do
        def initialize(merged: nil, overlapping: false, **) = super
      end

      # 著者辞書がプロジェクトに存在しない場合にだけ追加する「空の辞書」。
      # 雛形のサンプル辞書（開発リポジトリの実辞書）を配ると著者の本に無関係な
      # 用語が混入するため、空の初期形を用意する。
      EMPTY_DICTIONARY_TEMPLATES = {
        File.join('config', 'index_glossary_terms.yml') => <<~YAML,
          # 索引・用語集の統合辞書（vs index:auto → vs index:apply が管理します）
          terms: []
        YAML
        File.join('config', 'index_glossary_rejected.yml') => <<~YAML,
          # 索引候補の却下リスト（vs index:apply が管理します）
          rejected_terms: []
        YAML
        File.join('config', 'spellcheck_user_dictionary.yml') => <<~YAML,
          # スペルチェックのユーザー辞書。内蔵の辞書にない語を、正しい綴りとして登録します
          # 1 行 1 語。`vs lint --register` を実行すると、未知だった語がここへ追加されます
          []
        YAML
        File.join('config', 'textlint_allowlist.yml') => <<~YAML
          # textlint-filter-rule-allowlist で使用する除外語句リスト
          # 書籍名、資格名称、専門用語など、プロジェクト固有の除外対象を記載します
          # 正規表現も使用可能（例: "/pattern/flags"）
          []
        YAML
      }.freeze

      # 改名した設定ファイル（旧名 → 新名）。著者が編集するファイルなので、
      # 名前を変えただけでは**中身ごと読まれなくなる**——登録した表記ゆれルールや
      # 許可語が黙って効かなくなるため、雛形追従の前に移し替える。
      #
      # `textlint_prh.yml` は v0.14.0（2025-11-04）から配っており、ベータ版
      # （2026-04-26）の利用者の手元にもある。`user_words.txt` はベータの
      # 2 か月後（2026-06-30）の実装なので既存プロジェクトには無いが、
      # 開発中の本のために同じ経路で拾っておく。
      #
      # `spellcheck_allowlist.yml` は 1.0.0 の前に `spellcheck_user_dictionary.yml` へ改めた。
      # 中の語は内蔵の辞書と同じ表に読み込まれる「辞書」であって、指摘を後から外す一覧
      # （`textlint_allowlist.yml`）とは働きが違うため。`user_words.txt` も新しい名前へ直接移す。
      RENAMED_CONFIG_FILES = {
        File.join('config', 'textlint_prh.yml') => File.join('config', 'textlint_rewrite.yml'),
        File.join('config', 'user_words.txt') => File.join('config', 'spellcheck_user_dictionary.yml'),
        File.join('config', 'spellcheck_allowlist.yml') => File.join('config', 'spellcheck_user_dictionary.yml')
      }.freeze

      # 改名に伴って中身の参照も書き換えるファイル（著者が編集する設定）
      RENAMED_REFERENCES = {
        File.join('config', '.textlintrc.yml') => { './textlint_prh.yml' => './textlint_rewrite.yml' }
      }.freeze

      DIFF_PREVIEW_LINES = 20

      # 上書き・書き換えの前に元のファイルを退避する場所。.cache/ の外に置くのは、
      # vs clean がキャッシュを丸ごと消しても退避が残るようにするため。
      # 消すオプションは持たない（不要になったら著者がフォルダを削除する・51 章）。
      BACKUP_ROOT = File.join('.vs-backup', 'upgrade')

      # 以前の版の退避の置き場。キャッシュの下にあり、vs clean で消えてしまう
      LEGACY_BACKUP_ROOT = File.join(Common::CACHE_DIR, 'upgrade-backup')

      GEMFILE_LOCK = 'Gemfile.lock'

      # Gemfile.lock が固定している vivlio-starter の版を拾う。specs 節と CHECKSUMS 節に
      # 同じ綴りで現れるので先頭の 1 つだけ見る（DEPENDENCIES 節には括弧が付かない）。
      LOCKED_SELF_VERSION = /^\s+vivlio-starter \((\d[^)]*)\)/

      # 比較元の雛形ディレクトリ。テストではフィクスチャ雛形に差し替える（DI）。
      attr_writer :scaffold_source

      def scaffold_source = @scaffold_source || NewCommands::SCAFFOLD_SOURCE

      # ツール更新フェーズと自己更新の外部依存（テストで差し替える DI）
      attr_writer :tool_deps

      def tool_deps = @tool_deps || DoctorCommands::ToolUpgrader.default_deps

      # Samovar `UpgradeCommand` から呼び出すメイン処理（終了コードを返す）。
      # ①本体 gem 更新 → ②雛形追従 → ③外部ツール更新 の順に実行する（順序の理由は
      # ファイル冒頭コメント参照）。①で更新が走った場合は exec で新しい版に置き換わる
      # ため、②③は新しい版の vs が実行する。
      def run_from_command(cmd)
        options = cmd.options

        # --- Phase: ① 本体 gem 更新（--skip-self-update は再起動ループ防止も兼ねる）---
        self_result = options[:skip_self_update] ? :none : self_update!(options, tool_deps)

        # --- Phase: ② 雛形追従＋custom.css の変数の名前＋Gemfile.lock の追随（プロジェクト外はスキップ——③は場所を問わず有用）---
        sync = SyncResult.new
        theme_mismatches = []
        if gem_repository?
          Common.log_always('💡 vivlio-starter の開発リポジトリのため、雛形の追従はスキップします（書籍プロジェクトの直下で実行すると適用できます）。')
        elsif File.exist?(File.join('config', 'book.yml'))
          return 1 if uncommitted_before_migration?(options)

          move_legacy_backups!(options)
          remove_broken_subset_caches!(options)
          sync = sync_scaffold!(cmd)
          unless sync.aborted
            rename_legacy_tokens!(options)
            refresh_gemfile_lock!(options)
          end
          theme_mismatches = contract_mismatches
        else
          Common.log_always('💡 書籍プロジェクト外のため、雛形の追従はスキップします（プロジェクト直下で再実行すると適用できます）。')
        end

        # --- Phase: ③ 外部ツール更新 ---
        tools_summary = nil
        tools_code = DoctorCommands::ToolUpgrader.run!(
          { yes: options[:yes], dry_run: options[:dry_run] },
          deps: tool_deps, report: ->(text) { tools_summary = text }
        )

        # --- Phase: 改名と足した設定・読めない著者のテーマの案内（③の長い出力で流れないよう、いちばん最後に出す）---
        report_renames(sync.renames)
        report_contract_mismatches(theme_mismatches)
        report_kept_theme_files(sync.kept_theme_files)
        report_retired_stylesheets(sync.retired, sync.retired_diff)
        report_inline_attribute_hits(sync.inline_hits)
        ScaffoldUpdates.report_new_book_keys(sync.new_keys, scaffold_source:, dry_run: options[:dry_run])

        code = [self_result == :failed ? 1 : 0, sync.code, tools_code].max
        report_completion(code, scaffold: sync.summary, tools: tools_summary, dry_run: options[:dry_run])
        code
      end

      # 最後のまとめの行。どの段の報告も最後の行にならないよう、全部の段が終わった後に 1 行で出す
      # （改名の報告などで終わると、まだ続きがあるように見えて、終わったと分からなかった）。
      def report_completion(code, scaffold:, tools:, dry_run:)
        parts = [("雛形: #{scaffold}" if scaffold), ("外部ツール: #{tools}" if tools)].compact
        details = parts.empty? ? '' : "（#{parts.join('／')}）"
        if dry_run
          Common.log_result("vs upgrade --dry-run が終わりました。何も変更していません#{details}", status: :success)
        elsif code.zero?
          Common.log_result("vs upgrade が完了しました#{details}", status: :success)
        else
          Common.log_result("vs upgrade が終わりました。上の 🔴・🟡 を確かめてください#{details}", status: :warning)
        end
      end

      # gem 自身のリポジトリか。ここにも config/book.yml（本書の原稿の設定）があるので、
      # book.yml だけで判断すると書籍プロジェクトと取り違える。scaffold.lock が無いため差分が
      # すべて競合になり、[y] で gem 開発用の Gemfile・README.md が雛形のものに置き換わる
      def gem_repository? = File.exist?('vivlio-starter.gemspec')

      # 本体 gem の自己更新。新版があれば確認のうえ gem update し、新しい版の vs で
      # 同じ upgrade を再実行する（relaunch! で exec に置き換わり、戻ってこない）。
      # 更新失敗は警告して現在の版のまま続行——雛形追従・ツール更新の価値は残るため。
      # @return [Symbol] :none（新版なし）/ :skipped（案内のみ）/ :failed（更新失敗）
      def self_update!(options, deps, current: VivlioStarter::VERSION)
        latest = DoctorCommands::ToolUpgrader.latest_gem_version(deps, 'vivlio-starter')
        return :none unless latest && Gem::Version.correct?(current) &&
                            Gem::Version.new(latest) > Gem::Version.new(current)

        if options[:dry_run]
          Common.log_always("📣 vivlio-starter #{latest} が公開されています（現在 #{current}）。--dry-run のため更新しません。")
          return :skipped
        end
        unless options[:yes] || confirm_self_update?(latest, current, deps)
          Common.log_always("本体の更新をスキップしました（手動更新: gem update vivlio-starter）。今回は現在の版（#{current}）の雛形で続行します。")
          return :skipped
        end

        Common.log_always("⬆️  vivlio-starter を #{current} → #{latest} に更新しています…")
        unless DoctorCommands::ToolUpgrader.run_gem_command('gem update vivlio-starter', deps)
          Common.log_warn('vivlio-starter の更新に失敗しました。現在の版のまま続行します（手動更新: gem update vivlio-starter）。')
          return :failed
        end

        Common.log_always("🔁 vivlio-starter #{latest} で続きを実行します…")
        relaunch!(options)
      end

      # --- Phase: 分類（三者比較）以降の雛形追従フェーズ ---
      def sync_scaffold!(cmd)
        # --- Phase: 分類（三者比較） ---
        Common.log_summary("雛形との差分を確認しています…（gem #{VivlioStarter::VERSION} の雛形）")
        lock = ScaffoldLock.read
        scaffold_all = ScaffoldLock.digest_scaffold(scaffold_source)
        scaffold_digests = managed_theme_digests(scaffold_all, lock)
        warn_missing_lock if lock.nil?
        tidy = plan_tidy(lock)
        renames = plan_renames
        removed, kept = plan_theme_removals(scaffold_all, lock)
        # 改名の先のファイルは、改名で用意されるので雛形からは足さない（足すと空の辞書で塞がる）
        plan = build_plan(scaffold_digests, lock).reject { renames.moved.value?(it.relative) }
        plan = with_rename_rows(with_tidy_rows(plan, tidy), renames) + removed

        # --- Phase: 1.x の配置からの移行（v2-migration-plan.md §5.3 の 2・4・7、§5.2 の走査） ---
        migrating = V1Migration.legacy?(scaffold_source:)
        v1_items = migrating ? V1Migration.plan(lock&.dig(:files) || {}, scaffold_digests, ScaffoldBase.installed_scaffold_dirs) : []
        plan += v1_items.map { PlanItem.new(relative: it.relative, status: it.action) }
        retired = v1_items.select { it.action == :retire }.map(&:relative)
        retired_diff = V1Migration.diff_command(retired, lock&.dig(:files) || {}, ScaffoldBase.installed_scaffold_dirs)
        inline_hits = migrating ? V1Migration.inline_attribute_hits(V1Migration.manuscript_paths) : []

        # --- Phase: 計画表示（改名と著者データの整理も、確認の前に見せる） ---
        Common.log_always('📦 この本を 1.x の配置から 2.0 の配置へ移します（1.x の雛形の CSS を片付け、2.0 の CSS とテーマを置きます）') if migrating
        # 同じファイル（book.yml・catalog.yml）に整理と名前の書き換えが重なれば、両方の行を見せる
        display_plan(plan, tidy_details(tidy).merge(rename_details(renames)) { |_, tidied, renamed| tidied + renamed }
                                             .merge(retire_details(retired)) { |_, shown, retiring| shown + retiring })
        if plan.empty?
          Common.log_result('プロジェクトは雛形の最新状態です。', status: :success)
          return SyncResult.new(new_keys: tidy.new_keys, summary: '最新') if cmd.options[:dry_run]

          save_lock_and_base!(scaffold_digests, lock, applied: [])
          return SyncResult.new(new_keys: tidy.new_keys, summary: '最新', kept_theme_files: kept)
        end
        if cmd.options[:dry_run]
          finish_dry_run(plan)
          return SyncResult.new(new_keys: tidy.new_keys, summary: "変更できるもの #{plan.size} 件", inline_hits:)
        end

        # --- Phase: 適用（改名 → 追加・更新・合流 → 競合の個別確認） ---
        applied, skipped, backup_dir = apply_plan(cmd, plan, renames, migrating:)
        return SyncResult.new(aborted: true, summary: '適用しませんでした') if applied.nil? # 全体確認で中止

        # --- Phase: lock・基準の更新 → 著者データの整理 → 完了報告 ---
        save_lock_and_base!(scaffold_digests, lock, applied:, skipped:)
        backup_dir, new_keys = apply_tidy(tidy, lock, backup_dir)
        summary = print_summary(plan, applied, skipped, backup_dir)
        SyncResult.new(new_keys:, renames:, summary:, kept_theme_files: kept, retired:, retired_diff:, inline_hits:)
      end

      private

      # Gemfile.lock が指す vivlio-starter を、いま動いている版へ合わせる。
      #
      # upgrade の仕事は「プロジェクトを新しい版に合わせること」なので、雛形だけ進めて
      # lock を置き去りにすると半端に終わる。置き去りの lock は、著者が `bundle exec vs`
      # や `bundle install` を使う場面で「その版が無い」と言って止まる——古い版が yank
      # 済みの prerelease だと、ネットワークがあっても解決できない（実例: rc.2 は
      # 2026-08-22 に yank 済み）。
      #
      # 確認は求めない。触るのは生成物である lock だけで、入るのはプロジェクトが
      # すでに Gemfile で宣言している gem である。upgrade を打った時点で意思は足りている。
      def refresh_gemfile_lock!(options)
        return unless File.exist?(GEMFILE_LOCK)

        locked = locked_self_version
        return if locked.nil? || locked == Gem::Version.new(VivlioStarter::VERSION)

        if options[:dry_run]
          Common.log_always("📣 Gemfile.lock は #{locked} を指しています（現在 #{VivlioStarter::VERSION}）。--dry-run のため更新しません。")
          return
        end

        Common.log_always("⬆️  Gemfile.lock を追随させています（#{locked} → #{VivlioStarter::VERSION}）…")
        if DoctorCommands::ToolUpgrader.run_gem_command('bundle update vivlio-starter', tool_deps)
          Common.log_result("Gemfile.lock を #{VivlioStarter::VERSION} に合わせました。", status: :success)
        else
          Common.log_warn('Gemfile.lock の更新に失敗しました。手元で bundle update vivlio-starter を実行してください' \
                          '（vs コマンド自体は lock を見ないため、このままでも執筆は続けられます）。')
        end
      end

      # 作り置きの図のうち、Adobe Acrobat で字が抜ける字の組（maxp が小さい）を抱いたものを消す
      # （改善案 #227）。1.0.0 までに作った図が残っている本で、次の vs build に作り直させる。
      #
      # 確認は求めない（refresh_gemfile_lock! と同じ考え）。消すのは vs が作った作り置きだけで、
      # 原稿から同じものを作り直せる。雛形の更新を「いいえ」で断っても消す。
      def remove_broken_subset_caches!(options)
        broken = BrokenSubsetCache.scan
        return if broken.empty?

        if options[:dry_run]
          Common.log_always("📣 Acrobat で字が抜ける書体を抱いた作り置きの図 #{broken.size} 個を消します。--dry-run のため消しません。")
          return
        end

        BrokenSubsetCache.remove!(broken)
        Common.log_result("Acrobat で字が抜ける書体を抱いた作り置きの図 #{broken.size} 個を消しました。" \
                          '次の vs build で作り直します', status: :success)
      end

      # 以前の版が .cache/vs/upgrade-backup/ に残した退避を .vs-backup/upgrade/ へ移す。
      # 放っておくと、次の vs clean でキャッシュと一緒に消える。
      #
      # 確認は求めない（refresh_gemfile_lock! と同じ考え）。動かすのは vs upgrade 自身が
      # 作った退避だけで、中身は変えない。雛形の更新を「いいえ」で断っても移す。
      def move_legacy_backups!(options)
        return unless File.directory?(LEGACY_BACKUP_ROOT)

        stamps = Dir.children(LEGACY_BACKUP_ROOT).sort
        if options[:dry_run]
          unless stamps.empty?
            Common.log_always("📣 以前の退避 #{stamps.size} 件を #{BACKUP_ROOT}/ へ移します。--dry-run のため移しません。")
          end
          return
        end

        stamps.each { merge_backup!(File.join(LEGACY_BACKUP_ROOT, it), File.join(BACKUP_ROOT, it)) }
        FileUtils.rm_rf(LEGACY_BACKUP_ROOT)
        Common.log_result("以前の退避 #{stamps.size} 件を #{BACKUP_ROOT}/ へ移しました", status: :success) unless stamps.empty?
      end

      # 退避 1 回分を移す。同じ日時のフォルダが移し先にもあるときは、移し先に無いファイルだけを
      # 足す（同じ秒の退避は最初の中身を残す、backup! と同じ扱い）。
      def merge_backup!(source, destination)
        unless File.exist?(destination)
          FileUtils.mkdir_p(File.dirname(destination))
          FileUtils.mv(source, destination)
          return
        end

        Dir.glob('**/*', File::FNM_DOTMATCH, base: source).each do |relative|
          from = File.join(source, relative)
          to = File.join(destination, relative)
          next if File.directory?(from) || File.exist?(to)

          FileUtils.mkdir_p(File.dirname(to))
          FileUtils.mv(from, to)
        end
      end

      # 古い版から持ち越した著者データを、今の版に合わせて片づける計画（改善案.md #114）。
      #   - book.yml の廃止キー（読まれないのに、どのコマンドでも警告が出続ける）
      #   - 雛形で増えた book.yml のキー（scaffold-update-notice-spec.md §10）
      #   - 雛形で誤りを直した book.yml・catalog.yml の説明コメント（改善案 #187・#202）
      #   - 分冊の本の catalog.yml に、巻ごとに章扉・節絵を変える説明（改善案 #203）
      #   - 原稿の無い章を指す索引辞書の main:（ベータ版の雛形が配った本書の辞書の名残など）
      #   - contents/ に残った、今の版では使わない特別ページ
      #   - 雛形から外したファイル（ScaffoldLock::RETIRED_FILES・改善案.md #149）
      #
      # 雛形追従と違い、著者データ領域に手を入れる。だから計画の表に載せ、同じ確認に含める。
      # 確認の後に整理すると、何が変わるのかを知らないまま答えることになり、「いいえ」と
      # 答えてもファイルが書き換わる。
      def plan_tidy(lock)
        book_text = File.read(File.join('config', 'book.yml'), encoding: 'utf-8')
        TidyPlan.new(book_text:,
                     retired: RetiredKeyRemover.authored(book_text, ConfigKeys::RETIRED.keys),
                     orphans: UnifiedTermsManager.new.orphan_main_references,
                     pages: stale_system_pages,
                     dropped: retired_scaffold_files,
                     new_keys: ScaffoldUpdates.plan_new_book_keys(lock, scaffold_source:),
                     comments: BookCommentFixer.corrections(book_text),
                     catalog_comments: catalog_comment_corrections,
                     catalog_note: catalog_volume_theme_note)
      end

      # 整理で書き換えるファイルを計画の行にする
      def with_tidy_rows(plan, tidy) = plan + tidy.paths.map { PlanItem.new(relative: it, status: :tidy) }

      # 確認の後で整理を実行する。失う設定は無いので、退避を取って何をしたかを示す。
      # @return [Array(String?, BookKeyInserter::Result?)] バックアップ先と、足した設定の結果
      def apply_tidy(tidy, lock, backup_dir)
        return [backup_dir, tidy.new_keys] if tidy.empty?

        # --- Phase: book.yml の廃止キー（移した先のあるキーは移し、ほかは消す） ---
        book_yml = File.join('config', 'book.yml')
        if tidy.retired.any?
          moved, removed = tidy.retired.partition { moved_key_target(it) }
          rewritten = moved.reduce(tidy.book_text) do |text, path|
            text && RetiredKeyRemover.move(text, path, moved_key_target(path))
          end
          rewritten = RetiredKeyRemover.remove(rewritten, removed) if rewritten && removed.any?
          if rewritten
            backup_dir = backup!(book_yml, backup_dir)
            File.write(book_yml, rewritten, encoding: 'utf-8')
          else
            todo = moved.map { "#{it.join('.')} を #{moved_key_target(it).join('.')} へ移し" } +
                   removed.map { "#{it.join('.')} を消し" }
            Common.log_warn("#{book_yml} の廃止キーを自動で直せませんでした（書き方を読み取れない）",
                            detail: "#{todo.join('、')}てください")
          end
        end

        # --- Phase: 雛形で増えたキー（廃止キーを整理した後の中身へ差し込む） ---
        new_keys, backup_dir = add_new_book_keys!(lock, backup_dir)

        # --- Phase: 誤りを直した説明コメント（キーを整理した後の中身を直す） ---
        backup_dir = fix_book_comments!(book_yml, backup_dir) if tidy.comments.any?
        backup_dir = fix_book_comments!(BookCommentFixer::CATALOG_YML, backup_dir) if tidy.catalog_comments.any?
        backup_dir = append_catalog_note!(tidy.catalog_note, backup_dir) if tidy.catalog_note

        # --- Phase: 索引辞書の main: ---
        if tidy.orphans.any?
          backup_dir = backup!(UnifiedTermsManager::UNIFIED_FILE, backup_dir)
          UnifiedTermsManager.new.forget_missing_chapters!
        end

        # --- Phase: 使われなくなった特別ページ ---
        tidy.pages.each do |page|
          backup_dir = backup!(page, backup_dir)
          FileUtils.rm(page)
        end

        # --- Phase: 雛形から外したファイル ---
        tidy.dropped.each do |relative|
          backup_dir = backup!(relative, backup_dir)
          FileUtils.rm(relative)
        end

        Common.log_result("整理しました（バックアップ: #{backup_dir}/）", status: :success) if backup_dir
        [backup_dir, new_keys]
      end

      # 雛形で誤りを直した説明コメントを、今の文言に直す（改善案 #187・#202）。値とほかのコメントには触れない
      # @param path [String] BookCommentFixer::BOOK_YML か CATALOG_YML
      # @return [String] バックアップ先
      def fix_book_comments!(path, backup_dir)
        backup_dir = backup!(path, backup_dir)
        text = File.read(path, encoding: 'utf-8')
        File.write(path, BookCommentFixer.apply(text, file: path), encoding: 'utf-8')
        backup_dir
      end

      # catalog.yml の直すコメント。catalog.yml の無い本には直すものが無い
      def catalog_comment_corrections
        path = BookCommentFixer::CATALOG_YML
        File.file?(path) ? BookCommentFixer.corrections(File.read(path, encoding: 'utf-8'), file: path) : []
      end

      # 分冊の本の catalog.yml の末尾に足す説明（改善案 #203）。足さない本は nil
      def catalog_volume_theme_note
        path = BookCommentFixer::CATALOG_YML
        scaffold = File.join(scaffold_source, path)
        return nil unless File.file?(path) && File.file?(scaffold)

        BookCommentFixer.volume_theme_note(File.read(path, encoding: 'utf-8'), File.read(scaffold, encoding: 'utf-8'))
      end

      # 説明を catalog.yml の末尾に足す。古いコメントを直した後の中身に足す
      # @return [String] バックアップ先
      def append_catalog_note!(note, backup_dir)
        path = BookCommentFixer::CATALOG_YML
        backup_dir = backup!(path, backup_dir)
        File.write(path, BookCommentFixer.append_note(File.read(path, encoding: 'utf-8'), note), encoding: 'utf-8')
        backup_dir
      end

      # 雛形で増えたキーを book.yml へ足す（scaffold-update-notice-spec.md §10）。
      # @return [Array(BookKeyInserter::Result?, String?)] 知らせに使う結果と、バックアップ先
      def add_new_book_keys!(lock, backup_dir)
        plan = ScaffoldUpdates.plan_new_book_keys(lock, scaffold_source:)
        return [plan, backup_dir] if plan.nil? || plan.added.empty?

        book_yml = File.join('config', 'book.yml')
        backup_dir = backup!(book_yml, backup_dir)
        File.write(book_yml, plan.text, encoding: 'utf-8')
        [plan, backup_dir]
      end

      # contents/ に残った扉・免責・奥付・部扉の原稿（改善案.md #114）。
      #
      # 古い版はこれらを contents/ に置いていたが、今の版はビルドのたびに book.yml から
      # .cache/vs/ に作り直し、contents/ のものは読まない（TokenResolver::Resolver）。
      # 残っていると、著者が直しても紙面が変わらず戸惑うので、退避して消す。
      # 消しても紙面は変わらない。`_README.md` など、ほかの `_` で始まるファイルは触らない。
      # @return [Array<String>] プロジェクト直下からの相対パス
      def stale_system_pages
        Dir.glob(File.join(Common::CONTENTS_DIR, '_*.md')).select do |path|
          name = File.basename(path, '.md')
          TokenResolver::Resolver::CACHED_SYSTEM_FILES.include?(name) || name.match?(/\A_part\d+\z/)
        end.sort
      end

      # 雛形から外したファイルのうち、本から消してよいもの（改善案.md #149）。
      # 雛形が配った版のままのものだけを消す。手を加えてあれば残し、消してよいかを著者に任せる
      # @return [Array<String>] プロジェクト直下からの相対パス
      def retired_scaffold_files
        dropped, kept = ScaffoldLock.retired_files_in_project
        kept.each do |relative|
          Common.log_warn("#{relative} は雛形から外しましたが、手を加えてあるので残します",
                          detail: "#{ScaffoldLock::RETIRED_FILES.fetch(relative).reason}。不要なら削除してください")
        end
        dropped
      end

      # 値を別のキーへ移した廃止キーなら、移した先のパス（multivolume-spec.md §3.5）
      # @param path [Array<String>] 例: ["output", "cover"]
      # @return [Array<String>, nil] 例: ["book", "cover"]
      def moved_key_target(path)
        ConfigKeys.moves[path.map(&:to_sym)]&.map(&:to_s)
      end

      # 移す廃止キーの知らせ。移した先がすでに書かれていれば、そちらを残すので、値が違えば両方を示す
      # @param written [Hash] 書き換える前の book.yml
      def moved_key_details(from, to, written)
        old_value = written.dig(*from)
        return ["#{from.join('.')} を #{to.join('.')} へ移します（#{old_value}）"] unless written.dig(*to[0...-1])&.key?(to.last)

        kept = written.dig(*to)
        lines = ["#{to.join('.')} がすでにあるので、#{from.join('.')} の行を削除します"]
        lines << "#{to.join('.')}: #{kept} を残し、#{from.join('.')}: #{old_value} を削除します" unless kept == old_value
        lines
      end

      # 整理の行の下に並べる詳細（ファイルごと）。著者データに手を入れるので、確認の前に見せる
      # @return [Hash{String => Array<String>}]
      def tidy_details(tidy)
        details = { File.join('config', 'book.yml') => book_yml_details(tidy),
                    BookCommentFixer::CATALOG_YML => catalog_details(tidy) }
        if tidy.orphans.any?
          chapters = tidy.orphans.values.flatten.uniq
          listed = chapters.first(3).join('・') + (chapters.size > 3 ? " ほか #{chapters.size - 3} 章" : '')
          details[UnifiedTermsManager::UNIFIED_FILE] = ["原稿の無い章（#{listed}）を指す主要参照を外します（#{tidy.orphans.size} 語）",
                                                        '外した語は、次の vs index:auto が主要参照の候補を出します']
        end
        tidy.pages.each { details[it] = ['今の版では使わないので削除します（扉・免責・奥付は book.yml から作ります）'] }
        tidy.dropped.each { details[it] = ["雛形から外したので削除します（#{ScaffoldLock::RETIRED_FILES.fetch(it).reason}）"] }
        details
      end

      def book_yml_details(tidy)
        moved, removed = tidy.retired.partition { moved_key_target(it) }
        written = moved.any? ? (YAML.safe_load(tidy.book_text, aliases: true) || {}) : {}
        lines = moved.flat_map { moved_key_details(it, moved_key_target(it), written) }
        lines << "廃止キーを削除します（#{removed.map { it.join('.') }.join('・')}）" if removed.any?

        added = tidy.new_keys&.added.to_a
        lines << "新しい設定キーを追加します（#{added.first}#{" ほか #{added.size - 1} 件" if added.size > 1}）" if added.any?
        lines.concat(tidy.comments.map { comment_detail(it) })
      end

      def catalog_details(tidy)
        lines = tidy.catalog_comments.map { comment_detail(it) }
        lines << "末尾に、巻ごとに章扉・節絵を変える説明（#{BookCommentFixer::VOLUME_THEME_HEADING.delete_prefix('# ')}）を足します" if tidy.catalog_note
        lines
      end

      def comment_detail(correction) = "#{correction.key} の説明を直します（#{correction.old} → #{correction.new}）"

      # @return [Gem::Version, nil] lock が読めない・自分の行が無い・版が壊れていれば nil
      def locked_self_version
        found = File.read(GEMFILE_LOCK, encoding: 'utf-8')[LOCKED_SELF_VERSION, 1]
        found && Gem::Version.correct?(found) ? Gem::Version.new(found) : nil
      rescue StandardError
        nil
      end

      # 旧名の設定ファイルを新名へ移す計画と、参照している設定の書き換えの計画。
      # 新名が既にあるなら触らない（著者が手で移した後の再実行を壊さない）。
      # 著者のファイルの名前を変えるので、計画の表に載せて同じ確認に含め、確認の後で行う。
      def plan_renames
        moved = RENAMED_CONFIG_FILES.select { |old, new| File.exist?(old) && !File.exist?(new) }
        rewritten = RENAMED_REFERENCES.select do |path, pairs|
          File.exist?(path) && pairs.any? { |from, _| File.read(path, encoding: 'utf-8').include?(from) }
        end
        Renames.new(moved:, rewritten:)
      end

      def with_rename_rows(plan, renames)
        rows = (renames.moved.keys + renames.rewritten.keys).map { PlanItem.new(relative: it, status: :rename) }
        plan + rows
      end

      def rename_details(renames)
        details = renames.moved.to_h { |old, new| [old, ["→ #{new}（中身はそのままです）"]] }
        renames.rewritten.each do |path, pairs|
          details[path] = pairs.map { |from, to| "中で指している #{from} を #{to} に書き換えます" }
        end
        details
      end

      # 確認の後、雛形を適用する前に名前を変える（雛形の比較は新しい名前で行っている）。
      # 書き換える設定は退避してから直す。名前を変えるだけのファイルは中身が変わらないので退避しない。
      def apply_renames!(renames, backup_dir)
        renames.moved.each { |old, new| FileUtils.mv(old, new) }
        renames.rewritten.each do |path, pairs|
          backup_dir = backup!(path, backup_dir)
          body = File.read(path, encoding: 'utf-8')
          pairs.each { |from, to| body = body.gsub(from, to) }
          File.write(path, body, encoding: 'utf-8')
        end
        backup_dir
      end

      # 名前を変えたことは、ログの段階を問わず最後にもう一度示す。計画の表はツールの更新の
      # 出力で流れてしまい、著者が自分のファイルが消えたと思って古い名前で作り直さないように。
      def report_renames(renames)
        return if renames.empty?

        indent = Common::DETAIL_INDENT
        Common.log_result('設定ファイルの名前を変えました（中身はそのままです）', status: :success)
        renames.moved.each { |old, new| Common.log_always("#{indent}#{old} → #{new}") }
        renames.rewritten.each_key { Common.log_always("#{indent}#{it}: 中で指している名前も書き換えました") }
      end

      # ================================================================
      # テーマ（theme-contract-spec.md §7.3）
      # ================================================================

      # 雛形の themes/ のうち、この本で更新するテーマのファイルだけを残す。残さなかったファイルは計画に
      # 載らず、lock からも記録が消える。
      #   - 本にあり、lock に記録があるテーマ: 雛形から来たテーマ（vs new・vs theme:add で入れた同梱の
      #     テーマ）。ほかの雛形のファイルと同じに更新する
      #   - 本にあり、lock に記録が無いテーマ: 著者が入れたテーマなので触らない
      #   - 本に無いテーマ: 本が使う（theme.name とその extends:）ときだけ足す。1.x の本は themes/ を
      #     持たないので、ここで standard が入る。ほかの同梱のテーマは足さない（vs theme:add で入れる。§7.1）
      # @param scaffold_digests [Hash{String => String}] 雛形の全部のファイルのハッシュ表
      # @param lock [Hash, nil]
      # @return [Hash{String => String}]
      def managed_theme_digests(scaffold_digests, lock)
        lock_files = lock&.dig(:files) || {}
        used = used_theme_names
        scaffold_digests.select do |relative, _|
          name = relative[%r{\A#{Theme::DIR}/([^/]+)/}, 1] or next true

          dir = File.join(Theme::DIR, name)
          File.directory?(dir) ? recorded_theme?(dir, lock_files) : used.include?(name)
        end
      end

      def recorded_theme?(dir, lock_files) = lock_files.each_key.any? { it.start_with?("#{dir}/") }

      # 本が使うテーマ（theme.name と、その extends: の 1 段）。Common::CONFIG は読まない——vs upgrade は
      # 廃止キーの残った book.yml でも動き、CONFIG の読み込みの時点と作業ディレクトリが合うとも限らない。
      # theme.name を書いていなければ、本の種類の既定のテーマ（小説は novel。BookProfile）
      # @return [Array<String>]
      def used_theme_names
        book = YAML.safe_load_file(File.join('config', 'book.yml'), permitted_classes: [Date, Time], aliases: true)
        written = (book.dig('theme', 'name') if book.is_a?(Hash) && book['theme'].is_a?(Hash)).to_s.strip
        name = written.empty? ? type_theme_name(book) : written
        [name, theme_extends(name)].compact
      rescue StandardError
        [Theme::DEFAULT_NAME]
      end

      def type_theme_name(book)
        raw = book.is_a?(Hash) ? book.to_h { |key, value| [key.to_sym, value.is_a?(Hash) ? value.transform_keys(&:to_sym) : value] } : {}
        BookProfile.default_for(raw, %i[theme name]) || Theme::DEFAULT_NAME
      end

      # テーマの extends:。本のテーマを先に、無ければ雛形の同じ名前のテーマを読む
      def theme_extends(name)
        path = [File.join(Theme::DIR, name), File.join(scaffold_source, Theme::DIR, name)]
               .map { File.join(it, Theme::Manifest::FILE) }.find { File.file?(it) }
        manifest = path && YAML.safe_load_file(path)
        manifest['extends'] if manifest.is_a?(Hash) && manifest['extends'].is_a?(String)
      rescue StandardError
        nil
      end

      # 雛形から無くなったテーマのファイル（theme-contract-spec.md §7.3）。テーマのディレクトリは置いた
      # ファイルが読まれる（出力先の CSS）ので、残すと消えたはずの規則が効き続ける。対象は lock に記録の
      # あるファイル（＝雛形から来たテーマのファイル）だけで、著者が足したファイルと著者のテーマは見ない。
      # 本の中身が lock の記録と同じなら削除の行にし、著者が変えていれば残して最後に知らせる。
      # lock の記録は、どちらも record_lock! が「雛形に無いファイル」として落とす
      # @param scaffold_all [Hash{String => String}] 今の雛形の全ファイル（テーマで絞る前）
      # @return [Array(Array<PlanItem>, Array<String>)] 削除の行と、残すファイル
      def plan_theme_removals(scaffold_all, lock)
        gone = (lock&.dig(:files) || {}).select do |relative, _|
          relative.start_with?("#{Theme::DIR}/") && !scaffold_all.key?(relative) && File.file?(relative)
        end
        removed, kept = gone.partition { |relative, digest| ScaffoldLock.file_digest(relative) == digest }
        [removed.map { |relative, _| PlanItem.new(relative:, status: :remove) }, kept.map(&:first).sort]
      end

      # 出力先の CSS（epub*.css・kindle*.css。テーマのディレクトリの直下）は、置いてあるかぎり読まれる
      def report_kept_theme_files(paths)
        paths.each do |path|
          read = File.dirname(path).count('/') == 1 && File.basename(path).match?(/\A(?:epub|kindle)[\w-]*\.css\z/)
          Common.log_warn("#{path} は雛形から無くなったファイルですが、変更があるので残しました",
                          detail: read ? '置いてあるかぎり読まれます。要らなければ削除してください' : '読まれません')
        end
      end

      # 著者が入れたテーマ（lock に記録が無い）のうち、この vs が契約の版か requires_vs: で読めないもの。
      # 著者のテーマは更新しないので、合わないことだけを知らせる。theme.yml の書き方の誤りは vs theme:check と
      # vs build が示すので、ここでは挙げない
      # @return [Array(String, Theme::Error)] テーマのディレクトリと誤り
      def contract_mismatches
        lock_files = ScaffoldLock.read&.dig(:files) || {}
        Dir.glob("*/#{Theme::Manifest::FILE}", base: Theme::DIR).map { File.dirname(it) }.sort.filter_map do |name|
          dir = File.join(Theme::DIR, name)
          next if recorded_theme?(dir, lock_files)

          manifest = begin
            Theme::Manifest.load(dir, root: '.')
          rescue Theme::Error
            next
          end
          Theme::Contract.check!(manifest)
          nil
        rescue Theme::Error => e
          [dir, e]
        end
      end

      # Contract の誤りの案内（「vs upgrade で vs を新しく」）は、vs upgrade の最後では次の手にならない。
      # 版の事実だけを残し、テーマを入れ替える手を示す
      def report_contract_mismatches(mismatches)
        mismatches.each do |dir, error|
          facts = Array(error.detail).reject { it.include?('vs upgrade') || it.include?('入れ替えて') }
          Common.log_warn(error.message,
                          detail: [*facts, "#{dir}/ は著者が入れたテーマなので、vs upgrade は更新していません",
                                   '→ この vs に合う版のテーマを、vs theme:add で入れ直してください'])
        end
      end

      # ================================================================
      # 1.x の配置からの移行（v2-migration-plan.md §5.3。V1Migration）
      # ================================================================

      # 1.x の配置から移す前に、Git の作業ツリーがきれいかを確かめる（§5.3 の最後）。
      # 移行の変更が著者の作業中の変更と混ざると、移行だけを見直す・戻すことができない。
      # --dry-run は何も書かないので確かめない
      # @return [Boolean] 止めたら true
      def uncommitted_before_migration?(options)
        return false if options[:dry_run] || !V1Migration.legacy?(scaffold_source:)

        changes = V1Migration.uncommitted_changes
        return false if changes.empty?

        shown = changes.first(5).map { "  #{it.strip}" }
        shown << "  ほか #{changes.size - 5} 件" if changes.size > 5
        Common.log_error('この本を 2.0 の配置へ移す前に、コミットしていない変更をコミットしてください',
                         detail: ['コミットしていない変更:', *shown,
                                  '→ git add -A && git commit -m "2.0 へ移す前の状態" の後に、vs upgrade をもう一度実行してください',
                                  '移行の変更が 1 つのコミットにまとまり、git diff で見直し、git checkout で戻せます'])
        Common.log_result('vs upgrade を中止しました（何も変更していません）', status: :failure)
        true
      end

      # 移す CSS の行の下に、移す先を示す
      def retire_details(retired) = retired.to_h { [it, ["→ #{V1Migration.retired_path(it)}（2.0 では読みません）"]] }

      # 著者が変えた 1.x の雛形の CSS を stylesheets/_v1/ へ移す。中身は変えないので退避は取らない
      def retire!(relative)
        FileUtils.mkdir_p(V1Migration::RETIRE_DIR)
        FileUtils.mv(relative, V1Migration.retired_path(relative))
      end

      # 1.x の雛形の画像を消して空いたディレクトリ（stylesheets/images/bundled/ など）を消す
      def prune_empty_image_dirs
        return unless File.directory?(V1Migration::IMAGES_DIR)

        Dir.glob('**/', base: V1Migration::IMAGES_DIR).sort_by { -it.count('/') }.each do |relative|
          dir = File.join(V1Migration::IMAGES_DIR, relative)
          Dir.rmdir(dir) if Dir.empty?(dir)
        end
      end

      # 移したファイルと、次にすること（§5.3 の 7）。計画の表は外部ツールの更新の出力で流れるので、最後に出す
      def report_retired_stylesheets(retired, diff_command)
        return if retired.empty?

        detail = retired.map do |relative|
          scope = V1Migration.page_scope(relative)
          scope ? "#{V1Migration.retired_path(relative)}（1.x で読んでいたページ: #{scope}）" : V1Migration.retired_path(relative)
        end
        detail << '2.0 では、これらのファイルは読み込まれません'
        detail << '変更した規則を stylesheets/custom.css へ写してください（custom.css は、ほかのどの CSS よりも優先されます）'
        if retired.any? { V1Migration.page_scope(it) }
          example = retired.filter_map { V1Migration.page_scope(it) }.first
          detail << "custom.css はすべてのページで読まれるので、写す規則の選択子の前に、読んでいたページを付けてください（例: #{example} .book-title）"
        end
        detail << "雛形との違いは次のコマンドで見られます: #{diff_command}" if diff_command
        Common.log_warn("雛形の CSS のうち、変更のあった #{retired.size} ファイルを #{V1Migration::RETIRE_DIR}/ へ移しました",
                        detail:)
      end

      # 2.0 で行内の属性として読まれる原稿の箇所（v2-migration-plan.md §5.2）。
      # 1.x では `[文字]` が索引の印として読まれ（索引の無い本では角かっこを外し）、`{.class}` は字のまま
      # 紙面に出ていた。2.0 では `[文字]` が class の付いた span になり、索引語にならない。
      # 1.x はこの書き方を紹介していないので、原稿にあるのは行内の属性のつもりで書いた箇所と見て、
      # 直し方は示さない。組まれ方が変わる場所だけを示す（行末の段落に付けるクラスは 1.x と同じに組むので数えない）
      def report_inline_attribute_hits(hits)
        return if hits.empty?

        places = hits.first(10).map { "#{it.path}:#{it.lineno} - #{it.line}" }
        places << "ほか #{hits.size - 10} か所" if hits.size > 10
        Common.log_warn("原稿に「[文字]{.class}」の形が #{hits.size} か所あります。2.0 ではこの形を行内の属性として読み、" \
                        '[文字] を class の付いた span で組みます（索引語にはなりません）',
                        detail: places)
      end

      # ================================================================
      # custom.css の 1.x の変数の名前（css-layer-restructure-spec.md §7.2）
      # ================================================================

      CUSTOM_CSS = File.join('stylesheets', 'custom.css')

      # custom.css の 1.x の変数の名前を、新しい名前へ置き換える。著者のファイルなので、置き換える行を
      # 全部見せてから、--yes でも必ず尋ねる（競合と同じ扱い。--yes は競合以外を確認なしで適用する）。
      # いいえなら何も変えない。今の名前のままでも別名で効くので、断っても組み上がりは変わらない
      def rename_legacy_tokens!(options)
        return unless File.file?(CUSTOM_CSS)

        css = File.read(CUSTOM_CSS, encoding: 'utf-8')
        lines = Css::LegacyTokens.rename_lines(css)
        return if lines.empty?

        # --- Phase: 置き換える行と、残す行を全部見せる ---
        replaced, kept = lines.partition { !it.cyclic }
        print_token_renames(replaced, kept)
        return if replaced.empty?

        if options[:dry_run]
          Common.log_always('   --dry-run のため置き換えません')
          return
        end

        # --- Phase: 確認と書き換え ---
        unless Common.confirm?("#{CUSTOM_CSS} を書き換えますか？")
          Common.log_always("   #{CUSTOM_CSS} は変えていません（1.x の名前のままでも効きます）")
          return
        end

        backup_dir = backup!(CUSTOM_CSS, nil)
        File.write(CUSTOM_CSS, Css::LegacyTokens.renamed_css(css), encoding: 'utf-8')
        Common.log_result("#{CUSTOM_CSS} の変数の名前を置き換えました（#{replaced.size} 行・バックアップ: #{backup_dir}/）",
                          status: :success)
      end

      def print_token_renames(replaced, kept)
        Common.log_always('')
        unless replaced.empty?
          Common.log_always("📋 #{CUSTOM_CSS} の 1.x の変数の名前を、新しい名前に置き換えます（#{replaced.size} 行）:")
          replaced.each do |line|
            Common.log_always(format('   %5d 行目  - %s', line.lineno, line.before.strip))
            Common.log_always("               + #{line.after.strip}")
          end
        end
        return if kept.empty?

        Common.log_always("💡 #{CUSTOM_CSS} の次の行は変えません（1.x の名前を新しい名前の別名として定義した行で、" \
                          '置き換えると自分自身を読む定義になります。要らなければ削除してください）:')
        kept.each { Common.log_always(format('   %5d 行目    %s', it.lineno, it.before.strip)) }
      end

      def warn_missing_lock
        Common.log_warn('scaffold.lock が見つかりません（本機能導入前のプロジェクト）。現物と雛形を直接比較し、差分のあるファイルは安全側に倒してすべて「競合」として確認します。')
      end

      # 雛形の全ファイルを §1.2 の表にしたがって分類する
      # @param scaffold_digests [Hash{String => String}] 現在の雛形のハッシュ表
      # @param lock [Hash, nil] ScaffoldLock.read の結果
      # @return [Array<PlanItem>] :latest（表示不要）は含まない
      def build_plan(scaffold_digests, lock)
        lock_files = lock&.dig(:files) || {}
        roots = ScaffoldBase.ancestor_roots

        scaffold_digests.filter_map do |relative, scaffold_digest|
          status =
            if ScaffoldLock.author_data?(relative)
              classify_author_data(relative)
            else
              ScaffoldLock.classify(relative, scaffold_digest, lock_files)
            end
          next if status.nil? || status == :latest

          if status == :conflict
            plan_for_conflict(relative, lock_files[relative], roots)
          else
            PlanItem.new(relative:, status:)
          end
        end
      end

      # 競合と分類されたファイルを 3-way マージにかける。祖先が取れて衝突なく
      # 合流できたなら :merge（尋ねない）、そうでなければ従来どおり :conflict。
      def plan_for_conflict(relative, lock_digest, roots)
        base = ScaffoldBase.ancestor_path(relative, lock_digest, roots)
        return PlanItem.new(relative:, status: :conflict) if base.nil?

        merged = ScaffoldBase.merge(base, relative, File.join(scaffold_source, relative))
        return PlanItem.new(relative:, status: :merge, merged:) if merged

        PlanItem.new(relative:, status: :conflict, overlapping: true)
      end

      # 著者データ領域の分類。雛形で上書きしないので、計画に載せるのは足りない辞書だけ。
      # 雛形に同じ名前のファイル（contents/99-postface.md）があっても、中身は関係が無い
      # @return [Symbol, nil] :add_empty / nil（表示不要）
      def classify_author_data(relative)
        :add_empty if !File.exist?(relative) && EMPTY_DICTIONARY_TEMPLATES.key?(relative)
      end

      STATUS_LABELS = {
        add: ['追加', '雛形の新規ファイル'],
        add_empty: ['追加', '空の辞書を用意'],
        update: ['更新', '著者は未変更'],
        replace: ['更新', '同梱物 → 手元の版を退避'],
        merge: ['合流', '別の場所を変更 → 両立'],
        conflict: ['競合', '同じ場所を変更 → 確認'],
        remove: ['削除', '雛形から無くなったファイル'],
        retire: ['退避', '変更あり → stylesheets/_v1/'],
        tidy: ['整理', nil],
        rename: ['改名', nil]
      }.freeze

      # 整理の詳細を、行の真下に並べるときの字下げ
      PLAN_DETAIL_INDENT = ' ' * 12

      # @param details [Hash{String => Array<String>}] 行の下に並べる詳細
      def display_plan(plan, details)
        return if plan.empty?

        Common.log_always('📋 更新計画:')
        order = %i[rename add add_empty update replace merge conflict remove retire tidy]
        plan.sort_by { [order.index(it.status), it.relative] }.each do |item|
          label, note = STATUS_LABELS.fetch(item.status)
          row = note ? format('   %s   %-42s（%s）', label, item.relative, note) : "   #{label}   #{item.relative}"
          Common.log_always(row)
          lines = details.fetch(item.relative, []) + package_version_changes(item.relative)
          lines.each { Common.log_always("#{PLAN_DETAIL_INDENT}#{it}") }
        end
      end

      # package.json の行の下に並べる、ツールの版の変化（「Vivliostyle CLI 11.3.3 → 11.6.0」）。
      # 著者も依存を書き足すことがあるファイルなので、計画には載せたうえで、何が変わるかを示す。
      # 行の幅に収まるよう、整理の詳細と同じく行の下に出す。
      # 見るのは devDependencies（著者が使うツール）だけ。dependencies と
      # overrides は脆弱性への対策で版を固定しているもので、著者が選ぶものではない
      PACKAGE_JSON = 'package.json'
      PACKAGE_LABELS = { '@vivliostyle/cli' => 'Vivliostyle CLI', '@vivliostyle/vfm' => 'VFM' }.freeze

      # @return [Array<String>] 版が変わらない・読めないときは空
      def package_version_changes(relative)
        return [] unless relative == PACKAGE_JSON

        mine, theirs = [relative, File.join(scaffold_source, relative)].map { dev_dependencies(it) }
        return [] if mine.nil? || theirs.nil?

        theirs.filter_map do |name, version|
          next if mine[name].nil? || mine[name] == version

          "#{PACKAGE_LABELS.fetch(name, name)} #{mine[name]} → #{version}"
        end
      end

      def dev_dependencies(path)
        return nil unless File.file?(path)

        JSON.parse(File.read(path, encoding: 'utf-8')).fetch('devDependencies', {})
      rescue JSON::ParserError
        nil
      end

      def finish_dry_run(actionable)
        counts = actionable.group_by(&:status).transform_values(&:size)
        Common.log_always('')
        merged = counts[:merge] || 0
        message = "--dry-run のため適用しません（追加 #{counts.values_at(:add, :add_empty).compact.sum} 件" \
                  "・更新 #{counts.values_at(:update, :replace).compact.sum} 件"
        message += "・合流 #{merged} 件" if merged.positive?
        message += "・競合 #{counts[:conflict] || 0} 件"
        message += "・削除 #{counts[:remove]} 件" if counts[:remove]
        message += "・退避 #{counts[:retire]} 件" if counts[:retire]
        message += "・整理 #{counts[:tidy]} 件" if counts[:tidy]
        message += "・改名 #{counts[:rename]} 件" if counts[:rename]
        Common.log_always("#{message}）")
      end

      # 追加・更新の一括適用と、競合の個別確認を行う。
      # @return [Array(Array<PlanItem>, Array<PlanItem>, String?), Array(nil, nil, nil)]
      #   applied / skipped / バックアップ先（全体確認で中止した場合は applied が nil）
      # migrating は 1.x の配置から移すとき。著者のファイルを消し、移すので、--yes でも全体の確認を尋ねる
      def apply_plan(cmd, plan, renames, migrating: false)
        adds      = plan.select { %i[add add_empty].include?(it.status) }
        # 同梱物（:replace）は、著者に尋ねず、更新と同じく退避して置き換える（改善案.md #150）
        updates   = plan.select { %i[update replace].include?(it.status) }
        merges    = plan.select { it.status == :merge }
        conflicts = plan.select { it.status == :conflict }
        tidied    = plan.select { it.status == :tidy }
        renamed   = plan.select { it.status == :rename }
        removals  = plan.select { it.status == :remove }
        retires   = plan.select { it.status == :retire }
        applied = []
        skipped = []
        backup_dir = nil

        # --- Phase: 改名＋追加＋更新＋合流（全体確認は 1 回。--yes でスキップ） ---
        if [adds, updates, merges, tidied, renamed, removals, retires].any?(&:any?) && (migrating || !cmd.options[:yes])
          unless Common.confirm?("適用しますか？ #{bulk_summary(adds, updates, merges, tidied, renamed, removals, retires)}")
            Common.log_always('中止しました（ファイルは変更していません）。')
            return [nil, nil, nil]
          end
        end

        backup_dir = apply_renames!(renames, backup_dir)

        adds.each do |item|
          FileUtils.mkdir_p(File.dirname(item.relative))
          if item.status == :add_empty
            File.write(item.relative, EMPTY_DICTIONARY_TEMPLATES.fetch(item.relative), encoding: 'utf-8')
          else
            FileUtils.cp(File.join(scaffold_source, item.relative), item.relative)
          end
          applied << item
        end

        updates.each do |item|
          backup_dir = backup!(item.relative, backup_dir)
          FileUtils.cp(File.join(scaffold_source, item.relative), item.relative)
          applied << item
        end

        # 合流は雛形をコピーせず、マージ済みの中身を書く（著者の変更を残すため）。
        # 中身は分類の時点で確定しているので、ここで git を呼び直さない
        merges.each do |item|
          backup_dir = backup!(item.relative, backup_dir)
          File.binwrite(item.relative, item.merged)
          applied << item
        end

        # 雛形から無くなったテーマのファイルは、退避してから消す（中身は lock の記録と同じなので、
        # 退避は雛形の前の版の写しになる）
        removals.each do |item|
          backup_dir = backup!(item.relative, backup_dir)
          FileUtils.rm(item.relative)
          applied << item
        end
        prune_empty_image_dirs if migrating

        retires.each do |item|
          retire!(item.relative)
          applied << item
        end

        # --- Phase: 競合の個別確認（--yes でも必ず確認する） ---
        conflicts.each do |item|
          if confirm_conflict?(item)
            backup_dir = backup!(item.relative, backup_dir)
            FileUtils.cp(File.join(scaffold_source, item.relative), item.relative)
            applied << item
          else
            skipped << item
            Common.log_always("   スキップ: #{item.relative}（次回の upgrade でもう一度確認できます）")
          end
        end

        [applied, skipped, backup_dir]
      end

      # 全体確認の文言。合流は 0 件のことが多いので、あるときだけ足す
      def bulk_summary(adds, updates, merges, tidied, renamed, removals, retires)
        summary = "追加 #{adds.size} 件・更新 #{updates.size} 件"
        summary += "・合流 #{merges.size} 件" if merges.any?
        summary += "・削除 #{removals.size} 件" if removals.any?
        summary += "・退避 #{retires.size} 件" if retires.any?
        summary += "・整理 #{tidied.size} 件" if tidied.any?
        summary += "・改名 #{renamed.size} 件" if renamed.any?
        summary
      end

      # 競合ファイルの diff を提示して適用可否を尋ねる（y/n/d ループ）
      def confirm_conflict?(item)
        relative = item.relative
        Common.log_always('')
        Common.log_always("   競合 #{relative}:")
        # 3-way を通しても合流できなかった＝双方が同じ場所を変えている。
        # このときだけ「著者の変更が失われる」と断定できる（祖先が取れなかった
        # 競合では、そもそも双方が何を変えたのか分かっていない）
        Common.log_warn('雛形と著者が同じ場所を変えています。適用すると著者の変更は失われます。') if item.overlapping
        diff = unified_diff(File.join(scaffold_source, relative), relative)
        print_diff(diff, limit: DIFF_PREVIEW_LINES)

        loop do
          case prompt('   適用しますか？ [y]適用 / [n]スキップ / [d]diff 全文: ')
          in 'y' then return true
          in 'd' then print_diff(diff, limit: nil)
          else return false
          end
        end
      end

      def prompt(message)
        $stdout.print(message)
        $stdout.flush
        $stdin.gets&.strip.to_s.downcase
      end

      # 自己更新の最終確認。非対話（パイプ/CI）では安全側に倒して更新しない
      def confirm_self_update?(latest, current, deps)
        return false unless deps.stdin.tty?

        Common.confirm?("vivlio-starter を #{current} → #{latest} に更新しますか？", input: deps.stdin)
      end

      # 更新後の新しい gem の vs で同じ upgrade を続きから実行する（exec で置き換わる）。
      # --skip-self-update を付けて再帰を防ぐ。Bundler 配下だと exec 先が Gemfile に
      # 拘束されて新しい版を見られないため、素の環境で実行する。
      def relaunch!(options)
        args = [relaunch_command, 'upgrade', '--skip-self-update']
        args << '--yes' if options[:yes]
        defined?(Bundler) ? Bundler.with_unbundled_env { Kernel.exec(*args) } : Kernel.exec(*args)
      end

      # 再実行に使う vs。RubyGems の binstub は実行時に最新版を選ぶ。
      # $PROGRAM_NAME は使わない。bin/vs が __FILE__ で自分を起動し直すので、
      # いま動いている版の bin/vs を指し、更新前の版がもう一度動くため。
      def relaunch_command
        binstub = File.join(Gem.bindir, 'vs')
        File.executable?(binstub) ? binstub : $PROGRAM_NAME
      end

      # 上書き対象の現物を .vs-backup/upgrade/<timestamp>/ へツリー構造のまま退避する
      # @return [String] バックアップディレクトリ（初回呼び出しで作成）
      def backup!(relative, backup_dir)
        backup_dir ||= File.join(BACKUP_ROOT, Time.now.strftime('%Y%m%d-%H%M%S'))
        destination = File.join(backup_dir, relative)
        FileUtils.mkdir_p(File.dirname(destination))
        # 同じ秒に 2 度退避すると、書き換えた後の中身で元を潰す。最初の中身を残す
        FileUtils.cp(relative, destination) unless File.exist?(destination)
        backup_dir
      end

      # 適用結果を lock へ反映する。
      # - 適用済み・最新・著者データ: 現在の雛形ハッシュを記録
      # - スキップ（競合で n）: 旧ハッシュのまま → 次回また競合として確認できる。
      #   断ったときの雛形のハッシュは declined に残す。残さないと、ビルドのたびに
      #   同じ 💡 が出続ける（scaffold-update-notice-spec.md §3.2）
      # - 雛形から消えたファイルのエントリは除去（比較対象外のため）
      def record_lock!(scaffold_digests, lock, applied:, skipped: [])
        old_files = lock&.dig(:files) || {}
        applied_set = applied.map(&:relative)

        files = scaffold_digests.filter_map do |relative, scaffold_digest|
          recorded =
            if ScaffoldLock.author_data?(relative) || applied_set.include?(relative)
              scaffold_digest
            elsif File.exist?(relative) && ScaffoldLock.file_digest(relative) == scaffold_digest
              scaffold_digest # 最新（lock なしプロジェクトの初回記録を含む）
            else
              old_files[relative] # スキップ・未適用は展開時点のまま
            end
          recorded && [relative, recorded]
        end.to_h

        ScaffoldLock.write('.', version: VivlioStarter::VERSION, files:,
                                book_keys: ScaffoldLock.scaffold_book_keys(scaffold_source),
                                declined: skipped.to_h { [it.relative, scaffold_digests.fetch(it.relative)] })
        files
      end

      # lock を更新し、同じ内容で次回の共通祖先（雛形の基準）を保管する。
      # **必ず lock と同時に**行う——基準だけが先に進むと、次回のマージが
      # 祖先＝新版となって雛形側の変更を黙って捨てる（ScaffoldBase 冒頭）。
      def save_lock_and_base!(scaffold_digests, lock, applied:, skipped: [])
        files = record_lock!(scaffold_digests, lock, applied:, skipped:)
        ScaffoldBase.sync!('.', scaffold_source:, lock_files: files)
      end

      # 雛形の段の結果を報告し、件数の一言（最後のまとめの行に使う）を返す
      # @return [String] 例: "追加 6・更新 30・整理 1・改名 1"
      def print_summary(plan, applied, skipped, backup_dir)
        add_count    = applied.count { %i[add add_empty].include?(it.status) }
        merge_count  = applied.count { it.status == :merge }
        update_count = applied.count { %i[update replace conflict].include?(it.status) }
        counts = "追加 #{add_count}・更新 #{update_count}"
        tidy_count   = plan.count { it.status == :tidy }
        counts += "・合流 #{merge_count}" if merge_count.positive?
        remove_count = applied.count { it.status == :remove }
        counts += "・削除 #{remove_count}" if remove_count.positive?
        retire_count = applied.count { it.status == :retire }
        counts += "・退避 #{retire_count}" if retire_count.positive?
        counts += "・整理 #{tidy_count}" if tidy_count.positive?
        rename_count = plan.count { it.status == :rename }
        counts += "・改名 #{rename_count}" if rename_count.positive?
        message = "雛形を更新しました: #{counts}・スキップ #{skipped.size}"
        message += "（バックアップ: #{backup_dir}/）" if backup_dir
        Common.log_result(message, status: :success)

        Common.log_always('   git 管理下です。git diff で差分確認、git checkout で巻き戻しできます。') if Dir.exist?('.git')
        # まとめの行では、スキップは 1 件以上のときだけ言う
        skipped.any? ? "#{counts}・スキップ #{skipped.size}" : counts
      end

      # ================================================================
      # 簡易 unified diff（外部 diff コマンド・追加 gem なし）
      # 共通プレフィックス/サフィックスを除いた中間部を LCS で比較する。
      # 中間部が大きすぎる場合は全置換表示にフォールバックする。
      # ================================================================

      LCS_LIMIT = 2_000

      # @return [Array<String>] "+" "-" " " prefix 付きの表示行
      def unified_diff(new_path, current_path)
        new_text     = File.read(new_path, encoding: 'utf-8')
        current_text = File.read(current_path, encoding: 'utf-8')
        return ['   （バイナリファイルのため diff を表示できません）'] unless new_text.valid_encoding? && current_text.valid_encoding?

        old_lines = current_text.lines.map(&:chomp)
        new_lines = new_text.lines.map(&:chomp)

        # --- Phase: 共通プレフィックス/サフィックスの切り出し ---
        prefix = 0
        prefix += 1 while prefix < old_lines.size && prefix < new_lines.size && old_lines[prefix] == new_lines[prefix]
        suffix = 0
        while suffix < old_lines.size - prefix && suffix < new_lines.size - prefix &&
              old_lines[-1 - suffix] == new_lines[-1 - suffix]
          suffix += 1
        end
        old_mid = old_lines[prefix...(old_lines.size - suffix)]
        new_mid = new_lines[prefix...(new_lines.size - suffix)]

        # --- Phase: 中間部の diff（大きすぎる場合は全置換にフォールバック） ---
        ops =
          if old_mid.size > LCS_LIMIT || new_mid.size > LCS_LIMIT
            old_mid.map { ['-', it] } + new_mid.map { ['+', it] }
          else
            lcs_diff(old_mid, new_mid)
          end

        render_hunks(old_lines, prefix, ops)
      end

      # LCS（最長共通部分列）による行単位 diff
      # @return [Array<Array(String, String)>] [記号, 行] の列（記号は ' ' '-' '+'）
      def lcs_diff(old_lines, new_lines)
        table = Array.new(old_lines.size + 1) { Array.new(new_lines.size + 1, 0) }
        old_lines.each_index do |i|
          new_lines.each_index do |j|
            table[i + 1][j + 1] =
              old_lines[i] == new_lines[j] ? table[i][j] + 1 : [table[i][j + 1], table[i + 1][j]].max
          end
        end

        ops = []
        i = old_lines.size
        j = new_lines.size
        while i.positive? || j.positive?
          if i.positive? && j.positive? && old_lines[i - 1] == new_lines[j - 1]
            ops.unshift([' ', old_lines[i -= 1]])
            j -= 1
          elsif j.positive? && (i.zero? || table[i][j - 1] >= table[i - 1][j])
            ops.unshift(['+', new_lines[j -= 1]])
          else
            ops.unshift(['-', old_lines[i -= 1]])
          end
        end
        ops
      end

      CONTEXT_LINES = 2

      # diff の凡例。`-` / `+` だけでは**どちらが自分のファイルか分からない**ため、
      # 記号の意味と「適用するとどうなるか」を毎回添える。実測で「gem 側が ○○ で
      # プロジェクト側が ×× ということが分からない」という声があった（2026-08-12）。
      # 標準の unified diff の `--- a/` `+++ b/` に相当する行だが、パスではなく
      # **役割**を書く——著者に必要なのはファイル名ではなく、どちらが残るかである。
      #
      # 行頭を「凡例」で始めるのは色付けの都合でもある。`   - …` で始めると
      # paint_diff_line が削除行と見なして赤く塗ってしまう
      DIFF_LEGEND = [
        '   凡例  - 著者の今のファイル  /  + 新しい雛形（適用すると + の側になります）'
      ].freeze

      # 表示上の 1 ハンク。start_lineno は旧ファイル（＝著者の現物）基準の 1 起点
      Hunk = Data.define(:start_lineno, :lines)

      # ops（中間部）を、ハンクに分けた表示行へ整形する（upgrade-conflict-review-spec.md §3(b)）
      def render_hunks(old_lines, prefix, ops)
        hunks = build_hunks(restore_full_ops(old_lines, prefix, ops))
        return ['   （差分はありません）'] if hunks.empty?

        lines = [diff_summary(hunks), *DIFF_LEGEND]
        hunks.each do |hunk|
          lines << "   @@ #{hunk.start_lineno} 行目付近 @@"
          hunk.lines.each { |mark, line| lines << (mark == ' ' ? "    #{line}" : "   #{mark}#{line}") }
        end
        lines
      end

      # ops（中間部）の前後に共通部分を戻し、ファイル全体の op 列へ復元する。
      # ハンク分割は「変更の周囲だけを切り出す」操作なので、中間部だけを見ていると
      # 先頭側の文脈（共通プレフィックスの末尾）が取れない
      def restore_full_ops(old_lines, prefix, ops)
        consumed = ops.count { |mark, _| mark != '+' }
        head = old_lines[0...prefix].map { [' ', it] }
        tail = (old_lines[(prefix + consumed)..] || []).map { [' ', it] }
        head + ops + tail
      end

      # 各グループを前後 CONTEXT_LINES 行ぶん広げてハンクにする
      def build_hunks(all_ops)
        group_change_indexes(all_ops).map do |group|
          first = [group.first - CONTEXT_LINES, 0].max
          last  = [group.last + CONTEXT_LINES, all_ops.size - 1].min
          Hunk.new(start_lineno: old_lineno_at(all_ops, first), lines: all_ops[first..last])
        end
      end

      # 変更行の添字を、隙間が文脈で埋まらないところで切ってまとめる。
      # 標準の unified diff と同じ規則で、間の無変更行が CONTEXT_LINES × 2 以下なら
      # 1 つのハンクに残す。これを怠ると最初の変更から最後の変更までが 1 塊になり、
      # 無変更行が肝心の変更をプレビュー外へ押し出す（2026-08-12 の事故の真因）
      def group_change_indexes(all_ops)
        changed = all_ops.each_index.select { all_ops[it].first != ' ' }
        changed.each_with_object([]) do |index, groups|
          if groups.empty? || index - groups.last.last > (CONTEXT_LINES * 2) + 1
            groups << [index]
          else
            groups.last << index
          end
        end
      end

      # all_ops の添字が旧ファイルの何行目にあたるか（1 起点）。
      # 追加行は旧ファイルに存在しないので行数を進めない
      def old_lineno_at(all_ops, index)
        1 + all_ops[0...index].count { |mark, _| mark != '+' }
      end

      # prompt の前に置く要約。`-` 行はすべて著者の現在の内容なので、
      # この数字はそのまま「適用すると失われる行数」でもある
      def diff_summary(hunks)
        added   = hunks.sum { it.lines.count { |mark, _| mark == '+' } }
        removed = hunks.sum { it.lines.count { |mark, _| mark == '-' } }
        "   変更 #{hunks.size} 箇所（+#{added} / -#{removed} 行）"
      end

      def print_diff(diff, limit:)
        enabled = diff_color_enabled?
        shown = limit ? diff.first(limit) : diff
        shown.each { Common.log_always(paint_diff_line(it, enabled:)) }
        return unless limit && diff.size > limit

        print_truncation_notice(diff.drop(limit), enabled)
      end

      # 切り詰めたときに何を言うかが、事故を止める最後の砦になる。
      # 「残り N 行」だけでは「読まなくてよい続き」と読めてしまい、実際に
      # 見ていない変更が y で承認された（2026-08-12 の実測）
      def print_truncation_notice(hidden, enabled)
        hunks = hidden.count { it.start_with?('   @@') }
        tail  = hunks.positive? ? "・未表示 #{hunks} 箇所" : ''
        Common.log_always(paint("   … 残り #{hidden.size} 行#{tail}（[d] で全文表示）", :dim, enabled:))
        # 隠れているのが文脈行だけなら、変更はすべて見えている。ここで警告を出すと
        # 狼少年になり、本当に変更が隠れている場面での警告まで軽く扱われる
        return if hidden.none? { ['-', '+'].include?(it[3]) }

        Common.log_always(paint('   🟡 [y] は表示していない箇所にも適用されます', :yellow, enabled:))
      end

      ANSI_CODES = { red: 31, green: 32, yellow: 33, cyan: 36, dim: 2 }.freeze

      def paint(text, color, enabled:)
        enabled ? "\e[#{ANSI_CODES.fetch(color)}m#{text}\e[0m" : text
      end

      # 表示行 1 本を色付けする。
      # 記号の判定に lstrip を使ってはならない——CSS のカスタムプロパティを含む
      # 文脈行（"    --preface-h3-marker: …"）が削除行に化ける。render_hunks は
      # 変更行を "   -…"、文脈行を "    …" と組み立てるので、添字 3 が記号そのものになる
      def paint_diff_line(line, enabled:)
        color = case line[3]
                when '-' then :red
                when '+' then :green
                when '@' then :cyan
                end
        color ? paint(line, color, enabled:) : line
      end

      # 色を付けてよい環境か。NO_COLOR（no-color.org の事実上の標準）と TERM=dumb を
      # 尊重し、パイプ/リダイレクト先には付けない。
      # 色は「diff の生成」ではなく「出力」の関心事なので、ここだけに閉じ込める——
      # unified_diff / render_hunks は素のテキストを返し続けるため、diff の中身を
      # 検査するテストが色の有無に影響されない
      def diff_color_enabled?(io = $stdout, env = ENV)
        return false unless io.tty?
        return false unless env.fetch('NO_COLOR', '').to_s.empty?

        env['TERM'] != 'dumb'
      end
    end
  end
end
