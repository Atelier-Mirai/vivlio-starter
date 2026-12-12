# frozen_string_literal: true

# ================================================================
# Test: build/page_spreads_pdf_test.rb
# ================================================================
# テスト対象:
#   固定レイアウト（絵本）の PDF を組む段が Build::PageSpreads から引くもの（picture-book-spec.md §5.3・§6。S9-3）
#   - 組む順のページの HTML（原稿から決める。--no-clean で残った前のページを拾わない）
#   - title= のページからのしおりの項目（表紙を綴じた PDF ではずれる）
#   - 見開きで開く指定（/PageLayout。表紙のページ数の偶奇で選ぶ）
#   - 文字のあふれの検査（切れて PDF に出ない字と、仕上がり線にかかる字）
#   - 入稿用 PDF のページ数の知らせ（ページを足さず、@page blank の書き足しを案内する）
#   - 入稿用の組みでだけ、絵の枠を広げる --vs-bleed を Vivliostyle に渡す
# PDF は Prawn で作り、pdftotext・qpdf の無い環境ではそのテストをスキップする。
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'prawn'
require 'pdf-reader'
require 'vivlio_starter/cli/loader'

module VivlioStarter
  module CLI
    module Build
      class PageSpreadsPdfTest < Minitest::Test
        FIXED = BookTraits.new(writing_mode: :horizontal, layout: :fixed)

        def test_should_list_the_page_htmls_of_the_built_files_in_book_order
          in_dir do |dir|
            set = page_set(['10-mori', "@page\n\nあ\n\n@page\n\nい\n"], ['20-yoru', "@page\n\nう\n"])
            %w[001 002 003 009].each { File.write(File.join(dir, "page-#{it}.html"), '') }

            assert_equal %w[page-001.html page-002.html page-003.html],
                         PageSpreads.page_htmls(dir, [], page_set: set).map { File.basename(it) },
                         '前のビルドで残った page-009.html は拾わない'
            assert_equal %w[page-003.html], PageSpreads.page_htmls(dir, ['20-yoru'], page_set: set).map { File.basename(it) }
          end
        end

        def test_should_make_outline_items_from_titled_pages_shifted_by_the_front_cover
          in_dir do |dir|
            htmls = [%(<body data-vs-page="1" data-vs-title="森へ">), '<body data-vs-page="2">',
                     %(<body data-vs-page="3" data-vs-title=" よる ">)].each_with_index.map do |body, index|
              File.join(dir, "page-#{index + 1}.html").tap { File.write(it, "<html>#{body}</body></html>") }
            end

            assert_equal [{ level: 1, text: '森へ', page: 2 }, { level: 1, text: 'よる', page: 4 }],
                         PageSpreads.outline_items(htmls, offset: 1)
          end
        end

        # 本文の 1 ページ目が 1 枚で見える側に来るように。表紙を 1 枚綴じたら、表紙と 1 ページ目が並ぶ
        def test_should_open_the_pdf_as_spreads
          skip 'qpdf が未導入のためスキップ' unless Common.external_command_available?('qpdf')

          in_dir do |dir|
            pdf = make_pdf(File.join(dir, 'a.pdf'), [['abc', 100]])

            assert PageSpreads.apply_page_layout!(pdf, front_pages: 0)
            assert_equal :TwoPageRight, catalog(pdf)[:PageLayout]
            assert PageSpreads.apply_page_layout!(pdf, front_pages: 1)
            assert_equal :TwoPageLeft, catalog(pdf)[:PageLayout]
            assert_equal ['a.pdf'], Dir.children(dir), '作業のファイルを残さない'
          end
        end

        # 1 ページ目は全部出る。2 ページ目は jkl が切れて PDF に無い。3 ページ目は字が仕上がり線（下端）にかかる
        def test_should_warn_on_text_that_overflows_the_page
          skip 'pdftotext が未導入のためスキップ' unless Common.external_command_available?('pdftotext')

          in_dir do |dir|
            set = page_set(['10-mori', "@page\n\nabc\n\n@page\n\nghi\n\n@page\n\nxyz\n"])
            pdf_dir = File.join(dir, Common::BUILD_PDF_DIR)
            FileUtils.mkdir_p(pdf_dir)
            ['abc def', 'ghi jkl', 'xyz'].each.with_index(1) do |text, number|
              File.write(File.join(pdf_dir, format(PageSpreads::PAGE_FILE, number)),
                         %(<html><body data-vs-page="#{number}"><div class="vs-text"><p>#{text}</p></div></body></html>))
            end
            pdf = make_pdf(File.join(pdf_dir, '_sections.pdf'), [['abc def', 100], ['ghi', 100], ['xyz', 1]])

            warnings = []
            findings = Common.stub(:log_warn, ->(message, **) { warnings << message }) do
              PageSpreads.check_overflow!([], pdf:, page_set: set)
            end

            assert_equal ['contents/10-mori.md:5 - 2 ページ目の文字が、紙面からあふれています（3 字が切れています）',
                          'contents/10-mori.md:9 - 3 ページ目の文字が、紙面からあふれています（端で切れかけた行があります）'],
                         warnings
            assert(findings.all?(&:warn?))
          end
        end

        # height=20% の .top の箱は、200pt 四方のページの上から 12〜52pt。1 ページ目は 4 行目が 52pt を越え、
        # 2 ページ目は 2 行で収まる。3 ページ目は高さを書いていない箱なので、伸びるとみて見ない
        def test_should_warn_on_text_that_spills_out_of_a_box_with_a_written_height
          skip 'pdftotext が未導入のためスキップ' unless Common.external_command_available?('pdftotext')

          in_dir do |dir|
            box = ":::{.text .top height=20%}\nabc\n:::\n"
            set = page_set(['10-mori', "@page\n\n#{box}\n@page\n\n#{box}\n@page\n\n:::{.text .top}\nabc\n:::\n"])
            lines = [%w[abc def ghi jkl], %w[abc def], %w[abc def ghi jkl]]
            styles = ['--vs-height: 20%', '--vs-height: 20%', nil]
            pdf = in_pdf_dir(dir, lines, styles, classes: 'vs-text top')

            warnings = []
            findings = Common.stub(:log_warn, ->(message, detail:) { warnings << [message, detail] }) do
              PageSpreads.check_overflow!([], pdf:, page_set: set, vertical: false)
            end

            assert_equal [['contents/10-mori.md:3 - 1 ページ目の文字が、height=20% の箱からはみ出しています',
                           '→ 文を短くするか、height=20% を大きくして（外せば中身に合わせて伸びます）、箱に収めてください']],
                         warnings
            assert(findings.all?(&:warn?))
          end
        end

        # 縦書きの width=20% の右の箱は、左右 144〜184pt。行は左へ並ぶので、箱の中で始まって左の端を越えた
        # 塊を見る（1 ページ目は 100pt から、2 ページ目は 150pt から並ぶ）
        def test_should_warn_on_vertical_text_that_spills_left_of_a_box_with_a_written_width
          skip 'pdftotext が未導入のためスキップ' unless Common.external_command_available?('pdftotext')

          in_dir do |dir|
            box = ":::{.text width=20%}\nabc\n:::\n"
            set = page_set(['10-mori', "@page\n\n#{box}\n@page\n\n#{box}"])
            pdf = in_pdf_dir(dir, [%w[abcdefghijklm], %w[abc]], ['--vs-width: 20%'] * 2, classes: 'vs-text', xs: [100, 150])

            findings = Common.stub(:log_warn, nil) do
              PageSpreads.check_overflow!([], pdf:, page_set: set, vertical: true)
            end

            assert_equal ['1 ページ目の文字が、width=20% の箱からはみ出しています'], findings.map(&:message)
          end
        end

        def test_should_not_check_overflow_when_the_pages_do_not_line_up
          skip 'pdftotext が未導入のためスキップ' unless Common.external_command_available?('pdftotext')

          in_dir do |dir|
            set = page_set(['10-mori', "@page\n\nabc\n\n@page\n\nghi\n"])
            pdf_dir = File.join(dir, Common::BUILD_PDF_DIR)
            FileUtils.mkdir_p(pdf_dir)
            File.write(File.join(pdf_dir, 'page-001.html'), '<html><body data-vs-page="1"><div class="vs-text">abc</div></body></html>')
            pdf = make_pdf(File.join(pdf_dir, '_sections.pdf'), [['zzz', 100], ['zzz', 100]])

            assert_empty PageSpreads.check_overflow!([], pdf:, page_set: set)
          end
        end

        # 絵本はページを足さない（足すと奥付の後ろに白紙が並ぶ）。製本の方式を書いた本は 🟡、書いていない本は 💡
        def test_should_report_the_pages_needed_for_bookbinding_without_adding_any
          builder = PrintPdfBuilder.new([], derive: false)
          notices = []
          warnings = []
          Common.stub(:log_always, ->(message) { notices << message }) do
            Common.stub(:log_warn, ->(message, detail:) { warnings << [message, detail] }) do
              builder.send(:report_fixed_page_count, 6, nil)
              builder.send(:report_fixed_page_count, 7, :perfect)
              builder.send(:report_fixed_page_count, 8, :saddle)
            end
          end

          assert_equal ['💡 入稿用 PDF の本文は 6 ページです。中綴じで刷るなら、ページ数を 4 の倍数にそろえてください（あと 2 ページ）',
                        "#{Common::DETAIL_INDENT}→ 奥付の前などに @page blank を 2 つ書くと、白紙のページになります"], notices
          assert_equal [['入稿用 PDF の本文は 7 ページです。無線綴じは偶数のページが要ります（あと 1 ページ）',
                         '→ 奥付の前などに @page blank を 1 つ書くと、白紙のページになります']], warnings
        end

        def test_should_pass_the_bleed_to_the_art_frame_only_for_a_fixed_layout_book
          runner = PdfCommands::PrintPdfCommandRunner.new({}, config_path: 'c.js', output_path: 'o.pdf')
          fixed = Common.stub(:traits, FIXED) { runner.send(:build_command) }
          reflowable = Common.stub(:traits, BookTraits.new(writing_mode: :horizontal, layout: :reflowable)) do
            runner.send(:build_command)
          end

          assert_match(/ --css :root\\ \\\{\\ --vs-bleed:\\ \d+mm\\;\\ \\\}\z/, fixed)
          refute_includes reflowable, '--css'
        end

        # url= のある動画の QR コードを入稿用の組みでだけ出す（video-spec.md §4.1）。--css は後のものが前を
        # 上書きするので、絵本の塗り足しと同じ 1 つの :root にまとめる
        def test_should_pass_the_video_qr_switch_in_the_same_css_as_the_bleed
          runner = PdfCommands::PrintPdfCommandRunner.new({}, config_path: 'c.js', output_path: 'o.pdf')
          plan = BuildPlan.resolve
          with_qr = plan.with(features: plan.features.with(video_qr: true))
          reflowable = BookTraits.new(writing_mode: :horizontal, layout: :reflowable)
          commands = [[reflowable, with_qr], [FIXED, with_qr], [reflowable, plan.with(features: plan.features.with(video_qr: false))]]
                     .map { |traits, built| BuildPlan.install(built) { Common.stub(:traits, traits) { runner.send(:build_command) } } }

          assert_equal [1, 1, 0], commands.map { it.scan('--css').size }
          assert_match(/ --css :root\\ \\\{\\ --vs-video-qr:\\ block\\;\\ --vs-video-mark:\\ none\\;\\ \\\}\z/, commands[0])
          assert_match(/--vs-bleed:\\ \d+mm\\;\\ --vs-video-qr:\\ block\\;/, commands[1])
        end

        private

        def in_dir(&)
          Dir.mktmpdir('vs-page-spreads-pdf') { |dir| Dir.chdir(dir) { yield File.realpath(dir) } }
        end

        def page_set(*sources)
          FixedPages::PageSet.new(sources, traits: FIXED, page_mm: [182.0, 257.0], image_size: ->(_) {})
        end

        # @param pages [Array<Array(String, Numeric)>] ページごとの [字, 基線の高さ（pt）]
        # ページの HTML（箱 1 つ）と、その字を 14pt おきの行で描いた PDF を pdf/ に書く
        def in_pdf_dir(dir, lines, styles, classes:, xs: [20] * lines.size)
          pdf_dir = File.join(dir, Common::BUILD_PDF_DIR)
          FileUtils.mkdir_p(pdf_dir)
          lines.zip(styles).each.with_index(1) do |(texts, style), number|
            style_attr = style ? %( style="#{style}") : ''
            File.write(File.join(pdf_dir, format(PageSpreads::PAGE_FILE, number)),
                       %(<html><body data-vs-page="#{number}"><div class="#{classes}"#{style_attr}>) +
                       %(<p>#{texts.join(' ')}</p></div></body></html>))
          end
          path = File.join(pdf_dir, '_sections.pdf')
          Prawn::Fonts::AFM.hide_m17n_warning = true
          Prawn::Document.generate(path, page_size: [200, 200], margin: 0) do |pdf|
            lines.zip(xs).each_with_index do |(texts, x), index|
              pdf.start_new_page unless index.zero?
              texts.each_with_index { |text, row| pdf.draw_text text, at: [x, 180 - (14 * row)], size: 12 }
            end
          end
          path
        end

        def make_pdf(path, pages)
          Prawn::Fonts::AFM.hide_m17n_warning = true
          Prawn::Document.generate(path, page_size: [200, 200], margin: 0) do |pdf|
            pages.each_with_index do |(text, y), index|
              pdf.start_new_page unless index.zero?
              pdf.draw_text text, at: [10, y], size: 12
            end
          end
          path
        end

        def catalog(pdf)
          objects = ::PDF::Reader.new(pdf).objects
          objects.deref(objects.trailer[:Root])
        end
      end
    end
  end
end
