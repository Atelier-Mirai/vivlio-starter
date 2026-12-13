# frozen_string_literal: true

# ================================================================
# Test: build/video_replacement_test.rb
# ================================================================
# テスト対象:
#   Build::VideoReplacement（video-spec.md §4.1）
#   - PDF（閲覧用・入稿用）: <video> をポスター画像へ。url= があれば a.vs-video-link で包み、
#     QR コード（img.vs-video-qr）をリンクの中に置く（CSS が右下に重ねる）。小さいポスター画像では
#     図に .vs-video-qr-beside を付けてリンクの後に置く（CSS が図の横に並べる）
#   - Kindle: ポスター画像と、字のリンク「▶ 動画を見る」。画像はリンクにしない
#   - キャプションと図の属性はそのまま
#   - 絵本のページいっぱいの動画（video.vs-page-video）: PDF ではポスター画像を絵（img.vs-page-image）に敷き、
#     url= があれば絵をリンクにして、body の最後に QR コード（a.vs-page-qr）を置く
# ================================================================

require 'test_helper'
require 'vivlio_starter/cli/loader'

module VivlioStarter
  module CLI
    class VideoReplacementTest < Minitest::Test
      FIGURE = <<~HTML
        <figure id="video-steps" class="vs-video align-center" style="width: 80%">
        <video src="videos/12-a/a.mp4" poster="images/12-a/a.jpg" width="1280" height="720" controls data-vs-url="https://example.com/v?a=1&amp;b=2" aria-label="操作の &quot;画面&quot;">
        <p class="vs-video-fallback"><img src="images/12-a/a.jpg" alt="操作"> <a href="https://example.com/v">動画を見る</a></p>
        </video>
        <figcaption>動画 1-1: 操作</figcaption>
        </figure>
      HTML

      def test_should_replace_video_with_linked_poster_for_pdf
        doc = parse(FIGURE)

        assert_equal 1, Build::VideoReplacement.for_pdf!(doc)
        figure = doc.at_css('figure')
        assert_nil figure.at_css('video'), '<video> と代わりの表示は残さない'
        link = figure.at_css('a.vs-video-link')
        assert_equal 'https://example.com/v?a=1&b=2', link['href']
        poster = link.at_css('img.vs-video-poster')
        assert_equal ['images/12-a/a.jpg', '操作の "画面"', '1280', '720'], %w[src alt width height].map { poster[it] }
        assert_equal ['video-steps', 'vs-video align-center', 'width: 80%'], %w[id class style].map { figure[it] }
        assert_equal '動画 1-1: 操作', figure.at_css('figcaption').text
      end

      # QR は重ねる位置の基準（ポスター画像の箱）になるリンクの中に、ポスター画像の後に置く
      def test_should_put_qr_code_inside_the_link_after_the_poster
        urls = []
        doc = parse(FIGURE)
        Build::VideoReplacement.for_pdf!(doc, qr: ->(url) { urls << url; 'images/qr/abc.svg' })

        figure = doc.at_css('figure')
        assert_equal ['https://example.com/v?a=1&b=2'], urls
        assert_equal %w[a figcaption], figure.element_children.map(&:name)
        assert_equal %w[vs-video-poster vs-video-qr], figure.css('a.vs-video-link > img').map { it['class'] }
        qr = figure.at_css('a.vs-video-link > img.vs-video-qr')
        assert_equal ['images/qr/abc.svg', 'https://example.com/v?a=1&b=2'], [qr['src'], qr['alt']]
      end

      # 白い四角（23mm 角）がポスター画像の面積の 4 分の 1 を超えるときは、図に .vs-video-qr-beside を付け、QR を
      # リンクの後に置く（CSS が図の横に並べる）。版面 162mm の本で、1280×720 のポスター画像を幅 80%・50% なら
      # 重ね、30% なら横に並べる
      def test_should_put_qr_code_beside_a_small_poster
        placements = ['80%', '50%', '30%', '50mm', '640px'].map { placement(FIGURE.sub('80%', it)) }

        assert_equal %i[over over beside beside over], placements,
                     '50mm 幅は 28mm 高で白い四角が 4 割を覆う。640px は約 169mm で、版面の幅まで縮む'
        doc = replace(FIGURE.sub('80%', '30%'))
        figure = doc.at_css('figure')
        assert_equal %w[a img figcaption], figure.element_children.map(&:name)
        assert_equal 'vs-video align-center vs-video-qr-beside', figure['class']
      end

      # 横に QR のぶん（25mm）を足して版面に収まらなければ重ねる。幅を書いていない左寄せの図は版面の幅いっぱい、
      # 右寄せ・中央の図はポスター画像の幅に縮む
      def test_should_overlay_qr_code_on_a_small_poster_without_room_beside
        small = %(width="160" height="90")
        unsized = FIGURE.sub(' style="width: 80%"', '').sub('width="1280" height="720"', small)
        placements = [unsized.sub(' align-center', ''), unsized, unsized.sub('align-center', 'align-right'),
                      FIGURE.sub('80%', '90%').sub('width="1280" height="720"', 'width="1280" height="100"')]
                     .map { placement(it) }

        assert_equal %i[over beside beside over], placements, '160px は約 42mm 幅・24mm 高。90% の細長い画像（146mm 幅・11mm 高）は 146mm＋25mm で版面を超える'
      end

      def test_should_overlay_qr_code_when_the_poster_size_is_unknown
        sizes = [FIGURE.sub(/ width="1280" height="720"/, ''), FIGURE.sub('style="width: 80%"', 'style="width: 10em"')]
        placements = sizes.map do |html|
          doc = parse(html)
          Build::VideoReplacement.for_pdf!(doc, qr: ->(_) { 'images/qr/abc.svg' }, text_width_mm: 162.0)
          doc.at_css('a.vs-video-link > img.vs-video-qr') ? :over : :below
        end

        assert_equal %i[over over], placements, '画素の大きさが無い・mm に直せない幅（em）は重ねる'
      end

      def test_should_add_no_qr_code_without_url_or_when_it_cannot_be_made
        without_url = parse(FIGURE.sub(/ data-vs-url="[^"]*"/, ''))
        Build::VideoReplacement.for_pdf!(without_url, qr: ->(_) { flunk 'url= の無い動画には作らない' })
        failed = parse(FIGURE)
        Build::VideoReplacement.for_pdf!(failed, qr: ->(_) { nil })

        assert_nil without_url.at_css('img.vs-video-qr')
        assert_nil failed.at_css('img.vs-video-qr')
        assert failed.at_css('a.vs-video-link'), 'QR が作れなくてもリンクは残す'
      end

      def test_should_leave_poster_unlinked_without_url_for_pdf
        doc = parse(FIGURE.sub(/ data-vs-url="[^"]*"/, ''))
        Build::VideoReplacement.for_pdf!(doc)

        assert_nil doc.at_css('a')
        assert doc.at_css('figure > img.vs-video-poster')
      end

      def test_should_replace_video_with_poster_and_text_link_for_kindle
        doc = parse(FIGURE)

        assert_equal 1, Build::VideoReplacement.for_kindle!(doc)
        figure = doc.at_css('figure')
        assert figure.at_css('> img.vs-video-poster'), '画像はリンクにしない'
        link = figure.at_css('p.vs-video-link > a')
        assert_equal ['▶ 動画を見る', 'https://example.com/v?a=1&b=2'], [link.text, link['href']]
        assert_equal %w[img p figcaption], figure.element_children.map(&:name)
      end

      def test_should_lay_the_poster_of_a_page_video_as_the_picture_and_put_qr_code_in_the_page_corner
        doc = parse(<<~HTML)
          <div class="vs-page-art vs-fit-contain"><video class="vs-page-video" src="videos/10-a/hop.mp4" poster="images/10-a/hop.jpg" width="1920" height="1080" controls data-vs-url="https://example.com/hop" aria-label="うさぎ">
          <p class="vs-video-fallback"><img class="vs-page-image" src="images/10-a/hop.jpg" alt="うさぎ"></p>
          </video></div>
          <div class="vs-text bottom"><p>ぴょーん！</p></div>
        HTML

        assert_equal 1, Build::VideoReplacement.for_pdf!(doc, qr: ->(_) { 'images/qr/hop.svg' })
        image = doc.at_css('div.vs-page-art > a.vs-video-link > img.vs-page-image')
        assert_equal ['images/10-a/hop.jpg', 'うさぎ'], [image['src'], image['alt']]
        assert_nil doc.at_css('video')
        qr = doc.at_css('body > a.vs-video-link.vs-page-qr:last-child')
        assert_equal ['https://example.com/hop', 'images/qr/hop.svg'], [qr['href'], qr.at_css('img.vs-video-qr')['src']]

        plain = parse(%(<div class="vs-page-art"><video class="vs-page-video" src="v.mp4" poster="p.jpg" controls></video></div>))
        Build::VideoReplacement.for_pdf!(plain, qr: ->(_) { 'images/qr/x.svg' })
        assert_equal %w[img], plain.at_css('div.vs-page-art').element_children.map(&:name), 'url= が無ければリンクも QR も付けない'
        assert_nil plain.at_css('.vs-page-qr')
      end

      def test_should_count_zero_on_pages_without_videos
        assert_equal 0, Build::VideoReplacement.for_pdf!(parse('<p>本文</p>'))
      end

      private

      def replace(html)
        parse(html).tap { Build::VideoReplacement.for_pdf!(it, qr: ->(_) { 'images/qr/abc.svg' }, text_width_mm: 162.0) }
      end

      def placement(html)
        figure = replace(html).at_css('figure')
        return :beside if figure['class'].include?('vs-video-qr-beside') && figure.at_css('> img.vs-video-qr')

        figure.at_css('a.vs-video-link > img.vs-video-qr') ? :over : :unknown
      end

      def parse(body) = PostProcessCommands::HtmlParser.parse_html_document("<html><body>#{body}</body></html>")
    end
  end
end
