# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/cover/spread.rb
# ================================================================
# 責務:
#   製本の方式（output.print_pdf.binding）を書いた本の入稿用の表紙を、1 枚にして作る
#   （cover-spread-spec.md §4）。無線綴じ（perfect）は表 4・背・表 1 のくるみ表紙、
#   中綴じ（saddle）は背の無い表 4・表 1 の 1 枚。あわせて型紙（§3）を書き直す。
#
# 流れ:
#   1. 本文のページ数（入稿用の本文の PDF）から背幅を求める（Spine）
#   2. 型紙 covers/spreadcover_template.png を今の背幅で描く（TemplateImage）
#   3. 1 枚の SVG を組む。著者の 1 枚の画像 covers/spreadcover_<テーマ>.png があればそれを、
#      無ければ prepare cover assets の段が作った面の画像（塗り足し込みの PNG）と背を並べる
#   4. rsvg-convert で全紙の大きさの PDF にし、トンボ（背の折り目の印つき）・TrimBox・CMYK を当てる
#
# 背の字は SVG の <text> で組む（PDF の中で字のまま残る）。librsvg の writing-mode は欧文が
# 正立のまま重なり、括弧も回らないので使わず、1 字ずつ置く。欧文の語は 90 度回して置く。
# ================================================================

require 'cgi'
require 'fileutils'
require_relative '../common'
require_relative '../units'

