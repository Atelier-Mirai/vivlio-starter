# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/cover/svg_cover.rb
# ================================================================
# 責務:
#   SVG を元にする表紙（同梱テンプレートの light / dark と、著者が置いた
#   covers/<side>cover_<theme>.svg）を組み立て、PDF と電子書籍用の JPEG にする。
#   どちらのソースを使うかは CoverCommands.resolve_source が決める。
#
# SVG テンプレートのプレースホルダー:
#   CSS 変数（<style> の :root）:
#     --vs-text-main, --vs-text-sub, --vs-text-author, --vs-text-label,
#     --vs-grid-stroke, --vs-stroke-outer, --vs-stroke-mid, --vs-stroke-inner,
#     --vs-node-fill, --vs-node-stroke, --vs-icon-color
#   グラデーションの stop-color（rsvg-convert が CSS 変数を読まないため直接置き換える）:
#     {{bg-from}}, {{bg-to}}
#   文字:
#     {{title}}, {{subtitle}}, {{author}}, {{series}}, {{release}}
#   文字に応じて変わる値:
#     {{title-scale}}, {{subtitle-scale}} … 欄に収まる縮小率（収まるなら 1）
#     {{author-mark}} … 著者があれば「[著]」、空なら空文字
#
#   同梱テンプレートは light の値を持つ。dark ではパレットを差し替える。
#   著者の SVG には文字だけを当てる（色は著者が決めているため）。
# ================================================================

require 'fileutils'
require 'tmpdir'
require_relative '../common'
require_relative '../units'
require_relative '../build/cmyk_converter'
require_relative '../build/nombre_stamper'

