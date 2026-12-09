# frozen_string_literal: true

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'vivlio_starter/cli/samovar'
require 'vivlio_starter/cli/samovar/build_command'
require 'vivlio_starter/cli/token_resolver'

module VivlioStarter
  module CLI
    module SamovarCommands
      class BuildCommandOptionTest < Minitest::Test
        def test_should_keep_clean_enabled_by_default
          command = BuildCommand.new([])

          assert_equal true, command.options[:clean], '既定ではクリーンが有効のままになるはずです'
        end

        def test_should_disable_clean_when_no_clean_is_passed
          command = BuildCommand.new(['--no-clean'])

          assert_equal false, command.options[:clean], '--no-clean 指定時は options[:clean] が false になるはずです'
        end

        # book.yml の compress: true で作った圧縮版も、作成したファイルの一覧（📚）に入る。
        # --no-compress を付けた回は、残っている前回の圧縮版を載せない
        def test_should_list_compressed_pdf_when_book_yml_enables_compress
          Dir.mktmpdir do |dir|
            Dir.chdir(dir) do
              pdf = Common.generate_output_filename('pdf')
              compressed = Common.generate_compressed_pdf_filename('pdf')
              [pdf, compressed].each { File.write(it, '') }

              Build::PdfMerger.stub(:extract_targets, ['pdf']) do
                Common.stub(:pdf_compress?, true) do
                  assert_equal [pdf, compressed], BuildCommand.new([]).send(:get_created_files_list)
                  assert_equal [pdf], BuildCommand.new(['--no-compress']).send(:get_created_files_list)
                end
              end
            end
          end
        end

        # --[no]-clean は開発用の内部オプション。解釈はするが、使い方には出さない
        # 固定レイアウトの EPUB だけ、作成の一覧に大きさと同梱した書体を添える（picture-book-spec.md §4.2）
        def test_should_label_a_fixed_layout_epub_with_its_size_and_fonts
          Dir.mktmpdir('vs-created-label') do |dir|
            FileUtils.mkdir_p(File.join(dir, 'EPUB', 'fonts'))
            File.write(File.join(dir, 'EPUB', 'fonts', 'NotoSerifJP-Regular.ttf'), 'x' * 1024)
            epub = File.join(dir, 'mori.epub')
            system('zip', '-q', epub, 'EPUB/fonts/NotoSerifJP-Regular.ttf', chdir: dir, exception: true)
            command = BuildCommand.new([])

            fixed = Common.stub(:traits, BookTraits.new(writing_mode: :horizontal, layout: :fixed)) { command.send(:created_file_label, epub) }
            reflow = Common.stub(:traits, BookTraits.new(writing_mode: :horizontal, layout: :reflowable)) { command.send(:created_file_label, epub) }

            assert_equal 'mori.epub（0.0 MB・同梱した書体: NotoSerifJP-Regular）', fixed
            assert_equal 'mori.epub', reflow
          end
        end

        def test_should_hide_clean_option_from_usage
          output = StringIO.new
          BuildCommand.new(['--help'], name: 'build', output:).print_usage

          refute_includes output.string, 'clean', '使い方に --[no]-clean が出ないはずです'
          assert_includes output.string, '--verify-links', 'ほかのオプションは使い方に出るはずです'
        end

        # Samovar は `--opt=value` を解さないため、初期化時に `--opt value` へ開いている
        def test_should_accept_equals_separated_option_values
          assert_equal 'blue', BuildCommand.new(['x.md', '--theme=blue']).options[:theme]
          assert_equal '#e91e63', BuildCommand.new(['x.md', '--theme=#e91e63']).options[:theme]
          assert_equal 'debug', BuildCommand.new(['10-intro', '--log=debug']).options[:log_level]
        end

        def test_should_keep_space_separated_option_values
          command = BuildCommand.new(['x.md', '--theme', 'blue'])

          assert_equal 'blue', command.options[:theme]
          assert_equal ['x.md'], command.targets
        end

        # 値の既定を持つのは --log だけ（bare `--log` = info）
        def test_should_fill_default_value_only_for_log
          assert_equal 'info', BuildCommand.new(['--log']).options[:log_level]
          assert_nil BuildCommand.new(['x.md', '--theme']).options[:theme]
        end

        # 値が続かない --log の後ろに別オプションが並んでも取りこぼさない
        def test_should_not_swallow_the_option_following_a_bare_log
          command = BuildCommand.new(['10-intro', '--log', '--no-clean'])

          assert_equal 'info', command.options[:log_level]
          assert_equal false, command.options[:clean], '--log の次のオプションが失われないはずです'
        end

        # `=` を含むビルド対象は正規化の対象外（素通し）
        def test_should_pass_through_targets_containing_equals
          assert_equal ['a=b.md'], BuildCommand.new(['a=b.md']).targets
        end
      end

      class BuildCommandExecutionTest < Minitest::Test
        def setup
          @command = BuildCommand.new([])
        end

        def test_call_runs_full_pipeline_when_no_targets
          entries = sample_entries('11-sample', '12-tutorial')
          resolver_instances = [ResolverStub.new(entries)]

          with_resolver_sequence(resolver_instances) do
            pipelines = []
            with_pipeline_stub(pipelines) do
              suppress_build_outputs(@command) do
                assert_equal 0, @command.call
              end
            end

            pipeline = pipelines.last
            assert pipeline.run_called, 'pipeline#run が呼ばれるべきです'
            assert_equal :full, pipeline.mode
            assert_equal entries, pipeline.entries_param
          end
        end

        def test_call_runs_single_pipeline_when_targets_present
          entries = sample_entries('11-sample')
          resolver_instances = [ResolverStub.new(entries)]

          with_resolver_sequence(resolver_instances) do
            pipelines = []
            with_pipeline_stub(pipelines) do
              command = BuildCommand.new(['11-sample'])
              suppress_build_outputs(command) do
                assert_equal 0, command.call
              end
            end

            pipeline = pipelines.last
            assert pipeline.run_called, 'pipeline#run が呼ばれるべきです'
            assert_equal :single, pipeline.mode
            assert_equal entries, pipeline.entries_param
          end
        end

        # 雛形の知らせは全章のビルドだけ。章の指定は執筆中に何度も打つので言わない
        # （scaffold-update-notice-spec.md §2）
        def test_only_a_full_build_reports_scaffold_updates
          entries = sample_entries('11-sample')
          reported = []

          ScaffoldUpdates.stub(:report, -> { reported << :full }) do
            with_resolver_sequence([ResolverStub.new(entries)]) do
              with_pipeline_stub([]) { suppress_build_outputs(@command) { @command.call } }
            end
            assert_equal [:full], reported

            with_resolver_sequence([ResolverStub.new(entries)]) do
              with_pipeline_stub([]) do
                command = BuildCommand.new(['11-sample'])
                suppress_build_outputs(command) { command.call }
              end
            end
            assert_equal [:full], reported, '章の指定では言わない'
          end
        end

        # 単章ビルドは output.targets によらず閲覧用 PDF だけを作るため、成果物の報告と
        # 自動オープンも targets ではなく「生成できた事実」で決める（targets: kindle でも報告する）
        def test_single_mode_reports_and_opens_generated_pdf_regardless_of_targets
          original_config = Common::CONFIG
          kindle_only = Common.build_direct_configuration(output: { targets: ['kindle'] })

          Dir.mktmpdir do |dir|
            Dir.chdir(dir) do
              FileUtils.mkdir_p('contents')
              FileUtils.mkdir_p('config')
              File.write('config/catalog.yml', "CHAPTERS:\n  - 15\n")
              File.write('contents/15.md', "# Chapter 15\n")
              File.write('config/book.yml', "book:\n  main_title: 'test'\n")
              copy_standard_theme
              # PipelineStub が生成したと報告するファイル
              File.write('single.pdf', '%PDF-1.7')
              Common.install_configuration!(kindle_only)

              opened = []
              command = BuildCommand.new(['15'])
              command.stub(:open_generated_pdf, ->(path) { opened << path }) do
                with_pipeline_stub([]) do
                  out = capture_io { assert_equal 0, command.call }.join

                  assert_match(/single\.pdf を作成しました/, out, 'targets: kindle でも成果物を報告するべきです')
                  assert_equal ['single.pdf'], opened, '生成された PDF を開くべきです'
                end
              end
            end
          end
        ensure
          Common.install_configuration!(original_config)
        end

        def test_call_accepts_numeric_only_chapter_targets
          Dir.mktmpdir do |dir|
            Dir.chdir(dir) do
              FileUtils.mkdir_p('contents')
              FileUtils.mkdir_p('config')
              File.write('config/catalog.yml', <<~YAML)
                CHAPTERS:
                  - 15
              YAML
              File.write('contents/15.md', "# Chapter 15\n")
              # Guard（前提条件検証）を通過させるための最小プロジェクト構成
              File.write('config/book.yml', "book:\n  main_title: 'test'\n")
              copy_standard_theme

              pipelines = []
              with_pipeline_stub(pipelines) do
                command = BuildCommand.new(['15'])
                suppress_build_outputs(command) do
                  assert_equal 0, command.call
                end
              end

              pipeline = pipelines.last
              assert_equal ['15'], pipeline.entries_param.map(&:basename)
            end
          end
        end

        # ルート vivliostyle.config.js は撤去済み（手動フロー撤去・
        # vivlioverso-manual-flow-removal-spec.md）。build はルート config の
        # 存在に一切依存しない（パイプラインは workspace の生成 config を使う）。
        def test_call_proceeds_without_root_vivliostyle_config
          Dir.mktmpdir do |dir|
            Dir.chdir(dir) do
              FileUtils.mkdir_p('contents')
              FileUtils.mkdir_p('config')
              File.write('config/catalog.yml', "CHAPTERS:\n  - 15\n")
              File.write('contents/15.md', "# Chapter 15\n")
              File.write('config/book.yml', "book:\n  main_title: 'test'\n")
              copy_standard_theme
              refute_path_exists('vivliostyle.config.js')

              pipelines = []
              with_pipeline_stub(pipelines) do
                command = BuildCommand.new(['15'])
                suppress_build_outputs(command) do
                  assert_equal 0, command.call, 'ルート config が無くても build が進行するはずです'
                end
              end
            end
          end
        end

        # --- 分冊の本の章の指定（改善案 #126） ---

        def test_should_build_every_chapter_when_targets_span_volumes
          with_volume_project do
            entries, selection = build_chapters('11', '21')

            assert_equal %w[11-one 21-two], entries.map(&:basename), 'ほかの巻の章も落とさない'
            assert_equal :all, selection, '巻をまたぐ指定では巻を選ばない'
          end
        end

        def test_should_select_the_volume_when_targets_fit_in_one
          with_volume_project do
            entries, selection = build_chapters('21', '22')

            assert_equal %w[21-two 22-more], entries.map(&:basename)
            assert_equal 'lower', selection.id
          end
        end

        # 共通の付録は最初の巻にも載る。最初に書いた章の巻で選ぶと、21 章が落ちる
        def test_should_select_the_volume_holding_all_targets_with_a_shared_appendix
          with_volume_project do
            entries, selection = build_chapters('90', '21')

            assert_equal %w[90-shared 21-two], entries.map(&:basename)
            assert_equal 'lower', selection.id
          end
        end

        # 巻の id は 1 語で書くと巻の指定になる。大文字でもよい
        def test_should_build_the_volume_named_by_the_argument
          with_volume_project do
            entries, selection = build_chapters('LOWER')

            assert_equal 'lower', selection.id
            assert_includes entries.map(&:basename), '21-two'
            refute_includes entries.map(&:basename), '11-one', 'ほかの巻の章は組まない'
          end
        end

        # 巻と章を並べると章の指定として読むので、巻の id が見つからない章になって止まる
        def test_should_stop_when_a_volume_is_mixed_with_chapters
          with_volume_project do
            pipelines = []
            with_pipeline_stub(pipelines) do
              out, err = capture_io { assert_equal 1, BuildCommand.new(%w[upper 21]).call }

              assert_includes out + err, 'upper'
            end
            assert_empty pipelines
          end
        end

        def test_should_stop_on_an_unknown_volume
          with_volume_project do
            pipelines = []
            with_pipeline_stub(pipelines) do
              out, err = capture_io { assert_equal 1, BuildCommand.new(%w[nosuch]).call }

              assert_includes out + err, 'nosuch'
            end
            assert_empty pipelines
          end
        end

        # --- vs build all と all という名前の章（改善案 #230） ---

        # 巻の無い本の all は、all の章が無ければ、引数を付けない vs build と同じく本全体を組む
        def test_should_build_the_whole_book_with_all_in_a_book_without_volumes
          with_single_volume_project(%w[11-intro 12-basics]) do
            pipelines = []
            with_pipeline_stub(pipelines) do
              command = BuildCommand.new(%w[ALL])
              capture_io { suppress_build_outputs(command) { assert_equal 0, command.call } }
            end

            assert_equal :full, pipelines.last.mode
            assert_equal %w[11-intro 12-basics], pipelines.last.entries_param.map(&:basename)
          end
        end

        # all の章があれば、巻の無い本の all はその章だけを組み、本全体ではないことを一行添える
        def test_should_build_only_the_all_chapter_in_a_book_without_volumes
          with_single_volume_project(%w[11-intro 12-all]) do
            pipelines = []
            out = nil
            with_pipeline_stub(pipelines) do
              command = BuildCommand.new(%w[all])
              out, = capture_io { suppress_build_outputs(command) { assert_equal 0, command.call } }
            end

            assert_equal :single, pipelines.last.mode
            assert_equal %w[12-all], pipelines.last.entries_param.map(&:basename)
            assert_includes out, '💡 12-all の章だけを組みます（本全体は vs build で組みます）'
          end
        end

        # all を章と並べたときは、これまでどおり章の指定として読む
        def test_should_read_all_with_other_targets_as_a_chapter_in_a_book_without_volumes
          with_single_volume_project(%w[11-intro 12-all]) do
            pipelines = []
            with_pipeline_stub(pipelines) do
              command = BuildCommand.new(%w[11 all])
              capture_io { suppress_build_outputs(command) { assert_equal 0, command.call } }
            end

            assert_equal :single, pipelines.last.mode
            assert_equal %w[11-intro 12-all], pipelines.last.entries_param.map(&:basename)
          end
        end

        # 分冊の本では、all の章があると全巻とその章のどちらか決められないので、組まずに止めて改名を勧める
        def test_should_stop_all_volumes_when_a_chapter_is_named_all
          with_volume_project do
            File.write('contents/12-all.md', "# all\n")
            File.write('config/catalog.yml', File.read('config/catalog.yml').sub("      - 11-one\n", "      - 11-one\n      - 12-all\n"))

            command = BuildCommand.new(%w[all])
            out, err = command.stub(:system, ->(*) { flunk "巻を組み始めてはいけない" }) do
              capture_io { assert_equal 1, command.call }
            end

            assert_includes out + err, '🔴 all という名前の章があるので、vs build all が全巻とその章のどちらを指すか決められません'
            assert_includes out + err, '→ vs rename 12-all 12-all-chapters'
          end
        end

        private

        # S6-3 から、vs build の入口の検査は、book.yml の theme.name（既定 standard）のテーマが
        # 本の themes/ にあることを求める。最小の本にも、リポジトリの standard を置く
        def copy_standard_theme
          FileUtils.cp_r(File.expand_path('../../../../themes', __dir__), '.')
        end

        def with_single_volume_project(basenames)
          Dir.mktmpdir do |dir|
            Dir.chdir(dir) do
              FileUtils.mkdir_p(%w[config contents])
              File.write('config/book.yml', "book:\n  main_title: 'test'\n")
              copy_standard_theme
              File.write('config/catalog.yml', "CHAPTERS:\n#{basenames.map { "  - #{it}\n" }.join}")
              basenames.each { File.write("contents/#{it}.md", "# #{it}\n") }
              yield
            end
          end
        end

        def with_volume_project
          Dir.mktmpdir do |dir|
            Dir.chdir(dir) do
              FileUtils.mkdir_p(%w[config contents])
              File.write('config/book.yml', "book:\n  main_title: 'test'\n")
              copy_standard_theme
              File.write('config/catalog.yml', <<~YAML)
                VOLUMES:
                  - name: 上巻
                    id: upper
                    CHAPTERS:
                      - 11-one
                    APPENDICES:
                      - 90-shared
                  - name: 下巻
                    id: lower
                    CHAPTERS:
                      - 21-two
                      - 22-more
                    APPENDICES:
                      - 90-shared
              YAML
              %w[11-one 21-two 22-more 90-shared].each { File.write("contents/#{it}.md", "# #{it}\n") }
              # 巻を選ぶと終わりに設定を読み直す。試しの book.yml をほかのテストへ残さない
              Common.stub(:reload_configuration!, nil) { yield }
            end
          end
        end

        # @return [Array] 組む章の Entry と、組み始めたときの巻の選択
        def build_chapters(*argv)
          selections = []
          pipelines = []
          pipeline_new = lambda do |_cmd, entries:, mode:|
            selections << Build::Volumes.selection
            PipelineStub.new(entries, mode).tap { pipelines << it }
          end
          BuildCommands::UnifiedBuildPipeline.stub :new, pipeline_new do
            command = BuildCommand.new(argv)
            capture_io { suppress_build_outputs(command) { assert_equal 0, command.call } }
          end
          [pipelines.last.entries_param, selections.last]
        end

        def sample_entries(*basenames)
          basenames.map do |bn|
            number = bn[/^\d+/, 0].to_i
            slug = bn.sub(/^\d+-/, '')
            TokenResolver::Entry.new(
              number: number,
              slug: slug,
              kind: :chapter,
              label: bn,
              path: "contents/#{bn}.md",
              exists: true,
              in_catalog: true,
              valid: true
            )
          end
        end

        def suppress_build_outputs(command)
          command.stub :print_build_timings, nil do
            command.stub :print_outline_debug_info, nil do
              command.stub :open_pdf, nil do
                command.stub :open_generated_pdf, nil do
                  yield
                end
              end
            end
          end
        end

        def with_resolver_sequence(instances)
          original_new = TokenResolver::Resolver.method(:new)
          calls = instances.dup
          fallback = instances.last

          TokenResolver::Resolver.singleton_class.send(:define_method, :new) do |*args|
            instance = calls.shift || fallback
            if instance
              instance
            else
              original_new.call(*args)
            end
          end

          yield
        ensure
          TokenResolver::Resolver.singleton_class.send(:define_method, :new, original_new)
        end

        def with_pipeline_stub(registry)
          BuildCommands::UnifiedBuildPipeline.stub :new, ->(_cmd, entries:, mode:) {
            fake = PipelineStub.new(entries, mode)
            registry << fake
            fake
          } do
            yield
          end
        end

        # ----------------------------------------
        # Test Doubles
        # ----------------------------------------
        class ResolverStub
          def initialize(return_value)
            @return_value = return_value
          end

          def resolve(*_tokens)
            @return_value
          end

          def split_tokens(tokens) = Array(tokens).flat_map { it.to_s.split(',') }
        end

        class PipelineStub
          attr_reader :entries_param, :mode, :run_called, :generated_pdf_name, :wall_time,
                      :parallel_step_labels

          def initialize(entries, mode)
            @entries_param = entries
            @mode = mode
            @generated_pdf_name = mode == :single ? 'single.pdf' : nil
            @run_called = false
            @parallel_step_labels = []
          end

          def run
            @run_called = true
            @wall_time = 0.0
            []
          end
        end
      end
    end
  end
end
