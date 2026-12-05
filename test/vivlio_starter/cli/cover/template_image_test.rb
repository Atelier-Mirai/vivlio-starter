# frozen_string_literal: true

# ================================================================
# Test: cover/template_image_test.rb
# ================================================================
# テスト対象:
#   CoverCommands::TemplateImage のくるみ表紙の型紙（lib/vivlio_starter/cli/cover/template_image.rb）
#
# 検証内容（cover-spread-spec.md §3・§4.2・§5 の S8b-2 の完了の条件）:
#   - 寸法: 仕上がり × 2 ＋ 背幅 ＋ 塗り足し × 2。折り目は無線綴じで 2 本、中綴じで 1 本
#   - 仮の背幅では、目安の幅（上質紙 70kg・110kg）の折り目を背の中心から左右対称に引く
#   - 面の並び: 左綴じは左から表 4・表 1、右綴じは表 1・表 4
#   - PNG は 350dpi で、画素数が寸法どおり（rsvg-convert と ImageMagick がある環境だけ）
#
# 表と裏の下敷き（side_svg）は、scripts/make_cover_templates.rb から lib へ移した前後で
# 14 枚の画素が同じことを magick compare で確かめた（§8.2）。ここでは繰り返さない。
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'vivlio_starter/cli/common'
require 'vivlio_starter/cli/cover'

module VivlioStarter
  module CLI
    class CoverTemplateImageTest < Minitest::Test
      TemplateImage = CoverCommands::TemplateImage
      Spine = CoverCommands::Spine

      def test_should_size_the_spread_by_trim_spine_and_bleed
        geo = TemplateImage.spread_geometry(b5, spine_mm: 6.6, range: nil, bleed_mm: 3.0)

        assert_in_delta 376.6, geo.width, 1e-9 # 182 × 2 ＋ 6.6 ＋ 3 × 2
        assert_in_delta 263.0, geo.height, 1e-9
        assert_equal [185.0, 191.6], geo.folds.map { it.round(6) }
      end

      def test_should_draw_a_single_fold_for_saddle_stitch
        geo = TemplateImage.spread_geometry(b5, spine_mm: 0.0, range: nil, bleed_mm: 3.0)

        assert_in_delta 370.0, geo.width, 1e-9
        assert_equal [185.0], geo.folds
      end

      # 目安の両端の折り目は、仮の背幅の中心から左右に半分ずつ
      def test_should_center_the_range_folds_on_the_provisional_spine
        geo = TemplateImage.spread_geometry(b5, spine_mm: 6.6, range: [5.3, 8.0], bleed_mm: 3.0)

        assert_equal [[185.65, 190.95], [184.3, 192.3]], geo.range_folds.map { |pair| pair.map { it.round(6) } }
      end

      def test_should_write_pixel_sizes_and_labels_into_the_svg
        svg = spread_svg(provisional_spine, rtl: false)

        assert_match(/viewBox="0 0 5189 3624"/, svg) # 376.6 × 263 mm を 350dpi で
        assert_includes svg, '背幅 6.6 mm（仮・上質紙 90kg）'
        assert_includes svg, '表紙込み 104 ページ'
        assert_includes svg, '紙で変わる折り目（上質紙 70〜110kg・背幅 5.3〜8.0 mm）'
        assert_includes svg, 'covers/spreadcover_light.png'
      end

      # 左綴じは表 1 が右、右綴じは表 1 が左（cover-spread-spec.md §4.2）
      def test_should_order_the_panels_by_binding_direction
        ltr = panel_x(spread_svg(provisional_spine, rtl: false))
        rtl = panel_x(spread_svg(provisional_spine, rtl: true))

        assert_operator ltr[:back], :<, ltr[:front]
        assert_operator rtl[:front], :<, rtl[:back]
      end

      def test_should_label_a_saddle_stitched_template_without_a_spine
        svg = spread_svg(nil, rtl: false)

        assert_includes svg, '表紙の型紙（中綴じ）'
        assert_includes svg, '中綴じ（背なし）'
        assert_includes svg, '表紙込み 40 ページ'
        refute_includes svg, '背の字はこの線の内側へ'
      end

      def test_should_write_a_350_dpi_png_of_the_same_size
        skip 'rsvg-convert と ImageMagick が要ります' unless
          Common.external_command_available?('rsvg-convert') && CoverCommands.imagemagick_convert_command

        Dir.mktmpdir('spread-template') do |dir|
          output = File.join(dir, 'spreadcover_template.png')

          assert TemplateImage.write_png(spread_svg(provisional_spine, rtl: false), output)
          width, height, dpi = `magick identify -units PixelsPerInch -format "%w %h %x" "#{output}"`.split

          assert_equal [5189, 3624], [width.to_i, height.to_i]
          assert_in_delta 350, dpi.to_f, 0.1 # PNG は 1m あたりの画素で持つので 349.99 と読める
        end
      end

      private

      def b5 = CoverCommands.trim_size(size: 'B5')

      def provisional_spine
        Spine.resolve(100, Spine.settings(Common.wrap_config(output: { print_pdf: { spine: { cover_paper: '0.23mm' } } })))
      end

      def spread_svg(spine, rtl:)
        TemplateImage.spread_svg(b5, spine:, body_pages: 36, rtl:, bleed_mm: 3.0, theme: 'light')
      end

      # 面の名前の x（表 1・表 4）
      def panel_x(svg)
        { front: TemplateImage::FRONT_PANEL, back: TemplateImage::BACK_PANEL }.transform_values do |label|
          svg[/<text x="(\d+)"[^>]*>#{Regexp.escape(label)}</, 1].to_i
        end
      end
    end
  end
end