module VivlioStarter
  module CLI
    module CoverCommands
      module SvgCover
        module_function

        # 同梱テンプレートの CSS 変数と stop-color の置き換え表。
        # キーは <style> の CSS カスタムプロパティ名、または {{}} のプレースホルダー。
        LIGHT_PALETTE = {
          '{{bg-from}}' => '#f8f6f2',
          '{{bg-to}}' => '#f0ece4',
          '--vs-text-main' => '#1e3a60',
          '--vs-text-sub' => '#8090a8',
          '--vs-text-author' => '#2a4070',
          '--vs-text-label' => '#7080a0',
          '--vs-grid-stroke' => '#d0d0d0',
          '--vs-stroke-outer' => '#e0e0e0',
          '--vs-stroke-mid' => '#e8e8e8',
          '--vs-stroke-inner' => '#d0d0d0',
          '--vs-node-fill' => '#ffffff',
          '--vs-node-stroke' => '#1e3a60',
          '--vs-icon-color' => '#1e3a60'
        }.freeze

        DARK_PALETTE = {
          '{{bg-from}}' => '#0e1a2e',
          '{{bg-to}}' => '#060d1a',
          '--vs-text-main' => '#f0e8d0',
          '--vs-text-sub' => '#a8b8d0',
          '--vs-text-author' => '#d0c0a0',
          '--vs-text-label' => '#7080a0',
          '--vs-grid-stroke' => '#1e3358',
          '--vs-stroke-outer' => '#1a3560',
          '--vs-stroke-mid' => '#1e4070',
          '--vs-stroke-inner' => '#2a5590',
          '--vs-node-fill' => '#0e2040',
          '--vs-node-stroke' => '#4a80c8',
          '--vs-icon-color' => '#5b9ef5'
        }.freeze

        # 同梱テンプレートの題名と副題の字の設定（frontcover.svg の font-size・letter-spacing）。
        TITLE_STYLE = { font_size: 38, letter_spacing: 2 }.freeze
        SUBTITLE_STYLE = { font_size: 24, letter_spacing: 4 }.freeze

        # 題名と副題の欄の幅（viewBox の単位）。テンプレートの金の罫線の幅で、
        # 電子書籍で左右が切り落とされても残る。
        TEXT_FIELD_WIDTH = 495.0

        # 欧文の平均の字幅（em）。少し広めに見積もり、はみ出すより縮む側へ倒す。
        LATIN_WIDTH_EM = 0.6

        # 片面の SVG から、targets に応じた成果物を作る。
        #   pdf         → <side>cover_<theme>_<size>_rgb.pdf（仕上がりサイズ）
        #   print_pdf   → <side>cover_<theme>_<size>_cmyk.pdf（塗り足し・トンボ付き）→ 直下へ複製
        #   epub/kindle → cover_<theme>.jpg（表のみ）→ 直下へ複製
        #
        # @param side [String] 'front' / 'back'
        # @param source [String] 元の SVG（同梱テンプレートか著者の SVG）
        # @param bundled [Boolean] 同梱テンプレートか（パレットを当てるか）
        # @param trim [CoverCommands::TrimSize] 表紙の寸法
        def write_outputs!(side, source, theme, trim, targets, bundled:)
          # --- Phase: SVG の組み立て（常に作り直す。book.yml とテンプレートの変更を拾うため） ---
          svg = render_svg(source, side, theme, bundled:, trim:)
          trim_w_mm, trim_h_mm = trim.mm
          cache_dir = Common.cover_cache_dir

          # --- Phase: 成果物 ---
          if targets.include?('pdf')
            pdf = File.join(cache_dir, "#{side}cover_#{theme}_#{trim.name}_rgb.pdf")
            convert_svg_to_pdf(svg, pdf, trim_w_mm, trim_h_mm) && Common.log_info("カバーを生成しました: #{File.basename(pdf)}")
          end

          if targets.include?('print_pdf') && Common.bookbinding
            # 製本の方式を書いた本は、くるみ表紙へ並べる面の画像を作る（cover-spread-spec.md §4.1）
            write_spread_face(svg, side, theme, trim)
          elsif targets.include?('print_pdf')
            pdf = File.join(cache_dir, "#{side}cover_#{theme}_#{trim.name}_cmyk.pdf")
            convert_svg_to_pdf_with_crop_marks(svg, pdf, trim_w_mm, trim_h_mm)
            CoverCommands.publish_print_cover!(side, pdf)
          end

          return unless side == 'front' && CoverCommands.ebook_target?(targets)

          write_ebook_cover(svg, File.join(cache_dir, "cover_#{theme}.jpg"), trim)
        end

        # 表紙の SVG を組み立ててキャッシュに書き、そのパスを返す。
        # covers/ に書かないのは、著者の SVG（covers/<side>cover_<theme>.svg）と同じ名前になり、
        # 生成物をソースと取り違えるため（generated-assets 移設仕様 §3.5）。
        # rsvg-convert は CSS の var() を読まないので、どちらの SVG も変数を展開してから書く。
        # @param trim [CoverCommands::TrimSize, nil] 表紙の寸法。著者の SVG の比を判型と突き合わせる（nil なら見ない）
        def render_svg(source, side, theme, bundled:, trim: nil)
          # コメントを先に落とす。残すと説明の中の {{title}} に書名が入り、`--` を含む書名で XML が壊れる
          svg = File.read(source, encoding: 'utf-8').gsub(/<!--.*?-->/m, '')
          svg = fit_template_height(svg, trim) if bundled && trim
          palette = theme == 'dark' ? DARK_PALETTE : LIGHT_PALETTE
          # 著者の SVG には、色の印（{{bg-from}} など）だけを当てる。同梱の SVG を covers/ へ写して
          # 直すと、印が残って背景のグラデーションの色が無効になっていた（改善案.md #151）。
          # CSS 変数（--vs-text-main など）は、著者が値を書き換えているので触れない
          palette = palette.reject { |key, _| key.start_with?('--') } unless bundled
          svg = apply_palette(svg, palette)
          svg = replace_spaces_with_gaps(expand_css_custom_properties(apply_text_replacements(svg)))
          svg = fit_to_trim(svg, trim, source) if trim && !bundled

          output = File.join(Common.cover_cache_dir, bundled ? "#{side}cover_#{theme}.svg" : "#{side}cover_#{theme}_rendered.svg")
          FileUtils.mkdir_p(File.dirname(output))
          File.write(output, svg, encoding: 'utf-8')
          output
        end

        # 同梱のひな形の高さを判型の比に合わせる（cover-size-independence-spec.md §4）。幅（595）は変えず、
        # 字の大きさ・欄の幅・収まりの計算（fit_scale）をどの判型でも同じにする。増えた高さ Δ は、
        # ひな形の印へ割り振る:
        #   data-vs-anchor="middle" / "bottom" … Δ の MIDDLE_SHARE 倍 / Δ だけ下へ動かす（transform を前に足す）
        #   data-vs-stretch="y" / "middle"     … 高さを Δ / Δ の MIDDLE_SHARE 倍だけ伸ばす（rect の height・グラデーションの y2。
        #                                        middle は中央の図と一緒に下端が動くグリッド）
        # 差が高さの 1% 以下（A 列・B 列）なら何も書き換えない。今の判型の表紙を変えないため。
        def fit_template_height(svg, trim)
          root = svg.match(/<svg\b[^>]*>/m)
          view_box = root&.[](0)&.match(/viewBox\s*=\s*"0 0 ([\d.]+) ([\d.]+)"/)
          return svg unless view_box

          vb_w, vb_h = view_box.captures.map(&:to_f)
          delta = (vb_w * trim.height_mm / trim.width_mm) - vb_h
          return svg if delta.abs <= vb_h * CoverCommands::ASPECT_TOLERANCE

          height = format_number(vb_h + delta)
          svg = svg.sub(root[0]) do |tag|
            tag.sub(/viewBox\s*=\s*"[^"]*"/, %(viewBox="0 0 #{format_number(vb_w)} #{height}"))
               .sub(/\bheight\s*=\s*"[^"]*"/, %(height="#{height}"))
          end
          svg.gsub(/<[a-zA-Z]+\b[^>]*\bdata-vs-(?:anchor|stretch)="[^"]*"[^>]*>/) { apply_height_mark(it, delta) }
        end

        # middle の印（題名の塊・中央の図）を動かす量。Δ の 0.82 倍で、新書の題名の塊の中心が面の上から
        # 3 分の 1 に来る（半分では 0.27 で上に寄り、図との間が広く空いた）。cover-size-independence-spec.md §8.3
        MIDDLE_SHARE = 0.82

        # 印の付いた開きタグ 1 つに、Δ の割り振りを当てる
        def apply_height_mark(tag, delta)
          share = { 'middle' => MIDDLE_SHARE, 'bottom' => 1.0, 'y' => 1.0 }
          if (anchor = tag[/data-vs-anchor="([^"]*)"/, 1])
            shift = format_number(delta * share.fetch(anchor))
            return tag.sub(/\btransform="/, %(transform="translate(0 #{shift}) )) if tag.match?(/\btransform="/)

            return tag.sub(/\A<[a-zA-Z]+/) { %(#{it} transform="translate(0 #{shift})") }
          end

          amount = delta * share.fetch(tag[/data-vs-stretch="([^"]*)"/, 1])
          attribute = tag.start_with?('<linearGradient') ? 'y2' : 'height'
          tag.sub(/\b#{attribute}="([\d.-]+)"/) { %(#{attribute}="#{format_number(::Regexp.last_match(1).to_f + amount)}") }
        end

        # 座標の書き方（小数 2 桁。整数なら小数点を付けない）
        def format_number(value)
          rounded = value.round(2)
          rounded == rounded.round ? rounded.round.to_s : rounded.to_s
        end

        # 著者の SVG の viewBox の比が判型と違えば、判型の比の <svg> で包む（cover-size-independence-spec.md §3.2）。
        # rsvg-convert は幅と高さを両方渡すと preserveAspectRatio を見ずに引き伸ばすので、元の <svg> を
        # 内側の viewport にして、著者の preserveAspectRatio（既定は切らずに収める）で置かせる。
        # 元の viewBox と中身は書き換えない。外側の <defs> は、入稿用の塗り足しのクリップを差す所。
        def fit_to_trim(svg, trim, source)
          root = svg.match(/<svg\b[^>]*>/m)
          view_box = root&.[](0)&.match(/viewBox\s*=\s*"\s*-?[\d.]+[\s,]+-?[\d.]+[\s,]+([\d.]+)[\s,]+([\d.]+)\s*"/)
          return svg unless view_box

          vb_w, vb_h = view_box.captures.map(&:to_f)
          return svg unless vb_w.positive? && vb_h.positive?

          trim_ratio = trim.height_mm.to_f / trim.width_mm
          return svg if (((vb_h / vb_w) / trim_ratio) - 1).abs <= CoverCommands::ASPECT_TOLERANCE

          warn_svg_aspect_mismatch(source, trim)
          w, h = trim.mm
          inner = root[0].gsub(/\s(?:x|y|width|height)\s*=\s*"[^"]*"/, '')
                         .sub(/\A<svg\b/, %(<svg x="0" y="0" width="#{w}" height="#{h}"))
          outer = %(<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" ) +
                  %(width="#{w}mm" height="#{h}mm" viewBox="0 0 #{w} #{h}"><defs></defs>)
          "#{root.pre_match}#{outer}#{inner}#{root.post_match}</svg>"
        end

        # 1 ビルドの中で表紙の生成は何度か走りうるので、同じ SVG につき 1 回だけ知らせる
        def warn_svg_aspect_mismatch(source, trim)
          @warned_aspect ||= {}
          return if @warned_aspect[source]

          @warned_aspect[source] = true
          w, h = trim.mm.map { CoverCommands.format_mm(it) }
          Common.log_warn("#{source} の縦横比が、判型（#{CoverCommands.trim_description(trim)}）と違います",
                          detail: "→ viewBox を判型と同じ比（例: viewBox=\"0 0 #{w} #{h}\"）にすると、判型いっぱいに使えます")
        end

        # パレットを当てる。CSS 変数は "--vs-xxx: <値>;" の値を差し替え、
        # {{bg-from}} などの stop-color のプレースホルダーはそのまま置き換える。
        def apply_palette(svg, palette)
          palette.reduce(svg) do |result, (key, value)|
            if key.start_with?('--')
              result.gsub(/#{Regexp.escape(key)}\s*:\s*[^;]+;/, "#{key}: #{value};")
            else
              result.gsub(key, value)
            end
          end
        end

        # book.yml の書誌を {{title}} などへ埋める。SVG の構造と装飾には触れない。
        # SVG の <text> には文字しか入れられないので、扉で改行させる <br> などのタグは外し
        # （Common.plain_title）、& や < は文字参照にする（そのまま入ると SVG が壊れる）
        def apply_text_replacements(svg)
          title = Common.plain_title(Common::CONFIG.dig(:book, :main_title)).to_s
          subtitle = Common.plain_title(Common::CONFIG.dig(:book, :subtitle)).to_s
          author = Common::CONFIG.dig(:book, :author).to_s
          placeholders = {
            '{{title}}' => title,
            '{{title-scale}}' => fit_scale(title, **TITLE_STYLE),
            '{{subtitle}}' => subtitle,
            '{{subtitle-scale}}' => fit_scale(subtitle, **SUBTITLE_STYLE),
            '{{author}}' => author,
            '{{author-mark}}' => author.strip.empty? ? '' : Common::AUTHOR_MARK,
            '{{series}}' => Common::CONFIG.dig(:book, :series),
            '{{release}}' => Common::CONFIG.dig(:book, :release)
          }
          placeholders.reduce(svg) { |result, (placeholder, value)| result.gsub(placeholder, CGI.escapeHTML(value.to_s)) }
        end

        # 文字が欄に収まる縮小率を返す。折り返すと下の著者の行とぶつかるので、1 行のまま縮める。
        # rsvg-convert は textLength を読まないため、字幅を見積もって transform の scale に渡す。
        def fit_scale(text, font_size:, letter_spacing:)
          width = text.each_char.sum { ((it.ascii_only? ? LATIN_WIDTH_EM : 1.0) * font_size) + letter_spacing }
          [TEXT_FIELD_WIDTH / width, 1].min.round(3)
        end

        # <text> の中の語の間の空白を、tspan の dx の隙間に置き換える。
        # 空白の字（半角・全角とも）は rsvg-convert の PDF で Type 3 になる。何も印字しない字のために
        # Type 3 を残さないよう、空白を字として書かずに同じ幅だけ語を離す。
        def replace_spaces_with_gaps(svg)
          svg.gsub(%r{<text\b.*?</text>}m) do |text|
            text.gsub(/>[^<]+</) do |node| # タグの間の文字だけ。属性の空白には触れない
              node.gsub(/(?<=[^\p{Zs}\s>])(\p{Zs}+)([^\p{Zs}\s<]+)/) do
                gap, word = ::Regexp.last_match.captures
                em = gap.each_char.sum { it == "　" ? 1.0 : 0.3 }
                %(<tspan dx="#{em.round(1)}em">#{word}</tspan>)
              end
            end
          end
        end

        # :root で定義した CSS カスタムプロパティを、var(--xxx) の所へ展開する。
        def expand_css_custom_properties(svg_content)
          variables = extract_css_variables(svg_content)
          return svg_content if variables.empty?

          resolve_css_variables(svg_content, variables)
        end

        # <style> の :root { ... } からカスタムプロパティを集める。
        # @return [Hash{String => String}] { "--vs-text-main" => "#f0e8d0", ... }
        def extract_css_variables(svg_content)
          variables = {}
          svg_content.scan(%r{<style[^>]*>(.*?)</style>}m).flatten.each do |block|
            block.scan(/:root\s*\{([^}]*)\}/m).flatten.each do |root_block|
              root_block.scan(/(--[\w-]+)\s*:\s*([^;]+);/) { |name, value| variables[name.strip] = value.strip }
            end
          end
          variables
        end

        # var(--xxx) / var(--xxx, fallback) を解決する。変数が変数を指すこともあるので、
        # 残らなくなるまで繰り返す（循環に備えて 10 回まで）。
        def resolve_css_variables(svg_content, variables, depth: 10)
          return svg_content if depth.zero?

          resolved = svg_content.gsub(/var\((--[\w-]+)(?:\s*,\s*([^)]*))?\)/) do
            variables.fetch(::Regexp.last_match(1), ::Regexp.last_match(2)&.strip || 'unset')
          end

          resolved.include?('var(') ? resolve_css_variables(resolved, variables, depth: depth - 1) : resolved
        end

        # 電子書籍用の JPEG を作る（ebook-cover-jpeg-spec.md §3）。判型の比のまま縦 2,560 px の
        # PNG に焼き、あとは PNG の表紙と同じ作り方（CoverCommands.write_ebook_cover!）に渡す。
        def write_ebook_cover(svg_path, jpg_path, trim)
          # 長い辺を 2,560 px にする（横長の判型は横が長い。§3.3）
          long = CoverCommands::EPUB_SIZE[:height]
          w_px, h_px = if trim.height_mm > trim.width_mm
                         [(long * trim.width_mm / trim.height_mm.to_f).round, long]
                       else
                         [long, (long * trim.height_mm / trim.width_mm.to_f).round]
                       end

          Dir.mktmpdir('ebook-cover') do |tmp|
            png = File.join(tmp, 'cover.png')
            rasterize_svg_to_png(svg_path, png, w_px, h_px) && CoverCommands.write_ebook_cover!(png, jpg_path, trim:)
          end
        end

# くるみ表紙へ並べる面の画像（RGB の PNG・塗り足し込みの大きさ）を焼く。塗り足しの帯は、入稿用の
# 表紙と同じく viewBox を広げてテンプレートの背景で埋める（expand_svg_viewbox_for_bleed）
def write_spread_face(svg_path, side, theme, trim)
  bleed_mm = Build::NombreStamper.bleed_mm_from_config
  trim_w_mm, trim_h_mm = trim.mm
  expanded = expand_svg_viewbox_for_bleed(
    expand_css_custom_properties(File.read(svg_path, encoding: 'utf-8')), bleed_mm, trim_w_mm, trim_h_mm
  )
  tmp = "#{svg_path}.bleed.svg"
  File.write(tmp, expanded, encoding: 'utf-8')
  output = Spread.face_path(side, theme, trim)
  w_px, h_px = Spread.face_pixels(trim, bleed_mm)
  rasterize_svg_to_png(tmp, output, w_px, h_px)
ensure
  FileUtils.rm_f(tmp) if tmp
end

        # SVG → PDF（仕上がりサイズ）。rsvg-convert でページの寸法をぴったり合わせる。
        # rsvg-convert が無ければ ImageMagick で 350dpi に焼く。
        def convert_svg_to_pdf(input, output, w_mm, h_mm)
          if Common.external_command_available?('rsvg-convert')
            return Common.run_svg_converter!(
              ['rsvg-convert', '-f', 'pdf',
               '--page-width', "#{w_mm}mm", '--page-height', "#{h_mm}mm",
               '-w', "#{w_mm}mm", '-h', "#{h_mm}mm",
               '-o', output, input],
              input_path: input, output_path: output, purpose: 'カバー PDF 変換'
            )
          end

          convert_cmd = CoverCommands.imagemagick_convert_command
          unless convert_cmd
            Common.log_error('rsvg-convert も ImageMagick も見つかりません')
            return false
          end
          dpi = CoverCommands::DPI
          w_px = (w_mm / Units::MM_PER_INCH * dpi).round
          h_px = (h_mm / Units::MM_PER_INCH * dpi).round
          Common.run_svg_converter!(
            [*convert_cmd, '-density', dpi.to_s, input, '-resize', "#{w_px}x#{h_px}!", output],
            input_path: input, output_path: output, purpose: 'カバー PDF 変換 (ImageMagick)'
          )
        end

        # SVG → PDF（入稿用・塗り足しとトンボ付き）
        #
        # 内容は等倍（閲覧用と 1:1）でレンダし、塗り足しの帯はテンプレートの背景
        # （仕上がりの外まで描いた矩形と pad のグラデーション）を viewBox を広げて見せて埋める。
        # かつて SVG を仕上がり＋塗り足しへ拡大していたため内容が約 +2.86% 大きくなり、
        # 閲覧用と入稿用で絵柄がずれていた。
        # 1. viewBox を塗り足しぶん外へ広げ、rsvg-convert で大判のページへ等倍で置く
        # 2. トンボを重ね（CoverCommands.add_crop_marks!）、ICC があれば PDF/X-1a にする
        def convert_svg_to_pdf_with_crop_marks(input, output, trim_w_mm, trim_h_mm)
          bleed_mm = Build::NombreStamper.bleed_mm_from_config
          crop_offset_mm = CoverCommands::CROP_MARK_OFFSET_MM
          margin_mm = bleed_mm + crop_offset_mm

          unless Common.external_command_available?('rsvg-convert')
            Common.log_warn('rsvg-convert が見つかりません。トンボなしで生成します')
            convert_svg_to_pdf(input, output, trim_w_mm, trim_h_mm)
            return
          end

          expanded = expand_svg_viewbox_for_bleed(
            expand_css_custom_properties(File.read(input, encoding: 'utf-8')), bleed_mm, trim_w_mm, trim_h_mm
          )
          tmp = "#{input}.bleed.svg"
          File.write(tmp, expanded, encoding: 'utf-8')

          # 置く寸法は仕上がり＋塗り足し×2（トンボ代の帯は白のまま）
          success = Common.run_svg_converter!(
            ['rsvg-convert', '-f', 'pdf',
             '--page-width', "#{trim_w_mm + (2 * margin_mm)}mm",
             '--page-height', "#{trim_h_mm + (2 * margin_mm)}mm",
             '-w', "#{trim_w_mm + (2 * bleed_mm)}mm",
             '-h', "#{trim_h_mm + (2 * bleed_mm)}mm",
             '--left', "#{crop_offset_mm}mm",
             '--top', "#{crop_offset_mm}mm",
             '-o', output, tmp],
            input_path: input, output_path: output, purpose: 'カバー PDF（トンボ付き）変換'
          )
          FileUtils.rm_f(tmp)
          return unless success

          CoverCommands.add_crop_marks!(output, bleed_mm:, crop_offset_mm:)

          # rsvg-convert の出力は RGB。ICC が使えるなら Japan Color 2001 Coated で CMYK の PDF/X-1a にする
          # （ICC の無い環境では RGB のまま）。
          return unless Build::CmykConverter.available?

          Build::CmykConverter.to_pdfx!(output, bleed_mm:, crop_offset_mm:, title: File.basename(output, '.pdf'))
        end

        # viewBox を塗り足しぶん外へ広げ、広げた viewBox でクリップする。
        #
        # 内容の座標は変えず、viewBox の原点を塗り足しぶん負の方向へずらして全体を広げる。
        # これで閲覧用（仕上がりの viewBox）と入稿用が同じ倍率で描かれ、内容が 1:1 に一致する。
        # テンプレートは塗り足しを埋めたい要素（背景・上下の金のバーなど）を仕上がりの外まで
        # 描いておき、ここで広げた viewBox ちょうどのクリップを全体に掛ける。rsvg-convert は
        # 大判に置くとき viewBox の外を切らないので、これが無いとトンボ代の白い帯まではみ出す。
        # viewBox か <defs> の無い SVG はそのまま返す。
        def expand_svg_viewbox_for_bleed(svg, bleed_mm, trim_w_mm, trim_h_mm)
          return svg unless bleed_mm.positive?

          m = svg.match(/<svg\b[^>]*viewBox\s*=\s*"(-?[\d.]+)\s+(-?[\d.]+)\s+([\d.]+)\s+([\d.]+)"/m)
          return svg unless m

          min_x, min_y, vb_w, vb_h = m.captures.map(&:to_f)
          bx = (bleed_mm * vb_w / trim_w_mm).round(3)
          by = (bleed_mm * vb_h / trim_h_mm).round(3)
          new_x = (min_x - bx).round(3)
          new_y = (min_y - by).round(3)
          new_w = (vb_w + (2 * bx)).round(3)
          new_h = (vb_h + (2 * by)).round(3)

          # --- Phase: ルートの <svg> の viewBox / width / height を広げる ---
          svg = svg.sub(/<svg\b[^>]*>/m) do |tag|
            tag = tag.sub(/viewBox\s*=\s*"[^"]*"/, %(viewBox="#{new_x} #{new_y} #{new_w} #{new_h}"))
            tag = tag.sub(/\bwidth\s*=\s*"[^"]*"/, %(width="#{new_w}"))
            tag.sub(/\bheight\s*=\s*"[^"]*"/, %(height="#{new_h}"))
          end

          # --- Phase: 広げた viewBox ちょうどのクリップを全体へ掛ける ---
          clip = %(<clipPath id="vs-print-bleed-clip">) +
                 %(<rect x="#{new_x}" y="#{new_y}" width="#{new_w}" height="#{new_h}"/></clipPath>)
          svg.sub(%r{</defs>(.*)</svg>}m) do
            %(#{clip}</defs><g clip-path="url(#vs-print-bleed-clip)">#{::Regexp.last_match(1)}</g></svg>)
          end
        end

        # SVG を指定の画素数の PNG へ焼く。
        #
        # rsvg-convert を優先する。ImageMagick に SVG を直接読ませると、環境によっては SVG の
        # 読み込みを inkscape に任せ、壊れた inkscape（中身の無い Homebrew のラッパーなど）を踏んで
        # 失敗するため。PDF と同じエンジンになり、表紙の PDF と JPEG の絵柄もそろう。
        def rasterize_svg_to_png(input, output_png, w_px, h_px)
          if Common.external_command_available?('rsvg-convert')
            return Common.run_svg_converter!(
              ['rsvg-convert', '-f', 'png', '-w', w_px.to_s, '-h', h_px.to_s, '-o', output_png, input],
              input_path: input, output_path: output_png, purpose: 'カバー画像 (SVG→PNG) 変換'
            )
          end

          # --- Phase: rsvg-convert が無いときは ImageMagick に任せる ---
          convert_cmd = CoverCommands.imagemagick_convert_command
          unless convert_cmd
            Common.log_error('ImageMagick（magick/convert）が見つかりません')
            return false
          end
          Common.run_svg_converter!(
            [*convert_cmd, '-density', '300', input, '-resize', "#{w_px}x#{h_px}!", output_png],
            input_path: input, output_path: output_png, purpose: 'カバー画像 (SVG→PNG) 変換'
          )
        end
      end
    end
  end
end
