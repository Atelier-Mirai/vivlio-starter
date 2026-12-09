# frozen_string_literal: true

# ================================================================
# Test: build/epub/fixed_image_flow_test.rb
# ================================================================
# テスト対象:
#   Build::Epub::FixedImageFlow（固定レイアウトの Kindle 用の EPUB。picture-book-spec.md §2.4・§5.2・S9-5）
#   - 本文 PDF の各ページを長辺 1920px の JPEG にし、1 ページ 1 枚の XHTML に置いて梱包する
#   - OPF に Amazon の固定レイアウトの指針のメタデータを書く
#   - 画像の alt は、絵の alt とページの文字（ルビの読みを除く）をつないだもの
#   - 本文 PDF のページ数が原稿と違えば作らない
#   - PDF 枝の写しの段が、待っている EPUB 枝を解放する
# PDF と絵を作るのに ImageMagick、画像にするのに poppler を使うので、未導入の環境ではスキップする。
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'open3'
require 'nokogiri'
require 'vivlio_starter/cli/loader'

module VivlioStarter
  module CLI
    module Build
      class FixedImageFlowTest < Minitest::Test
        REPO_ROOT = File.expand_path('../../../../..', __dir__)
        SOURCES = { '10-mori' => <<~MD }.freeze
          @page image=images/p01.jpg alt="森の入り口" title="森へ"

          むかし むかし

          @spread image=images/spread.jpg alt="夜の森"

          :::{.text .right}
          よる
          :::
        MD

        def setup
          %w[magick pdftoppm pdfinfo].each do |command|
            skip "#{command} が見つかりません" unless system("which #{command} >/dev/null 2>&1")
          end
        end

        def test_should_package_the_pdf_pages_as_images
          in_book do |page_set|
            write_pdf('pages.pdf', 3)
            output = Common.stub(:log_info, nil) do
              Epub::FixedImageFlow.build!(OutputTarget.for(:kindle, Common.traits), page_set:, output: 'mori-kindle.epub', pdf: 'pages.pdf')
            end

            entries = Open3.capture2('zipinfo', '-1', output).first.lines.map(&:chomp)
            assert_equal 'mimetype', entries.first
            assert_equal %w[EPUB/images/pages/page-001.jpg EPUB/images/pages/page-002.jpg EPUB/images/pages/page-003.jpg],
                         entries.grep(/\.jpg\z/).sort
            refute(entries.any? { it.start_with?('EPUB/fonts/') }, '画像のページは書体を持たない')
            image = File.join(Dir.pwd, 'page.jpg')
            File.binwrite(image, unzip(output, 'EPUB/images/pages/page-001.jpg'))
            assert_equal '1360x1920', Open3.capture2('magick', 'identify', '-format', '%wx%h', image).first

            opf = unzip(output, 'EPUB/content.opf')
            assert_equal %w[right left right], opf.scan(/page-spread-(\w+)/).flatten
            { 'fixed-layout' => 'true', 'original-resolution' => '688x971', 'orientation-lock' => 'none',
              'primary-writing-mode' => 'horizontal-lr', 'book-type' => 'children' }.each do |name, content|
              assert_includes opf, %(<meta name="#{name}" content="#{content}"/>)
            end
            assert_equal ['森へ'], unzip(output, 'EPUB/nav.xhtml').scan(%r{<li><a href="page-001.xhtml">([^<]+)</a>}).flatten

            first = xhtml(output, 'EPUB/page-001.xhtml')
            assert_equal 'width=688, height=971', first.at('meta[name="viewport"]')['content']
            assert_equal 'images/pages/page-001.jpg', first.at('img')['src']
            assert_equal '森の入り口　むかし むかし', first.at('img')['alt']
            assert_equal '夜の森　よる', xhtml(output, 'EPUB/page-003.xhtml').at('img')['alt']
            assert_equal '夜の森', xhtml(output, 'EPUB/page-002.xhtml').at('img')['alt'], '箱の無い側は絵の alt だけ'
          end
        end

        def test_should_not_package_when_the_pdf_has_a_different_page_count
          in_book do |page_set|
            write_pdf('pages.pdf', 2)
            errors = []
            output = Common.stub(:log_error, ->(message, **) { errors << message }) do
              Epub::FixedImageFlow.build!(OutputTarget.for(:kindle, Common.traits), page_set:, output: 'mori-kindle.epub', pdf: 'pages.pdf')
            end

            assert_nil output
            refute_path_exists 'mori-kindle.epub'
            assert_equal ['Kindle 用の EPUB を作れませんでした（本文 PDF が 2 ページで、原稿は 3 ページです）'], errors
          end
        end

        # ルビの読みは代わりの文に入れない
        def test_should_drop_ruby_readings_from_the_alt_text
          Dir.mktmpdir('vs-fixed-image-alt') do |dir|
            Dir.chdir(dir) do
              FileUtils.mkdir_p(Common::BUILD_HTML_DIR)
              File.write(File.join(Common::BUILD_HTML_DIR, 'page-001.html'),
                         '<body><img class="vs-page-image" alt="森"><div class="vs-text"><p><ruby>森<rp>(</rp><rt>もり</rt><rp>)</rp></ruby>へ</p></div></body>')
              sheet = FixedPages::Sheet.new(number: 1, page: nil, side: nil, lead: true)

              assert_equal '森　森へ', Epub::FixedImageFlow.alt_text(sheet)
            end
          end
        end

        # PDF 枝の写しの段が、待っている EPUB 枝を解放する。写しの段が無いまま終わっても、PDF 枝の終わりで解放する
        def test_should_release_the_waiting_branch_after_the_snapshot
          Dir.mktmpdir('vs-fixed-image-gate') do |dir|
            Dir.chdir(dir) do
              FileUtils.mkdir_p(Common::BUILD_PDF_DIR)
              File.write(Epub::FixedImageFlow.sections_pdf, '%PDF-1.4')
              Common.stub(:log_info, nil) do
                Epub::FixedImageFlow.arm!(true)
                waiter = Thread.new { Epub::FixedImageFlow.wait_until_ready! }
                Epub::FixedImageFlow.snapshot!

                assert waiter.join(5), '写しの後に待ちが解ける'
                assert_path_exists Epub::FixedImageFlow.snapshot_pdf
              end
            ensure
              Epub::FixedImageFlow.arm!(false)
            end
          end
        end

        private

        def unzip(epub, member) = Open3.capture2('unzip', '-p', epub, member).first.force_encoding('utf-8')

        def xhtml(epub, member) = Nokogiri::XML(unzip(epub, member)).tap(&:remove_namespaces!)

        # 判型（B5・72dpi の pt で 516 × 729）の白いページの PDF
        def write_pdf(path, pages)
          system('magick', *Array.new(pages) { %w[-size 516x729 xc:white] }.flatten, path, exception: true)
        end

        # 設定はこのリポジトリの本のものを写し、レイアウトだけを替える。ページの HTML は Renderer で直に書く
        def in_book
          original = Common::CONFIG
          Dir.mktmpdir('vs-fixed-image-flow') do |dir|
            Dir.chdir(dir) do
              FileUtils.mkdir_p(['contents', 'images', Common::BUILD_HTML_DIR, Common.cache_dir])
              FileUtils.cp_r(File.join(REPO_ROOT, 'config'), '.')
              book = File.read('config/book.yml').sub(/^  layout: reflowable /, '  layout: fixed      ')
              File.write('config/book.yml', book)
              SOURCES.each { |name, text| File.write("contents/#{name}.md", text) }
              Common.reload_configuration!(silent: true)

              page_set = FixedPages::PageSet.new(SOURCES.to_a, traits: Common.traits, page_mm: [182.0, 257.0], image_size: ->(_) {})
              page_set.sheets.each { write_page(it) }
              BuildPlan.install(BuildPlan.resolve) { yield page_set }
            end
          end
        ensure
          Common.install_configuration!(original)
        end

        def write_page(sheet)
          boxes = sheet.page.boxes.to_h { [it.id, "<p>#{it.markdown.strip}</p>"] }
          html = FixedPages::Renderer.render(sheet, box_html: boxes, page_mm: [182.0, 257.0], lang: 'ja', book_title: '森の本',
                                                    css_href: 'page.css', image_src: sheet.page.image)
          File.write(File.join(Common::BUILD_HTML_DIR, format(PageSpreads::PAGE_FILE, sheet.number)), html)
        end
      end
    end
  end
end
