# frozen_string_literal: true

# ================================================================
# Test: build/epub/fixed_package_test.rb
# ================================================================
# テスト対象:
#   Build::Epub::FixedPackage（固定レイアウトの EPUB の梱包。picture-book-spec.md §5.2）
#   - mimetype を無圧縮で zip の先頭に置き、並べた素材だけを入れる
#   - OPF に rendition:*・page-progression-direction・各ページの page-spread-*・表紙・Kindle の meta
#   - nav は title= のページだけを載せ、無ければ最初のページを本の題で載せる
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'open3'
require 'vivlio_starter/cli/loader'

module VivlioStarter
  module CLI
    module Build
      class FixedPackageTest < Minitest::Test
        Package = Epub::FixedPackage

        def test_should_package_the_pages_with_mimetype_first_and_stored
          in_workspace do |workspace, root|
            File.write(File.join(root, 'stray.txt'), '並べていないファイルは入れない')
            output = File.join(workspace, 'book.epub')
            Package.write!(workspace:, output:, metadata: metadata, items: items, spine: spine, toc: [])

            head = File.binread(output, 38)
            assert_equal "PK\x03\x04".b, head[0, 4]
            assert_equal 0, head[8, 2].unpack1('v'), 'mimetype は無圧縮'
            assert_equal 'mimetype', head[30, 8]
            assert_equal %w[mimetype META-INF/container.xml EPUB/content.opf EPUB/nav.xhtml EPUB/covers/cover.jpg
                            EPUB/page-001.xhtml EPUB/page-002.xhtml EPUB/page-003.xhtml EPUB/styles/fixed-page.css],
                         zip_entries(output)
          end
        end

        def test_should_declare_the_fixed_layout_and_the_spread_sides_in_the_opf
          in_workspace do |workspace, root|
            Package.write!(workspace:, output: File.join(workspace, 'book.epub'), metadata: metadata(meta: { 'book-type' => 'children' }),
                           items: items, spine: spine, toc: [])
            opf = File.read(File.join(root, 'content.opf'))

            assert_includes opf, '<meta property="rendition:layout">pre-paginated</meta>'
            assert_includes opf, '<meta property="rendition:spread">landscape</meta>'
            assert_includes opf, '<spine page-progression-direction="rtl">'
            assert_equal %w[right left right], opf.scan(/properties="page-spread-(\w+)"/).flatten
            assert_includes opf, '<meta name="cover" content="item-covers-cover-jpg"/>'
            assert_includes opf, 'properties="cover-image"'
            assert_includes opf, '<meta name="book-type" content="children"/>'
            assert_includes opf, '<item id="item-nav-xhtml" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>'
            assert_includes opf, '<dc:title>森の本 &amp; まるくん</dc:title>'
          end
        end

        def test_should_list_only_the_titled_pages_in_the_nav
          in_workspace do |workspace, root|
            toc = [Package::TocEntry.new(href: 'page-001.xhtml', label: '森へ'), Package::TocEntry.new(href: 'page-003.xhtml', label: 'よる')]
            Package.write!(workspace:, output: File.join(workspace, 'book.epub'), metadata: metadata, items: items, spine: spine, toc:)
            nav = File.read(File.join(root, 'nav.xhtml'))

            assert_equal [%w[page-001.xhtml 森へ], %w[page-003.xhtml よる]], nav.scan(%r{<li><a href="([^"]+)">([^<]+)</a></li>})
            assert_includes nav, '<a epub:type="bodymatter" href="page-001.xhtml">本文</a>'
          end
        end

        # nav は EPUB に必須なので、title= が 1 つも無ければ最初のページを本の題で載せる
        def test_should_list_the_first_page_when_no_page_has_a_title
          in_workspace do |workspace, root|
            Package.write!(workspace:, output: File.join(workspace, 'book.epub'), metadata: metadata, items: items, spine: spine, toc: [])

            assert_equal [['page-001.xhtml', '森の本 &amp; まるくん']],
                         File.read(File.join(root, 'nav.xhtml')).scan(%r{<li><a href="([^"]+)">([^<]+)</a></li>})
          end
        end

        def test_should_know_the_media_types_of_the_package_files
          assert_equal 'image/webp', Package.media_type('images/pages/p01.webp')
          assert_equal 'font/ttf', Package.media_type('fonts/NotoSerifJP-Regular.TTF')
          assert_equal 'video/mp4', Package.media_type('videos/a.mp4')
          assert_nil Package.media_type('README.md')
        end

        private

        def metadata(meta: {})
          Package::Metadata.new(identifier: 'urn:uuid:00000000-0000-0000-0000-000000000000', title: '森の本 & まるくん',
                                creator: '作者', language: 'ja', progression: 'rtl', meta:)
        end

        def items
          [Package::Item.new(href: 'covers/cover.jpg', media_type: 'image/jpeg', properties: 'cover-image'),
           *%w[page-001.xhtml page-002.xhtml page-003.xhtml].map { Package::Item.new(href: it, media_type: 'application/xhtml+xml', properties: nil) },
           Package::Item.new(href: 'styles/fixed-page.css', media_type: 'text/css', properties: nil)]
        end

        def spine
          %w[right left right].each_with_index.map do |side, index|
            Package::SpineEntry.new(href: format('page-%03d.xhtml', index + 1), side: side.to_sym)
          end
        end

        def in_workspace
          Dir.mktmpdir('vs-fixed-package') do |workspace|
            root = File.join(workspace, Package::PACKAGE_DIR)
            FileUtils.mkdir_p(%w[covers styles].map { File.join(root, it) })
            items.each { File.write(File.join(root, it.href), it.href) }
            yield workspace, root
          end
        end

        def zip_entries(path)
          out, = Open3.capture2('zipinfo', '-1', path)
          out.lines.map(&:chomp)
        end
      end
    end
  end
end
