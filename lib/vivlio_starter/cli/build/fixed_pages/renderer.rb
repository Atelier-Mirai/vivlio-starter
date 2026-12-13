# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/build/fixed_pages/renderer.rb
# ================================================================
# 責務:
#   紙の 1 ページを、固定レイアウトの契約 HTML（theme-contract-spec.md §2.7）にする。
#
#   <body class="vs-fixed vs-page-picture" data-vs-page="3">
#     <div class="vs-page-art"><img class="vs-page-image" src="…" alt="…"></div>
#     <div class="vs-text bottom" style="--vs-x: 10%; --vs-y: 70%; --vs-width: 80%"><p>…</p></div>
#   </body>
#
# 位置の名前のクラスと割合の変数を、ここでそろえる（base/fixed.css が 1 つの規則で読めるように）:
#   - 見開きの箱の .left・.right は、箱を置くページを選ぶのに使い、クラスからは外す
#   - y= を書いた箱は縦の名前（.top・.center・.bottom）を、x= を書いた箱は横の名前を外す
#     （割合が名前に勝つ。両方を残すと、上と下の両方から位置が決まり、箱が伸びる）
#   - 文字だけのページの、位置を何も書いていない箱には .center を付ける（ページの中ほどに置く）
#
# 動画（video-spec.md §2.3・§3）:
#   - ページいっぱいの動画（@page video=）は、絵の枠に <video class="vs-page-video"> を敷く
#   - ページの中の動画は figure.vs-video に、align= の縦の名前（.top・.center・.bottom）と横の名前
#     （.left・.right。横の真ん中は名前なし）、割合の変数（--vs-x・--vs-y・--vs-width・--vs-height）を付ける。
#     x= を書いた動画は横の名前を、y= を書いた動画は縦の名前を外す（文字の箱と同じ）
#   <video> の中身（代わりの表示を含む）は、リフローの図と同じものを video_tag が書く
#
# head の viewport は判型を 96dpi の px に直した値（picture-book-spec.md §4.1）。CSS の 1mm が
# 96/25.4px なので、同じ HTML と CSS が PDF（@page の大きさ）と EPUB（viewport）で同じ釣り合いになる。
# ================================================================

require 'cgi'
require_relative 'manuscript'