module VivlioStarter
  module CLI
    module CoverCommands
      module Spread
        # 背の字を天と地から離す量（mm）。断裁のずれ（3mm）より内へ取り、面の文字を置ける線（5mm）と並びをそろえる
        SPINE_END_MM = 10.0

        # 背と面の境目に下の地が細い筋で見えないよう、背の地を面の下へ潜らせる幅（mm）
        SPINE_UNDERLAP_MM = 0.5

        # 背の字の大きさの上限（§4.3・§6 の 6。約 20pt）
        MAX_LETTER_MM = 7.0

        # 著者名の字の大きさ（書名に対する比）と、書名と著者名の間の最小の空き（書名の字の大きさの倍数）
        AUTHOR_SCALE = 0.8
        TITLE_AUTHOR_GAP_EM = 2.0

        # 背の書名・著者名で、語ごとに組み方を指定する記法（cover-spread-spec.md §4.3）。本文の縦中横と同じ形
        #   [10]{.tcy} … 縦中横・[Rust]{.upright} … 1 字ずつ立てる・[ChatGPT]{.sideways} … 横に倒す
        SPINE_NOTATION = /\[([^\[\]]+)\]\{\.([\w-]+)\}/
        SPINE_CLASSES = %w[tcy upright sideways].freeze

        # 指定の無い半角英数字の自動の組み方。縦中横は本文の自動（novel-vertical-spec.md §5.3）と同じ並び、
        # 立てるのはこの字数までの語（AI・Web）、それより長い語（ChatGPT）は横に倒す
        AUTO_TCY = /\A(?:\d{1,2}|!!|\?\?|!\?|\?!)\z/
        AUTO_UPRIGHT_MAX = 3

        # 欧文の字と語の間の空きの幅（em）の見積もり。少し広めに取り、はみ出すより縮む側へ倒す
        LATIN_WIDTH_EM = 0.6
        SPACE_EM = 0.3

        # 縦に組むとき 90 度回す字（音引き・ダッシュ・括弧）と、右上へ寄せる字（句読点）
        ROTATED_CHARS = 'ー－―‐〜～…‥（）「」『』【】〔〕［］｛｝〈〉《》＝'
        CORNER_CHARS = '、。，．'

        # 背の字の書体（同梱のひな形の題名と同じ明朝。§4.3）
        FONT_FAMILY = "'Hiragino Mincho ProN', 'Yu Mincho', 'MS Mincho', 'Noto Serif CJK JP', serif"

        # 背の字の色を決める地の明るさの境（0〜1）。これより明るい地には濃い字、暗い地には淡い字
        LIGHT_BACKGROUND = 0.55
        DARK_TEXT = '#1a1a1a'
        LIGHT_TEXT = '#f5f5f5'

        # 著者の 1 枚の画像の寸法を「合う」とみなす差（背幅に直した mm。§4.1）
        SIZE_TOLERANCE_MM = 0.5

        module_function

        # --- 置き場と名前 ---

        # 面の画像（prepare cover assets の段が作る。塗り足し込みの大きさ）
        def face_path(side, theme, trim) = File.join(Common.cover_cache_dir, "#{side}cover_#{theme}_#{trim.name}_bleed.png")

        # 面の画像の画素数。入稿用の表紙と同じく、仕上がりの画素に塗り足しの画素を足す
        def face_pixels(trim, bleed_mm)
          bleed_px = (bleed_mm / Units::MM_PER_INCH * DPI).round
          [trim.width + (2 * bleed_px), trim.height + (2 * bleed_px)]
        end

        # 型紙。分冊の巻を組むときは巻の id を付ける（ページ数が巻で違う。§4.6）
        def template_path
          volume = Build::Volumes.current
          File.join(Common.covers_dir, volume ? "spreadcover_template_#{volume.id}.png" : 'spreadcover_template.png')
        end

        # --- 入口 ---

        # vs build の段 build cover spread。入稿用の本文の PDF は print pdf の段がルートへ移している
        def build_for_build! = build!(Common.generate_print_pdf_filename)

        # 1 枚の表紙と型紙を作る。
        # @param body_pdf [String] 入稿用の本文の PDF（ページ数を数える。中綴じは無くてもよい）
        # @return [Boolean] 表紙を作れたか
        def build!(body_pdf)
          bookbinding = Common.bookbinding or return false
          trim = CoverCommands.book_trim_size or return false

          # --- Phase: 背幅 ---
          body_pages = File.exist?(body_pdf) ? Build::Utilities.page_count(body_pdf) : nil
          if bookbinding == :perfect && body_pages.nil?
            Common.log_error('くるみ表紙の背幅は本文のページ数で決まります。先に vs build を実行してください',
                             detail: "入稿用の本文の PDF（#{body_pdf}）が見つかりません")
            return false
          end
          spine = Spine.resolve(body_pages, Spine.settings) if bookbinding == :perfect
          bleed_mm = Build::NombreStamper.bleed_mm_from_config
          geo = TemplateImage.spread_geometry(trim, spine_mm: spine&.width_mm || 0.0, range: spine&.range, bleed_mm:)
          theme = Common.cover_theme
          rtl = Common.traits.binding == :rtl

          # --- Phase: 型紙 ---
          template = template_path
          FileUtils.mkdir_p(File.dirname(template))
          TemplateImage.write_png(TemplateImage.spread_svg(trim, spine:, body_pages:, rtl:, bleed_mm:, theme:), template)

          # --- Phase: 1 枚の SVG を組み、PDF にする ---
          FileUtils.mkdir_p(Common.cover_cache_dir)
          # 著者の 1 枚の画像の寸法が合わない（false）ときは、面を並べた表紙で代えずに止める（§4.1）
          body = author_spread(theme, geo, template)
          return false if body == false

          body ||= composed_spread(theme, trim, geo, spine, rtl)
          return false unless body

          name = "spreadcover_#{theme}_#{trim.name}_#{Spine.format_mm(geo.spine)}mm"
          svg = File.join(Common.cover_cache_dir, "#{name}.svg")
          File.write(svg, wrap_svg(geo, body), encoding: 'utf-8')
          pdf = File.join(Common.cover_cache_dir, "#{name}_cmyk.pdf")
          return false unless write_pdf!(svg, pdf, geo)

          # --- Phase: 成果品と報告 ---
          output = Common.generate_cover_output_filename('spread')
          FileUtils.cp(pdf, output)
          report(output, spine, template, vs_spine: body.include?('data-vs-spine='))
          true
        end

        # --- 表紙の元 ---

        # 著者の 1 枚の画像（§4.1 の 1）。無ければ nil。寸法が今の背幅と合わなければ 🔴 で知らせ、false
        # （伸ばすと絵が歪み、背の位置もずれるため作らない）
        # @return [String, false, nil] SVG の中身
        def author_spread(theme, geo, template)
          image = Common.cover_raster_path("spreadcover_#{theme}") or return nil
          iw, ih = Common.image_size(image)
          return false unless iw&.positive? && ih&.positive?

          # 高さを合わせたときの幅の違い（背幅の違いとして示す）
          diff = (iw.to_f / ih * geo.height) - geo.width
          if diff.abs > SIZE_TOLERANCE_MM
            px = [geo.width, geo.height].map { TemplateImage.mm_to_px(it) }.map { TemplateImage.with_comma(it) }
            Common.log_error("#{image} の寸法が、今のくるみ表紙の寸法と合いません" \
                             "（背幅に直して #{Spine.format_mm(diff.abs.round(1))}mm #{diff.positive? ? '広い' : '狭い'}）",
                             detail: "→ 型紙 #{template}（#{px.join(' × ')} px）に合わせて描き直してください")
            return false
          end

          source = stage_png(image, "spreadcover_#{theme}_source.png") or return false
          %(<image x="0" y="0" width="#{n(geo.width)}" height="#{n(geo.height)}" preserveAspectRatio="none" xlink:href="#{source}"/>)
        end

        # 面の画像と背を並べる（§4.1 の 2・§4.2・§4.3）。面の画像が 1 枚も無ければ nil
        # @return [String, nil] SVG の中身
        def composed_spread(theme, trim, geo, spine, rtl)
          faces = %w[front back].to_h { [it, face_path(it, theme, trim)] }.select { |_, path| File.exist?(path) }
          if faces.empty?
            Common.log_error('くるみ表紙に並べる表紙の画像がありません（上のメッセージを確かめてください）')
            return nil
          end

          # --- Phase: 面の並び（左綴じは表 4・表 1、右綴じは表 1・表 4） ---
          left_side, right_side = rtl ? %w[front back] : %w[back front]
          bleed_px = (face_pixels(trim, geo.bleed).first - trim.width) / 2
          # 背の地は表 1 の背の側の端（仕上がりの最初の列）から取る。表 1 が無ければ表 4 の背の側の端から
          edge_side = faces.key?('front') ? 'front' : 'back'
          edge_x = edge_side == left_side ? bleed_px + trim.width - 1 : bleed_px
          background = edge_color(faces[edge_side], edge_x, bleed_px, trim.height)

          # --- Phase: 背の地（無線綴じだけ。面の下に敷く） ---
          parts = [%(<rect width="#{n(geo.width)}" height="#{n(geo.height)}" fill="#{background}"/>)]
          spine_image = spine && Common.cover_raster_path("spine_#{theme}")
          if spine && !spine_image
            parts << (spine_ground(theme, geo, faces[edge_side], edge_x) ||
                      %(<rect data-vs-spine="" x="#{n(geo.bleed + geo.trim_w)}" y="0" width="#{n(geo.spine)}" height="#{n(geo.height)}" fill="#{background}"/>))
          end

          # --- Phase: 面（背の側の塗り足しは捨てる） ---
          face_w = geo.trim_w + (geo.bleed * 2)
          panel_w = geo.trim_w + geo.bleed
          [[left_side, 0.0, 0.0], [right_side, geo.width - panel_w, geo.bleed]].each do |side, x, view_x|
            next unless faces[side]

            parts << %(<svg x="#{n(x)}" y="0" width="#{n(panel_w)}" height="#{n(geo.height)}" ) +
                     %(viewBox="#{n(view_x)} 0 #{n(panel_w)} #{n(geo.height)}" preserveAspectRatio="none">) +
                     %(<image x="0" y="0" width="#{n(face_w)}" height="#{n(geo.height)}" preserveAspectRatio="none" ) +
                     %(xlink:href="#{File.basename(faces[side])}"/></svg>)
          end

          # --- Phase: 背の中身（著者の背の画像か、vs が組む書名と著者名） ---
          parts << spine_content(theme, geo, spine, spine_image, background) if spine
          parts.compact.join("\n")
        end

        # 背の地。表 1 の背の側の端の列（塗り足しを含む高さ）を背の幅へ伸ばして敷く。金の帯やグラデーションが、
        # 背を通って表 1 から表 4 まで続く（cover-spread-spec.md §4.3）。列を切り出せなければ nil（呼び出し側が地の色で塗る）
        # data-vs-spine は vs が背を描いた印（背に字を入れなかった 💡 を出すかの判定に使う）
        def spine_ground(theme, geo, face, edge_x)
          convert = CoverCommands.imagemagick_convert_command or return nil
          name = "spine_#{theme}_edge.png"
          ok = system(*convert, face, '-crop', "1x#{Common.image_size(face).last}+#{edge_x}+0", '+repage',
                      File.join(Common.cover_cache_dir, name), out: File::NULL, err: File::NULL)
          return nil unless ok

          x = geo.bleed + geo.trim_w - SPINE_UNDERLAP_MM
          %(<image data-vs-spine="" x="#{n(x)}" y="0" width="#{n(geo.spine + (SPINE_UNDERLAP_MM * 2))}" ) +
            %(height="#{n(geo.height)}" preserveAspectRatio="none" xlink:href="#{name}"/>)
        end

        # 背の中身。covers/spine_<テーマ>.png があれば背の大きさに合わせて置き、字は載せない（著者が字ごと描いたもの）。
        # 無ければ書名と著者名を縦に組む（背幅が 3mm に満たなければ字を入れない）
        def spine_content(theme, geo, spine, spine_image, background)
          x = geo.bleed + geo.trim_w
          if spine_image && (source = stage_png(spine_image, "spine_#{theme}_source.png"))
            return %(<image x="#{n(x)}" y="0" width="#{n(geo.spine)}" height="#{n(geo.height)}" ) +
                   %(preserveAspectRatio="none" xlink:href="#{source}"/>)
          end
          return nil unless spine.lettering?

          # 目安で組んだときは、狭い側（上質紙 70kg）の背に収まる大きさにする（型紙の背の字の線と同じ）
          width = (spine.range&.first || spine.width_mm) - (TemplateImage::SPINE_SAFE_MM * 2)
          # 背の書名・著者名は output.print_pdf.spine.title・author（記法で語ごとに組み方を指定できる）。空なら本の書名・著者名
          title = spine_text(:title) || Common.plain_title(Common::CONFIG.dig(:book, :main_title)).to_s.strip
          author = spine_text(:author) || Common::CONFIG.dig(:book, :author).to_s.strip
          spine_lettering(title, author, center_x: geo.center, top: geo.bleed + SPINE_END_MM,
                                         bottom: geo.bleed + geo.trim_h - SPINE_END_MM, width:,
                                         color: text_color(theme, background))
        end

        # output.print_pdf.spine の title・author。書いていなければ nil
        def spine_text(key)
          spine = Common::CONFIG&.dig(:output, :print_pdf, :spine)
          spine = spine.to_h if spine.respond_to?(:to_h) && !spine.is_a?(String)
          value = spine.is_a?(Hash) ? spine[key].to_s.strip : ""
          value.empty? ? nil : value
        end

        # 背の書名と著者名の <text> を組む。書名は天寄せ、著者名は地寄せ。収まらなければ両方を同じ比で縮める
        # @param center_x [Float] 背の中心（mm）
        # @param top [Float] 書名を置き始める位置（mm）
        # @param bottom [Float] 著者名を置き終える位置（mm）
        # @param width [Float] 字を置ける幅（mm）
        # @return [String]
        def spine_lettering(title, author, center_x:, top:, bottom:, width:, color:)
          title_size = [width, MAX_LETTER_MM].min
          author_size = title_size * AUTHOR_SCALE
          needed = (vertical_length(title) * title_size)
          needed += (TITLE_AUTHOR_GAP_EM * title_size) + (vertical_length(author) * author_size) unless author.empty?
          scale = [(bottom - top) / needed, 1.0].min
          title_size *= scale
          author_size *= scale

          tags = vertical_tags(title, center_x, top, title_size, weight: 700)
          tags += vertical_tags(author, center_x, bottom - (vertical_length(author) * author_size), author_size, weight: 400)
          %(<g font-family="#{FONT_FAMILY}" fill="#{color}">#{tags.join}</g>)
        end

        # 縦に組んだときの長さ（em）
        def vertical_length(text) = vertical_segments(text).sum { |kind, segment| segment_length(kind, segment) }

        def segment_length(kind, segment)
          case kind
          in :space then segment.length * SPACE_EM
          in :sideways then segment.each_char.sum { it.ascii_only? ? LATIN_WIDTH_EM : 1.0 }
          else 1.0
          end
        end

        # 縦に組む単位 [種類, 文字] に分ける。記法（SPINE_NOTATION）で指定した語はその組み方に、
        # ほかは自動で決める。種類は :space（空き）・:sideways（倒す）・:tcy（縦中横）・:upright（立てる）・
        # :rotated（括弧・音引きを回す）・:corner（句読点を右上へ）
        def vertical_segments(text)
          segments = []
          rest = text.gsub(SPINE_NOTATION) do
            body, klass = ::Regexp.last_match.captures
            segments << [::Regexp.last_match.begin(0), notation_segments(body, klass)]
            "\u0000" * ::Regexp.last_match(0).length # 指定した語の場所を、自動の字と混ざらない印で埋める
          end
          auto = rest.to_enum(:scan, /\u0000+|\p{Zs}+|[!-~]+|./).filter_map do
            match = ::Regexp.last_match
            [match.begin(0), auto_segments(match[0])] unless match[0].start_with?("\u0000")
          end
          (segments + auto).sort_by(&:first).flat_map(&:last)
        end

        # 記法で指定した語。知らないクラスは Guards::BookbindingCheck が 🔴 で止めるので、ここでは自動に回す
        def notation_segments(body, klass)
          case klass
          in 'tcy' then [[:tcy, body]]
          in 'upright' then body.scan(/\p{Zs}+|./).map { it.match?(/\A\p{Zs}+\z/) ? [:space, it] : char_segment(it) }
          in 'sideways' then body.scan(/\p{Zs}+|[^\p{Zs}]+/).map { [it.match?(/\A\p{Zs}+\z/) ? :space : :sideways, it] }
          else auto_segments(body)
          end
        end

        # 指定の無い 1 つの単位（空白の並び・半角英数字の並び・1 字）
        def auto_segments(token)
          if token.match?(/\A\p{Zs}+\z/) then [[:space, token]]
          elsif token.match?(/\A[!-~]+\z/)
            if token.match?(AUTO_TCY) then [[:tcy, token]]
            elsif token.length <= AUTO_UPRIGHT_MAX then token.chars.map { [:upright, it] }
            else [[:sideways, token]]
            end
          else [char_segment(token)]
          end
        end

        def char_segment(char)
          if ROTATED_CHARS.include?(char) then [:rotated, char]
          elsif CORNER_CHARS.include?(char) then [:corner, char]
          else [:upright, char]
          end
        end

        # 天から y で始まる縦の <text> の列。空白は字にせず空きにする（空白の字は rsvg-convert の PDF で Type 3 になる）
        def vertical_tags(text, center_x, y, size, weight:)
          attrs = %(font-size="#{n(size)}" font-weight="#{weight}")
          vertical_segments(text).map do |kind, segment|
            body = CGI.escapeHTML(segment)
            tag = case kind
                  in :space then ''
                  in :sideways
                    # 回すと字の天が右を向く。字の中ほどが背の中心に来るよう、ベースラインを左へずらす
                    %(<text transform="translate(#{n(center_x - (size * 0.35))} #{n(y)}) rotate(90)" #{attrs}>#{body}</text>)
                  in :tcy
                    # 1 字分の幅に収まるよう横だけ縮める（欧文の字幅の見積もりで。2 字までは縮めない）
                    squeeze = [1.0 / (segment.length * LATIN_WIDTH_EM), 1.0].min
                    %(<text transform="translate(#{n(center_x)} #{n(y + (size * 0.88))}) scale(#{n(squeeze)} 1)" ) +
                      %(text-anchor="middle" #{attrs}>#{body}</text>)
                  in :rotated
                    %(<text transform="translate(#{n(center_x)} #{n(y + (size / 2))}) rotate(90)" x="0" y="#{n(size * 0.38)}" ) +
                      %(text-anchor="middle" #{attrs}>#{body}</text>)
                  in :corner
                    # 横組みの字面では左下にある句読点を、縦組みの位置（右上）へ動かす
                    %(<text x="#{n(center_x + (size * 0.6))}" y="#{n(y + (size * 0.28))}" text-anchor="middle" #{attrs}>#{body}</text>)
                  in :upright
                    %(<text x="#{n(center_x)}" y="#{n(y + (size * 0.88))}" text-anchor="middle" #{attrs}>#{body}</text>)
                  end
            y += segment_length(kind, segment) * size
            tag
          end
        end

        # 背の字の色。同梱のひな形（light・dark）は題名の色、ほかは地の明るさで濃い字か淡い字を選ぶ
        def text_color(theme, background)
          case theme
          in 'light' then SvgCover::LIGHT_PALETTE['--vs-text-main']
          in 'dark' then SvgCover::DARK_PALETTE['--vs-text-main']
          else
            r, g, b = background.delete_prefix('#').scan(/../).map { it.to_i(16) / 255.0 }
            ((0.2126 * r) + (0.7152 * g) + (0.0722 * b)) >= LIGHT_BACKGROUND ? DARK_TEXT : LIGHT_TEXT
          end
        end

        # 面の端の列（仕上がりの高さ）の画素の色の中央値（§4.3）。読めなければ白
        # @return [String] #rrggbb
        def edge_color(png, x, y, height)
          convert = CoverCommands.imagemagick_convert_command or return '#ffffff'
          raw = IO.popen([*convert, png, '-crop', "1x#{height}+#{x}+#{y}", '+repage', '-alpha', 'off',
                          '-depth', '8', 'rgb:-'], 'rb', err: File::NULL, &:read)
          return '#ffffff' if raw.to_s.empty?

          channels = raw.bytes.each_slice(3).select { it.size == 3 }.transpose
          "##{channels.map { |values| format('%02x', values.sort[values.size / 2]) }.join}"
        end

        # 著者の画像を、SVG から読める PNG にして生成キャッシュへ置く（rsvg-convert は SVG と同じ所の
        # ファイルだけを読み、WebP を読めない環境もあるため）。@return [String, nil] SVG からの相対の名前
        def stage_png(image, name)
          convert = CoverCommands.imagemagick_convert_command
          unless convert
            Common.log_error 'ImageMagick（magick/convert）が見つかりません'
            return nil
          end
          output = File.join(Common.cover_cache_dir, name)
          ok = system(*convert, image, '-background', 'white', '-alpha', 'remove', '-alpha', 'off', '-colorspace', 'sRGB',
                      output, out: File::NULL, err: File::NULL)
          ok ? name : nil
        end

        # --- PDF ---

        # 1 枚の SVG（単位は mm。塗り足し込みの大きさ）
        def wrap_svg(geo, body)
          <<~SVG
            <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="#{n(geo.width)}mm" height="#{n(geo.height)}mm" viewBox="0 0 #{n(geo.width)} #{n(geo.height)}">
            #{body}
            </svg>
          SVG
        end

        # 全紙の大きさの PDF にし、トンボ（背の折り目の印つき）・TrimBox / BleedBox・CMYK を当てる。
        # 道具は面ごとの入稿用の表紙と同じ（§4.4）。トンボは output.print_pdf.crop_marks に従う
        # @return [Boolean]
        def write_pdf!(svg, pdf, geo)
          unless Common.external_command_available?('rsvg-convert')
            Common.log_error(Common.missing_external_command_message('rsvg-convert', purpose: 'くるみ表紙の PDF'))
            return false
          end

          offset = crop_marks? ? CROP_MARK_OFFSET_MM : 0.0
          ok = Common.run_svg_converter!(
            ['rsvg-convert', '-f', 'pdf',
             '--page-width', "#{n(geo.width + (2 * offset))}mm", '--page-height', "#{n(geo.height + (2 * offset))}mm",
             '-w', "#{n(geo.width)}mm", '-h', "#{n(geo.height)}mm",
             '--left', "#{n(offset)}mm", '--top', "#{n(offset)}mm", '-o', pdf, svg],
            input_path: svg, output_path: pdf, purpose: 'くるみ表紙の PDF 変換'
          )
          return false unless ok

          if crop_marks?
            CoverCommands.add_crop_marks!(pdf, bleed_mm: geo.bleed, crop_offset_mm: offset,
                                               folds_mm: geo.folds.map { it - geo.bleed })
          else
            Build::PrintGeometry.finalize_boxes!(pdf, bleed_mm: geo.bleed, crop_offset_mm: 0)
          end
          if Build::CmykConverter.available?
            Build::CmykConverter.to_pdfx!(pdf, bleed_mm: geo.bleed, crop_offset_mm: offset, title: File.basename(pdf, '.pdf'))
          end
          true
        end

        def crop_marks? = Common::CONFIG.dig(:output, :print_pdf, :crop_marks) != false

        # --- 報告 ---

        # ビルドの結果の行（§2.4）。くるみ表紙は背幅と表紙込みのページ数、中綴じは成果品と型紙だけ
def report(output, spine, template, vs_spine:)
  Common.log_result("#{spine ? 'くるみ表紙' : '表紙（中綴じ）'}: #{output}", status: :artifact)
  lines = spine ? Spine.summary_lines(spine) : []
  (lines + ["型紙: #{template}"]).each { Common.log_always("   #{it}") }
  return unless spine

  Spine.warnings(spine).each { |message, detail| Common.log_warn(message, detail:) }
  # 著者の画像（1 枚の表紙・背の画像）を使ったときは、vs が字を入れる背が無いので知らせない
  notice = Spine.lettering_notice(spine)
  Common.log_always("💡 #{notice}") if notice && vs_spine
end

        # SVG に書く数（小数 3 桁まで）
        def n(value)
          rounded = value.to_f.round(3)
          rounded == rounded.round ? rounded.round.to_s : rounded.to_s
        end
      end
    end
  end
end
