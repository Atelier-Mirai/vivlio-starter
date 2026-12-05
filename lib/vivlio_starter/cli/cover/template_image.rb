# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/cover/template_image.rb
# ================================================================
# 責務:
#   表紙を自作する著者が、ほかのツール（CLIP STUDIO・Canva・Illustrator など）で下に敷いて
#   寸法を合わせるための画像（型紙）を描く。2 種類ある。
#
#   - 表と裏の下敷き（covers/templates/<side>cover_<判型>.png）… 判型ごとに固定。
#     scripts/make_cover_templates.rb が作って雛形に入れる（cover-size-independence-spec.md §5）
#   - くるみ表紙の型紙（covers/spreadcover_template.png）… 背幅で寸法が変わるので、ビルドのたびに作る
#     （cover-spread-spec.md §3）
#
# どちらも SVG を組み、rsvg-convert で PNG にし、ImageMagick で 350dpi を書き込む。
# 数値の単位はすべて画素。くるみ表紙の位置は mm で求めてから画素へ直す（画素を足し重ねると
# 丸めの誤差がたまり、折り目の位置が 0.1mm を超えてずれる）。
# ================================================================

require 'tmpdir'
require_relative '../common'
require_relative '../units'

module VivlioStarter
  module CLI
    module CoverCommands
      module TemplateImage
        # 表と裏の下敷きの塗り足し（output.print_pdf.bleed の既定値）。くるみ表紙は本の設定の値を使う
        SIDE_BLEED_MM = 3

        # 文字を置ける内側の線。断裁のずれを見込んで裁ち落としより 2 mm 内へ取る。
        SAFE_MM = 5

        # 背の字を置ける線。製本で背が左右へ 0.5mm ほど動くので、折り目から内へ取る（cover-spread-spec.md §4.3）
        SPINE_SAFE_MM = 0.5

        # 電子書籍の表紙の縦横比（CoverCommands::EPUB_SIZE）。高さをそろえて左右を切るので、
        # この比より横に広い判型は左右の帯が見えなくなる。新書のように細長い判型は左右が切れないので、帯を描かない。
        EBOOK_ASPECT = 1600.0 / 2560

        # 字の大きさを高さで決める判型の比の上限（高さ ÷ 幅）。これより細長い判型は幅で決める
        TEXT_ASPECT_LIMIT = 1.45

        BLEED_COLOR = '#fbdcdc'
        EBOOK_COLOR = '#dcebfb'
        SAFE_COLOR = '#c0392b'
        SPINE_COLOR = '#2471a3'
        RANGE_COLOR = '#7d3c98'
        FOLD_COLOR = '#333333'
        TEXT_COLOR = '#333333'
        FONT_FAMILY = "'Hiragino Sans', 'Noto Sans CJK JP', sans-serif"

        SIDES = {
          'front' => { label: '表紙', master: 'frontcover_master', ebook: true },
          'back' => { label: '裏表紙', master: 'backcover_master', ebook: false }
        }.freeze

        # くるみ表紙の面の名前（左綴じの並び。右綴じは逆）
        FRONT_PANEL = '表 1（表紙）'
        BACK_PANEL = '表 4（裏表紙）'

        module_function

        def mm_to_px(mm) = (mm / Units::MM_PER_INCH * DPI).round

        def with_comma(number) = number.to_s.reverse.scan(/\d{1,3}/).join(',').reverse

        def text_tag(text, x, y, size, anchor: 'middle', weight: 400)
          %(<text x="#{x}" y="#{y}" font-size="#{size}" font-weight="#{weight}" text-anchor="#{anchor}">#{text}</text>)
        end

        # 表か裏の下敷き 1 枚の SVG を組み立てる。
        # @param page [TrimSize] 判型の寸法
        # @param side_name [String] 'front' | 'back'
        # @return [String]
        def side_svg(page, side_name)
          side = SIDES.fetch(side_name)

          # --- Phase: 寸法 ---
          width = page.width
          height = page.height
          trim_w, trim_h = page.mm
          bleed = mm_to_px(SIDE_BLEED_MM)
          safe = mm_to_px(SAFE_MM)
          ebook_band = ((width - (height * EBOOK_ASPECT)) / 2).round
          ebook = side[:ebook] && ebook_band.positive?
          bleed_w = mm_to_px(trim_w + (SIDE_BLEED_MM * 2))
          bleed_h = mm_to_px(trim_h + (SIDE_BLEED_MM * 2))
          unit = height / 100.0
          # 字と見本の大きさの単位。高さの 100 分の 1 だが、新書のように細長い判型では幅で抑える
          # （高さで決めると、使い方の行が左右の端まで届く）。A 列・B 列は高さのまま
          text_unit = [height, width * TEXT_ASPECT_LIMIT].min / 100.0
          center = width / 2
          swatch_x = (width * 0.2).round
          label_x = swatch_x + (text_unit * 5).round
          swatch_w = (text_unit * 3.6).round
          swatch_h = (text_unit * 1.8).round

          # --- Phase: 目安の線と帯 ---
          bands = []
          if ebook
            bands << %(<rect x="0" y="0" width="#{ebook_band}" height="#{height}" fill="#{EBOOK_COLOR}"/>)
            bands << %(<rect x="#{width - ebook_band}" y="0" width="#{ebook_band}" height="#{height}" fill="#{EBOOK_COLOR}"/>)
          end
          inner = "M#{bleed} #{bleed}H#{width - bleed}V#{height - bleed}H#{bleed}Z"
          bands << %(<path d="M0 0H#{width}V#{height}H0Z#{inner}" fill="#{BLEED_COLOR}" fill-rule="evenodd"/>)
          dash = (unit * 0.8).round
          stroke = (unit * 0.12).round(1)
          bands << %(<rect x="#{safe}" y="#{safe}" width="#{width - (safe * 2)}" height="#{height - (safe * 2)}" fill="none" ) +
                   %(stroke="#{SAFE_COLOR}" stroke-width="#{stroke}" stroke-dasharray="#{dash} #{dash}"/>)

          # --- Phase: 見出しと寸法 ---
          lines = [
            text_tag("#{side[:label]}の雛形", center, (unit * 24).round, (text_unit * 4.2).round, weight: 700),
            text_tag("#{page.label}（#{trim_w} × #{trim_h} mm）", center, (unit * 30).round, (text_unit * 2.6).round),
            text_tag("#{with_comma(width)} × #{with_comma(height)} px", center, (unit * 38).round, (text_unit * 4.6).round, weight: 700),
            text_tag("#{DPI} dpi", center, (unit * 42).round, (text_unit * 2).round)
          ]

          # --- Phase: 凡例 ---
          legend = [["裁ち落とされる範囲（#{SIDE_BLEED_MM} mm）", BLEED_COLOR]]
          ebook_mm = (ebook_band / unit * trim_h / 100).round
          legend << ["電子書籍では切れる範囲（左右 #{ebook_mm} mm ずつ）", EBOOK_COLOR] if ebook
          legend << ["文字はこの線の内側へ（端から #{SAFE_MM} mm）", nil]
          legend.each_with_index do |(label, color), index|
            y = (unit * (50 + (index * 4))).round
            lines << if color
                       %(<rect x="#{swatch_x}" y="#{y - swatch_h}" width="#{swatch_w}" height="#{swatch_h}" fill="#{color}" ) +
                         %(stroke="#{TEXT_COLOR}" stroke-width="1"/>)
                     else
                       %(<line x1="#{swatch_x}" y1="#{y - (swatch_h / 2)}" x2="#{swatch_x + swatch_w}" y2="#{y - (swatch_h / 2)}" ) +
                         %(stroke="#{SAFE_COLOR}" stroke-width="#{stroke}" stroke-dasharray="#{dash / 2} #{dash / 2}"/>)
                     end
            lines << text_tag(label, label_x, y, (text_unit * 1.9).round, anchor: 'start')
          end

          # --- Phase: 使い方 ---
          [
            ["完成したら covers/#{side[:master]}.png として保存し、", 68],
            ['book.yml を cover: master にします。', 71.4],
            ["塗り足しまで描くときは #{side[:master]}_bleed.png", 76.6],
            ["（#{with_comma(bleed_w)} × #{with_comma(bleed_h)} px）で保存します。", 80],
            ['仕上げるときは、この文字と線を消してください。', 85.2]
          ].each { |text, row| lines << text_tag(text, center, (unit * row).round, (text_unit * 1.9).round) }

          <<~SVG
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 #{width} #{height}" width="#{width}" height="#{height}">
              <rect width="#{width}" height="#{height}" fill="#ffffff"/>
              #{bands.join("\n  ")}
              <g font-family="#{FONT_FAMILY}" fill="#{TEXT_COLOR}">
              #{lines.join("\n  ")}
              </g>
            </svg>
          SVG
        end

        # くるみ表紙の型紙の寸法（mm。左端・上端は塗り足しの外側）。
        #   width・height … 全体（仕上がり × 2 ＋ 背幅 ＋ 塗り足し × 2）
        #   folds         … 背の折り目の x（無線綴じは 2 本・中綴じは 1 本）
        #   range_folds   … 目安の幅の両端の折り目の x（仮の背幅のときだけ。[狭い側の 2 本, 広い側の 2 本]）
        SpreadGeometry = Data.define(:width, :height, :bleed, :trim_w, :trim_h, :spine, :folds, :range_folds) do
          def center = bleed + trim_w + (spine / 2.0)
        end

        # @param page [TrimSize]
        # @param spine_mm [Float] 背幅（中綴じは 0）
        # @param range [Array(Float, Float), nil] 目安の幅（Spine::Result#range）
        # @param bleed_mm [Float]
        # @return [SpreadGeometry]
        def spread_geometry(page, spine_mm:, range:, bleed_mm:)
          trim_w, trim_h = page.mm.map(&:to_f)
          left_fold = bleed_mm + trim_w
          folds = spine_mm.positive? ? [left_fold, left_fold + spine_mm] : [left_fold]
          center = left_fold + (spine_mm / 2.0)
          range_folds = range&.map { [center - (it / 2.0), center + (it / 2.0)] }

          SpreadGeometry.new(width: (trim_w * 2) + spine_mm + (bleed_mm * 2), height: trim_h + (bleed_mm * 2),
                             bleed: bleed_mm, trim_w:, trim_h:, spine: spine_mm, folds:, range_folds:)
        end

        # くるみ表紙の型紙の SVG（cover-spread-spec.md §3）。
        # @param page [TrimSize] 判型の寸法
        # @param spine [Spine::Result, nil] 背幅（中綴じは nil）
        # @param body_pages [Integer, nil] 本文のページ数（中綴じの表示に使う。無線綴じは spine から読む）。
        #   中綴じを本文の PDF の無いまま作る（vs cover）ときは nil で、ページ数の行を省く
        # @param rtl [Boolean] 右綴じ（左から表 1・背・表 4）
        # @param bleed_mm [Float] 塗り足し（output.print_pdf.bleed）
        # @param theme [String] 表紙のテーマ（保存する名前 covers/spreadcover_<テーマ>.png に使う）
        # @return [String]
        def spread_svg(page, spine:, body_pages:, rtl:, bleed_mm:, theme:)
          geo = spread_geometry(page, spine_mm: spine&.width_mm || 0.0, range: spine&.range, bleed_mm:)

          # --- Phase: 寸法（画素） ---
          px = ->(mm) { mm_to_px(mm) }
          width = px.(geo.width)
          height = px.(geo.height)
          top = px.(geo.bleed)
          bottom = px.(geo.bleed + geo.trim_h)
          left = px.(geo.bleed)
          right = px.(geo.width - geo.bleed)
          unit = px.(geo.trim_h) / 100.0
          text_unit = [px.(geo.trim_h), px.(geo.trim_w) * TEXT_ASPECT_LIMIT].min / 100.0
          stroke = (unit * 0.12).round(1)
          dash = (unit * 0.8).round

          # 面の文字を置ける線。背の側は折り目から（目安のときは広い側の折り目から）SAFE_MM 内へ取る
          outer_folds = geo.range_folds&.last || [geo.folds.first, geo.folds.last]
          left_panel = [geo.bleed + SAFE_MM, outer_folds.first - SAFE_MM]
          right_panel = [outer_folds.last + SAFE_MM, geo.width - geo.bleed - SAFE_MM]

          # --- Phase: 塗り足しと線 ---
          shapes = []
          inner = "M#{left} #{top}H#{right}V#{bottom}H#{left}Z"
          shapes << %(<path d="M0 0H#{width}V#{height}H0Z#{inner}" fill="#{BLEED_COLOR}" fill-rule="evenodd"/>)
          shapes << %(<rect x="#{left}" y="#{top}" width="#{right - left}" height="#{bottom - top}" fill="none" ) +
                    %(stroke="#{FOLD_COLOR}" stroke-width="#{stroke}"/>)
          geo.folds.each do |x|
            shapes << %(<line x1="#{px.(x)}" y1="0" x2="#{px.(x)}" y2="#{height}" stroke="#{FOLD_COLOR}" stroke-width="#{stroke}"/>)
          end
          geo.range_folds&.flatten&.each do |x|
            shapes << %(<line x1="#{px.(x)}" y1="0" x2="#{px.(x)}" y2="#{height}" stroke="#{RANGE_COLOR}" ) +
                      %(stroke-width="#{stroke}" stroke-dasharray="#{dash} #{dash}"/>)
          end
          safe_top = px.(geo.bleed + SAFE_MM)
          safe_bottom = px.(geo.bleed + geo.trim_h - SAFE_MM)
          [left_panel, right_panel].each do |x1, x2|
            shapes << %(<rect x="#{px.(x1)}" y="#{safe_top}" width="#{px.(x2) - px.(x1)}" height="#{safe_bottom - safe_top}" ) +
                      %(fill="none" stroke="#{SAFE_COLOR}" stroke-width="#{stroke}" stroke-dasharray="#{dash} #{dash}"/>)
          end

          # 背の字を置ける線。目安のときは狭い側の折り目から取る（どちらの紙でも背からはみ出さない）
          inner_folds = geo.range_folds&.first || [geo.folds.first, geo.folds.last]
          spine_x1 = inner_folds.first + SPINE_SAFE_MM
          spine_x2 = inner_folds.last - SPINE_SAFE_MM
          if spine && spine_x2 > spine_x1
            shapes << %(<rect x="#{px.(spine_x1)}" y="#{safe_top}" width="#{px.(spine_x2) - px.(spine_x1)}" ) +
                      %(height="#{safe_bottom - safe_top}" fill="none" stroke="#{SPINE_COLOR}" stroke-width="#{stroke}" ) +
                      %(stroke-dasharray="#{dash / 2} #{dash / 2}"/>)
          end

          # --- Phase: 面の名前と寸法（表 1 の面）・凡例と使い方（表 4 の面） ---
          front_x, back_x = [left_panel, right_panel].map { |x1, x2| px.((x1 + x2) / 2.0) }
          front_x, back_x = back_x, front_x unless rtl
          back_panel = rtl ? right_panel : left_panel
          y = ->(row) { top + (unit * row).round }
          size = ->(scale) { (text_unit * scale).round }

          provisional = spine&.source == :provisional ? "（仮・上質紙 #{Spine::PROVISIONAL_PAPER}）" : ''
          spine_text = spine ? "背幅 #{Spine.format_mm(spine.width_mm)} mm#{provisional}" : '中綴じ（背なし）'
          pages = spine ? spine.pages_with_cover : body_pages&.+(Spine::COVER_PAGES)
          lines = [
            text_tag(spine ? 'くるみ表紙の型紙' : '表紙の型紙（中綴じ）', front_x, y.(18), size.(2.6)),
            text_tag(FRONT_PANEL, front_x, y.(25), size.(4.2), weight: 700),
            text_tag("#{page.label}（#{page.width_mm} × #{page.height_mm} mm）", front_x, y.(33), size.(2.6)),
            text_tag(spine_text, front_x, y.(38), size.(2.6)),
            (text_tag("表紙込み #{pages} ページ", front_x, y.(42.5), size.(2.6)) if pages),
            text_tag("#{with_comma(width)} × #{with_comma(height)} px", front_x, y.(51), size.(4.6), weight: 700),
            text_tag("#{DPI} dpi", front_x, y.(55), size.(2)),
            text_tag(BACK_PANEL, back_x, y.(25), size.(4.2), weight: 700)
          ].compact
          lines << spine_label(px.(geo.center), px.(geo.bleed + (geo.trim_h / 2.0)), px.(geo.spine)) if spine

          bleed_text = geo.bleed == geo.bleed.round ? geo.bleed.round : geo.bleed
          legend = [["裁ち落とされる範囲（#{bleed_text} mm）", :band, BLEED_COLOR],
                    ["文字はこの線の内側へ（仕上がりと折り目から #{SAFE_MM} mm）", :dash, SAFE_COLOR]]
          legend << ["背の字はこの線の内側へ（折り目から #{SPINE_SAFE_MM} mm）", :dash, SPINE_COLOR] if spine
          if spine&.range
            legend << ["紙で変わる折り目（上質紙 #{Spine::RANGE_PAPERS.map { it.delete_suffix('kg') }.join('〜')}kg・" \
                       "背幅 #{spine.range.map { Spine.format_mm(it) }.join('〜')} mm）", :dash, RANGE_COLOR]
          end
          swatch_x = px.(back_panel.first) + (text_unit * 2).round
          swatch_w = (text_unit * 3.6).round
          swatch_h = (text_unit * 1.8).round
          legend.each_with_index do |(label, kind, color), index|
            row_y = y.(36 + (index * 4))
            lines << if kind == :band
                       %(<rect x="#{swatch_x}" y="#{row_y - swatch_h}" width="#{swatch_w}" height="#{swatch_h}" fill="#{color}" ) +
                         %(stroke="#{TEXT_COLOR}" stroke-width="1"/>)
                     else
                       %(<line x1="#{swatch_x}" y1="#{row_y - (swatch_h / 2)}" x2="#{swatch_x + swatch_w}" ) +
                         %(y2="#{row_y - (swatch_h / 2)}" stroke="#{color}" stroke-width="#{stroke}" stroke-dasharray="#{dash / 2} #{dash / 2}"/>)
                     end
            lines << text_tag(label, swatch_x + (text_unit * 5).round, row_y, size.(1.7), anchor: 'start')
          end

          [
            ["完成したら、この大きさのまま covers/spreadcover_#{theme}.png", 68],
            ['として保存します。', 71.4],
            ['仕上げるときは、この文字と線を消してください。', 76.6]
          ].each { |text, row| lines << text_tag(text, back_x, y.(row), size.(1.9)) }

          <<~SVG
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 #{width} #{height}" width="#{width}" height="#{height}">
              <rect width="#{width}" height="#{height}" fill="#ffffff"/>
              #{shapes.join("\n  ")}
              <g font-family="#{FONT_FAMILY}" fill="#{TEXT_COLOR}">
              #{lines.join("\n  ")}
              </g>
            </svg>
          SVG
        end

        # 背の名前「背」。背幅に収まる大きさで、背の中ほどに置く。狭すぎる背には置かない
        def spine_label(center_x, center_y, spine_px)
          size = [(spine_px * 0.6).round, mm_to_px(7)].min
          return '' if size < mm_to_px(1.5)

          text_tag('背', center_x, center_y + (size / 2), size, weight: 700)
        end

        # SVG を 350dpi の PNG にする。rsvg-convert の PNG は解像度の情報を持たないので、
        # 作図ソフトで開いたときに実寸で見えるよう、ImageMagick で 350 dpi を書き込む。
        # @return [Boolean] 書けたか
        def write_png(svg, output)
          convert = CoverCommands.imagemagick_convert_command
          return false unless convert && Common.external_command_available?('rsvg-convert')

          Dir.mktmpdir('cover-template') do |tmp|
            svg_path = File.join(tmp, 'template.svg')
            png_path = File.join(tmp, 'template.png')
            File.write(svg_path, svg, encoding: 'utf-8')
            system('rsvg-convert', '-f', 'png', '-o', png_path, svg_path) &&
              system(*convert, png_path, '-units', 'PixelsPerInch', '-density', DPI.to_s, output)
          end
        end
      end
    end
  end
end
