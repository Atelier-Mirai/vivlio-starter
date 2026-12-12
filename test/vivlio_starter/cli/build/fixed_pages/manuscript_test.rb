# frozen_string_literal: true

# ================================================================
# Test: build/fixed_pages/manuscript_test.rb
# ================================================================
# テスト対象:
#   Build::FixedPages::Manuscript（固定レイアウトの原稿をページに読む。picture-book-spec.md §2.2・§2.3）
#   - ページの区切り（@page・@spread・colophon・blank）と属性（image・alt・fit・title）
#   - 文字の箱（:::{.text …}）と、箱に入れない段落の既定の箱
#   - 🔴（読めない属性・位置）と 🟡（使えない記法・最初の @page の前の文字）の行の番号
# ================================================================

require 'test_helper'
require 'vivlio_starter/cli/build/fixed_pages/manuscript'

module VivlioStarter
  module CLI
    module Build
      module FixedPages
        class ManuscriptTest < Minitest::Test
          def test_should_read_pages_attributes_and_boxes
            pages, findings = parse(<<~MD)
              @page image=images/p01.jpg alt="森の入り口に立つ、まるくん" title="森へ"

              むかし むかし、{森|もり}の おくに
              まるくんが すんでいました。

              @spread image=images/p02-03.jpg alt="夜の森" fit=contain

              :::{.text .left .bottom}
              まるくんは あるきました。
              :::

              :::{.text .right x=55% y=10% width=35% height=20% .mybox}
              「だれか いますか」
              :::

              @page

              えの ない、もじだけの ページです。

              @page blank

              @page colophon
            MD

            assert_empty findings
            assert_equal %i[picture spread text blank colophon], pages.map(&:kind)
            assert_equal [1, 6, 16, 20, 22], pages.map(&:line)

            first = pages.first
            assert_equal ['images/p01.jpg', '森の入り口に立つ、まるくん', '森へ', 'cover'],
                         [first.image, first.alt, first.title, first.fit]
            assert_equal ["むかし むかし、{森|もり}の おくに\nまるくんが すんでいました。"], first.boxes.map(&:markdown)
            assert_equal [[]], first.boxes.map(&:classes), '箱に入れない段落は、位置のクラスの無い既定の箱に入る'

            spread = pages[1]
            assert_predicate spread, :contain?
            assert_equal 2, spread.page_count
            assert_pattern do
              spread.boxes => [{ classes: %w[left bottom], x: nil, markdown: 'まるくんは あるきました。', line: 8 },
                               { classes: %w[right mybox], x: '55%', y: '10%', width: '35%', height: '20%', line: 12 }]
            end
            assert_equal spread.boxes.map(&:id).uniq.size, 2, '箱の id はファイルの中で重ならない'
            assert_empty pages[3].boxes
          end

          def test_should_stop_unreadable_attributes_and_positions
            _, findings = parse(<<~MD)
              @page imgae=images/p01.jpg fit=crop
              @spread alt="絵が無い"
              @page colophon blank
              @page blank image=images/p01.jpg
              @page cover

              :::{.text .top .bottom x=10 #id w=80%}
              ことば
              :::
            MD

            assert(findings.all?(&:error?))
            assert_equal [[1, '@page の属性 imgae= は使えません'],
                          [1, 'fit=crop は読めません'],
                          [2, '@spread に見開きの絵がありません'],
                          [3, '@page に colophon と blank を一緒に書けません'],
                          [4, '@page blank に絵は付けられません'],
                          [5, '@page の後の「cover」は読めません'],
                          [7, 'x=10 は読めません'],
                          [7, '文字の箱の「#id」は読めません'],
                          [7, '文字の箱の幅は w= でなく width= と書きます（w=80%）'],
                          [7, '文字の箱の位置 .top と .bottom は一緒に使えません']],
                         findings.map { [it.line, it.message] }
            assert_equal '→ x=10% のように、ページの幅・高さに対する割合（0〜100%）で書いてください',
                         findings[6].detail
            assert_equal '→ w=80% を width=80% に書き換えてください', findings[8].detail
          end

          def test_should_drop_unsupported_notations_and_point_at_their_lines
            pages, findings = parse(<<~MD)
              @page

              ## 見出し

              - 箇条書き
              - 二つめ

              ふつうの段落 `code` と脚注[^1]。

              :::{.memo}
              囲みの中
              :::{.tip}
              入れ子
              :::
              :::

              ```ruby
              puts 1
              ```

              | 表 |
              @pagebreak

              おわり
            MD

            assert(findings.all?(&:warn?))
            assert_equal [[3, '見出し'], [5, '箇条書き'], [8, 'コード'], [8, '脚注'], [10, '囲み'], [17, 'コード'],
                          [21, '表']], findings.map { [it.line, it.message[/ページでは(.+)を使えません/, 1]] }
            assert_equal "ふつうの段落  と脚注。\n\nおわり", pages.first.boxes.first.markdown,
                         '使えない記法はブロックごと（行の中の記法は字ごと）落とし、空行の後から読み直す'
          end

          def test_should_ignore_text_before_the_first_page_and_inside_comments
            pages, findings = parse(<<~MD)
              まえがきのつもり

              <!--
              @page image=images/old.jpg
              -->
              @page colophon

              奥付の下の字
            MD

            assert_equal %i[colophon], pages.map(&:kind), 'コメントの中の @page は区切りと読まない'
            assert_empty pages.first.boxes
            assert_equal [[1, '最初の @page より前の文字は組みません'], [8, '奥付の後の文字は組みません']],
                         findings.map { [it.line, it.message] }
            assert_equal 'contents/10-mori.md:1', findings.first.location
          end

          def test_should_not_read_pagebreak_as_a_page
            pages, = parse("@pagebreak\n\n@page\n\nことば\n")

            assert_equal %i[text], pages.map(&:kind)
          end

          private

          def parse(text) = Manuscript.parse(text, file: '10-mori.md')
        end
      end
    end
  end
end
