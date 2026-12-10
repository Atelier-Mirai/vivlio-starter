# frozen_string_literal: true

# ================================================================
# Test: build/epub/fixed_fonts_test.rb
# ================================================================
# テスト対象:
#   Build::Epub::FixedFonts（固定レイアウトの EPUB の書体の同梱。picture-book-spec.md §5.2）
#   - 字ごとに、要素に当たる font-family（var() を解く）と font-weight から面を選び、その字だけの部分集合を入れる
#   - 先頭の書体に無い字は、並びの次の書体の面で組む（予備の書体）
#   - 使われない面の @font-face を消し、入れた面の src を fonts/ へ付け替える
# 書体は、このリポジトリの stylesheets/fonts/ の実物を使う。
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'vivlio_starter/cli/loader'

module VivlioStarter
  module CLI
    module Build
      class FixedFontsTest < Minitest::Test
        FONTS = File.expand_path('../../../../../stylesheets/fonts', __dir__)

        CSS = <<~CSS
          @font-face { font-family: "Noto Serif JP"; font-weight: 400; src: url("../src/NotoSerifJP-Regular.ttf") format("truetype"); }
          @font-face { font-family: "Noto Serif JP"; font-weight: 700; src: url("../src/NotoSerifJP-Bold.ttf") format("truetype"); }
          @font-face { font-family: "Zen Maru Gothic"; font-weight: 400; src: url("../src/ZenMaruGothic-Regular.ttf") format("truetype"); }
          @font-face { font-family: "HackGen35 Console NF"; font-weight: 400; src: url("../src/HackGen35ConsoleNF-Regular.ttf") format("truetype"); }
          @font-face { font-family: "Noto Sans JP"; font-weight: 400; src: url("../src/NotoSansJP-Regular.ttf") format("truetype"); }
          :root { --book-font-body: "Noto Serif JP", "HackGen35 Console NF", serif; --book-font-column: "Zen Maru Gothic", serif; }
          body.vs-fixed { font-family: var(--book-font-body); }
          .vs-text.maru { font-family: var(--book-font-column); }
          h1 { font-family: "Noto Sans JP", sans-serif; }
        CSS

        PAGE = <<~HTML
          <!DOCTYPE html>
          <html lang="ja"><head><link rel="stylesheet" href="styles/fixed-page.css"><title>題は数えない</title></head>
          <body class="vs-fixed vs-page-text">
          <div class="vs-text"><p>もり <strong>よる</strong> xⁿ</p></div>
          <div class="vs-text maru"><p>まる</p></div>
          </body></html>
        HTML

        def test_should_embed_only_the_used_faces_with_the_used_characters
          in_package do |root, page|
            embedded = Common.stub(:log_info, nil) { Epub::FixedFonts.embed!(root, [page], source: ->(rel) { rel }) }

            assert_equal %w[HackGen35ConsoleNF-Regular.ttf NotoSerifJP-Bold.ttf NotoSerifJP-Regular.ttf ZenMaruGothic-Regular.ttf],
                         embedded.map(&:name).sort
            counts = embedded.to_h { [it.name, it.chars] }
            assert_equal 3, counts['NotoSerifJP-Regular.ttf'], 'も・り・x だけ（よるは太字の面・<title> の字は数えない）'
            assert_equal 2, counts['NotoSerifJP-Bold.ttf']
            assert_equal 1, counts['HackGen35ConsoleNF-Regular.ttf'], '明朝に無い ⁿ は並びの次の書体で組む'
            assert_equal 2, counts['ZenMaruGothic-Regular.ttf']
            assert(embedded.none?(&:whole))

            font = Build::FontMetrics.load(File.join(root, 'fonts', 'NotoSerifJP-Regular.ttf'))
            assert font.glyph?('も')
            refute font.glyph?('ま'), '丸ゴシックで組む字は明朝の部分集合に入れない'
          end
        end

        # 縦書きの本は、使う面を丸ごと入れる。部分集合は縦書きの字形の置き換え（GSUB）と縦の送り（vmtx）を
        # 持たず、句読点が横書きの形で組まれる（picture-book-spec.md §11.7）。使わない面は縦書きでも入れない
        def test_should_embed_whole_faces_for_a_vertical_book
          in_package do |root, page|
            logs = []
            embedded = Common.stub(:log_info, ->(message) { logs << message }) do
              Epub::FixedFonts.embed!(root, [page], source: ->(rel) { rel }, vertical: true)
            end

            assert_equal 4, embedded.size
            assert(embedded.all? { it.whole == :vertical })
            maru = embedded.find { it.name == 'ZenMaruGothic-Regular.ttf' }
            assert_equal File.size(File.join(FONTS, 'Zen_Maru_Gothic', 'ZenMaruGothic-Regular.ttf')), maru.bytes
            tables = TTFunk::File.open(File.join(root, 'fonts', maru.name)).directory.tables.keys
            assert_empty %w[GSUB vhea vmtx] - tables, '縦書きの字形と縦の送りの表が残る'
            assert(logs.any? { it.include?('ZenMaruGothic-Regular.ttf（縦書きの字形を保つため丸ごと') })
          end
        end

        def test_should_drop_the_unused_faces_and_point_the_used_ones_to_the_package_fonts
          in_package do |root, page|
            Common.stub(:log_info, nil) { Epub::FixedFonts.embed!(root, [page], source: ->(rel) { rel }) }
            css = File.read(File.join(root, 'styles', 'fixed-page.css'))

            assert_equal 4, css.scan('@font-face').size
            refute_includes css, 'Noto Sans JP"; font-weight', 'h1 の無いページでは、ゴシックの面を入れない'
            assert_includes css, 'src: url("../fonts/ZenMaruGothic-Regular.ttf") format("truetype")'
            refute_includes css, '../src/'
          end
        end

        def test_should_read_unicode_ranges_and_choose_the_nearest_weight
          assert_equal [0x3042..0x3042, 0x3000..0x30FF, 0x400..0x4FF],
                       Epub::FixedFonts.unicode_ranges('U+3042, U+3000-30FF, U+4??')
          assert_equal 700, Epub::FixedFonts.nearest_weight([400, 700], 600)
          assert_equal 400, Epub::FixedFonts.nearest_weight([400, 700], 500)
          assert_equal 400, Epub::FixedFonts.nearest_weight([400], 700), '太字の面が無ければ標準の面（太さは合成される）'
        end

        private

        # パッケージの置き場（root）と、書体の実物を写した src/（root の外）を作る
        def in_package
          Dir.mktmpdir('vs-fixed-fonts') do |dir|
            Dir.chdir(dir) do
              FileUtils.mkdir_p(%w[EPUB/styles src])
              %w[Noto_Serif_JP/NotoSerifJP-Regular.ttf Noto_Serif_JP/NotoSerifJP-Bold.ttf Zen_Maru_Gothic/ZenMaruGothic-Regular.ttf
                 hackgen35/HackGen35ConsoleNF-Regular.ttf Noto_Sans_JP/NotoSansJP-Regular.ttf].each do |font|
                FileUtils.ln_s(File.join(FONTS, font), File.join('src', File.basename(font)))
              end
              File.write('EPUB/styles/fixed-page.css', CSS.gsub('../src/', '../../src/'))
              File.write('EPUB/page-001.html', PAGE)
              yield 'EPUB', 'EPUB/page-001.html'
            end
          end
        end
      end
    end
  end
end
