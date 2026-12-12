# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/build/video_replacement.rb
# ================================================================
# 責務:
#   契約 HTML の動画（figure.vs-video > video）を、再生できない出力先の形へ置き換える
#   （video-spec.md §4.1）。
#
#   - PDF: ポスター画像。url= があれば画像をリンクで包み、CSS が再生の印（▶）を重ねる
#   - Kindle: ポスター画像と、その下の字のリンク「▶ 動画を見る」。Kindle の端末は画像を押すと
#     拡大の表示になり、リンクに飛ばないことがあるので、画像はリンクにしない
#
#   クリーン EPUB は置き換えない（<video> の中の代わりの表示は契約 HTML が持つ）。
#   置き換えた紙面のクラス（vs-video-poster・vs-video-link）は契約 HTML の保証に載せる（HtmlContract）。
# ================================================================

require 'cgi'

module VivlioStarter
  module CLI
    module Build
      # 動画を、ポスター画像とリンクへ置き換える
      module VideoReplacement
        module_function

        # Kindle のリンクの文面（video-spec.md §4.1。2026-12-12 ユーザー了承）
        KINDLE_LINK_TEXT = '▶ 動画を見る'

        # url= のある動画には、入稿用 PDF のための QR コード（img.vs-video-qr）をポスター画像の下に書いておく。
        # 閲覧用 PDF と入稿用 PDF は同じ pdf/ の HTML を組むので、QR は CSS で隠し、入稿用の組み直し
        # （PrintPdfCommandRunner）だけが --css で出す（video-spec.md §4.1）
        # @param doc [Nokogiri::HTML5::Document] 1 ページの HTML（破壊的に書き換える）
        # @param qr [#call, nil] url= を受けて QR コードの SVG の参照を返す（作れなければ nil）。
        #   nil なら QR を書かない（入稿用 PDF を作らないビルド）
        # @return [Integer] 置き換えた動画の数
        def for_pdf!(doc, qr: nil)
          each_video(doc) do |video, poster, url|
            next video.replace(poster) unless url

            src = qr&.call(url)
            code = src ? %(<img class="vs-video-qr" src="#{h(src)}" alt="#{h(url)}">) : ''
            video.replace(%(<a class="vs-video-link" href="#{h(url)}">#{poster}</a>#{code}))
          end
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
