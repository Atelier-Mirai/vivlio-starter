# frozen_string_literal: true

require 'test_helper'
require 'vivlio_starter/cli/index_markup'

module VivlioStarter
  module CLI
    # 索引マークアップの綴りの正典テスト。
    # inline-footnote-index-collision-spec.md §5 の受け入れ基準表に対応する。
    class IndexMarkupTest < Minitest::Test
      # --- phase: 索引マークアップとして拾うもの ---

      def test_should_detect_plain_and_yomi_terms
        terms = '[Ruby]と[標準入出力|ひょうじゅん]。'.scan(IndexMarkup::TERM_PATTERN).flatten

        assert_equal ['Ruby', '標準入出力|ひょうじゅん'], terms
      end

      def test_should_detect_author_marked_symbols_as_terms
        # [!] [&&] [<h1>] は著者が意図的にマークアップした語なので除外しない
        terms = '[!] 注意 [&&] [<h1>]'.scan(IndexMarkup::TERM_PATTERN).flatten

        assert_equal ['!', '&&', '<h1>'], terms
        terms.each { refute IndexMarkup.skip_term?(it), "#{it} は索引語として扱う" }
      end

      # --- phase: 他の記法が自分の構文として持つブラケット（除外対象） ---

      def test_should_not_detect_inline_footnote_as_term
        # ^ はブラケットの外側にあるため、中身を見る skip_term? では区別できない。
        # パターン側の (?<!\^) で弾く必要がある（spec §4.1）
        assert_empty '本文です^[短い補足]。'.scan(IndexMarkup::TERM_PATTERN)
      end

      def test_should_not_detect_consecutive_inline_footnotes_as_terms
        assert_empty 'A^[補足1]とB^[補足2]。'.scan(IndexMarkup::TERM_PATTERN)
      end

      def test_should_not_detect_links_or_images_as_terms
        assert_empty '[公式](https://example.com)と ![図](img.png)'.scan(IndexMarkup::TERM_PATTERN)
      end

      # 行内の属性 `[文字]{.class}`・`{color=…}`・`{background=…}` は索引語にしない（3 つのパターンとも）。
      # 行末の段落のクラス `[用語]{.text-right}`・`[用語]{.aki}` は段落の記法なので、索引語のまま読む
      def test_should_not_detect_inline_attribute_but_keep_paragraph_attribute
        line = '[傍点]{.sesame}と[漢字|かんじ]{.tcy}と[緑]{color=#3a9d5d}と[字]{background=red}と[用語]'

        assert_equal [['用語']], line.scan(IndexMarkup::TERM_PATTERN)
        assert_equal [['用語']], line.scan(IndexMarkup::TERM_ONLY_PATTERN)
        assert_empty line.scan(IndexMarkup::TERM_WITH_YOMI_PATTERN)
        assert_equal [['用語']], '右に寄せる[用語]{.text-right}'.scan(IndexMarkup::TERM_PATTERN)
        assert_equal [['用語']], '下を空ける[用語]{.aki}'.scan(IndexMarkup::TERM_PATTERN)
        assert_equal [['用語']], '小さく組む[用語]{.small}'.scan(IndexMarkup::TERM_ONLY_PATTERN)
        assert_equal [['用語']], '[用語]\{.x} は 1.x と同じに読む'.scan(IndexMarkup::TERM_PATTERN)
        assert_equal [['用語']], '[[用語]]{.red}'.scan(IndexMarkup::TERM_PATTERN), '中の [用語] は索引に載る'
      end

      # --- phase: 参照脚注は「中身」で落とす（パターンには一致する） ---

      def test_should_match_but_skip_footnote_reference
        inner = '本文です[^ref1]。'.scan(IndexMarkup::TERM_PATTERN).flatten.first

        assert_equal '^ref1', inner, 'パターンには一致する（外側では見分けられない）'
        assert IndexMarkup.skip_term?(inner), '中身が ^ で始まるので索引語にしない'
      end

      def test_should_skip_blank_terms
        assert IndexMarkup.skip_term?(nil)
        assert IndexMarkup.skip_term?('')
      end

      # --- phase: 辞書登録用の 2 パターン（読み付き / 読みなし） ---

      def test_should_split_term_and_yomi_for_dictionary
        pairs = '[標準入出力|ひょうじゅん]'.scan(IndexMarkup::TERM_WITH_YOMI_PATTERN)

        assert_equal [['標準入出力', 'ひょうじゅん']], pairs
      end

      def test_should_not_register_inline_footnote_containing_pipe
        # ^[A|B] を読み付き索引語 term=A yomi=B として辞書へ書き込んでいた（spec §3.3）
        assert_empty '読み付き^[A|B]。'.scan(IndexMarkup::TERM_WITH_YOMI_PATTERN)
      end

      def test_should_not_register_inline_footnote_as_dictionary_term
        assert_empty '本文^[この 49 ページというずれです]。'.scan(IndexMarkup::TERM_ONLY_PATTERN)
      end

      def test_term_only_pattern_should_not_double_register_yomi_form
        # 辞書登録は 2 パターンを順に当てるため、読みなし側が [用語|読み] にも
        # 一致すると同じ語が二重登録される。汎用の TERM_PATTERN を使えない理由
        assert_empty '[標準入出力|ひょうじゅん]'.scan(IndexMarkup::TERM_ONLY_PATTERN)
        refute_empty '[標準入出力|ひょうじゅん]'.scan(IndexMarkup::TERM_PATTERN)
      end

      # --- plain_text（索引タグを付けられないときの素のテキスト表現） -------

      def test_plain_text_drops_yomi
        assert_equal '引数', IndexMarkup.plain_text('引数|ひきすう')
      end

      def test_plain_text_keeps_term_without_yomi
        assert_equal '基本情報技術者', IndexMarkup.plain_text('基本情報技術者')
      end

      # `[<h1>]` を素通しすると生タグとして VFM に渡り、**本物の章見出しになる**。
      # 目次と PDF アウトラインまで汚れた（index-markup-plain-fallback-spec.md §2.2）。
      def test_plain_text_escapes_tag_shaped_term
        assert_equal '&lt;h1&gt;', IndexMarkup.plain_text('<h1>')
        assert_equal '&lt;/h1&gt;', IndexMarkup.plain_text('</h1>')
      end

      # 索引スキャナ（process_term）と同じ規則であること。片方だけ変えると、
      # 索引が有効か無効かで `&` の見え方が変わる
      def test_plain_text_escapes_ampersand_like_the_index_scanner
        assert_equal '&amp;&amp;', IndexMarkup.plain_text('&&')
        assert_equal CGI.escapeHTML('&&'), IndexMarkup.plain_text('&&')
      end

      def test_plain_text_keeps_operator_terms_readable
        assert_equal '!DOCTYPE', IndexMarkup.plain_text('!DOCTYPE')
        assert_equal '404', IndexMarkup.plain_text('404')
      end

      # --- 参照リンクとの共存（markdown-notation-collision-spec.md §3・T-1）------

      def test_link_labels_collects_definitions
        text = "[sample]: https://example.com\n  [Indented Label]: /foo \"title\"\n本文\n"
        assert_equal %w[sample indented\ label], IndexMarkup.link_labels(text)
      end

      # CommonMark はラベルの大文字小文字を区別せず、連続する空白を 1 つに畳む。
      def test_normalize_label_follows_commonmark
        assert_equal 'foo bar', IndexMarkup.normalize_label("  Foo   BAR \n")
      end

      # 脚注定義は綴りが同じだが別の記法。拾うとラベル表が汚れる。
      def test_link_labels_ignores_footnote_definition
        assert_empty IndexMarkup.link_labels("[^1]: 脚注の本体です。\n")
      end

      # 行頭のインデントは 3 つまで。4 つ以上は字下げコードブロックの領域。
      def test_link_labels_ignores_over_indented_definition
        assert_empty IndexMarkup.link_labels("    [deep]: https://example.com\n")
      end

      # `[本文][ref]` は前半も後半も索引語にしない。定義の有無を問わない
      # ——索引語を 2 つ区切りなしで並べる用途が存在しないため。
      def test_reference_link_detects_adjacent_brackets
        line = '参照リンク [完全形][undefined] です。'
        matches = matches_in(line)
        assert_equal 2, matches.size
        assert(matches.all? { IndexMarkup.reference_link?(it, []) })
      end

      # 定義済みラベルの単独形（省略参照）も索引語にしない。
      def test_reference_link_detects_shortcut_form
        match = matches_in('省略形 [sample] です。').first
        assert IndexMarkup.reference_link?(match, ['sample'])
        refute IndexMarkup.reference_link?(match, ['other'])
      end

      # 定義の無い `[基本情報技術者]` は従来どおり索引マークアップ。
      def test_reference_link_keeps_plain_index_markup
        match = matches_in('索引語 [基本情報技術者] は残ります。').first
        refute IndexMarkup.reference_link?(match, ['sample'])
      end

      # --- GFM のタスクリストとの共存（§4・T-2）------------------------------

      def test_task_list_marker_detects_list_item_head
        ['- [ ] やること', '* [x] 済んだ', '+ [X] 済んだ', '1. [ ] 番号付き', '2) [ ] 片括弧'].each do |line|
          match = matches_in(line).first
          assert IndexMarkup.task_list_marker?(match), "#{line} を見分けられません"
        end
      end

      # 行中の `[ ]` はタスクリストではない。従来どおり扱う。
      def test_task_list_marker_ignores_mid_line_brackets
        match = matches_in('行中の [ ] は索引語のままです。').first
        refute IndexMarkup.task_list_marker?(match)
      end

      # GFM はマーカーの直後に空白を求める。`- [x]済んだ` はタスクリストではない。
      def test_task_list_marker_requires_trailing_space
        refute IndexMarkup.task_list_marker?(matches_in('- [x]済んだ').first)
      end

      # 中身が空白・x・X 以外ならタスクリストではない（索引マークアップのまま）。
      def test_task_list_marker_rejects_other_states
        refute IndexMarkup.task_list_marker?(matches_in('- [g] フラグ').first)
      end

      # 消費側はこれ 1 つを見ればよい。
      def test_other_notation_covers_both_forms
        assert IndexMarkup.other_notation?(matches_in('- [ ] やること').first, [])
        assert IndexMarkup.other_notation?(matches_in('省略形 [sample] です。').first, ['sample'])
        refute IndexMarkup.other_notation?(matches_in('索引語 [基本情報技術者] です。').first, [])
      end

      # --- 本文の角かっこを記法と取り違えない（spiral-ruby で辞書が汚れた 3 例） ---

      # 区間の `[0,1)` から次の `]` までを一語にしない。ビルドの TERM_PATTERN と同じ読み方
      def test_dictionary_patterns_should_not_span_other_brackets
        line = 'Ruby の rand は [0,1)、すなわち 1.0 を返しません。半開 [0,1) か閉 [0,1] か。'

        assert_equal [['0,1']], line.scan(IndexMarkup::TERM_ONLY_PATTERN)
        assert_empty "[A\nB|よみ]".scan(IndexMarkup::TERM_WITH_YOMI_PATTERN), '行をまたがない'
        assert_equal [%w[語 よみ]], '[0,1) と [語|よみ]'.scan(IndexMarkup::TERM_WITH_YOMI_PATTERN), '区間の [ から始めない'
      end

      # 区間・座標・配列は、カンマを含む数の並びとして記法にしない
      def test_number_lists_are_not_index_terms
        ['0,1', '1, 2, 3', '-1, 1', '0.5,1'].each { assert IndexMarkup.skip_term?(it), "#{it} は数の並び" }
        ['3', 'CSS', '1, 2 章', 'x,y'].each { refute IndexMarkup.skip_term?(it), "#{it} は数の並びではない" }
      end

      # 画像の説明文の中の添字（table[4]）は本文の表記。索引語にすると画像の記法が壊れる
      def test_image_alt_brackets_are_other_notation
        alt = '![失敗関数 table[4]=3 にしたがい、[CSS] を比べる図](070-kmp-shift.svg) と [索引語]'
        found = matches_in(alt).to_h { [it[1], IndexMarkup.other_notation?(it, [])] }

        assert_equal({ '4' => true, 'CSS' => true, '索引語' => false }, found)
      end

      # --- 数式の退避（改善案 #115） ---

      # 4 種類の区切りを退避し、数式の外の印だけが照合に残る
      def test_protect_math_hides_brackets_inside_all_four_delimiters
        text = '$$5\,[\Omega]$$ \[x = [a]\] $[\text{W}]$ \([b]\) と [索引語]'

        protected_text, spans = IndexMarkup.protect_math(text)

        assert_equal ['索引語'], protected_text.scan(IndexMarkup::TERM_PATTERN).flatten
        assert_equal 4, spans.size
        assert_equal text, IndexMarkup.restore_math(protected_text, spans)
      end

      # 複数行の数式でも行数を保ち、戻せば元どおりになる
      def test_protect_math_keeps_line_count_across_display_math
        text = "前\n$$\nP = [W]\n$$\n後 [語]\n"

        protected_text, spans = IndexMarkup.protect_math(text)

        assert_equal text.count("\n"), protected_text.count("\n")
        assert_equal 5, protected_text.lines.index { it.include?('[語]') } + 1
        assert_equal text, IndexMarkup.restore_math(protected_text, spans)
      end

      # エスケープした `\$` は数式の区切りではない
      def test_protect_math_ignores_escaped_dollars
        protected_text, spans = IndexMarkup.protect_math('価格は \$5 と [索引語] と \$8 です')

        assert_empty spans
        assert_includes protected_text, '[索引語]'
      end

      private

      def matches_in(line)
        line.to_enum(:scan, IndexMarkup::TERM_PATTERN).map { Regexp.last_match }
      end
    end
  end
end
