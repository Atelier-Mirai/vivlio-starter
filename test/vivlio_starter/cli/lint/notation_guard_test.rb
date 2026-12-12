# frozen_string_literal: true

# ================================================================
# Test: notation_guard_test.rb
# ================================================================
# テスト対象:
#   Lint::NotationGuard（lib/vivlio_starter/cli/lint/notation_guard.rb）
#
# 検証内容:
#   - G1 機械データ・ブロック（:::{.showcase} / .output / .terminal）の空行化と、未終了時の据え置き
#   - G2 コンテナのマーカー行の空行化（内部の地の文は残す）
#   - G3 ふりがな記法（親文字は指摘しないので、無害な語へ置き換える）
#   - G4 クラス属性記法の除去
#   - G6 fancy list のマーカーを標準リストへ読み替える（字下げの保存・誤爆防止）
#   - コード領域（フェンス・インラインコード）を 1 文字も変えないこと
#   - I1 行数の保存
#
# 仕様: lint-notation-guard-spec.md §3
# ================================================================

require 'test_helper'
require 'vivlio_starter/cli/lint/notation_guard'

module VivlioStarter
  module CLI
    module Lint
      class NotationGuardTest < Minitest::Test
        # ----------------------------------------------------------------
        # G1: 機械データ・ブロック
        # ----------------------------------------------------------------
        def test_should_blank_out_whole_showcase_block
          source = <<~MD
            この画面の操作を説明します。

            :::{.showcase}
            ![バイオリンを弾くアインシュタイン](Einstein.webp)
            rect:1 530, 335, 175, 165 {pos=bottom} 愛用のバイオリン
            pointer:2 490, 130 {label="白髪"} くしゃくしゃの白髪
            :::

            以上です。
          MD

          # ブロック（3〜7 行目）は全行が空行になり、地の文と行数はそのまま残る。
          # 空行だけの期待値は heredoc だと読めないので明示的に組み立てる。
          expected = "この画面の操作を説明します。\n" + ("\n" * 7) + "以上です。\n"

          assert_equal expected, NotationGuard.strip_notation(source)
        end

        def test_should_leave_unterminated_showcase_block_untouched
          # 閉じの無いブロックは ShowcaseTransformer が消費せず本文として残るため、
          # ガードが先に消すと実在する文が textlint の目から消えてしまう。
          source = <<~MD
            :::{.showcase}
            ![図](shot.png)
            rect:1 530, 335, 175, 165 {pos=bottom} 保存ボタン
          MD

          result = NotationGuard.strip_notation(source)

          assert_includes result, 'rect:1 530, 335, 175, 165',
                          '未終了ブロックの中身はブロックとして落とさないこと'
        end

        def test_should_treat_declared_container_as_machine_data_block
          # 記法追加時の変更点が MACHINE_DATA_CONTAINERS の 1 語で済むことの担保。
          refute_includes NotationGuard::MACHINE_DATA_CONTAINERS, 'column'
          refute_match NotationGuard::MACHINE_BLOCK_OPEN, ":::{.column}\n"
          assert_match NotationGuard::MACHINE_BLOCK_OPEN, ":::{.showcase}\n"
          assert_match NotationGuard::MACHINE_BLOCK_OPEN, "::: { .showcase }\n"
          refute_match NotationGuard::MACHINE_BLOCK_OPEN, ":::{.showcase} 説明文\n",
                       '行末に本文が続く形は ShowcaseTransformer が消費しないためブロック扱いしない'
        end

        # 実行結果・ログは機械が出した文字列なので、著者が直せる指摘にならない。
        # 同じ文字列がすぐ上のフェンスにも書かれることが多く（記法とその表示例）、
        # 外さないと**フェンスの外に置いた片方だけ**が指摘される
        def test_should_blank_out_output_and_terminal_blocks
          source = <<~MD
            次のように表示されます。

            :::{.output}
            @ruby-sample は、Ruby で画面表示を行うサンプルコードです
            :::

            :::{.terminal}
            $ vs build
            :::

            以上です。
          MD

          result = NotationGuard.strip_notation(source)

          refute_includes result, 'サンプルコード', '出力例は地の文として読ませない'
          refute_includes result, 'vs build', 'ターミナルの入力例も同じ'
          assert_includes result, '次のように表示されます。', '地の文はそのまま残す'
          assert_equal source.lines.size, result.lines.size, 'I1 行数の保存'
        end

        # 普通の文章を書く囲みは対象外。一律に外すと本物の誤りを見逃す
        def test_should_keep_prose_containers_visible
          source = ":::{.column}\nここは普通の文章です。\n:::\n"

          assert_includes NotationGuard.strip_notation(source), 'ここは普通の文章です。'
        end

        # ----------------------------------------------------------------
        # G2: コンテナのマーカー行
        # ----------------------------------------------------------------
        def test_should_blank_container_markers_but_keep_inner_prose
          source = <<~MD
            :::{.column}
            コラムの本文です。
            :::

            ::::{.note}
            入れ子のマーカーも落とします。
            ::::
          MD

          result = NotationGuard.strip_notation(source)

          assert_includes result, 'コラムの本文です。', 'コンテナ内部の地の文は検査対象のまま残すこと'
          assert_includes result, '入れ子のマーカーも落とします。'
          refute_includes result, ':::', 'マーカー行は残さないこと'
        end

        def test_should_not_blank_commented_out_container_closer
          # 94 章の実害の回帰テスト。コメントアウトされた表 `<!--::: {.long-table}` 〜
          # `:::-->` の閉じ行を「::: で始まるからマーカー」と誤認して空行化すると、
          # `-->` が消えて HTML コメントが永久に閉じず、その中身（表・数式）を読んだ
          # textlint が暴走する（CPU 99% で戻らない）。
          source = <<~MD
            本文です。

            <!--::: {.long-table}
            | 名称 | 記号 |
            |---|---|
            | 質量 | $\\text{kg}$ |
            :::-->

            本文の続きです。
          MD

          result = NotationGuard.strip_notation(source)

          assert_includes result, ":::-->\n", 'コメントの閉じを含む行はマーカー扱いせず素のまま残すこと'
          assert_includes result, '本文の続きです。'
        end

        def test_should_not_blank_marker_like_line_with_trailing_text
          source = "::: 説明文が続く行はマーカーではありません\n"

          result = NotationGuard.strip_notation(source)

          assert_includes result, '説明文が続く行はマーカーではありません',
                          'コロンの後に本文が続く行は空行化しないこと（地の文を落とさない）'
        end

        # ----------------------------------------------------------------
        # G3: ふりがな記法
        # ----------------------------------------------------------------
        # 親文字は指摘しない（読みを添えた時点で著者はその字を選んでいる）。消さずに
        # 無害な語へ置き換え、文の形を保つ
        def test_should_replace_furigana_with_stand_in
          source = "{Albert Einstein|アルバート・アインシュタイン}が語った言葉です。\n"

          assert_equal "語が語った言葉です。\n", NotationGuard.strip_notation(source)
        end

        # ----------------------------------------------------------------
        # G4: クラス属性記法
        # ----------------------------------------------------------------
        def test_should_remove_class_attribute_but_keep_surrounding_prose
          source = "この段落は右寄せにします。{.text-right}\n"

          assert_equal "この段落は右寄せにします。\n", NotationGuard.strip_notation(source)
        end

        # ----------------------------------------------------------------
        # G6: fancy list のマーカー
        # ----------------------------------------------------------------
        # textlint のパーサは Pandoc 由来のマーカーを知らず、リストを段落として読む。
        # 標準の `-` へ読み替えて、箇条書きのための検査（ListItem の除外）へ載せる。
        def test_should_rewrite_fancy_list_markers_as_standard_list_items
          source = "(1) 括弧付き数字の項目\n(2) 二番目の項目\na. 英字の項目\n(iv) ローマ数字の項目\n"

          assert_equal "- 括弧付き数字の項目\n- 二番目の項目\n- 英字の項目\n- ローマ数字の項目\n",
                       NotationGuard.strip_notation(source)
        end

        # 入れ子は字下げで表すので、字下げを保ったまま読み替える。
        def test_should_keep_indent_of_nested_fancy_list_markers
          source = "1. 概要\n   (a) 選択肢イ\n   (b) 選択肢ロ\n2. インストール方法\n"

          assert_equal "1. 概要\n   - 選択肢イ\n   - 選択肢ロ\n2. インストール方法\n",
                       NotationGuard.strip_notation(source)
        end

        # 大文字＋ピリオドに空白 1 つは前処理もリストにしない（`B. Russell` 誤爆防止）。
        # 判定に迷う行はガードしない＝素のまま渡す。
        def test_should_not_rewrite_a_sentence_that_begins_like_an_uppercase_marker
          source = "B. Russell は哲学者です。\n"

          assert_equal source, NotationGuard.strip_notation(source)
        end

        def test_should_not_rewrite_fancy_list_markers_inside_code_fence
          source = "書き方は次のとおりです。\n\n```markdown\n(1) 括弧付き数字の項目\n```\n"

          assert_equal source, NotationGuard.strip_notation(source),
                       'フェンス内の記法解説は 1 文字も変えないこと'
        end

        # ----------------------------------------------------------------
        # コード領域の保全
        # ----------------------------------------------------------------
        def test_should_not_touch_notation_inside_code_fence
          # 22-extensions.md は ```markdown フェンスの中に showcase の「書き方の例」を含む。
          source = <<~MD
            書き方は次のとおりです。

            ```markdown
            :::{.showcase}
            ![図](shot.png)
            rect:1 530, 335, 175, 165 {pos=bottom} 保存ボタン
            :::
            ```

            以上です。
          MD

          assert_equal source, NotationGuard.strip_notation(source),
                       'フェンス内の記法は 1 文字も変えないこと'
        end

        def test_should_not_touch_notation_inside_inline_code
          source = "クラス属性は `{.aki}` のように書き、ルビは `{漢字|かんじ}` と書きます。\n"

          assert_equal source, NotationGuard.strip_notation(source),
                       '記法を解説しているインラインコードは壊さないこと'
        end

        # ----------------------------------------------------------------
        # I1: 行数の保存
        # ----------------------------------------------------------------
        def test_should_preserve_line_count
          sources = [
            "本文\n:::{.showcase}\n![図](a.png)\nrect:1 1, 2, 3, 4 コメント\n:::\n本文\n",
            "本文だけ\n",
            ":::{.column}\n本文\n:::\n",
            "```ruby\nputs 'hi'\n```\n",
            "末尾に改行が無い{.aki}"
          ]

          sources.each do |source|
            result = NotationGuard.strip_notation(source)
            assert_equal source.lines.count, result.lines.count,
                         "行数が保存されること: #{source.inspect}"
          end
        end

        def test_should_preserve_last_line_without_trailing_newline
          source = ":::{.showcase}\n![図](a.png)\n:::"

          result = NotationGuard.strip_notation(source)

          assert_equal "\n\n", result, '末尾に改行が無い最終行は空文字にして末尾の形状を変えないこと'
        end

        # 値つきの属性記法は機械データであって地の文ではない（G5）。放置すると
        # `{width=20%}` の半角 % が「全角にせよ」と指摘され、`--fix` が当たれば
        # `{width=20％}` になって**画像の幅指定が効かなくなる**（実測: 本書の前書きで 4 件）。
        def test_should_neutralize_value_attributes_in_the_analysis_path
          stripped = NotationGuard.strip_notation("![](logo.webp){width=20%}\n")

          refute_includes stripped, 'width=20%', '幅指定は地の文として読ませない'
          assert_includes stripped, '![](logo.webp)', '画像記法そのものは残す'
        end

        # クラスと幅を併記した形（どちらの順でも）も対象にする
        def test_should_neutralize_value_attributes_written_with_a_class
          ['![](a.webp){.bordered width=20%}', '![](a.webp){width=20% .bordered}'].each do |line|
            refute_includes NotationGuard.strip_notation("#{line}\n"), 'width=20%', line
          end
        end

        # ふりがな `{親文字|ふりがな}` を属性と取り違えない（属性なら消えて「な字。」になる）
        def test_should_not_mistake_furigana_for_an_attribute
          stripped = NotationGuard.strip_notation("{難読|なんどく}な字。\n")

          assert_equal "語な字。\n", stripped
        end

        # 修正パスは退避して守る。strip_notation は非可逆なので --fix では使えず、
        # 目印へ逃がして戻すしかない
        def test_should_mask_and_restore_value_attributes_for_the_fix_path
          src = "![](logo.webp){width=20%}\n地の文の 20% は直されるべきです。\n"
          masked, spans = NotationGuard.mask_for_fix(src)

          refute_includes masked, 'width=20%', '属性は目印へ退避される'
          assert_includes masked, '地の文の 20% は', '地の文の % は残す（本物の指摘を消さない）'
          assert_equal 1, spans.size
          assert_equal src, NotationGuard.restore_masked(masked, spans), '往復で原文に戻る'
        end

        # 出力例の囲み（G1）は解析パスで中和されるので指摘が出ない。修正パスでも守らないと、
        # 見えない指摘が --fix で当たり、出力例が書き換わる（実測: `:::{.output}` の中の
        # `@ruby-sample` が `@Ruby-sample` にされ、相互参照のラベルが壊れた）
        def test_should_mask_machine_data_blocks_for_the_fix_path
          src = <<~MD
            地の文の ruby は直されるべきです。

            :::{.output}
            @ruby-sample は、Ruby で画面表示を行うサンプルコードです。
            :::

            :::{.terminal}
            概念が無い
            :::
          MD
          masked, spans = NotationGuard.mask_for_fix(src)

          refute_includes masked, '@ruby-sample', '出力例の中は目印へ退避される'
          refute_includes masked, '概念が無い'
          assert_includes masked, '地の文の ruby は', '囲みの外の地の文は残す（本物の指摘を消さない）'
          assert_equal src.lines.size, masked.lines.size, '行数を変えない'
          assert_equal src, NotationGuard.restore_masked(masked, spans), '往復で原文に戻る'
        end

        # 囲みの中のコードフェンスは退避しない。フェンスの行まで目印にすると、textlint が
        # コードブロックと認識できなくなり、中身を地の文として直しにかかる
        def test_should_leave_code_fences_inside_machine_blocks_alone
          src = ":::{.output}\n```ruby\nputs 'hello'\n```\n:::\n"
          masked, spans = NotationGuard.mask_for_fix(src)

          assert_includes masked, "```ruby\nputs 'hello'\n```", 'フェンスとその中身はそのまま'
          assert_equal src, NotationGuard.restore_masked(masked, spans)
        end

        # 退避は重なる（数式を目印にした後で、その行ごと出力例として退避する）。
        # 復元は重ねた逆の順で剥がさないと、外側を戻した時点で内側の目印が原稿に残る
        def test_should_restore_nested_masks_in_reverse_order
          src = ":::{.output}\n面積は $\\pi r^2$ です。![](a.webp){width=20%}\n:::\n"
          masked, spans = NotationGuard.mask_for_fix(src)

          restored = NotationGuard.restore_masked(masked, spans)

          assert_equal src, restored
          refute_match(/VS(?:MATH|ATTR|MACH)\d{4}/, restored, '目印を原稿に残さない')
        end

        # ふりがなは記法ごと退避する。修正を記法の内側へ当てると `{たくさん|たくさん}` に
        # なる（実測）
        def test_should_mask_furigana_for_the_fix_path
          src = "{沢山|たくさん}の案があります。\n"
          masked, spans = NotationGuard.mask_for_fix(src)

          refute_includes masked, '{沢山|', 'ふりがなは記法ごと目印へ退避される'
          assert_includes masked, 'の案があります。', '地の文は残す'
          assert_equal src, NotationGuard.restore_masked(masked, spans)
        end

        # 相互参照のラベルは識別子。修正パスでは退避し、`@ruby-sample` の `ruby` を
        # 「Ruby」へ直させない（実測で参照が壊れた）。`@pageref:` は引数ごと守る
        def test_should_mask_label_references_for_the_fix_path
          src = "@ruby-sample と @pageref:javascript-intro を参照します。連絡は a@example.com へ。\n"
          masked, spans = NotationGuard.mask_for_fix(src)

          refute_includes masked, 'ruby-sample'
          refute_includes masked, 'javascript-intro', '@pageref: の引数まで守る'
          assert_includes masked, 'a@example.com', 'メールアドレスはラベルではない（ビルドと同じ定義）'
          assert_equal src, NotationGuard.restore_masked(masked, spans)
        end

        # 解析パスではラベルの中身を見せない。見せると `ruby => Ruby` と指摘され、著者が直せば
        # 参照が壊れる。**消さずに形の同じ語へ置き換える**——消すと `（@auto / @omakase）` が
        # `（ /  ）` になり、かっこの前の空白という原稿に無い指摘が生まれた（実測）
        def test_should_replace_label_references_with_a_stand_in_when_linting
          stripped = NotationGuard.strip_notation("@ruby-sample は Ruby のサンプルです。自動ID（@auto / @omakase）\n")

          refute_includes stripped, 'ruby-sample'
          assert_includes stripped, '@label は Ruby のサンプルです。', '地の文は 1 文字も落とさない'
          assert_includes stripped, '（@label / @label）', '空白とかっこの形は原稿のまま'
        end

        # QR コードの記法は URL と大きさの指定ごと 1 語として扱う（改善案.md #57）。
        # `@qr` だけを置き換えると残った URL がリンクとして読まれ、直後の空白が指摘される。
        # 指摘に従って空白を消すと、後ろの「です」まで URL として QR コードになる
        def test_should_replace_qr_directives_with_a_stand_in_when_linting
          stripped = NotationGuard.strip_notation("サンプルは @qr:https://example.com/repo{width=25mm} です。\n")

          refute_includes stripped, 'example.com'
          refute_includes stripped, 'width'
          assert_includes stripped, 'サンプルは @label です。', '空白の形は原稿のまま'
        end

        def test_should_mask_qr_directives_for_the_fix_path
          src = "サンプルは @qr:https://example.com/repo{width=25mm} です。@qr:https://example.com/b です。\n"
          masked, spans = NotationGuard.mask_for_fix(src)

          refute_includes masked, 'example.com'
          assert_includes masked, ' です。', '記法は目印へ退避し、後ろの空白と地の文は原稿のまま残す'
          assert_equal src, NotationGuard.restore_masked(masked, spans)
        end

        # キーの記法 〘`〙 のバッククォートは、textlint にコードの開きと読ませない（改善案 #170）。
        # 読ませると後ろのコード `ruby title.rb` が地の文として点検され、--fix で書き換えられる。
        # コードの中の 〘`〙 は触らない
        def test_should_hide_keycap_backticks_from_the_linter
          stripped = NotationGuard.strip_notation("〘⌃〙 + 〘`〙 を押し、`ruby title.rb` と打つ。``〘`〙`` と書く。\n")

          assert_equal "〘⌃〙 + 〘&#96;〙 を押し、`ruby title.rb` と打つ。``〘`〙`` と書く。\n", stripped
        end

        def test_should_mask_keycap_backticks_for_the_fix_path
          src = "〘⌃〙 + 〘`〙 を押し、`ruby title.rb` と打つ。ruby で書く。\n"
          masked, spans = NotationGuard.mask_for_fix(src)

          refute_includes masked, '〘`〙'
          assert_includes masked, '`ruby title.rb`', 'コードは原稿のまま残り、textlint がコードとして飛ばす'
          assert_includes masked, 'ruby で書く。', '地の文は点検と修正の対象に残す'
          assert_equal src, NotationGuard.restore_masked(masked, spans)
        end

        # 出力例の囲みの行番号は、解析・修正・独自校正が同じ答えを使う
        def test_should_report_machine_data_lines
          src = "地の文\n\n:::{.output}\n出力 1\n\n```\ncode\n```\n:::\n後の文\n"

          assert_equal Set[3, 4, 5, 9], NotationGuard.machine_data_lines(src), 'フェンスの行は含めない'
        end

        # 修正パスは数式と属性を同時に守る（どちらも 1 つの spans で戻せる）
        def test_should_mask_both_math_and_attributes_for_the_fix_path
          src = "$(4/3)πr³$ の図です。\n\n![](sphere.webp){width=50%}\n"
          masked, spans = NotationGuard.mask_for_fix(src)

          assert_equal 2, spans.size
          assert_equal src, NotationGuard.restore_masked(masked, spans)
        end

        # 数式は日本語の文ではない。放置すると数式の中の半角括弧が prh に「全角にせよ」と
        # 指摘され、`--fix` が当たれば `$(4/3)πr³$` が `$（4/3）πr³$` になって壊れる。
        # コードスパンは textlint が Code ノードとして飛ばすのに、数式は素の文として読まれていた。
        def test_should_mask_math_from_the_linter
          src = "球の体積は $(4/3)πr³$ です。地の文の (4/3) は直されるべきです。\n"
          masked, spans = NotationGuard.mask_math(src)

          refute_includes masked, '(4/3)πr³', '数式は目印へ退避される'
          assert_includes masked, '地の文の (4/3) は', '地の文の括弧は残す（本物の指摘を消さない）'
          assert_equal 1, spans.size
          assert_equal src, NotationGuard.restore_masked(masked, spans), '往復で原文に戻る'
        end

        # 行数を保存する（I1）。複数行のディスプレイ数式でも指摘の行番号がずれない。
        def test_should_preserve_line_count_when_masking_multi_line_display_math
          src = "前。\n\n$$\n面積 = π × r²\n= πr²\n$$\n\n後。\n"
          masked, spans = NotationGuard.mask_math(src)

          assert_equal src.lines.size, masked.lines.size
          assert_equal src, NotationGuard.restore_masked(masked, spans)
        end

        # コード領域の中の数式らしい綴りは触らない（記法を解説する行を壊さない）。
        def test_should_not_mask_math_inside_code
          src = "インライン数式は `$x^2$` と書きます。\n"
          masked, spans = NotationGuard.mask_math(src)

          assert_equal src, masked
          assert_empty spans
        end

        # strip_notation（解析パス）にも効いている。
        def test_strip_notation_should_neutralize_math
          stripped = NotationGuard.strip_notation("球の体積は $(4/3)πr³$ です。\n")

          refute_includes stripped, '(4/3)'
        end

        # 投稿サイトの記法を読む本（notation.web_novel）は、ビルドと同じ読み替えを通して見る
        # （novel-vertical-spec.md §5.4）。ルビの親文字は見せず、傍点は字だけ残し、行頭の全角空白は残す
        def test_should_read_web_novel_marks_only_for_web_novel_books
          src = "　|沢山《たくさん》と《《傍点》》と|《題名》。\n"

          assert_equal "　語と[傍点]と《題名》。\n", NotationGuard.strip_notation(src, web_novel: true)
          assert_includes NotationGuard.strip_notation(src, web_novel: false), '|沢山《たくさん》'
        end

        # 修正パスも記法ごと守る。解析パスは親文字を見せないので、修正だけが内側へ当たらないように
        def test_should_mask_web_novel_marks_for_the_fix_path
          src = "|沢山《たくさん》と沢山《たくさん》と《《傍点》》と|《題名》。\n"
          masked, spans = NotationGuard.mask_for_fix(src, web_novel: true)

          refute_includes masked, '沢山'
          refute_includes masked, '《'
          assert_equal src, NotationGuard.restore_masked(masked, spans), '往復で原文に戻る'
          assert_includes NotationGuard.mask_for_fix(src, web_novel: false).first, '沢山《たくさん》'
        end

        # 行の中の数式は 1 字を残す。跡形なく消すと、数式の前の空白と閉じかっこが隣り合い、
        # 原稿に無い「高さ ）」を textlint が読んでいた（改善案 #207）。ディスプレイ数式は今までどおり消す
        def test_strip_notation_should_leave_a_stand_in_for_inline_math
          src = "円柱（底の半径 $r$、高さ $2r$）を比べる。\n\n$$\nV = \\pi r^2 h\n$$\n"

          assert_equal "円柱（底の半径 〓、高さ 〓）を比べる。\n\n\n\n\n", NotationGuard.strip_notation(src)
        end

        # データ展開の行（`= 名前 | 条件`）は記法なので、解析パスでは空行にし、修正パスでは退避する。
        # `category=javascript` を `JavaScript` に直されると data/ の値と合わなくなる（改善案 #180）。
        # 地の文の `=` は query-stream の判定に合わないので読む
        def test_should_hide_data_expansion_lines_from_both_paths
          src = "前の文\n= reference_books | category=javascript\n= books\nx = books is prose\n"

          assert_equal "前の文\n\n\nx = books is prose\n", NotationGuard.strip_notation(src)

          masked, spans = NotationGuard.mask_for_fix(src)
          refute_includes masked, 'javascript'
          assert_includes masked, 'x = books is prose'
          assert_equal src, NotationGuard.restore_masked(masked, spans)
        end

        # 出典の囲みは、textlint と文体の規則には見せず、スペルチェックには残す（改善案 #196）
        def test_should_hide_references_except_for_spellcheck
          src = "前の文\n\n:::{.references}\n- J. Doe, \"Title\"\n:::\n\n後の文\n"

          refute_includes NotationGuard.strip_notation(src), 'Title'
          assert_includes NotationGuard.strip_notation(src, keep_sources: true), 'Title'
          assert_equal src.lines.size, NotationGuard.strip_notation(src).lines.size

          masked, spans = NotationGuard.mask_for_fix(src)
          refute_includes masked, 'Title', '--fix にも見せない'
          assert_equal src, NotationGuard.restore_masked(masked, spans)
        end

        # 絵本のページの区切りの行は、固定レイアウトの本でだけ、解析パスでは空行にし、修正パスでは退避する
        # （picture-book-spec.md §6）。`colophon` がスペルチェックに掛かり、`--fix` が属性の値を書き換えないように。
        # 文字の箱の行（:::{.text …}）は囲みのマーカーとしてすでに空行になる
        def test_should_hide_page_directives_only_in_fixed_layout_books
          src = <<~MD
            @page image=images/p01.jpg alt="森の入り口" title="森へ"

            :::{.text .right x=10% y=70% width=80%}
            {森|もり}の おくに
            :::

            @page colophon
            おしまい
          MD
          stripped = NotationGuard.strip_notation(src, fixed: true)

          assert_equal ['', '', '', '語の おくに', '', '', '', 'おしまい'], stripped.lines(chomp: true)
          assert_includes NotationGuard.strip_notation(src, fixed: false), 'colophon', 'リフローの本の行頭の @page は地の文'

          masked, spans = NotationGuard.mask_for_fix(src, fixed: true)
          refute_includes masked, 'images/p01.jpg'
          refute_includes masked, 'colophon'
          assert_includes masked, 'おしまい'
          assert_equal src, NotationGuard.restore_masked(masked, spans)
          assert_includes NotationGuard.mask_for_fix(src, fixed: false).first, 'colophon'
        end

        # リードの囲みの開始行と終了行だけを、目印のコメントに置き換える（改善案 #196）
        def test_should_mark_lead_containers
          src = <<~MD
            :::{.chapter-lead}
            導入です。
            :::

            ::::{.note}
            :::{.small}
            本文
            :::
            ::::

            :::{.section-lead}
            閉じの無い囲み
          MD
          marked = NotationGuard.mark_leads(NotationGuard.strip_notation(src), src)

          assert_equal ['<!-- vs-lead-start -->', '導入です。', '<!-- vs-lead-end -->'], marked.lines(chomp: true).first(3)
          assert_equal 2, marked.scan('vs-lead').size
          assert_equal src.lines.size, marked.lines.size
        end
      end
    end
  end
end
