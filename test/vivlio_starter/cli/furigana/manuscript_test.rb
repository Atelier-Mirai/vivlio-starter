# frozen_string_literal: true

# ================================================================
# Test: cli/furigana/manuscript_test.rb
# ================================================================
# テスト対象:
#   原稿の字ごとの区分（lib/vivlio_starter/cli/furigana/manuscript.rb）
#
# 検証内容（仕様: furigana-spec.md §1.2・§2.2）:
#   MS-01: 本文は :write、見出し・表・キャプション・角括弧の中・傍点は :hidden
#   MS-02: コード・URL・数式・属性・相互参照・frontmatter・囲みの行は :never
#   MS-03: 既にあるルビ（3 つの形）は親文字だけを plain に残し :ruby にする。origins は原稿の字の位置
#   MS-04: 囲みの中の地の文は本文として書き込める
# ================================================================

require_relative '../../../test_helper'
require 'vivlio_starter/cli/furigana'

class TestFuriganaManuscript < Minitest::Test
  Manuscript = VivlioStarter::CLI::Furigana::Manuscript

  # 行の plain の字のうち、語の区分（語が plain に 1 回だけ出る前提）
  def zone(line, word)
    start = line.plain.index(word) or flunk "#{word} が「#{line.plain}」に無い"
    line.zone_of(start, start + word.length)
  end

  def line_of(text, number) = Manuscript.lines(text)[number - 1]

  def test_should_hide_headings_tables_captions_and_brackets
    text = <<~MD
      # 見出しの碍子

      本文の碍子と[角括弧の碍子](https://example.jp/)と《《傍点の碍子》》。
      ![キャプションの碍子](a.png){width=50%}
      | 表の碍子 |
    MD

    assert_equal :hidden, zone(line_of(text, 1), '碍子')
    body = line_of(text, 3)
    assert_equal :write, zone(body, '本文の碍子')
    assert_equal :hidden, zone(body, '角括弧の碍子')
    assert_equal :hidden, zone(body, '傍点の碍子')
    assert_equal :hidden, zone(line_of(text, 4), 'キャプションの碍子')
    assert_equal :hidden, zone(line_of(text, 5), '表の碍子')
  end

  def test_should_never_look_into_code_math_urls_or_attributes
    text = <<~MD
      ---
      title: 碍子
      ---
      `碍子`と$\\alpha$と https://example.jp/碍子 と[碍子]{.red}と@fig:碍子の本文。
      ```ruby
      碍子 = 1
      ```
      :::{.note}
      囲みの中の碍子
      :::
    MD

    lines = Manuscript.lines(text)
    assert(lines[0..2].all? { it.zones.all?(:never) }, 'frontmatter')
    prose = lines[3]
    assert_equal :never, zone(prose, '`碍子`')
    assert_equal :never, zone(prose, '$\\alpha$')
    assert_equal :never, zone(prose, 'https://example.jp/碍子')
    assert_equal :never, zone(prose, '{.red}')
    assert_equal :write, zone(prose, 'の本文')
    assert(lines[4..6].all? { it.zones.all?(:never) }, 'コードブロック')
    assert(lines[7].zones.all?(:never), '囲みの行')
    assert_equal :write, zone(lines[8], '囲みの中の碍子')
  end

  def test_should_collapse_existing_ruby_to_its_base
    line = line_of("駅前の{喫茶店|きっさてん}で｜躊躇《ためら》い、碍子《がいし》を見た。\n", 1)

    assert_equal '駅前の喫茶店で躊躇い、碍子を見た。', line.plain
    assert_equal :ruby, zone(line, '喫茶店')
    assert_equal :ruby, zone(line, '躊躇')
    assert_equal :ruby, zone(line, '碍子')
    assert_equal :write, zone(line, '駅前')
    # 「を見た」の「を」は原稿の何文字目か
    assert_equal line.raw.index('を見た'), line.origins[line.plain.index('を見た')]
    assert line.contiguous?(line.plain.index('を見た'), line.plain.index('を見た') + 3)
    refute line.contiguous?(line.plain.index('喫茶店で'), line.plain.index('喫茶店で') + 4)
  end
end
