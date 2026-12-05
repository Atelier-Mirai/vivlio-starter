# frozen_string_literal: true

# ================================================================
# Test: cover/spread_test.rb
# ================================================================
# テスト対象:
#   CoverCommands::Spread（lib/vivlio_starter/cli/cover/spread.rb）
#
# 検証内容（cover-spread-spec.md §4・§5 の S8b-3 の完了の条件）:
#   - 背の字の組み方: 欧文の語は回し、空白は字にせず空きにする。書名は天寄せ・著者名は地寄せ・収まらなければ縮める
#   - 背の字の色: 地の明るさで選ぶ（同梱のひな形は題名の色）
#   - 1 枚の表紙: 全紙・TrimBox・BleedBox の寸法、背の字の位置（pdftotext -bbox）、面の並び（左綴じ・右綴じ）、
#     背の地の色、中綴じの 1 枚、別々の入稿用の表紙を作らないこと、型紙の画素数
#   - 止める場合: 著者の 1 枚の画像の寸法違い（🔴）、無線綴じで本文の PDF が無い（🔴）
#
# 一時の本では press-ready（ICC）が見つからないので、CMYK へは変えず、背の字は PDF の中で字のまま残る。
# 外部の道具（rsvg-convert・ImageMagick・qpdf・pdftotext）が無い環境では、組む方のテストを飛ばす。
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'yaml'
require 'prawn'
require 'pdf/reader'
require 'vivlio_starter/cli/common'
require 'vivlio_starter/cli/cover'

module VivlioStarter
  module CLI
    class CoverSpreadTest < Minitest::Test
      Spread = CoverCommands::Spread

      PT_PER_MM = 72 / 25.4

      PAGE_PRESETS = {
        'b5_standard' => {
          'size' => 'B5', 'base_font_size' => '10.5pt', 'base_line_height' => '17pt',
          'margin_top' => '20mm', 'margin_bottom' => '20mm', 'margin_inner' => '20mm', 'margin_outer' => '20mm'
        }
      }.freeze

      def teardown
        Common.reload_configuration!(silent: true) if File.file?('config/book.yml')
      end

      # --- 背の字の組み方（外部の道具は要らない） ---

      def test_should_split_vertical_text_into_rotated_words_spaces_and_upright_characters
        kinds = Spread.vertical_segments('Vivlio 物語「夜ー」、').map(&:first)

        assert_equal %i[sideways space upright upright rotated upright rotated rotated corner], kinds
      end

# 指定の無い半角英数字は、数字 1〜2 桁を縦中横、3 字までの語を立て、長い語を倒す（本文の縦中横の自動とそろえる）
def test_should_choose_how_to_set_latin_words_automatically
  assert_equal [[:tcy, '10'], [:upright, '万']], Spread.vertical_segments('10万')
  assert_equal [[:upright, 'A'], [:upright, 'I'], [:upright, 'に']], Spread.vertical_segments('AIに')
  assert_equal [[:upright, 'W'], [:upright, 'e'], [:upright, 'b']], Spread.vertical_segments('Web')
  assert_equal [[:sideways, 'ChatGPT']], Spread.vertical_segments('ChatGPT')
  assert_equal [[:sideways, '2026']], Spread.vertical_segments('2026')
  assert_equal [[:tcy, '!?']], Spread.vertical_segments('!?')
end

# 記法で語ごとに組み方を指定できる。記法の外は自動のまま、並びは書いた順
def test_should_follow_the_spine_notation_word_by_word
  assert_equal [[:upright, 'R'], [:upright, 'u'], [:upright, 's'], [:upright, 't'], [:upright, '言']],
               Spread.vertical_segments('[Rust]{.upright}言')
  assert_equal [[:upright, 'ム'], [:tcy, 'AI'], [:upright, '解']], Spread.vertical_segments('ム[AI]{.tcy}解')
  assert_equal [[:upright, 'の'], [:sideways, 'AI'], [:space, ' '], [:sideways, 'Web'], [:tcy, '10']],
               Spread.vertical_segments('の[AI Web]{.sideways}10')
end

