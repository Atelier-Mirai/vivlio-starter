# frozen_string_literal: true

# ================================================================
# Test: build/fixed_pages/renderer_test.rb
# ================================================================
# テスト対象:
#   Build::FixedPages::Renderer（紙の 1 ページを固定レイアウトの契約 HTML にする。theme-contract-spec.md §2.7）
#   - body のページの種類のクラス・data-vs-page・題は先の 1 枚だけ・判型を 96dpi にした viewport
#   - 位置のそろえ方: 見開きの .left・.right はページ選びに使って外す・割合を書いた箱から名前を外す
#   - 出たクラスは HtmlContract の表にある（著者が足したクラスを除く）
#   - 動画: ページいっぱいの動画は絵の枠に video.vs-page-video、ページの中の動画は figure.vs-video に
#     align= の名前と割合の変数（video-spec.md §2.3・§3）
# ================================================================

require 'test_helper'
require 'nokogiri'
require 'vivlio_starter/cli/loader'

module VivlioStarter
  module CLI
    module Build
      module FixedPages
        class RendererTest < Minitest::Test
          B5 = [182.0, 257.0].freeze

          def test_should_render_a_picture_page_as_the_contract_html
            sheet = sheet_of(<<~MD)
              @page image=images/p01.jpg alt="森の <入り口>" title="森へ"

              むかし むかし
            MD
            doc = render(sheet, image_src: '../../../../images/p01.jpg')

            assert_equal 'vs-fixed vs-page-picture', doc.at('body')['class']
            assert_equal ['1', '森へ'], [doc.at('body')['data-vs-page'], doc.at('body')['data-vs-title']]
            assert_equal 'width=688, height=971', doc.at('meta[name=viewport]')['content']
            assert_equal '森へ', doc.at('title').text
            assert_equal '森の <入り口>', doc.at('div.vs-page-art > img.vs-page-image')['alt']
            assert_equal ['vs-text'], doc.css('div.vs-text').map { it['class'] }
            assert_empty HtmlContract.unclassified_classes(doc)
          end

          def test_should_split_spread_boxes_between_the_two_pages
            page = page_of(<<~MD)
              @spread image=images/spread.jpg alt="夜の森" title="よる"

              :::{.text .left .top}
              ひだり
              :::

              :::{.text .right x=10% y=70% width=80% height=15% .mybox}
              みぎ
              :::

              :::{.text .bottom}
              どちらでもない
              :::
            MD
            left = render(Sheet.new(number: 2, page:, side: :left, lead: true))
            right = render(Sheet.new(number: 3, page:, side: :right, lead: false))

            assert_equal 'vs-fixed vs-page-spread-left', left.at('body')['class']
            assert_equal [%w[vs-text top], %w[vs-text bottom]], left.css('div.vs-text').map { it['class'].split }
            assert_equal ['vs-text mybox'], right.css('div.vs-text').map { it['class'] }, '割合を書いた箱から .right を外す'
            assert_equal '--vs-x: 10%; --vs-y: 70%; --vs-width: 80%; --vs-height: 15%', right.at('div.vs-text')['style']
            assert_nil right.at('body')['data-vs-title'], '見開きの題は先のページにだけ付ける'
            assert_equal ['mybox'], HtmlContract.unclassified_classes(right).to_a, '著者が足したクラスだけが表に無い'
          end

          def test_should_render_a_contained_picture_a_blank_page_and_a_colophon
            contained = page_of(%(@page image=images/p07.jpg alt="月" fit=contain\n\n:::{.text .center y=40%}\nよる\n:::\n))
            doc = render(Sheet.new(number: 5, page: contained, side: nil, lead: true), image_src: 'p07.jpg')
            assert_equal 'vs-page-art vs-fit-contain', doc.at('div.vs-page-art')['class']
            assert_equal 'vs-text', doc.at('div.vs-text')['class'], 'y= を書いた箱から縦の名前を外す'

            blank = render(Sheet.new(number: 6, page: page_of('@page blank'), side: nil, lead: true))
            assert_equal 'vs-fixed vs-page-blank', blank.at('body')['class']
            assert_nil blank.at('div.vs-page-art')

            colophon = render(Sheet.new(number: 7, page: page_of('@page colophon'), side: nil, lead: true),
                              colophon: %(<section role="doc-colophon"><h1 class="book-title">本</h1></section>))
            assert_equal 'vs-fixed vs-page-colophon', colophon.at('body')['class']
            assert_equal '本', colophon.at('div.vs-colophon section[role=doc-colophon] h1.book-title').text
            assert_empty HtmlContract.unclassified_classes(colophon)
          end

          # 文字だけのページの、位置を書いていない箱はページの中ほどに置く（.center を付ける）。
          # 位置を書いた箱と、絵のあるページの箱には付けない（picture-book-spec.md §11.7）
          def test_should_center_unplaced_boxes_on_a_text_only_page
            text = render(sheet_of(<<~MD))
              @page

              えの ない ページ

              :::{.text .top}
              うえ
              :::

              :::{.text x=10%}
              ひだり
              :::
            MD
            assert_equal 'vs-fixed vs-page-text', text.at('body')['class']
            assert_equal [%w[vs-text center], %w[vs-text top], %w[vs-text]], text.css('div.vs-text').map { it['class'].split }

            picture = render(sheet_of("@page image=images/p01.jpg alt=\"森\"\n\nもり\n"), image_src: 'p01.jpg')
            assert_equal ['vs-text'], picture.css('div.vs-text').map { it['class'] }
          end

          def test_should_render_a_page_video_in_the_art_frame_and_place_videos_on_the_page
            doc = render(sheet_of(<<~MD))
              @page video=hop.mp4 poster=hop.jpg url=https://example.com/hop alt="うさぎ" fit=contain

              ![とり](bird.mp4){poster=bird.jpg width=45% align=top-right}

              ![さかな](fish.mp4){poster=fish.jpg x=10% y=70% height=20% align=bottom-left}

              ![かえる](frog.mp4){poster=frog.jpg align=left}

              ぴょーん！
            MD

            assert_equal 'vs-fixed vs-page-picture', doc.at('body')['class']
            art = doc.at('div.vs-page-art.vs-fit-contain > video.vs-page-video')
            assert_equal ['hop.mp4', 'https://example.com/hop'], [art['src'], art['data-vs-url']]
            assert_equal 'vs-page-image', art.at('p.vs-video-fallback > img')['class']
            assert_equal [['vs-video top right', '--vs-width: 45%'], ['vs-video', '--vs-x: 10%; --vs-y: 70%; --vs-height: 20%'],
                          ['vs-video center left', nil]],
                         doc.css('figure').map { [it['class'], it['style']] }, '横の真ん中は名前なし・割合を書いた向きの名前は外す'
            assert_equal %w[bird.mp4 fish.mp4 frog.mp4], doc.css('figure.vs-video > video').map { it['src'] }
            assert_equal %w[div figure figure figure div], doc.at('body').element_children.map(&:name), '動画は文字の箱より前'
            assert_empty HtmlContract.unclassified_classes(doc)
          end

          private

          def page_of(text) = Manuscript.parse(text, file: '10-mori.md').first.first
          def sheet_of(text) = Sheet.new(number: 1, page: page_of(text), side: nil, lead: true)

          # 箱の中身は、VFM に通した後の形を手で書く（箱の Markdown を <p> にしただけ）
          def render(sheet, image_src: nil, colophon: nil)
            box_html = sheet.page.boxes.to_h { [it.id, "<p>#{it.markdown}</p>"] }
            # <video> の中身は VideoTransformer の形を短く写す（ここで見るのは置き場とクラス）
            video_tag = lambda do |video, video_class:, fallback_class:|
              klass = video_class ? %( class="#{video_class}") : ''
              img_class = fallback_class ? %( class="#{fallback_class}") : ''
              url = video.url ? %( data-vs-url="#{video.url}") : ''
              %(<video#{klass} src="#{video.src}"#{url} controls><p class="vs-video-fallback"><img#{img_class} src="#{video.poster}" alt=""></p></video>)
            end
            html = Renderer.render(sheet, box_html:, page_mm: B5, css_href: 'entry-fixed-page.css', lang: 'ja',
                                          book_title: '本の題', image_src:, colophon:, video_tag:)
            Nokogiri::HTML5(html)
          end
        end
      end
    end
  end
end
