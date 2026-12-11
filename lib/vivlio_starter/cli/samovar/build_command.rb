# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/samovar/build_command.rb
# ================================================================
# 責務:
#   Samovar CLI の build コマンドを実装する。
#   書籍全体または指定章の PDF 生成を実行する。
#
# 実行モード:
#   - フルビルド（引数なし）: 全章を含む書籍全体の PDF を生成
#   - 単章ビルド（章番号指定）: 指定章のみの PDF を生成
#
# 主要オプション:
#   - --[no]-compress: PDF 圧縮の有効/無効
#
# 依存:
#   - Build::UnifiedBuildPipeline: ビルドパイプライン
#   - TokenResolver: 章トークンの解決
# ================================================================

require 'open3'
require_relative '../build'
require_relative '../build/build_lock'
require_relative '../build/direct_build'
require_relative '../build/kindle_previewer_notice'
require_relative '../build/text_grid_notice'
require_relative '../build/pipeline'
require_relative '../build/output_helpers'
require_relative '../pre_process'
require_relative '../convert'
require_relative '../post_process'
require_relative '../entries'
require_relative '../epub'
require_relative '../pdf'
require_relative '../token_resolver'
require_relative '../guards'
require_relative '../scaffold_updates'
require_relative 'vs_command'

module VivlioStarter
  module CLI
    module SamovarCommands
      # build コマンドの Samovar 実装
      class BuildCommand < VsCommand
        self.description = '書籍全体または指定章をビルドします'

        many :targets, 'ビルド対象（章番号 / 範囲 / ベース名 / 単一の .md ファイル / 分冊の巻の id / all で本全体（分冊の本は全巻））', default: []

        options do
          option '--theme <color>', 'テーマカラー（.md 直接指定時のみ有効）', key: :theme
          option '--[no]-compress', 'PDF圧縮を行う（--no-compress でスキップ）', key: :compress
          # 開発用（中間生成物を調べるとき）。著者には要らないので、使い方には出さない
          internal_option '--[no]-clean', '中間生成物をクリーンアップ（--no-clean でスキップ）', default: true, key: :clean
          option '--verify-links', '外部 URL の HTTP 到達性チェックを実行する', default: false, key: :verify_links
          option '--log <level>', 'ログレベルを指定（error/warn/info/debug）', key: :log_level
          option '-h/--help', 'このコマンドの使い方を表示', key: :help
        end

        include VivlioStarter::CLI::BuildCommands::OutputHelpers

        def call
          if options[:help]
            print_usage
            return 0
          end

          # 設定ファイルを経由しない直接ビルド（vs build myawesome.md）。
          # プロジェクト前提の Guard は通さず、PDF 生成に必須の Node と VFM だけを確認する
          # （直接ビルドも Markdown → HTML は VFM を通る）。
          if direct_mode?
            Guards::Guard.run!(Guards::NodeCheck.new, Guards::VfmCheck.new)
            DoctorCommands.repair_vivliostyle_chrome!
            return run_direct_build
          end

          warn_theme_option_ignored

          # 巻の id は巻、all は全巻、それ以外は章の指定（改善案 #126）
          volume_token = Build::Volumes.token_in(targets)
          self.targets = [] if volume_token
          return run_all_volumes if volume_token == Build::Volumes::ALL

          # 巻の無い本の all は、all の章があればその章を、無ければ本全体を組む（改善案 #230）
          read_all_in_book_without_volumes! if Build::Volumes.all_token?(targets)

          volume = volume_token && Build::Volumes.find!(volume_token)

          # 前提条件の検証（precondition-guard-spec.md）
          # 違反があれば 🔴 メッセージを表示して本処理に入らず終了する
          Guards::Guard.run!(
            Guards::ProjectRootCheck.new,
            Guards::TraitCombinationCheck.new,
            Guards::BookbindingCheck.new,
            Guards::CatalogFileCheck.new,
            Guards::CatalogEntriesCheck.new,
            Guards::ChapterFileNameCheck.new,
            Guards::DuplicateNumberCheck.new,
            Guards::CatalogSectionCheck.new,
            Guards::VolumeDefinitionCheck.new,
            Guards::FixedLayoutCatalogCheck.new,
            Guards::FixedPageCheck.new,
            Guards::DuplicateSlugCheck.new,
            Guards::ContentsDirCheck.new,
            Guards::NodeCheck.new,
            Guards::VfmCheck.new,
            Guards::ImageFilenameCheck.new,
            Guards::ChapterTargetCheck.new(targets)
          )
          Guards::ChapterTargetCheck.range_notices(targets, verb: "ビルド").each { Common.log_always(it) }
          # 中断したビルドで壊れた Chrome のキャッシュは、PDF の生成を失敗させるので、組む前に削除する
          DoctorCommands.repair_vivliostyle_chrome!
          # 原稿の中身の検査（閉じ忘れは 🔴 で止める）。preflight と同じ並び
          run_manuscript_checks!
          select_volume!(volume)

          # 検証オプションをスレッドローカルに設定（LinkImageValidator が参照）
          setup_verify_options!
          PreProcessCommands::LinkImageValidator.reset!
          PreProcessCommands::IssueRegistry.reset!

          # 同一プロジェクトでの多重 build を防ぐため、.cache/vs/.build.lock を
          # File::LOCK_EX | LOCK_NB で取得する。取得失敗時は即座にエラー終了。
          BuildCommands::BuildLock.with_lock do
            if targets.any?
              target_entries = resolve_target_entries

              # 解決できない章指定は ChapterTargetCheck が本処理の前に止めるので、
              # ここへ来るのは空白だけの引数（vs build ""）のような、
              # 検査対象にすらならなかった指定に限られる。最後の網として残す。
              if target_entries.empty?
                Common.log_error("章として読める指定がありません: #{targets.join(', ').inspect}")
                return 1
              end

              warn_compress_ignored_in_single_mode
              run_single_mode_build(target_entries)
            else
              run_full_mode_build
            end
          end

          0
        rescue Guards::GuardError
          # 違反は Guard.run! が 1 件ずつ 🔴 で出している。要約を重ねて言わない
          1
        rescue Build::Volumes::SelectionError => e
          Common.log_error(e.message, detail: e.detail)
          1
        rescue BuildCommands::BuildLock::AlreadyLockedError => e
          Common.log_error(e.message)
          1
        rescue StandardError => e
          Common.log_error("Error: #{e.message}")
          1
        ensure
          Thread.current[:vs_verify_options] = nil
          PostProcessCommands::HeadingProcessor.chapter_tokens_override = nil
          PostProcessCommands::HeadingProcessor.chapter_numbering = true
          restore_volume_selection
        end

        # プロジェクト文脈（config/book.yml）なしで実行できるか。
        # RootCommand#ensure_project_context! がこの応答を見て ensure_configured! を省く。
        # 直接ビルドは book.yml の値に依存しないことが機能の定義そのもの（spec §2.2）。
        def projectless? = direct_mode?

        private

        # ターゲットが .md ファイル指定なら直接ビルドの候補とする（spec §1.3）。
        # catalog の章 basename は拡張子を含まないため衝突しない。
        # 個数・混在・実在の検証は run_direct_build 側で行い、ここでは分岐だけを決める。
        def direct_mode? = targets.any? { it.to_s.end_with?('.md') }

        # 設定ファイルを経由しない単一 Markdown のビルドを実行する（spec §1.3）。
        # 誤用（複数指定・章トークンとの混在・不在ファイル）は従来解釈へフォールバック
        # させず、その場で 🔴 と対処を示して終える。
        def run_direct_build
          mixed = targets.reject { it.to_s.end_with?('.md') }
          if mixed.any?
            Common.log_error(".md ファイルと章の指定は同時に使えません: #{mixed.join(', ')}",
                             detail: '対処: 直接ビルドなら .md だけ' \
                                     "（vs build #{targets.find { it.to_s.end_with?('.md') }}）、" \
                                     "プロジェクトの章なら拡張子なし（vs build #{mixed.first}）で指定してください。")
            return 1
          end

          if targets.size > 1
            Common.log_error("直接ビルドは 1 ファイルのみ指定できます: #{targets.join(', ')}",
                             detail: '対処: 1 ファイルずつ実行するか、複数の原稿を 1 冊にまとめるなら ' \
                                     'vs new でプロジェクトを作成してください。')
            return 1
          end

          source = targets.first.to_s
          unless File.file?(source)
            Common.log_error("ファイルが見つかりません: #{source}",
                             detail: '対処: パスを確認してください。プロジェクトの章を指定する場合は' \
                                     '拡張子を付けません（例: vs build 10-intro）。')
            return 1
          end

          warn_ignored_options!
          hint_book_build(source)
          BuildCommands::DirectBuild.new(source, theme: options[:theme], compress: options[:compress] == true,
                                                 verify_links: options[:verify_links] == true).call
        end

        # プロジェクトの章を .md で指定すると直接ビルドになり、book.yml を読まない
        # （テーマ色・判型などが本と違う）。推敲中のプレビューのつもりで使うと戸惑うので、
        # 本の設定で組む指定を添える（改善案 #83）。
        def hint_book_build(source)
          return unless File.file?(Common::CONFIG_FILE)

          path = File.expand_path(source)
          return unless File.dirname(path) == File.expand_path(Common::CONTENTS_DIR)

          Common.log_always("💡 本の設定（book.yml）で組むなら vs build #{File.basename(path, '.md')} と指定します" \
                            '（.md を付けると、設定ファイルなしのビルドになります）')
        end

        # 直接ビルドで受け付けないオプションを 1 回だけ通知する（spec §1.4）。
        # 既定値と区別できる「明示指定」だけを拾う。
        def warn_ignored_options!
          ignored = []
          ignored << '--no-clean' if options[:clean] == false
          return if ignored.empty?

          Common.log_warn("直接ビルドでは次のオプションは無視されます: #{ignored.join(', ')}",
                          detail: '対処: これらを使うには vs new で作成したプロジェクトでビルドしてください。')
        end

        # 単章ビルドで --compress を付けたときに、圧縮しないことを知らせる。単章ビルドは紙面の確認用で、
        # 圧縮の段を持たない。指定したのに何も起きないと、圧縮したつもりの PDF を配ることになる。
        # book.yml の output.pdf.compress は全章ビルド向けの設定なので、ここでは触れない
        def warn_compress_ignored_in_single_mode
          return unless options[:compress] == true

          Common.log_warn('単章ビルドでは圧縮しません（--compress は無視されます）',
                          detail: '→ 圧縮した PDF が要るときは、章を指定せずに vs build --compress を実行してください')
        end

        # 通常ビルドでの --theme を案内する（テーマ色はプロジェクトの設定が正典・spec §2.1）。
        def warn_theme_option_ignored
          return if options[:theme].nil?

          Common.log_warn('--theme は直接ビルド（.md 指定）専用です。',
                          detail: "対処: config/book.yml の theme.color を '#{options[:theme]}' に変更してください。")
        end

        # 分冊の本で、組む範囲を選ぶ（multivolume-spec.md §4）。
        #   章を指定した     … すべての章を載せた巻（@chapref と図表番号の章番号を巻の振り方にするため）。
        #                      一つの巻に収まらなければ巻を選ばない（巻の無い本と同じ単章ビルドになる）
        #   巻を指定した     … その巻（書名・副題・表紙も巻の値にする）
        #   どちらもない     … 合本
        # 巻の無い本では何もしない
        def select_volume!(volume)
          return unless Build::Volumes.enabled?

          volume = volume_of_targets if targets.any?
          Build::Volumes.select!(volume || (targets.any? ? :all : :combined))
          return unless volume

          Common.log_action("#{volume.name}（#{volume.id}）を組みます")
          Build::Volumes.apply_config!(volume)
          @volume_config_applied = true
          # 単章ビルドは対象の章だけで「第1章」から数える（chapter-reference-spec.md）ので、全章ビルドのときだけ足す
          PostProcessCommands::HeadingProcessor.chapter_number_offset = Build::Volumes.chapter_offset if targets.empty?
        end

        # 指定した章をすべて載せた巻。巻を選ぶと、その巻に無い章は目次から外れて組まれないので、
        # 最初の章だけで選ばない（改善案 #126）
        def volume_of_targets = Build::Volumes.containing_all(resolve_target_entries.map(&:basename))

        # 巻の選択と、巻の値を重ねた設定を元に戻す（同じプロセスで続けて呼ばれるテストのため）
        def restore_volume_selection
          Build::Volumes.select!(nil)
          PostProcessCommands::HeadingProcessor.chapter_number_offset = 0
          Common.reload_configuration!(silent: true) if @volume_config_applied
          @volume_config_applied = false
        end

        # 全巻を巻の順に、一巻ずつ別のプロセスで組む（§4.2）。設定や章の並びの記録は
        # プロセスの中に残るので、同じプロセスで巻を切り替えると前の巻の値が混ざる
        def run_all_volumes
          return refuse_all_with_reserved_chapter if ChapterNames.reserved_chapters.any?

          volumes = Build::Volumes.list
          # VOLUMES はあるが読める巻が一つも無い本は、書き方を案内して止める（VOLUMES の無い本はここへ来ない）
          Build::Volumes.find!(Build::Volumes::ALL) if volumes.empty?
          volumes.each do |volume|
            Common.log_action("== #{volume.name}（#{volume.id}）を組みます（#{volume.index + 1}/#{volumes.size}）")
            # 雛形の知らせは巻ごとでなく、全巻を組み終えた後に 1 回だけ出す
            next if system({ ScaffoldUpdates::SILENT_ENV => '1' }, RbConfig.ruby,
                           "-I#{File.expand_path('../../..', __dir__)}", $PROGRAM_NAME,
                           'build', volume.id, *passthrough_options)

            Common.log_error("#{volume.name}（#{volume.id}）の組版に失敗したので、ここで止めます",
                             detail: "それまでに組んだ巻の出力は残しています。直したら vs build #{volume.id} から組み直せます。")
            return 1
          end
          Common.log_success("全 #{volumes.size} 巻を組みました: #{volumes.map(&:name).join('、')}")
          ScaffoldUpdates.report
          0
        rescue Build::Volumes::SelectionError => e
          Common.log_error(e.message, detail: e.detail)
          1
        end

        # 巻の無い本の vs build all（改善案 #230）。all の章（手で改名した原稿や vs import で取り込んだ原稿）があれば、
        # 章の指定としてその章だけを組み、本全体と取り違えないよう一行添える。無ければ、引数を付けない vs build と同じく
        # 本全体を組む
        def read_all_in_book_without_volumes!
          chapter = ChapterNames.reserved_chapters.first
          if chapter
            Common.log_always("💡 #{chapter} の章だけを組みます（本全体は vs build で組みます）")
          else
            Common.log_info('巻のない本なので、本全体を組みます')
            self.targets = []
          end
        end

        # 分冊の本の vs build all に all の章があれば、全巻とその章のどちらを指すか決められないので止める（改善案 #230）
        def refuse_all_with_reserved_chapter
          Common.log_error('all という名前の章があるので、vs build all が全巻とその章のどちらを指すか決められません',
                           detail: [*ChapterNames.reserved_chapter_lines,
                                    '章の名前を変えると、vs build all で全巻を組めます。'])
          1
        end

        # vs build all から各巻の vs build へ渡すオプション（明示したものだけ）
        def passthrough_options
          [
            ({ true => '--compress', false => '--no-compress' }[options[:compress]]),
            ('--no-clean' if options[:clean] == false),
            ('--verify-links' if options[:verify_links]),
            *(['--log', options[:log_level]] if options[:log_level])
          ].compact
        end

        # 単章/選択ビルドを実行
        # @param entries [Array<TokenResolver::Entry>] ビルド対象の Entry 配列
        def run_single_mode_build(entries)
          basenames = entries.map(&:basename)
          Common.log_action("単章/選択ビルドを実行します: #{basenames.join(', ')}")

          PostProcessCommands::HeadingProcessor.chapter_tokens_override = basenames

          pipeline = BuildCommands::UnifiedBuildPipeline.new(self, entries: entries, mode: :single)
          build_timings = pipeline.run
          IndexCommands.flush_post_build_messages

          # 単章ビルドは output.targets によらず閲覧用 PDF だけを作る
          # （pipeline.rb register_single_mode_steps）。よって成果物の報告・自動オープンも
          # targets ではなく「実際に生成された PDF」で判断する——targets: kindle 等のときに
          # PDF は出来ているのに無言で終わり、開きもしない、という食い違いを避けるため。
          generated_pdf = pipeline.generated_pdf_name
          open_generated_pdf(generated_pdf)

          # 外部 URL の到達性チェック（--verify-links 有効時のみ）
          PreProcessCommands::LinkImageValidator.check_external_urls!
          # 検証サマリーを表示
          PreProcessCommands::LinkImageValidator.print_summary

          Common.log_success("単章ビルドが完了しました: #{generated_pdf}")
          created_files = [generated_pdf].compact.select { File.exist?(it) }
          print_created_files_message(created_files, build_timings:, wall_time: pipeline.wall_time)

          print_build_timings(build_timings, wall_time: pipeline.wall_time,
                                             parallel_labels: pipeline.parallel_step_labels)
        ensure
          PostProcessCommands::HeadingProcessor.chapter_tokens_override = nil
        end

        # フルビルドを実行
        def run_full_mode_build
          resolver = TokenResolver::Resolver.new
          entries = resolver.resolve # 引数なし = catalog.yml 全章

          if entries.any?
            Common.log_action("[Subset] 対象章: #{entries.map(&:basename).inspect}")
          else
            Common.log_action('[Subset] catalog.yml に章が定義されていません')
          end

          pipeline = BuildCommands::UnifiedBuildPipeline.new(self, entries: entries, mode: :full)
          build_timings = pipeline.run
          IndexCommands.flush_post_build_messages

          open_pdf(print_pdf_only? ? Common.generate_print_pdf_filename : nil)

          # 外部 URL の到達性チェック（--verify-links 有効時のみ）
          PreProcessCommands::LinkImageValidator.check_external_urls!
          # 検証サマリーを表示
          PreProcessCommands::LinkImageValidator.print_summary

          Common.log_success('全ファイルのビルドが完了しました')

          created_files = get_created_files_list
          print_created_files_message(created_files, build_timings:, wall_time: pipeline.wall_time)

          print_outline_debug_info
          print_build_timings(build_timings, wall_time: pipeline.wall_time,
                                             parallel_labels: pipeline.parallel_step_labels)
          ScaffoldUpdates.report
        end

        # 単章ビルドの成果物を開く。フルビルドの open_pdf と違い output.targets は見ない——
        # 単章は targets によらず常に閲覧用 PDF だけを生成するため、生成できた事実が唯一の条件。
        def open_generated_pdf(path)
          return unless path && File.exist?(path)

          PdfCommands::PdfOpener.new({}, path).call
        rescue StandardError
          # PDF を開く処理は失敗してもビルド結果には影響させない
        end

        def open_pdf(path = nil)
          unless pdf_outputs_requested?
            Common.log_info('[open] output.targets に pdf/print_pdf が含まれないためスキップします')
            return
          end

          PdfCommands::PdfOpener.new({}, path).call
        rescue StandardError
          # macOS 専用機能のため失敗しても握りつぶす
        end

        # targets に print_pdf のみ（pdf なし）が指定されているかを判定する
        def print_pdf_only?
          cfg = Common::CONFIG
          targets = Build::PdfMerger.extract_targets(cfg.dig(:output, :targets))
          targets.include?('print_pdf') && !targets.include?('pdf')
        end

        # pdf または print_pdf の出力が要求されているかを判定する
        def pdf_outputs_requested?
          cfg = Common::CONFIG
          targets = Build::PdfMerger.extract_targets(cfg.dig(:output, :targets))

          # targets未指定時はデフォルトでpdfを開く
          return true if targets.empty?

          targets.any? { |target| target.include?('pdf') }
        end

        # 生成されたファイルのリストを取得
        def get_created_files_list
          files = []
          targets = Build::PdfMerger.extract_targets(Common::CONFIG.output.targets)

          # PDF系
          if targets.include?('pdf')
            normal_pdf = Common.generate_output_filename('pdf')
            files << normal_pdf if File.exist?(normal_pdf)
          end

          if targets.include?('pdf') && compress_requested?
            compressed_pdf = Common.generate_compressed_pdf_filename('pdf')
            files << compressed_pdf if File.exist?(compressed_pdf)
          end

          if targets.include?('print_pdf')
            print_pdf = Common.generate_print_pdf_filename
            files << print_pdf if File.exist?(print_pdf)
          end

          # EPUB
          if targets.include?('epub')
            epub_file = Common.generate_epub_filename
            files << epub_file if File.exist?(epub_file)
          end

          # Kindle（KPF・最終成果物）。固定レイアウトの本は KPF にせず、EPUB を KDP へ出す（picture-book-spec.md §5.2）
          if targets.include?('kindle')
            kpf_file = Common.traits.fixed? ? Common.generate_kindle_epub_filename : Common.generate_kpf_filename
            files << kpf_file if File.exist?(kpf_file)
          end

          files
        end

        # 閲覧用 PDF を圧縮したか。--compress / --no-compress を優先し、無ければ book.yml の
        # output.pdf.compress を見る（パイプラインの determine_compress_setting と同じ決め方）。
        # --compress だけを見ていたときは、book.yml で圧縮した PDF が作成の一覧から漏れていた
        def compress_requested? = options[:compress].nil? ? Common.pdf_compress? : options[:compress]

        # 作成の一覧の 1 項目。固定レイアウト（絵本）の EPUB には、大きさと同梱した書体を添える。
        # 絵が中身なので大きくなりやすく、ストアには上限がある（Kobo は 100 MB。picture-book-spec.md §4.2）。
        # 書体は本の中に入るので、著者が利用の条件を確かめられるよう名前を示す（v2-migration-plan.md §2.4 の 14）。
        # リフローの本の一覧は変えない
        def created_file_label(path)
          name = File.basename(path)
          return name unless path.end_with?('.epub') && Common.traits.fixed?

          fonts = Open3.capture2('zipinfo', '-1', path).first.lines
                       .filter_map { File.basename(it.chomp, '.*') if it.start_with?('EPUB/fonts/') }
          size = "#{format('%.1f', File.size(path) / 1024.0 / 1024.0)} MB"
          fonts.empty? ? "#{name}（#{size}）" : "#{name}（#{size}・同梱した書体: #{fonts.join('・')}）"
        end

        # 作成されたファイルメッセージを表示
        # build_timings が渡された場合は所要時間を末尾に付加する（通常時のみ）。
        # 枝を並列に走らせるとステップ計時の合計は実際に待った時間より長くなるため、
        # 著者へ見せるのは壁時計（wall_time）を優先する（§3.5）。
        def print_created_files_message(files, build_timings: nil, wall_time: nil)
          unless files.empty?
            file_list = files.map { created_file_label(it) }.join(', ')

            if build_timings && Common.current_log_level < 3
              aggregated, = aggregate_step_timings(build_timings)
              total = wall_time || aggregated.map { |(_, dt)| dt }.inject(0.0, :+)
              Common.log_result("#{file_list} を作成しました (#{format('%.1f', total)}s)", status: :artifact)
            else
              Common.log_result("#{file_list} を作成しました。", status: :artifact)
            end
          end

          # Kindle を選んだ本で Kindle Previewer が無ければ、ビルドの終わりに入れ方を添える
          Build::KindlePreviewerNotice.report
          # 縦書きの本の版面の字数と行数（--log のときだけ。novel-vertical-spec.md §4.2）
          Build::TextGridNotice.report(verbose: Common.current_log_level >= 2)
        end
      end
    end
  end
end