# 背の字には記法の括弧を残さない。縦中横は 1 字分の高さで進む
def test_should_not_print_the_notation_on_the_spine
  svg = Spread.spine_lettering('[Rust]{.upright}言語[10]{.tcy}', '', center_x: 50, top: 10, bottom: 250, width: 6, color: '#000')

  refute_includes svg, '{.'
  refute_includes svg, '['
  assert_includes svg, 'text-anchor="middle" font-size="6" font-weight="700">10</text>'
  assert_equal 6 + 1, svg.scan('<text').size # R・u・s・t・言・語・10
end

      def test_should_start_the_title_at_the_top_and_end_the_author_at_the_bottom
        svg = Spread.spine_lettering('背の本', '山田', center_x: 100, top: 13, bottom: 250, width: 5, color: '#000')
        texts = text_tags(svg)

        assert_equal 5, texts.size # 背・の・本・山・田
        assert texts.all? { it[:size] <= 5 }, '字は背の字を置ける幅に収める'
        # 書名の 1 字目は天から（ベースラインは字の大きさの 0.88 倍下）
        assert_in_delta 13 + (5 * 0.88), texts.first[:y], 0.01
        # 著者名の最後の字は地で終わる（字の下端 ＝ ベースライン ＋ 0.12 字）
        assert_in_delta 250, texts.last[:y] + (texts.last[:size] * 0.12), 0.01
        assert texts.all? { it[:x] == 100 }, '正立の字は背の中心に置く'
      end

      def test_should_cap_the_letter_size_at_seven_millimetres
        texts = text_tags(Spread.spine_lettering('本', '', center_x: 50, top: 10, bottom: 200, width: 20, color: '#000'))

        assert_in_delta 7.0, texts.first[:size], 0.001
      end

      # 背の高さに収まらない書名は、書名と著者名を同じ比で縮める
      def test_should_shrink_title_and_author_together_when_they_do_not_fit
        title = '長' * 40
        texts = text_tags(Spread.spine_lettering(title, '著者', center_x: 50, top: 10, bottom: 210, width: 7, color: '#000'))
        title_size = texts.first[:size]
        author_size = texts.last[:size]

        assert_operator title_size, :<, 7.0
        assert_in_delta Spread::AUTHOR_SCALE, author_size / title_size, 0.001
        assert_in_delta 210, texts.last[:y] + (author_size * 0.12), 0.01
      end

      # 空白の字は rsvg-convert の PDF で Type 3 になる。空白は字として書かず、空きにする
      def test_should_not_write_space_characters_into_the_spine
        svg = Spread.spine_lettering('Vivlio Starter 入門', '山田 太郎', center_x: 50, top: 10, bottom: 250, width: 6, color: '#000')

        refute_match(%r{<text[^>]*>[^<]*[\p{Zs}][^<]*</text>}, svg)
        assert_includes svg, '>Vivlio</text>'
        assert_includes svg, 'rotate(90)'
      end

      def test_should_choose_the_spine_text_colour_by_the_ground
        assert_equal Spread::DARK_TEXT, Spread.text_color('floral', '#f0ece4')
        assert_equal Spread::LIGHT_TEXT, Spread.text_color('floral', '#1a2030')
        assert_equal CoverCommands::SvgCover::DARK_PALETTE['--vs-text-main'], Spread.text_color('dark', '#060d1a')
      end

      # --- 1 枚の表紙を組む ---

      # 左綴じ・無線綴じ。全紙は 仕上がり × 2 ＋ 背幅 ＋ (塗り足し ＋ トンボ代) × 2、背の字は 2 本の折り目の間
      def test_should_build_a_perfect_bound_spread_for_a_left_bound_book
        skip_unless_tools
        within_book(binding: 'perfect', width: '6mm') do
          made = nil
          out, = capture_io { made = build_spread(body_pages: 100) }

          assert made
          pdf = Common.generate_cover_output_filename('spread')
          page = ::PDF::Reader.new(pdf).pages.first
          margin = (3 + 13) * PT_PER_MM
          width = ((182 * 2) + 6) * PT_PER_MM
          assert_box [0, 0, width + (2 * margin), (257 * PT_PER_MM) + (2 * margin)], page.attributes[:MediaBox]
          assert_box [margin, margin, margin + width, margin + (257 * PT_PER_MM)], page.attributes[:TrimBox]
          assert_box [13 * PT_PER_MM, 13 * PT_PER_MM, width + margin + (3 * PT_PER_MM),
                      (257 * PT_PER_MM) + margin + (3 * PT_PER_MM)], page.attributes[:BleedBox]

          # 背の字（書名「背の本」・著者名「山田」）は折り目（198mm・204mm）の間に、書名は天寄せ・著者名は地寄せ
          words = pdf_words(pdf)
          fold_left = (13 + 3 + 182) * PT_PER_MM
          fold_right = fold_left + (6 * PT_PER_MM)
          assert_equal %w[背 の 本 山 田], words.map { it[:text] }
          words.each { assert_operator fold_left, :<, it[:x_min]; assert_operator it[:x_max], :<, fold_right }
          trim_top = margin
          assert_in_delta trim_top + (10 * PT_PER_MM), words.first[:y_min], 3.0
          assert_in_delta trim_top + ((257 - 10) * PT_PER_MM), words.last[:y_max], 3.0

          assert_includes out, '📚 くるみ表紙: '
          assert_includes out, '背幅 6.0mm（book.yml の値）'
          assert_includes out, '「表紙込み 104 ページ」'
          refute File.exist?(Common.generate_cover_output_filename('front')), '別々の入稿用の表紙は作らない'
          assert_equal [5_181, 3_624], png_size('covers/spreadcover_template.png') # 376 × 263 mm を 350dpi で
        end
      end

      # 面の並び（§4.2）と背の地（表 1 の背の側の端の列を背の幅へ伸ばし、面の下に敷く・§4.3）。
      # 表 1 を赤、表 4 を青で描いて見分ける
      def test_should_order_the_faces_by_the_binding_direction
        skip_unless_tools
        { 'horizontal' => %w[back front], 'vertical' => %w[front back] }.each do |writing_mode, order|
          within_book(binding: 'perfect', width: '6mm', writing_mode:) do
            capture_io { build_spread(body_pages: 100) }

            svg = File.read(Dir['.cache/**/spreadcover_master_b5_6.0mm.svg'].first)
            assert_equal order, svg.scan(/xlink:href="(front|back)cover_master_b5_bleed\.png"/).flatten, writing_mode
            ground = svg.index('<image data-vs-spine="" ')
            assert ground, '背の地は端の列の画像'
            assert_operator ground, :<, svg.index('cover_master_b5_bleed.png'), '面より先に（下に）敷く'
            edge = Dir['.cache/**/spine_master_edge.png'].first
            assert_equal [1, Common.image_size(Dir['.cache/**/frontcover_master_b5_bleed.png'].first).last], Common.image_size(edge), '塗り足しを含む高さの 1 列'
            assert_equal '#ff0000', Spread.edge_color(edge, 0, 0, 3_000), '表 1 の端の列'
          end
        end
      end

      # 中綴じは背の無い 1 枚。折り目は 1 本で、背の字も背幅の行も無い
      def test_should_build_a_spineless_cover_for_saddle_stitch
        skip_unless_tools
        within_book(binding: 'saddle') do
          out, = capture_io { assert build_spread(body_pages: 32) }

          page = ::PDF::Reader.new(Common.generate_cover_output_filename('spread')).pages.first
          assert_in_delta ((182 * 2) + 32) * PT_PER_MM, page.attributes[:MediaBox][2].to_f, 0.05 # 仕上がり ＋ (3 ＋ 13) × 2
          assert_empty pdf_words(Common.generate_cover_output_filename('spread'))
          assert_includes out, '📚 表紙（中綴じ）: '
          refute_includes out, '背幅'
        end
      end

      # 著者の 1 枚の画像は、背幅に直して 0.5mm を超えて違えば作らない（伸ばすと絵が歪む。§4.1）
      def test_should_refuse_an_author_spread_image_of_a_different_size
        skip_unless_tools
        within_book(binding: 'perfect', width: '6mm') do
          paint_png('covers/spreadcover_master.png', 5_300, 3_624, 'white')
          made = nil
          out, = capture_io { made = build_spread(body_pages: 100) }

          refute made
          assert_includes out, '🔴 covers/spreadcover_master.png の寸法が、今のくるみ表紙の寸法と合いません（背幅に直して'
          assert_includes out, '型紙 covers/spreadcover_template.png（5,181 × 3,624 px）'
          refute File.exist?(Common.generate_cover_output_filename('spread'))
        end
      end

      # 無線綴じの背幅は本文のページ数で決まるので、本文の PDF が無ければ止める（vs cover・§4.5）
      def test_should_stop_a_perfect_bound_cover_without_the_body_pdf
        within_book(binding: 'perfect') do
          made = nil
          out, = capture_io { made = Spread.build!('missing_print.pdf') }

          refute made
          assert_includes out, '🔴 くるみ表紙の背幅は本文のページ数で決まります。先に vs build を実行してください'
        end
      end

      private

      def skip_unless_tools
        %w[rsvg-convert qpdf pdftotext].each { skip "#{it} がありません" unless Common.external_command_available?(it) }
        skip 'ImageMagick がありません' unless CoverCommands.imagemagick_convert_command
      end

      # 表紙のテーマ master（表 1 は赤・表 4 は青の画像）の B5 の本を一時の場所に作る
      def within_book(binding:, width: nil, writing_mode: 'horizontal')
        Dir.mktmpdir do |dir|
          Dir.chdir(dir) do
            FileUtils.mkdir_p(%w[config covers])
            print_pdf = { 'bleed' => '3mm', 'crop_marks' => true, 'binding' => binding }
            print_pdf['spine'] = { 'width' => width } if width
            config = {
              'directories' => { 'covers' => 'covers' },
              'project' => { 'name' => 'spread_test' },
              'book' => { 'cover' => 'master', 'main_title' => '背の本', 'author' => '山田' },
              'output' => { 'targets' => 'print_pdf', 'print_pdf' => print_pdf },
              'page' => { 'use' => 'b5_standard', 'writing_mode' => writing_mode }
            }
            File.write('config/book.yml', config.to_yaml)
            File.write('config/page_presets.yml', PAGE_PRESETS.to_yaml)
            File.write('config/catalog.yml', { 'PREFACE' => [], 'CHAPTERS' => [], 'APPENDICES' => [], 'POSTFACE' => [] }.to_yaml)
            Common.reload_configuration!(silent: true)
            if CoverCommands.imagemagick_convert_command
              paint_png('covers/frontcover_master.png', 2_508, 3_541, '#ff0000')
              paint_png('covers/backcover_master.png', 2_508, 3_541, '#0000ff')
            end
            yield
          end
        end
      end

      # vs build と同じ順に、面の画像（prepare cover assets）→ 1 枚の表紙（build cover spread）を作る
      def build_spread(body_pages:)
        body = Common.generate_print_pdf_filename
        Prawn::Document.generate(body, page_size: 'B5') { |pdf| (body_pages - 1).times { pdf.start_new_page } }
        CoverCommands.generate!(targets: ['print_pdf'])
        Spread.build!(body)
      end

      def paint_png(path, width, height, color)
        system(*CoverCommands.imagemagick_convert_command, '-size', "#{width}x#{height}", "xc:#{color}", path,
               out: File::NULL, err: File::NULL)
      end

      def png_size(path) = Common.image_size(path)

      # pdftotext -bbox の語（座標は pt・左上が原点）
      def pdf_words(pdf)
        IO.popen(['pdftotext', '-bbox', pdf, '-'], err: File::NULL, &:read).scan(
          /<word xMin="([\d.]+)" yMin="([\d.]+)" xMax="([\d.]+)" yMax="([\d.]+)">([^<]+)</
        ).map { |x1, y1, x2, y2, text| { x_min: x1.to_f, y_min: y1.to_f, x_max: x2.to_f, y_max: y2.to_f, text: } }
      end

      def text_tags(svg)
        svg.scan(/<text x="([\d.]+)" y="([\d.]+)"[^>]*font-size="([\d.]+)"/).map do |x, y, size|
          { x: x.to_f, y: y.to_f, size: size.to_f }
        end
      end

      def assert_box(expected, actual)
        expected.zip(actual.map(&:to_f)).each { |e, a| assert_in_delta e, a, 0.05 }
      end
    end
  end
end
