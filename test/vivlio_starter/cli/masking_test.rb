# frozen_string_literal: true

# ================================================================
# Test: masking_test.rb
# ================================================================
# テスト対象:
#   CLI::Masking（Markdown コード領域解釈の唯一実装）
#   - each_prose_line: コード外の行だけを行番号つきで走査
#   - strip_code: コード除去（行数維持・インライン空白化）
#   - protect_code / restore_code: 退避→復元の往復同一性
#
# 回帰ゲート:
#   入れ子フェンス（````markdown の中の ```）・~~~・include: 除外・
#   インラインコード・行番号維持を横断的に固定する。
# ================================================================

require 'test_helper'
require 'vivlio_starter/cli/masking'

module VivlioStarter
  module CLI
    class MaskingTest < Minitest::Test
      # --- each_prose_line ------------------------------------------------

      def test_each_prose_line_skips_fenced_code
        md = <<~MD
          本文A
          ```ruby
          code_line
          ```
          本文B
        MD

        prose = Masking.each_prose_line(md).map { |line, _| line.chomp }

        assert_equal %w[本文A 本文B], prose
      end

      def test_each_prose_line_preserves_line_numbers
        md = <<~MD
          本文A
          ```
          code
          ```
          本文B
        MD

        pairs = Masking.each_prose_line(md).map { |line, lineno| [lineno, line.chomp] }

        assert_equal [[1, '本文A'], [5, '本文B']], pairs
      end

      # ````markdown の中の ``` は入れ子フェンスとして閉じない（本文が誤ってコード外化しない）。
      def test_each_prose_line_handles_nested_longer_outer_fence
        md = <<~MD
          外の本文
          ````markdown
          ```
          inner_code
          ```
          ````
          後の本文
        MD

        prose = Masking.each_prose_line(md).map { |line, _| line.chomp }

        assert_equal %w[外の本文 後の本文], prose
        refute_includes prose, 'inner_code'
      end

      def test_each_prose_line_recognizes_tilde_fence
        md = <<~MD
          本文A
          ~~~
          tilde_code
          ~~~
          本文B
        MD

        prose = Masking.each_prose_line(md).map { |line, _| line.chomp }

        assert_equal %w[本文A 本文B], prose
      end

      # ```include: は単一行のインクルード指令でありフェンスではない。
      def test_each_prose_line_treats_include_directive_as_prose
        md = <<~MD
          ```include: codes/sample.rb
          後続の本文
        MD

        prose = Masking.each_prose_line(md).map { |line, _| line.chomp }

        assert_equal ['```include: codes/sample.rb', '後続の本文'], prose
      end

      def test_each_prose_line_returns_enumerator_without_block
        assert_kind_of Enumerator, Masking.each_prose_line("a\n")
      end

      # CommonMark はブロック引用の中のフェンスドコードブロックを認める。剥がさないと
      # `> ```html` が地の文になり、索引付与などがコード内へ食い込む。
      # 実測: 引用で示した AI との対話例のコードへ `<span class="index-term">` が注入された。
      def test_each_prose_line_skips_fenced_code_inside_blockquote
        md = <<~MD
          > **あなた**: 説明文。
          >
          > ```html
          > <p id="message">このテキストが赤くなるはず</p>
          > ```
          >
          > 何が問題でしょうか？
        MD

        prose = Masking.each_prose_line(md).map { |line, _| line.chomp }

        assert_equal ['> **あなた**: 説明文。', '>', '>', '> 何が問題でしょうか？'], prose
      end

      # 入れ子引用（`> >`）と、`>` の前の字下げも引用として扱う。
      def test_each_prose_line_skips_fenced_code_inside_nested_blockquote
        md = <<~MD
          > > ```ruby
          > > code_line
          > > ```
          本文
        MD

        prose = Masking.each_prose_line(md).map { |line, _| line.chomp }

        assert_equal ['本文'], prose
      end

      # 引用つきフェンスの「解説」を書いた場合。外側フェンス（コード外化してはいけない）を
      # 内側の `> ``` ` が途中で閉じてしまわないこと。開始フェンスと引用の深さが一致した
      # 行だけを閉じフェンスと認めることで担保する。
      def test_each_prose_line_does_not_let_quoted_fence_close_unquoted_fence
        md = <<~MD
          説明の前文
          ```markdown
          > 引用の中にコードを書く例
          > ```js
          > console.log("hi")
          > ```
          ```
          説明の後文
        MD

        prose = Masking.each_prose_line(md).map { |line, _| line.chomp }

        assert_equal %w[説明の前文 説明の後文], prose
      end

      # --- strip_code -----------------------------------------------------

      def test_strip_code_removes_fenced_block_keeping_line_count
        md = "本文A\n```\ncode\n```\n本文B\n"

        stripped = Masking.strip_code(md)

        refute_includes stripped, 'code'
        assert_includes stripped, '本文A'
        assert_includes stripped, '本文B'
        # 行数維持（コード行は空行に置換）
        assert_equal md.each_line.count, stripped.each_line.count
      end

      def test_strip_code_blanks_inline_code
        stripped = Masking.strip_code('設定は `config_key` を使います。')

        refute_includes stripped, 'config_key'
      end

      # 2 個以上のバッククォートで囲んだコードも外す。1 個囲みだけを見ていた頃は
      # `` `[g]` `` の中身が地の文に残り、索引の走査が `[g]` を記法と見なした（改善案 #99）
      def test_strip_code_blanks_code_spans_of_any_length
        stripped = Masking.strip_code("バッククォートで囲んで `` `[g]` `` と書く。`x` も外す。\n")

        refute_includes stripped, '[g]'
        refute_includes stripped, 'x'
        assert_includes stripped, 'と書く。'
      end

      # 地の文中のインライン ``` がフェンス対をズラさない（内外反転しない）。
      def test_strip_code_inline_triple_backtick_does_not_shift_fences
        md = <<~MD
          コードブロック（` ``` ` で囲んだ部分）は分析から除きます。

          ```
          [##########  ] 2,500 文字
          ```

          ```json
          { "exclude": [00, 90-98, 99] }
          ```
        MD

        stripped = Masking.strip_code(md)
        brackets = stripped.scan(/\[([^\]\n]+)\]/).map { it.first }

        assert_empty brackets, "コード内の [] が残っている: #{brackets.inspect}"
      end

      # --- protect_code / restore_code ------------------------------------

      def test_protect_and_restore_round_trip_identity
        text = +''
        5.times { |i| text << "段落#{i} `inline#{i}`\n\n```\ncode #{i}\n```\n\n" }
        text << "`open\n```\nfenced\n```\nclose`\n"

        protected_text, spans = Masking.protect_code(text)

        assert_equal text, Masking.restore_code(protected_text, spans)
      end

      def test_protect_code_masks_inline_and_fenced
        text = "見出し `foo`\n```\nbar\n```\n"
        protected_text, spans = Masking.protect_code(text)

        refute_includes protected_text, '`foo`'
        refute_includes protected_text, 'bar'
        assert_includes spans.values, '`foo`'
        assert(spans.values.any? { it.include?('bar') })
      end

      # 入れ子（フェンスを内包する行跨ぎインライン）でも LIFO 復元でプレースホルダが残らない。
      def test_protect_restore_lifo_for_nested_placeholders
        text = "`a\n```ruby\nx\n```\nb`\n"
        protected_text, spans = Masking.protect_code(text)

        assert_operator spans.size, :>=, 2
        restored = Masking.restore_code(protected_text, spans)

        assert_equal text, restored
        refute_match(/__VS_CODE_SPAN__\d+__/, restored)
      end

      # キーの記法の中のバッククォート（〘`〙）はコードの区切りではない（改善案 #167）。
      # 区切りと見なすと後ろのコードの開きと対になり、間の地の文がコードとして退避される
      def test_should_not_pair_backtick_inside_keycap
        text = "〘⌃〙 + 〘`〙 を押すと、`Ruby title.rb` のような命令を打てます。\n" \
               "〘Ctrl + `〙 と `x` と `y`\n"
        _protected_text, spans = Masking.protect_code(text)

        assert_equal ['`Ruby title.rb`', '`x`', '`y`'], spans.values
        assert_equal "〘⌃〙 + 〘`〙 を押すと、  のような命令を打てます。\n〘Ctrl + `〙 と   と  \n",
                     Masking.strip_inline_code(text)
      end

      # 〘 〙 をコードの中に書いた形（記法の説明）は、今までどおりコードとして退避する
      def test_should_keep_code_spans_that_contain_keycap_brackets
        text = "`〘` と `〙` で囲み、``〘`〙`` と書きます。\n"
        _protected_text, spans = Masking.protect_code(text)

        assert_equal ['`〘`', '`〙`', '``〘`〙``'], spans.values
      end

      def test_protect_code_leaves_prose_untouched
        text = 'No code spans here'
        protected_text, spans = Masking.protect_code(text)

        assert_equal text, protected_text
        assert_empty spans
      end

      # フェンス終端行の改行はプレースホルダの外に残り、後続行が同一行へ癒着しない。
      # 癒着すると `__VS_CODE_SPAN__N__:::` のようになり、行頭 `:::` を前提とする
      # コンテナ変換が閉じを見失って後続ブロックごと飲み込む（book-card 崩れの実バグ）。
      def test_protect_code_keeps_newline_after_fence_outside_placeholder
        text = ":::{.output}\n```text\ncols\n```\n:::\n"
        protected_text, spans = Masking.protect_code(text)

        assert_match(/__VS_CODE_SPAN__\d+__\n:::\n/, protected_text,
                     '閉じ ::: はプレースホルダの次の行に留まる')
        assert_equal text, Masking.restore_code(protected_text, spans), '往復同一性は保たれる'
      end

      # --- 意味論統一の回帰ゲート -----------------------------------------
      # lint / metrics / index の各経路が共有する状態機械が、入れ子フェンスを含む
      # 原稿に対し「コードとみなす行の集合」を一致させることを固定する。
      def test_code_line_set_is_consistent_across_paths
        md = <<~MD
          地の文1
          ````markdown
          ```ruby
          nested = [inner]
          ```
          ````
          地の文2 `inline`
          ~~~
          tilde
          ~~~
          地の文3
        MD

        prose_lines = Masking.each_prose_line(md).map { |_, lineno| lineno }.sort
        # strip_code の残存行（空行でない行）＝地の文行に一致するはず
        kept = []
        Masking.send(:scan_lines, md) { |_line, lineno, in_code| kept << lineno unless in_code }

        assert_equal prose_lines, kept.sort
        assert_equal [1, 7, 11], prose_lines
      end

      # --- replace_top_level_fences ---------------------------------------

      def test_replace_top_level_fences_replaces_selected_blocks_with_lineno
        md = <<~MD
          本文A
          ```mermaid
          graph LR
          ```
          本文B
          ```ruby
          code
          ```
        MD

        seen = []
        result = Masking.replace_top_level_fences(md) do |block, lineno|
          seen << [block.lines.first.strip, lineno]
          block.start_with?('```mermaid') ? '[FIGURE]' : nil
        end

        # mermaid だけ置換され、ruby は nil 戻りで原文のまま
        assert_includes result, '[FIGURE]'
        refute_includes result, '```mermaid'
        assert_includes result, "```ruby\ncode\n```"
        # 開始フェンスの行番号が yield される
        assert_equal [['```mermaid', 2], ['```ruby', 6]], seen
      end

      # ````markdown の中の ```mermaid は外側フェンスの本文であり、独立ブロックとして
      # yield されない（記法解説の作例を横取りしない）。
      def test_replace_top_level_fences_does_not_yield_nested_fences
        md = <<~MD
          ````markdown
          ```mermaid
          graph LR
          ```
          ````
        MD

        openers = []
        result = Masking.replace_top_level_fences(md) do |block, _lineno|
          openers << block.lines.first.strip
          nil
        end

        assert_equal ['````markdown'], openers
        assert_equal md, result
      end

      # 未終了フェンスは yield されず原文のまま残る（protect_code と同じ従来挙動）。
      def test_replace_top_level_fences_keeps_unterminated_fence
        md = "本文\n```mermaid\ngraph LR\n"

        yielded = 0
        result = Masking.replace_top_level_fences(md) do |_block, _lineno|
          yielded += 1
          '[FIGURE]'
        end

        assert_equal 0, yielded
        assert_equal md, result
      end

      # URL はバッククォートで終わる。インラインコードの URL が閉じのバッククォートまで取ると、
      # 行のインラインコードの対がずれる（改善案 #176）。全角の記号・対の無い `)` で止まるのは今までどおり
      def test_url_should_stop_at_a_backtick
        line = '配布元（`https://github.com/yuru7/HackGen`）と https://ja.wikipedia.org/wiki/Alan_Kay_(cropped).jpg）'

        assert_equal %w[https://github.com/yuru7/HackGen https://ja.wikipedia.org/wiki/Alan_Kay_(cropped).jpg],
                     line.scan(Masking::URL)
      end

      # --- 複数行の HTML コメント（改善案 #204） -----------------------------

      # 複数行のコメントを空白にし、行数と位置は保つ。1 行で閉じるコメント（抑止の指示）は残す
      def test_should_blank_multiline_comments_only
        md = "本文<!--\nメモ\n-->後ろ\n<!-- no-lint -->\n"

        assert_equal "本文    \n  \n   後ろ\n<!-- no-lint -->\n", Masking.blank_comment_blocks(md)
        assert_equal Set[1, 2, 3], Masking.comment_block_lines(md)
      end

      # コードの中の `<!--` はコメントの開きと見ない。書き方を説明する行の先の本文を消さない
      def test_should_ignore_comment_markers_in_code
        md = "`<!--` と書きます。\n本文\n```html\n<!--\n```\n本文\n-->\n"

        assert_equal md, Masking.blank_comment_blocks(md)
        assert_empty Masking.comment_block_lines(md)
      end
    end
  end
end
