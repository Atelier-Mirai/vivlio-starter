# frozen_string_literal: true

# ================================================================
# Test: build/video_replacement_test.rb
# ================================================================
# テスト対象:
#   Build::VideoReplacement（video-spec.md §4.1）
#   - PDF（閲覧用・入稿用）: <video> をポスター画像へ。url= があれば a.vs-video-link で包み、
#     QR コード（img.vs-video-qr）をリンクの中に置く（CSS が右下に重ねる）
#   - Kindle: ポスター画像と、字のリンク「▶ 動画を見る」。画像はリンクにしない
#   - キャプションと図の属性はそのまま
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

      def test_should_count_zero_on_pages_without_videos
        assert_equal 0, Build::VideoReplacement.for_pdf!(parse('<p>本文</p>'))
      end

      private

      def parse(body) = PostProcessCommands::HtmlParser.parse_html_document("<html><body>#{body}</body></html>")
    end
  end
end