module VivlioStarter
  module CLI
    module Build
      module FixedPages
        # 紙の 1 ページの HTML
        module Renderer
          PAGE_CLASSES = { picture: 'vs-page-picture', text: 'vs-page-text', colophon: 'vs-page-colophon',
                           blank: 'vs-page-blank' }.freeze
          POSITION_NAMES = [*Manuscript::VERTICAL_NAMES, *Manuscript::HORIZONTAL_NAMES].freeze
          SPREAD_CLASSES ={ left: 'vs-page-spread-left', right: 'vs-page-spread-right' }.freeze
          MM_PER_INCH = 25.4
          CSS_PX_PER_INCH = 96

          module_function

          # @param sheet [Sheet]
          # @param box_html [Hash{String => String}] 箱の id → VFM に通した中身の HTML
          # @param page_mm [Array(Float, Float)] 判型の幅と高さ（mm）
          # @param image_src [String, nil] 絵の src（ページの HTML からの相対）
          # @param colophon [String, nil] 奥付の中身の HTML（@page colophon のページだけ）
          # @param video_tag [#call, nil] (video, video_class:, fallback_class:) を受けて <video> の HTML を返す
          #   （PreProcessCommands::VideoTransformer.video_html。動画のあるページでだけ呼ぶ）
          # @return [String]
          def render(sheet, box_html:, page_mm:, css_href:, lang:, book_title:, image_src: nil, colophon: nil,
                     video_tag: nil)
            page = sheet.page
            title = sheet.lead && page.title
            body_attrs = %(class="vs-fixed #{page_class(sheet)}" data-vs-page="#{sheet.number}")
            body_attrs += %( data-vs-title="#{h(title)}") if title
            videos = sheet.lead ? page.videos : []
            parts = [art_html(page, image_src, video_tag), *videos.map { video_figure(it, video_tag) },
                     *boxes_on(sheet).map { box_div(it, box_html, page:) },
                     (%(<div class="vs-colophon">\n#{colophon.strip}\n</div>) if page.kind == :colophon && colophon)]

            <<~HTML
              <!DOCTYPE html>
              <html lang="#{h(lang)}">
              <head>
              <meta charset="utf-8">
              <meta name="viewport" content="#{viewport(page_mm)}">
              <title>#{h(title || book_title)}</title>
              <link rel="stylesheet" href="#{h(css_href)}">
              </head>
              <body #{body_attrs}>
              #{parts.compact.join("\n")}
              </body>
              </html>
            HTML
          end

          # 判型を 96dpi の px にした viewport（B5 は width=688, height=971）
          def viewport(page_mm)
            width, height = page_mm.map { (it * CSS_PX_PER_INCH / MM_PER_INCH).round }
            "width=#{width}, height=#{height}"
          end

          def page_class(sheet)
            sheet.page.spread? ? SPREAD_CLASSES.fetch(sheet.side) : PAGE_CLASSES.fetch(sheet.page.kind)
          end

          def art_html(page, image_src, video_tag)
            art_class = page.contain? ? 'vs-page-art vs-fit-contain' : 'vs-page-art'
            if page.video
              return %(<div class="#{art_class}">#{video_tag.call(page.video, video_class: 'vs-page-video', fallback_class: 'vs-page-image')}</div>)
            end
            return unless image_src

            %(<div class="#{art_class}"><img class="vs-page-image" src="#{h(image_src)}" alt="#{h(page.alt)}"></div>)
          end

          # ページの中の動画。文字の箱より前に置く（箱の字が動画に隠れないように）
          def video_figure(placed, video_tag)
            vertical, horizontal = placed.align
            classes = ['vs-video']
            classes << vertical unless placed.y
            classes << horizontal unless placed.x || horizontal == 'center'
            style = { '--vs-x' => placed.x, '--vs-y' => placed.y, '--vs-width' => placed.width, '--vs-height' => placed.height }
                    .compact.map { |name, value| "#{name}: #{value}" }
            attrs = %(class="#{classes.join(' ')}")
            attrs += %( style="#{style.join('; ')}") unless style.empty?
            "<figure #{attrs}>#{video_tag.call(placed.video, video_class: nil, fallback_class: nil)}</figure>"
          end

          # そのページに置く箱。見開きでは .left・.right でページを選び、どちらも無ければ先のページに置く
          def boxes_on(sheet)
            return sheet.page.boxes unless sheet.page.spread?

            sheet.page.boxes.select do |box|
              side = (box.classes & Manuscript::HORIZONTAL_NAMES).first&.to_sym
              side ? side == sheet.side : sheet.lead
            end
          end

          def box_div(box, box_html, page:)
            inner = box_html.fetch(box.id, '').strip
            return if inner.empty?

            classes = box.classes.dup
            classes -= Manuscript::HORIZONTAL_NAMES if box.x || page.spread?
            classes -= Manuscript::VERTICAL_NAMES if box.y
            classes << 'center' if page.kind == :text && unplaced?(box)
            style = { '--vs-x' => box.x, '--vs-y' => box.y, '--vs-width' => box.width, '--vs-height' => box.height }
                    .compact.map { |name, value| "#{name}: #{value}" }
            attrs = %(class="#{['vs-text', *classes].join(' ')}")
            attrs += %( style="#{style.join('; ')}") unless style.empty?
            "<div #{attrs}>#{inner}</div>"
          end

          # 位置を何も書いていない箱。文字だけのページでは、ページの中ほどに置く（名前の .center と同じ）
          def unplaced?(box) = (box.classes & POSITION_NAMES).empty? && !box.x && !box.y

          def h(value) = CGI.escapeHTML(value.to_s)
        end
      end
    end
  end
end
