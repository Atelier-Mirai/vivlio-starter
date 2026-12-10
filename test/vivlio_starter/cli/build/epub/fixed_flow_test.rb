# frozen_string_literal: true

# ================================================================
# Test: build/epub/fixed_flow_test.rb
# ================================================================
# テスト対象:
#   Build::Epub::FixedFlow（固定レイアウトのクリーンな EPUB。picture-book-spec.md §5.2・S9-4）
#   - ページの HTML を XHTML にし、vs-epub の印・平らな CSS・同梱の書体・WebP の絵と一緒に梱包する
#   - 見開きの 2 ページは同じ絵を 1 枚だけ入れる
#   - 背表紙の並びの左右は、見開きはその左右、ほかは綴じの向きとページの偶奇で決まる
# 絵を作るのに ImageMagick を使うので、未導入の環境ではスキップする。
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
      class FixedFlowTest < Minitest::Test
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
          skip 'ImageMagick (magick) が見つかりません' unless system('which magick >/dev/null 2>&1')
        end

        def test_should_package_the_pages_into_a_fixed_layout_epub
          in_book do |page_set|
            output = Common.stub(:log_info, nil) do
              Epub::FixedFlow.build!(OutputTarget.for(:epub, Common.traits), page_set:, output: 'mori.epub')
            end

            entries = Open3.capture2('zipinfo', '-1', output).first.lines.map(&:chomp)
            assert_equal 'mimetype', entries.first
            assert_includes entries, 'EPUB/fonts/NotoSerifJP-Regular.ttf'
            assert_equal 2, entries.count { it.match?(%r{\AEPUB/images/pages/.+\.webp\z}) }, '見開きの絵は 1 枚だけ'
            refute(entries.any? { it.end_with?('.html', '.jpg') }, 'ページの HTML と元の絵は入れない')

            opf = unzip(output, 'EPUB/content.opf')
            assert_equal %w[right left right], opf.scan(/page-spread-(\w+)/).flatten
            assert_includes opf, '<spine page-progression-direction="ltr">'
            assert_equal ['森へ'], unzip(output, 'EPUB/nav.xhtml').scan(%r{<li><a href="page-001.xhtml">([^<]+)</a>}).flatten

            page = Nokogiri::XML(unzip(output, 'EPUB/page-003.xhtml'))
            page.remove_namespaces!
            assert_equal 'vs-fixed vs-page-spread-right vs-epub', page.at('body')['class']
            assert_equal 'width=688, height=971', page.at('meta[name="viewport"]')['content']
            assert_match(%r{\Aimages/pages/spread-\h+\.webp\z}, page.at('img')['src'])
            assert_equal 'よる', page.at('div[@class="vs-text"]').text.strip
          end
        end

        # 絵の名前は絵の中身で決まる。別の場所で組んでも、同じ絵なら同じ名前になる（S9-7 の二度組み）
        def test_should_name_the_page_images_by_their_content
          names = Array.new(2) do
            in_book do |page_set|
              output = Common.stub(:log_info, nil) do
                Epub::FixedFlow.build!(OutputTarget.for(:epub, Common.traits), page_set:, output: 'mori.epub')
              end
              Open3.capture2('zipinfo', '-1', output).first.lines.map(&:chomp).grep(%r{\AEPUB/images/pages/}).sort
            end
          end

          assert_equal 2, names.first.size
          assert_equal names.first, names.last
        end

        # 右綴じでは 1 ページ目が左（1 枚だけで見える側）
        def test_should_place_single_pages_by_the_binding
          sheet = ->(number) { FixedPages::Sheet.new(number:, page: nil, side: nil, lead: true) }
          ltr = Common.stub(:traits, BookTraits.new(writing_mode: :horizontal, layout: :fixed)) do
            [1, 2].map { Epub::FixedFlow.spread_side(sheet.call(it)) }
          end
          rtl = Common.stub(:traits, BookTraits.new(writing_mode: :vertical, layout: :fixed)) do
            [1, 2].map { Epub::FixedFlow.spread_side(sheet.call(it)) }
          end

          assert_equal %i[right left], ltr
          assert_equal %i[left right], rtl
        end

        private

        def unzip(epub, member) = Open3.capture2('unzip', '-p', epub, member).first.force_encoding('utf-8')

        # 設定はこのリポジトリの本のものを写し、レイアウトだけを替える。CSS はリポジトリの stylesheets/ を読む。
        # ページの HTML は build page spreads の代わりに Renderer で直に書く（VFM を通さない）
        def in_book
          original = Common::CONFIG
          Dir.mktmpdir('vs-fixed-flow') do |dir|
            Dir.chdir(dir) do
              FileUtils.mkdir_p(['contents', 'images', Common::BUILD_HTML_DIR, Common.cache_dir])
              FileUtils.ln_s(File.join(REPO_ROOT, 'stylesheets'), 'stylesheets')
              FileUtils.cp_r(File.join(REPO_ROOT, 'config'), '.')
              book = File.read('config/book.yml').sub(/^  layout: reflowable /, '  layout: fixed      ')
              File.write('config/book.yml', book)
              %w[book-settings.css book-fonts.css].each { File.write(File.join(Common.cache_dir, it), '') }
              system('magick', '-size', '688x971', 'xc:#bfe6ff', 'images/p01.jpg', exception: true)
              system('magick', '-size', '1376x971', 'xc:#1d3557', 'images/spread.jpg', exception: true)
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
                                                    css_href: "#{Common.asset_prefix}#{Css::EntryWriter.path_for(PageSpreads::CSS_KIND)}",
                                                    image_src: "#{Common.asset_prefix}#{sheet.page.image}")
          File.write(File.join(Common::BUILD_HTML_DIR, format(PageSpreads::PAGE_FILE, sheet.number)), html)
        end
      end
    end
  end
end
