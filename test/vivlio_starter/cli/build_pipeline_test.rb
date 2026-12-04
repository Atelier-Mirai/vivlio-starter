# frozen_string_literal: true

# ================================================================
# Test: build_pipeline_test.rb
# ================================================================
# テスト対象:
#   UnifiedBuildPipeline（lib/vivlio_starter/cli/build/pipeline.rb）
#
# 検証内容:
#   - フルビルドモード: 全ステップの実行順序（Step 1-12）
#   - 単章ビルドモード: 指定章のみの処理
#   - 各ステップへの引数渡し（keep オプション等）
#
# ビルドパイプライン概要:
#   Step  1-3:  準備（クリーン、画像最適化）
#   Step  4:    Markdown前処理（frontmatter付加、画像パス修正）
#   Step  5:    索引スキャン・索引ページ生成
#   Step  6:    Markdown→HTML変換
#   Step  7:    目次生成
#   Step  8:    全体PDF生成（前書き+目次+本文+付録+後書き+索引）
#   Step  9:    表紙・奥付PDF生成
#   Step 10:    PDF結合
#   Step 11:    アウトライン付与
#   Step 12:    リネーム・クリーンアップ
#
# テスト手法:
#   - 各ステップをスタブ化して呼び出し順を記録
#   - 引数の検証をラムダ内で実行
# ================================================================

require 'test_helper'
require 'vivlio_starter/cli/common'
require 'vivlio_starter/cli/build'
require 'vivlio_starter/cli/token_resolver'

