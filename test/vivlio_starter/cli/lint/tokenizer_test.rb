# frozen_string_literal: true

require_relative '../../../test_helper'
require 'vivlio_starter/cli/lint/tokenizer'

class TestTokenizer < Minitest::Test
  T = VivlioStarter::CLI::Lint::Tokenizer

  # 基本的な英単語が正しく抽出されることを確認する
  def test_basic_word_extraction
    tokens = T.tokenize("Hello world\n")
    words = tokens.map { _1[0] }
    assert_includes words, 'Hello'
    assert_includes words, 'world'
  end

  # 各トークンに正しい行番号が付与されることを確認する
  def test_line_number_tracking
    content = "first line\nsecond line\nthird line\n"
    tokens = T.tokenize(content)
    assert tokens.select { _1[1] == 1 }.map { _1[0] }.include?('first')
    assert tokens.select { _1[1] == 2 }.map { _1[0] }.include?('second')
    assert tokens.select { _1[1] == 3 }.map { _1[0] }.include?('third')
  end

  # YAMLフロントマター内の単語がスキップされることを確認する
  def test_frontmatter_skipped
    content = "---\ntitle: My Book\nauthor: Someone\n---\nHello world\n"
    words = T.tokenize(content).map { _1[0] }
    refute_includes words, 'title'
    refute_includes words, 'author'
    assert_includes words, 'Hello'
  end

  # デフォルト設定でコードブロック内の単語がスキップされることを確認する
  def test_code_fence_skipped_by_default
    content = "Normal text\n```\nwrongword typo\n```\nAfter fence\n"
    words = T.tokenize(content).map { _1[0] }
    refute_includes words, 'wrongword'
    assert_includes words, 'Normal'
    assert_includes words, 'After'
  end

  # check_code_blocks: true の場合にコードブロック内もチェックされることを確認する
  def test_code_fence_checked_when_enabled
    content = "```\nwrongword\n```\n"
    words = T.tokenize(content, check_code_blocks: true).map { _1[0] }
    assert_includes words, 'wrongword'
  end

  # 回帰(P1-4): ````markdown の中の ``` は入れ子フェンスであり、````で閉じるまで
  # コード扱い。フェンス後の本文がコード扱いに反転せず正しく検査される。
  def test_nested_longer_outer_fence_does_not_invert
    content = "before word\n````markdown\n```\ninnerword\n```\n````\nafter word\n"
    words = T.tokenize(content).map { _1[0] }
    refute_includes words, 'innerword'
    assert_includes words, 'before'
    assert_includes words, 'after'
  end

  # ~~~ フェンスもコードブロックとして除外される（従来の /^```/ では未対応だった）。
  def test_tilde_fence_skipped
    content = "text one\n~~~\ntildeword\n~~~\ntext two\n"
    words = T.tokenize(content).map { _1[0] }
    refute_includes words, 'tildeword'
    assert_includes words, 'text'
  end

  # バッククォートで囲まれたインラインコード内の単語がスキップされることを確認する
  def test_inline_code_skipped
    words = T.tokenize("Use `wrongword` here\n").map { _1[0] }
    refute_includes words, 'wrongword'
    assert_includes words, 'Use'
    assert_includes words, 'here'
  end

  # HTMLタグが除去されてタグ内容のみ抽出されることを確認する
  def test_html_tags_removed
    words = T.tokenize("Text <span class=\"foo\">hello</span> end\n").map { _1[0] }
    refute_includes words, 'span'
    assert_includes words, 'hello'
  end

  # Vivliostyle拡張記法 {.xxx} がスキップされることを確認する
  def test_vivliostyle_class_notation_skipped
    words = T.tokenize("This is {.aki} extended syntax\n").map { _1[0] }
    refute_includes words, 'aki'
    assert_includes words, 'This'
    assert_includes words, 'extended'
  end

  # 複合クラス名を持つ拡張記法 {.chapter-lead} もスキップされることを確認する
  def test_vivliostyle_chapter_lead_notation_skipped
    words = T.tokenize("paragraph {.chapter-lead} here\n").map { _1[0] }
    refute_includes words, 'chapter'
    refute_includes words, 'lead'
    assert_includes words, 'paragraph'
  end

  # <!-- no-lint --> コメントの次の行がスキップされることを確認する
  def test_vs_lint_disable_next_line_skips_next_line
    content = "good word\n<!-- no-lint -->\nbadword\nmore words\n"
    words = T.tokenize(content).map { _1[0] }
    refute_includes words, 'badword'
    assert_includes words, 'good'
    assert_includes words, 'more'
  end

  # <!-- no-lint-start --> 〜 <!-- no-lint-end --> の範囲がスキップされることを確認する
  def test_vs_lint_disable_enable_block_skipped
    content = "before\n<!-- no-lint-start -->\nbadword1\nbadword2\n<!-- no-lint-end -->\nafter\n"
    words = T.tokenize(content).map { _1[0] }
    refute_includes words, 'badword1'
    refute_includes words, 'badword2'
    assert_includes words, 'before'
    assert_includes words, 'after'
  end

  # <!-- no-lint-end --> がない場合にファイル末尾まで除外されることを確認する
  def test_vs_lint_disable_without_enable_skips_to_end
    content = "before\n<!-- no-lint-start -->\nbadword1\nbadword2\n"
    tokens = nil
    capture_io { tokens = T.tokenize(content) }
    words = tokens.map { _1[0] }
    refute_includes words, 'badword1'
    refute_includes words, 'badword2'
    assert_includes words, 'before'
  end

  # 閉じ忘れの警告は出さない。日本語校正の [unclosed-suppression] が報告する（二重に出さない）
  def test_unclosed_range_is_left_to_the_prose_check
    content = "before\n<!-- no-lint-start -->\nbadword\n"
    out, err = capture_io { T.tokenize(content) }
    assert_empty out + err
  end

  # vs-lint コメント行自体がスキップされることを確認する
  def test_vs_lint_comment_lines_themselves_skipped
    content = "<!-- no-lint-start -->\n<!-- no-lint-end -->\n<!-- no-lint -->\n"
    words = T.tokenize(content).map { _1[0] }
    assert_empty words
  end

  # コードフェンスの中のコメントは「記法の例示」であって指示ではない。
  # 校正の使い方を解説する原稿はフェンスへ書き写すので、それを本物の指示と取ると
  # 例示のつもりの 1 行がファイル末尾までの抑止になる（実測で speling が消えた）
  def test_vs_lint_comment_inside_code_fence_is_not_a_directive
    content = <<~MD
      ````markdown
      <!-- no-lint-start -->
      除外の例です。
      ````

      これは speling ミスです。
    MD

    words = T.tokenize(content).map { _1[0] }

    assert_includes words, 'speling', 'フェンスの外の本文は検査対象のまま'
  end

  # 地の文のコメントは従来どおり効く（フェンス除外で殺していないこと）
  def test_vs_lint_comment_outside_code_fence_still_works
    content = <<~MD
      ````markdown
      <!-- no-lint-start -->
      ````

      <!-- no-lint -->
      これは anthoer ですが抑止されます。
      これは mistaek なので検出されます。
    MD

    words = T.tokenize(content).map { _1[0] }

    refute_includes words, 'anthoer'
    assert_includes words, 'mistaek'
  end

  # URLが除去されてURL内の単語が誤検出されないことを確認する
  def test_url_removed
    words = T.tokenize("Visit https://example.com for details\n").map { _1[0] }
    refute_includes words, 'https'
    refute_includes words, 'example'
    assert_includes words, 'Visit'
    assert_includes words, 'for'
  end

  # URL は全角の記号の手前で終わり、その先の語は検査することを確認する
  def test_url_ends_before_full_width_symbol
    words = T.tokenize("公式（https://example.com/）の「Mistaek」を選ぶ\n").map { _1[0] }
    refute_includes words, 'example'
    assert_includes words, 'Mistaek'
  end

  # URL の中で対になった括弧は URL に含め、リンクの後の語は検査することを確認する
  def test_url_keeps_balanced_parentheses
    words = T.tokenize("[Photo](https://commons.wikimedia.org/wiki/File:Kay_(cropped).jpg)\" in Mistaek\n").map { _1[0] }
    refute_includes words, 'cropped'
    assert_includes words, 'Mistaek'
  end

  # Markdownリンクのリンクテキストは残りURLは除去されることを確認する
  def test_markdown_link_text_kept_url_removed
    words = T.tokenize("See [Ruby docs](https://ruby-lang.org) for info\n").map { _1[0] }
    assert_includes words, 'Ruby'
    assert_includes words, 'docs'
    refute_includes words, 'ruby'  # URL部分は除去済み
  end

  # 画像の代替テキストは、中のパスごと調べない（改善案 #146）
  def test_should_skip_image_alt_text
    line = '![参考画像：sources/images/haruka-winter-casual.png（冬の普段着）](illust-bridge-snow.webp)' \
           "{width=60%} Mistaek\n"
    words = T.tokenize(line).map { _1[0] }
    assert_equal ['Mistaek'], words
  end

  # 参照形の画像も代替テキストごと落とし、参照リンクのラベルは残す
  def test_should_skip_reference_image_but_keep_reference_link_label
    words = T.tokenize("![status-card-lv][card] and [Ruby docs][ruby]\n").map { _1[0] }
    assert_equal %w[and Ruby docs], words
  end

  # 画像を包むリンクは、ラベルの中の画像だけを落とす
  def test_should_keep_link_label_around_an_image
    words = T.tokenize("[![haruka-badge](badge.svg) Status page](https://example.com)\n").map { _1[0] }
    assert_equal %w[Status page], words
  end

  # ハイフン複合語が1つのトークンとして抽出されることを確認する
  def test_hyphenated_word_extracted_as_one
    words = T.tokenize("use vivlio-starter here\n").map { _1[0] }
    assert_includes words, 'vivlio-starter'
  end

  # 1文字の単語が除外され2文字以上のみ抽出されることを確認する
  def test_single_char_words_excluded
    words = T.tokenize("a b c in on\n").map { _1[0] }
    refute_includes words, 'a'
    refute_includes words, 'b'
    refute_includes words, 'c'
    assert_includes words, 'in'
    assert_includes words, 'on'
  end

  # 空文字列を渡した場合に空配列が返ることを確認する
  def test_empty_content
    assert_empty T.tokenize('')
  end

  # Markdownの見出し記号（##等）が除去されて単語のみ抽出されることを確認する
  def test_heading_prefix_removed
    words = T.tokenize("## Introduction\n").map { _1[0] }
    assert_includes words, 'Introduction'
  end

  # 相互参照ラベル @id が除外され、ラベル内の語が誤検出されないことを確認する
  def test_cross_reference_label_excluded
    words = T.tokenize("@photoelectric-table に示した値\n").map { _1[0] }
    refute_includes words, 'photoelectric-table'
    refute_includes words, 'photoelectric'
  end

  # 見出し中のラベル定義 ** タイトル @id ** でもラベルが除外されることを確認する
  def test_cross_reference_label_in_caption_excluded
    words = T.tokenize("**しきい周波数 @photoelectric-table**\n").map { _1[0] }
    refute_includes words, 'photoelectric-table'
  end

  # ページ番号つきの参照 @pageref:ラベル も 1 つの記法として除外されることを確認する
  def test_cross_reference_label_with_pageref_excluded
    words = T.tokenize("参照すると @pageref:heading-label のようになります\n").map { _1[0] }
    refute_includes words, 'heading-label'
    refute_includes words, 'pageref'
  end

  # 脚注のラベルは記法なので除外し、定義行の説明文は検査対象に残すことを確認する
  def test_footnote_label_excluded_but_definition_text_kept
    words = T.tokenize("[^folio-offset]: この値は viewer ごとに違います\n").map { _1[0] }
    refute_includes words, 'folio-offset'
    assert_includes words, 'viewer'
  end

  # 可変長のコードスパン（記法の解説）で、後続の地の文までコード扱いが外れないことを確認する
  def test_variable_length_code_span_does_not_leak
    line = "```` ```mermaid ```` のようなフェンスは `notation-implementation-guide.md` にあります\n"

    assert_empty T.tokenize(line).map { _1[0] }
  end

  # 値が URL の記法（@qr:）で、URL の中身が語として取り出されないことを確認する
  def test_directive_with_url_value_excluded
    words = T.tokenize("サンプルはこちら: @qr:https://github.com/Atelier-Mirai/vivlio-starter\n").map { _1[0] }

    assert_empty words
  end

  # メールアドレスは相互参照ラベルとして分解せず、宛先の名前として丸ごと点検しない（改善案 #171）。
  # ラベルとして読むと `@example` だけが落ち、`contact` と `.com` の断片が残る
  def test_email_address_not_treated_as_label
    words = T.tokenize("contact@example.com まで mail を送る\n").map { _1[0] }
    assert_equal %w[mail], words
  end

  # `.`・`/` で英数字どうしをつないだ名前（ファイル名・パッケージ名・ドメイン）は割らず、丸ごと点検しない。
  # 割ると拡張子が辞書にあるかの偶然で指摘が決まる（`main.py` が `py => y` になった。改善案 #171）。
  # 文末の `.` の後ろに空白が続く語と、名前の外の語は今までどおり点検する
  def test_should_skip_names_joined_by_dots_and_slashes
    words = T.tokenize("main.py と src/led.c と ruby/ruby.wasm と example.com、__init__.py を書く。Use pyhton. Then go\n")
              .map { _1[0] }

    assert_equal %w[Use pyhton Then go], words
  end

  # アクセント記号の付いた文字で単語を割らない（改善案.md #63）。全角英字や × は拾わない
  def test_accented_latin_letters_stay_in_one_word
    words = T.tokenize("CSS は Håkon Wium Lie、Poincaré と Erdős、ＡＢＣ と 2×3\n").map { _1[0] }

    assert_equal %w[CSS Håkon Wium Lie Poincaré Erdős], words
  end

  # ラテン文字拡張追加（ṛ・ṭ・ả）でも単語を割らない（改善案 #210）
  def test_latin_extended_additional_letters_stay_in_one_word
    words = T.tokenize("Vargaprakṛti と Kuṭṭaka、Qusṭā ibn Lūqā、Ngô Bảo Châu\n").map { _1[0] }

    assert_equal %w[Vargaprakṛti Kuṭṭaka Qusṭā ibn Lūqā Ngô Bảo Châu], words
  end

  # 英字に挟まれたアポストロフィと、英字に続く数字で語を割らない（改善案 #179）。
  # 引用符として使ったアポストロフィ、数字で始まる部分は今までどおり語に含めない
  def test_should_keep_apostrophes_and_digits_inside_a_word
    words = T.tokenize("It doesn't fit. It’s 'quoted' and users' files.\n").map { _1[0] }
    assert_equal %w[It doesn't fit It’s quoted and users files], words

    words = T.tokenize("MDN の「CanvasRenderingContext2D」と Float32Array と html5、3D と 2nd\n").map { _1[0] }
    assert_equal %w[MDN CanvasRenderingContext2D Float32Array html5 nd], words
  end

  # 英字が 1 字だけの型番（`Z80`・`s2`）は、1 字の語と同じく点検しない
  def test_should_skip_model_numbers_with_a_single_letter
    words = T.tokenize("Z80 と s2 と CP2102\n").map { _1[0] }

    assert_equal %w[CP2102], words
  end

  # データ展開の行（`= 名前 | 条件`）は記法なので読まない。地の文の `=` は読む（改善案 #179）
  def test_should_skip_data_expansion_lines
    content = "= reference_books | category=html-css\n= books\nx = books is prose\n"
    tokens = T.tokenize(content)

    assert_equal [%w[books 3], %w[is 3], %w[prose 3]], tokens.map { |word, line| [word, line.to_s] }
  end

  # 複数行の HTML コメント（章末の執筆メモ）の中は読まない。1 行の抑止の指示は今までどおり効く（改善案 #204）
  def test_should_skip_multiline_comments
    content = "Before\n<!--\nTohoku Tate SSS\n-->\n<!-- no-lint -->\nSkipped\nAfter\n"
    tokens = T.tokenize(content)

    assert_equal [['Before', 1], ['After', 7]], tokens
  end
end
