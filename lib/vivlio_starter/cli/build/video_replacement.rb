# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/build/video_replacement.rb
# ================================================================
# 責務:
#   契約 HTML の動画（figure.vs-video > video）を、再生できない出力先の形へ置き換える
#   （video-spec.md §4.1）。
#
#   - PDF（閲覧用・入稿用）: ポスター画像。url= があれば画像をリンクで包み、右下に QR コードを重ねる
#   - Kindle: ポスター画像と、その下の字のリンク「▶ 動画を見る」。Kindle の端末は画像を押すと
#     拡大の表示になり、リンクに飛ばないことがあるので、画像はリンクにしない
#
#   クリーン EPUB は置き換えない（<video> の中の代わりの表示は契約 HTML が持つ）。
#   置き換えた紙面のクラス（vs-video-poster・vs-video-link・vs-video-qr）は契約 HTML の保証に載せる（HtmlContract）。
# ================================================================

require 'cgi'
require_relative '../units'

module VivlioStarter
  module CLI
    module Build
      # 動画を、ポスター画像とリンクへ置き換える
      module VideoReplacement
        module_function

        # Kindle のリンクの文面（video-spec.md §4.1。2026-12-12 ユーザー了承）
        KINDLE_LINK_TEXT = '▶ 動画を見る'

        # QR コードの白い四角の辺（18mm 角＋白い余白 2.5mm×2。parts/figure.css と合わせる）
        QR_BADGE_MM = 23.0
        # 白い四角がポスター画像の面積のこの割合を超える小さいポスター画像は、QR を重ねずに下に出す
        QR_OVERLAY_MAX_AREA = 0.25
        # CSS の px（1/96 in）を mm に直す
        MM_PER_PX = 25.4 / 96

        # url= のある動画は、ポスター画像の右下に QR コード（img.vs-video-qr）を重ねる。画面で読む閲覧用 PDF は
        # ポスター画像を押せばリンクで飛べ、紙に刷る入稿用 PDF は QR で動画へ行ける。二つの PDF は同じ紙面に
        # なり、入稿用 PDF は閲覧用 PDF から導出できる（video-spec.md §4.1・§12。2026-12-13 ユーザーと決定）。
        #
        # 重ねるときは QR をリンクの中に置き、位置の基準をポスター画像の箱（a.vs-video-link）にする。
        # ポスター画像が小さく、QR が絵の大半を覆うときは、リンクの後（ポスター画像の下）に置く。
        # どちらにするかは CSS では決められない（Vivliostyle はコンテナクエリを解さない）ので、ここで
        # ポスター画像の紙面での大きさを見積もって決め、CSS は要素の並びで書き分ける
        # @param doc [Nokogiri::HTML5::Document] 1 ページの HTML（破壊的に書き換える）
        # @param qr [#call, nil] url= を受けて QR コードの SVG の参照を返す（作れなければ nil で、QR を書かない）
        # @param text_width_mm [Float, nil] 版面の幅（% の幅を mm に直す）。nil なら大きさを見積もらずに重ねる
        # @return [Integer] 置き換えた動画の数
        def for_pdf!(doc, qr: nil, text_width_mm: nil)
          each_video(doc) do |video, poster, url|
            next video.replace(poster) unless url

            src = qr&.call(url)
            code = src ? %(<img class="vs-video-qr" src="#{h(src)}" alt="#{h(url)}">) : ''
            link = ->(inner) { %(<a class="vs-video-link" href="#{h(url)}">#{inner}</a>) }
            size = poster_size_mm(video, text_width_mm)
            video.replace(qr_fits_on?(size) ? link.(poster + code) : link.(poster) + code)
          end
        end

        # ポスター画像の紙面での [幅, 高さ]（mm）。図の style の幅（%・px・mm など）か、書いていなければ
        # 画素の大きさ（版面の幅まで）から求める。求められなければ nil
        def poster_size_mm(video, text_width_mm)
          width_px = video['width'].to_f
          height_px = video['height'].to_f
          return nil unless text_width_mm && width_px.positive? && height_px.positive?

          declared = video.parent&.[]('style').to_s[/\bwidth:\s*([^;]+)/, 1]&.strip
          width = case declared
                  in nil then width_px * MM_PER_PX
                  in /\A([\d.]+)%\z/ then text_width_mm * Regexp.last_match(1).to_f / 100
                  in /\A([\d.]+)(?:px)?\z/ then Regexp.last_match(1).to_f * MM_PER_PX
                  else Units.length_to_mm(declared)
                  end
          return nil unless width

          width = [width, text_width_mm].min
          [width, width * height_px / width_px]
        end

        # 白い四角がポスター画像の面積の 4 分の 1 までなら重ねる。大きさが分からなければ重ねる
        def qr_fits_on?(size)
          return true unless size

          QR_BADGE_MM**2 <= size.inject(:*) * QR_OVERLAY_MAX_AREA
        end

        # @param doc [Nokogiri::HTML5::Document] 1 ページの HTML（破壊的に書き換える）
        # @return [Integer] 置き換えた動画の数
        def for_kindle!(doc)
          each_video(doc) do |video, poster, url|
            link = url ? %(<p class="vs-video-link"><a href="#{h(url)}">#{KINDLE_LINK_TEXT}</a></p>) : ''
            video.replace("#{poster}#{link}")
          end
        end

        # 置き換える動画ごとに、ポスター画像の <img> の HTML と url= を渡す
        def each_video(doc)
          videos = doc.css('figure.vs-video > video')
          videos.each do |video|
            alt = video['aria-label'].to_s
            size = video['width'] && video['height'] ? %( width="#{h(video['width'])}" height="#{h(video['height'])}") : ''
            poster = %(<img class="vs-video-poster" src="#{h(video['poster'])}" alt="#{h(alt)}"#{size}>)
            yield video, poster, video['data-vs-url']
          end
          videos.size
        end

        def h(value) = CGI.escapeHTML(value.to_s)
      end
    end
  end
end