module VivlioStarter
  module CLI
    # P2: pdf 専用の Targets（旧 pdf_target? 等の override の代替）を供給する DI ヘルパー。
    module PdfOnlyTargetsHelper
      def pdf_only_targets
        Build::Targets.new(pdf: true, print_pdf: false, epub: false, kindle: false)
      end
    end

    # UnifiedBuildPipeline フルモードのユニットテスト
    # 単章モードのステップは full mode の表から導出されるため、SectionBuilder を
    # 通る。実処理を走らせずにステップ列だけを見たいテストが共有する。
    module SectionBuilderSilencer
      # SectionBuilder はモジュールなので define_singleton_method で潰すと復元されず、
      # 後続のテストへ漏れる（build-pipeline-pitfalls-notes.md「モジュール状態は
      # テスト間で漏れて再現しない」）。ブロックスコープの stub で包む。
      def with_section_builder_silenced(&)
        Build::SectionBuilder.stub(:preprocess_sections!, ->(*) {}) do
          Build::SectionBuilder.stub(:convert_sections_html!, ->(*) {}, &)
        end
      end
    end

    class UnifiedBuildPipelineFullModeTest < Minitest::Test
      include PdfOnlyTargetsHelper
      # フルビルドパイプラインが登録順にステップを実行することを確認
      def test_run_executes_each_step_in_order
        pipeline = build_full_pipeline
        order = []
        test_case = self

        # 各ステップをスタブ化し、呼び出し順と渡される引数を確認する
        # entries は空配列（フルビルドモードではカタログから読み込む）
        stubs = [
          [pipeline, :run_step0_clean, -> { order << 'step0' }],
          [pipeline, :run_step1_optimize_images, -> { order << 'step1' }],
          [Build::ImageOptimizer, :prepare_theme_images!, -> { order << 'step2' }],
          [pipeline, :run_prepare_cover_assets, -> { order << 'step2b' }],
          [Build::SectionBuilder, :preprocess_sections!, lambda { |entries|
            test_case.assert_equal [], entries
            order << 'step3'
          }],
          [pipeline, :run_step4_index_processing, -> { order << 'step4' }],
          [Build::SectionBuilder, :convert_sections_html!, lambda { |entries|
            test_case.assert_equal [], entries
            order << 'step5'
          }],
          [Build::PartTitleGenerator, :generate_all!, -> { order << 'step5b' }],
          # 前付・奥付の生成は前処理と VFM 変換を本当に走らせるので止める（順序の検査対象外）
          [Build::PdfBuilder, :generate_front_and_back_matter_html!, -> {}],
          [Build::TocGenerator, :generate_toc_html!, lambda { |dir, entries|
            test_case.assert_equal Common::BUILD_HTML_DIR, dir
            test_case.assert_equal [], entries
            order << 'step6'
          }],
          [Build::PdfBuilder, :build_overall_pdf_from_dir!, lambda { |entries|
            test_case.assert_equal [], entries
            order << 'step7'
          }],
          [Build::BacklinkDedupOrchestrator, :run!, lambda { |entries, **|
            test_case.assert_equal [], entries
            order << 'step8'
          }],
          [pipeline, :run_step9_front_pages_and_tail, -> { order << 'step9' }],
          [Build::PdfMerger, :merge_all_pdfs!, lambda { |entries|
            test_case.assert_equal [], entries
            order << 'step10'
          }],
          [Build::PdfMerger, :add_outline_to_output_pdf!, lambda { |entries|
            test_case.assert_equal [], entries
            order << 'step11'
          }],
          [pipeline, :run_step12_rename_and_clean, -> { order << 'step12' }]
        ]

        with_stubs(stubs) do
          pipeline.run
        end

        # 期待する実行順を明示（Step 0, 1, 2, 2b, 3, 4, 5, 5b, 6, 7, 8, 9, 10, 11, 12）
        expected_order = %w[step0 step1 step2 step2b step3 step4 step5 step5b step6 step7 step8 step9 step10 step11
                            step12]
        assert_equal expected_order, order
      end

      def test_full_mode_step_labels
        pipeline = build_full_pipeline
        stub_all_steps(pipeline)

        with_build_stubs { pipeline.run }

        # P2-2: ステップ番号を撤去し、番号なしの安定ラベルへ統一済み。
        expected_labels = [
          'clean',
          'optimize images',
          'prepare theme images',
          'prepare cover assets',
          'preprocess sections',
          'index scan and build',
          'convert sections html',
          'generate part title pages',
          'generate front and back matter html',
          'techbook post-process',
          'generate toc html',
          'build overall pdf',
          'shrink oversized images',
          'backlink dedup',
          'build front and back matter',
          'merge all pdfs',
          'apply outline to output pdf',
          'shorten destination names',
          'check chapter leads',
          'compress, rename and final clean',
          'check type 3 fonts', 'check font maxp'
        ]
        labels = pipeline.timings.map(&:first)
        assert_equal expected_labels, labels
      end

      def test_timings_are_numeric
        pipeline = build_full_pipeline
        stub_all_steps(pipeline)

        with_build_stubs { pipeline.run }

        pipeline.timings.each do |(_, duration)|
          assert duration.is_a?(Numeric), 'each timing entry should record elapsed seconds'
        end
      end

      def test_mode_is_full
        pipeline = build_full_pipeline
        assert_equal :full, pipeline.mode
      end

      private

      def build_full_pipeline
        options = default_options
        command = Struct.new(:options).new(options)
        # book.yml の targets 設定に依存しないよう pdf 専用モードを強制する
        klass = BuildCommands::UnifiedBuildPipeline
        # カバー資産ステップの有無も book.yml（output.pdf.combined）で揺れるため、
        # 出荷時の既定「表紙を結合する」に固定する
        Common.stub :pdf_combined?, true do
          klass.new(command, entries: [], mode: :full, targets: pdf_only_targets)
        end
      end

      def default_options
        {
          clean: true,
          resize: true,
          compress: true,
          high: false,
          low: false,
          force: false,
          :'no-cache' => false
        }
      end

      def stub_all_steps(pipeline)
        # インスタンスメソッドのスタブ
        pipeline.define_singleton_method(:run_step0_clean) {}
        pipeline.define_singleton_method(:run_step1_optimize_images) {}
        pipeline.define_singleton_method(:run_prepare_cover_assets) {}
        pipeline.define_singleton_method(:run_step4_index_processing) {}
        pipeline.define_singleton_method(:run_step9_front_pages_and_tail) {}
        pipeline.define_singleton_method(:run_step12_rename_and_clean) {}
      end

      def with_build_stubs
        Build::ImageOptimizer.stub :prepare_theme_images!, -> {} do
          Build::SectionBuilder.stub :preprocess_sections!, ->(_) {} do
            Build::SectionBuilder.stub :convert_sections_html!, ->(_) {} do
              Build::PartTitleGenerator.stub :generate_all!, -> {} do
                Build::TocGenerator.stub :generate_toc_html!, ->(_, _) {} do
                  Build::PdfBuilder.stub :build_overall_pdf_from_dir!, ->(_) {} do
                    # 前付・奥付の生成は前処理と VFM 変換を本当に走らせるので止める
                    Build::PdfBuilder.stub :generate_front_and_back_matter_html!, -> {} do
                      Build::BacklinkDedupOrchestrator.stub :run!, ->(_, **) {} do
                        Build::PdfMerger.stub :merge_all_pdfs!, ->(_) {} do
                          Build::PdfMerger.stub :add_outline_to_output_pdf!, ->(_) {} do
                            yield
                          end
                        end
                      end
                    end
                  end
                end
              end
            end
          end
        end
      end

      def with_stubs(stubs, &block)
        if stubs.empty?
          yield
        else
          obj, method_name, impl = stubs.first
          obj.stub(method_name, impl) do
            with_stubs(stubs.drop(1), &block)
          end
        end
      end
    end

    # ================================================================
    # UnifiedBuildPipeline Single Mode Tests
    # ================================================================
    class UnifiedBuildPipelineSingleModeTest < Minitest::Test
      include SectionBuilderSilencer

      include PdfOnlyTargetsHelper
      def test_single_mode_executes_correct_steps
        pipeline = build_single_pipeline(targets: ['45-first-html'])
        order = []

        stubs = [
          [pipeline, :run_step0_clean, -> { order << 'step0' }],
          [pipeline, :run_step1_optimize_images, -> { order << 'step1' }],
          [Build::ImageOptimizer, :prepare_theme_images!, -> { order << 'step2' }],
          [Build::SectionBuilder, :preprocess_sections!, ->(*) { order << 'step3a' }],
          [pipeline, :run_step4_index_processing, -> { order << 'step3b' }],
          [Build::SectionBuilder, :convert_sections_html!, ->(*) { order << 'step3c' }],
          [pipeline, :generate_entries_and_pdf, -> { order << 'step4' }],
          [pipeline, :rename_single_mode_pdf, -> { order << 'step5' }],
          [pipeline, :run_final_clean, -> { order << 'stepF' }]
        ]

        with_stubs(stubs) do
          pipeline.run
        end

        expected_order = %w[step0 step1 step2 step3a step3b step3c step4 step5 stepF]
        assert_equal expected_order, order
      end

      def test_single_mode_step_labels
        pipeline = build_single_pipeline(targets: ['45-first-html'])
        stub_all_single_mode_steps(pipeline)

        with_section_builder_silenced do
          Build::ImageOptimizer.stub :prepare_theme_images!, -> {} do
            pipeline.run
          end
        end

        expected_labels = [
          'clean',
          'optimize images',
          'prepare theme images',
          'preprocess sections',
          'index scan and build',
          'convert sections html',
          'entries.js + pdf',
          'shorten single pdf destination names',
          'check chapter leads',
          'rename output pdfs',
          'final clean'
        ]
        labels = pipeline.timings.map(&:first)
        assert_equal expected_labels, labels
      end

      def test_mode_is_single
        pipeline = build_single_pipeline(targets: ['45-first-html'])
        assert_equal :single, pipeline.mode
      end

      def test_entries_are_stored
        targets = ['45-first-html', '46-first-css']
        pipeline = build_single_pipeline(targets: targets)
        # entries の basename が正しく格納されていることを確認
        assert_equal targets, pipeline.entries.map(&:basename)
      end

      private

      def build_single_pipeline(targets:)
        options = default_options
        command = Struct.new(:options).new(options)
        entries = targets.map { |bn| make_entry(bn) }
        klass = BuildCommands::UnifiedBuildPipeline
        klass.new(command, entries: entries, mode: :single, targets: pdf_only_targets)
      end

      def make_entry(basename)
        name = basename.sub(/\.md\z/, '')
        num = name[/\A(\d+)-/, 1]&.to_i
        slug = name.sub(/\A\d+-/, '')
        TokenResolver::Entry.new(
          number: num,
          slug: slug,
          kind: :chapter,
          label: name,
          path: "contents/#{name}.md",
          exists: true,
          in_catalog: true,
          valid: true
        )
      end

      def default_options
        {
          clean: true,
          resize: true,
          compress: true,
          high: false,
          low: false,
          force: false,
          :'no-cache' => false
        }
      end

      def stub_all_single_mode_steps(pipeline)
        pipeline.define_singleton_method(:run_step0_clean) {}
        pipeline.define_singleton_method(:run_step1_optimize_images) {}
        pipeline.define_singleton_method(:run_step4_index_processing) {}
        pipeline.define_singleton_method(:generate_entries_and_pdf) {}
        pipeline.define_singleton_method(:rename_single_mode_pdf) {}
        # Step F もスタブしないと実際にビルドの作業フォルダを消してしまう
        pipeline.define_singleton_method(:run_final_clean) {}
      end

      def with_stubs(stubs, &block)
        if stubs.empty?
          yield
        else
          obj, method_name, impl = stubs.first
          obj.stub(method_name, impl) do
            with_stubs(stubs.drop(1), &block)
          end
        end
      end
    end

    # ================================================================
    # PDF Output Filename Tests
    # ================================================================
    class PdfOutputFilenameTest < Minitest::Test
      include PdfOnlyTargetsHelper
      def test_single_chapter_pdf_name
        pipeline = build_single_pipeline(targets: ['54-operator'])

        # determine_single_mode_pdf_name は private なので send で呼び出し
        result = pipeline.send(:determine_single_mode_pdf_name)
        assert_equal '54-operator.pdf', result
      end

      def test_multiple_chapters_pdf_name_consecutive
        pipeline = build_single_pipeline(targets: ['54-operator', '55-condition', '56-loop'])

        result = pipeline.send(:determine_single_mode_pdf_name)
        assert_equal '54-56.pdf', result
      end

      def test_multiple_chapters_pdf_name_non_consecutive
        pipeline = build_single_pipeline(targets: ['45-first-html', '47-wave-studio-css'])

        result = pipeline.send(:determine_single_mode_pdf_name)
        assert_equal '45-47.pdf', result
      end

      def test_multiple_chapters_pdf_name_unordered
        # 入力順序に関係なく、番号でソートされて最初と最後の番号が使われる
        pipeline = build_single_pipeline(targets: ['56-loop', '54-operator', '55-condition'])

        result = pipeline.send(:determine_single_mode_pdf_name)
        assert_equal '54-56.pdf', result
      end

      def test_two_chapters_pdf_name
        pipeline = build_single_pipeline(targets: ['45-first-html', '46-first-css'])

        result = pipeline.send(:determine_single_mode_pdf_name)
        assert_equal '45-46.pdf', result
      end

      private

      def build_single_pipeline(targets:)
        options = { clean: true, resize: true, compress: true, high: false, low: false }
        command = Struct.new(:options).new(options)
        entries = targets.map { |bn| make_entry(bn) }
        klass = BuildCommands::UnifiedBuildPipeline
        klass.new(command, entries: entries, mode: :single, targets: pdf_only_targets)
      end

      def make_entry(basename)
        name = basename.sub(/\.md\z/, '')
        num = name[/\A(\d+)-/, 1]&.to_i
        slug = name.sub(/\A\d+-/, '')
        TokenResolver::Entry.new(
          number: num,
          slug: slug,
          kind: :chapter,
          label: name,
          path: "contents/#{name}.md",
          exists: true,
          in_catalog: true,
          valid: true
        )
      end
    end

    # ================================================================
    # Option Handling Tests
    # ================================================================
    class BuildOptionHandlingTest < Minitest::Test
      include PdfOnlyTargetsHelper
      def test_no_clean_option_detected
        options = default_options.merge(clean: false)
        pipeline = build_pipeline(options, mode: :full)
        stub_all_steps(pipeline)

        # オプションが正しく設定されていることを確認
        assert_equal false, pipeline.send(:options)[:clean]
      end

      def test_no_resize_option_detected
        options = default_options.merge(resize: false)
        pipeline = build_pipeline(options, mode: :full)
        stub_all_steps(pipeline)

        assert_equal false, pipeline.send(:options)[:resize]
      end

      def test_high_preset_option_detected
        options = default_options.merge(high: true)
        pipeline = build_pipeline(options, mode: :full)
        stub_all_steps(pipeline)

        detected_preset = %i[high low].find { |k| pipeline.send(:options)[k] } || :medium
        assert_equal :high, detected_preset, '--high オプションでプリセットが high になるべき'
      end

      def test_low_preset_option_detected
        options = default_options.merge(low: true)
        pipeline = build_pipeline(options, mode: :full)
        stub_all_steps(pipeline)

        detected_preset = %i[high low].find { |k| pipeline.send(:options)[k] } || :medium
        assert_equal :low, detected_preset, '--low オプションでプリセットが low になるべき'
      end

      def test_default_preset_is_medium
        options = default_options
        pipeline = build_pipeline(options, mode: :full)
        stub_all_steps(pipeline)

        detected_preset = %i[high low].find { |k| pipeline.send(:options)[k] } || :medium
        assert_equal :medium, detected_preset, 'デフォルトプリセットは medium であるべき'
      end

      private

      def default_options
        {
          clean: true,
          resize: true,
          compress: true,
          high: false,
          low: false,
          force: false,
          :'no-cache' => false
        }
      end

      def build_pipeline(options, mode:)
        command = Struct.new(:options).new(options)
        # book.yml の targets 設定に依存しないよう pdf 専用モードを強制する
        klass = BuildCommands::UnifiedBuildPipeline
        klass.new(command, entries: [], mode: mode, targets: pdf_only_targets)
      end

      def stub_all_steps(pipeline)
        pipeline.define_singleton_method(:run_step0_clean) {}
        pipeline.define_singleton_method(:run_step1_optimize_images) {}
        pipeline.define_singleton_method(:run_step4_index_processing) {}
        pipeline.define_singleton_method(:run_step9_front_pages_and_tail) {}
        pipeline.define_singleton_method(:run_step12_rename_and_clean) {}
      end
    end

    # ================================================================
    # Timing Measurement Tests
    # ================================================================
    class BuildTimingMeasurementTest < Minitest::Test
      include SectionBuilderSilencer

      include PdfOnlyTargetsHelper
      def test_timings_are_recorded_for_each_step
        pipeline = build_full_pipeline
        stub_pipeline_steps(pipeline)

        with_build_stubs { pipeline.run }

        # 各ステップの timing が記録されていることを確認
        assert pipeline.timings.length.positive?, 'タイミングが記録されるべき'
        pipeline.timings.each do |(label, duration)|
          assert label.is_a?(String), 'ラベルは文字列であるべき'
          assert duration.is_a?(Numeric), '時間は数値であるべき'
          assert duration >= 0, '時間は非負であるべき'
        end
      end

      def test_single_mode_timings_has_11_entries
        pipeline = build_single_pipeline(['45-test'])
        stub_single_pipeline_steps(pipeline)

        with_section_builder_silenced do
          Build::ImageOptimizer.stub :prepare_theme_images!, -> {} do
            pipeline.run
          end
        end

        # single mode は 11 ステップ。章単位の 6 つ（clean / optimize images /
        # prepare theme images / preprocess sections / index scan and build /
        # convert sections html）を full mode の表から導出し、単章固有の出力を 5 つ足す
        # （リンク先の名前の付け替え・改善案 #81、章扉のリードの確かめ・改善案 #125 を含む）
        assert_equal 11, pipeline.timings.length, 'single mode は 11 ステップを記録するべき'
      end

      def test_full_mode_timings_has_22_entries
        pipeline = build_full_pipeline
        stub_pipeline_steps(pipeline)

        with_build_stubs { pipeline.run }

        # full mode（pdf専用）は 22 ステップ。前付・奥付の HTML 生成
        # （front-back-matter-single-render-spec.md §2.1）とカバー資産の生成
        # （build-target-parallelization-spec.md §3.2）を共通前段へ前倒ししたぶんで
        # 元の 15 から 2 つ、過剰解像度の縮小（image-format-per-target-spec.md §3.6）で
        # さらに 1 つ、リンク先の名前の付け替え（改善案 #81）でもう 1 つ、
        # Type 3 書体の点検（改善案 #124）でもう 1 つ、章扉のリードの確かめ（改善案 #125）でもう 1 つ、
        # 書体の maxp の点検（改善案 #227）でもう 1 つ増えている。
        assert_equal 22, pipeline.timings.length, 'full mode は 22 ステップを記録するべき'
      end

      private

      def build_full_pipeline
        options = { clean: true, resize: true, compress: true, high: false, low: false }
        command = Struct.new(:options).new(options)
        # book.yml の targets 設定に依存しないよう pdf 専用モードを強制する
        klass = BuildCommands::UnifiedBuildPipeline
        # カバー資産ステップの有無も book.yml（output.pdf.combined）で揺れるため、
        # 出荷時の既定「表紙を結合する」に固定する
        Common.stub :pdf_combined?, true do
          klass.new(command, entries: [], mode: :full, targets: pdf_only_targets)
        end
      end

      def build_single_pipeline(targets)
        options = { clean: true, resize: true, compress: true, high: false, low: false }
        command = Struct.new(:options).new(options)
        entries = targets.map { |bn| make_entry(bn) }
        klass = BuildCommands::UnifiedBuildPipeline
        klass.new(command, entries: entries, mode: :single, targets: pdf_only_targets)
      end

      def make_entry(basename)
        name = basename.sub(/\.md\z/, '')
        num = name[/\A(\d+)-/, 1]&.to_i
        slug = name.sub(/\A\d+-/, '')
        TokenResolver::Entry.new(
          number: num,
          slug: slug,
          kind: :chapter,
          label: name,
          path: "contents/#{name}.md",
          exists: true,
          in_catalog: true,
          valid: true
        )
      end

      def stub_pipeline_steps(pipeline)
        pipeline.define_singleton_method(:run_step0_clean) {}
        pipeline.define_singleton_method(:run_step1_optimize_images) {}
        pipeline.define_singleton_method(:run_prepare_cover_assets) {}
        pipeline.define_singleton_method(:run_step4_index_processing) {}
        pipeline.define_singleton_method(:run_step9_front_pages_and_tail) {}
        pipeline.define_singleton_method(:run_step12_rename_and_clean) {}
      end

      def stub_single_pipeline_steps(pipeline)
        pipeline.define_singleton_method(:run_step0_clean) {}
        pipeline.define_singleton_method(:run_step1_optimize_images) {}
        pipeline.define_singleton_method(:run_step4_index_processing) {}
        pipeline.define_singleton_method(:generate_entries_and_pdf) {}
        pipeline.define_singleton_method(:rename_single_mode_pdf) {}
        # Step F もスタブしないと実際にビルドの作業フォルダを消してしまう
        pipeline.define_singleton_method(:run_final_clean) {}
      end

      def with_build_stubs
        Build::ImageOptimizer.stub :prepare_theme_images!, -> {} do
          Build::SectionBuilder.stub :preprocess_sections!, ->(_) {} do
            Build::SectionBuilder.stub :convert_sections_html!, ->(_) {} do
              Build::PartTitleGenerator.stub :generate_all!, -> {} do
                Build::TocGenerator.stub :generate_toc_html!, ->(_, _) {} do
                  Build::PdfBuilder.stub :build_overall_pdf_from_dir!, ->(_) {} do
                    # 前付・奥付の生成は前処理と VFM 変換を本当に走らせるので止める
                    Build::PdfBuilder.stub :generate_front_and_back_matter_html!, -> {} do
                      Build::BacklinkDedupOrchestrator.stub :run!, ->(_, **) {} do
                        Build::PdfMerger.stub :merge_all_pdfs!, ->(_) {} do
                          Build::PdfMerger.stub :add_outline_to_output_pdf!, ->(_) {} do
                            yield
                          end
                        end
                      end
                    end
                  end
                end
              end
            end
          end
        end
      end
    end

    # catalog.yml に記載があるのに contents/ に原稿が存在しない場合の
    # フェイルファスト（ensure_entry_files_exist!）を検証する
    class UnifiedBuildPipelineMissingFileTest < Minitest::Test
      include PdfOnlyTargetsHelper
      def test_should_abort_with_guidance_when_catalog_entry_file_is_missing
        existing = make_entry('11-install', exists: true)
        missing  = make_entry('89-bugfix-check', exists: false)
        pipeline = build_pipeline(entries: [existing, missing])

        out, = capture_io do
          error = assert_raises(SystemExit) { pipeline.run }
          assert_equal 1, error.status, '欠落検出時は exit 1 で終了するべき'
        end

        assert_includes out, 'contents/89-bugfix-check.md'
        assert_includes out, 'catalog.yml'
        assert_includes out, 'vs delete'
        refute_includes out, 'contents/11-install.md', '存在する章はエラー一覧に含めない'
      end

      def test_should_run_steps_when_all_entry_files_exist
        pipeline = build_pipeline(entries: [make_entry('11-install', exists: true)])

        capture_io { pipeline.run }

        assert_equal 1, pipeline.timings.length, '検証通過後はステップが実行されるべき'
      end

      private

      # 検証ロジックのみを対象にするため、ステップは1つのダミーに差し替える
      def build_pipeline(entries:)
        command = Struct.new(:options).new({ clean: false, resize: false })
        klass = Class.new(BuildCommands::UnifiedBuildPipeline) do
          define_method(:register_steps) { add_step('Step dummy', -> {}) }
        end
        klass.new(command, entries: entries, mode: :full)
      end

      def make_entry(basename, exists:)
        num = basename[/\A(\d+)-/, 1]
        TokenResolver::Entry.new(
          number: num,
          slug: basename.sub(/\A\d+-/, ''),
          kind: :chapter,
          label: basename,
          path: "contents/#{basename}.md",
          exists: exists,
          in_catalog: true,
          valid: true
        )
      end
    end
  end
end
