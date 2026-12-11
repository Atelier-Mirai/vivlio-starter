# frozen_string_literal: true

# ================================================================
# Test: cli/furigana/aligner_test.rb
# ================================================================
# テスト対象:
#   送り仮名を外に出す割り付けと、記法との行き来（lib/vivlio_starter/cli/furigana/aligner.rb）
#
# 検証内容（仕様: furigana-spec.md §4.3・§4.5）:
#   AL-01: 割り付けの表（送り仮名・熟字訓・接頭辞・踊り字・片仮名の読み）
#   AL-02: 割り付けが決まらない語は nil（読みが表層の仮名と合わない・当て方が 2 通り）
#   AL-03: vs の記法と投稿サイトの記法で書く
#   AL-04: 書き込む形を区切りに読み戻す（両方の記法・記法の無い形は nil）
#   AL-05: 片仮名の語の読みは平仮名に直し、長音「ー」を前の音の母音で書く（furigana-spec.md §9）
# ================================================================

require_relative '../../../test_helper'
require 'vivlio_starter/cli/furigana'

class TestFuriganaAligner < Minitest::Test
  Aligner = VivlioStarter::CLI::Furigana::Aligner
  Segment = VivlioStarter::CLI::Furigana::Segment

  # [表層, 読み, 書き込む形]。読みは MeCab が返す片仮名のままのものも混ぜる
  ALIGNED = [
    # 送り仮名
    %w[食べる たべる {食|た}べる],
    %w[躊躇う ためらう {躊躇|ためら}う],
    %w[美しい うつくしい {美|うつく}しい],
    %w[隠れ カクレ {隠|かく}れ],
    %w[歩き回る あるきまわる {歩|ある}き{回|まわ}る],
    %w[取り敢えず とりあえず {取|と}り{敢|あ}えず],
    %w[落ち着く おちつく {落|お}ち{着|つ}く],
    %w[書き換え かきかえ {書|か}き{換|か}え],
    %w[申し込み もうしこみ {申|もう}し{込|こ}み],
    %w[引っ越し ひっこし {引|ひ}っ{越|こ}し],
    %w[飛び込ん トビコン {飛|と}び{込|こ}ん],
    %w[気の毒 きのどく {気|き}の{毒|どく}],
    %w[横っ腹 よこっぱら {横|よこ}っ{腹|ぱら}],
    %w[消しゴム けしごむ {消|け}しゴム],
    # 漢字の並びが 1 つ（熟語・熟字訓・当て字）は並びの全体に
    %w[喫茶店 きっさてん {喫茶店|きっさてん}],
    %w[碍子 ガイシ {碍子|がいし}],
    %w[今日 きょう {今日|きょう}],
    %w[大人 おとな {大人|おとな}],
    %w[煙草 たばこ {煙草|たばこ}],
    %w[一昨日 おととい {一昨日|おととい}],
    %w[御飯 ごはん {御飯|ごはん}],
    # 仮名の接頭辞は外に出る
    %w[お茶 おちゃ お{茶|ちゃ}],
    %w[ご飯 ごはん ご{飯|はん}],
    %w[ご覧 ごらん ご{覧|らん}],
    %w[お互い おたがい お{互|たが}い],
    # 踊り字・「ヶ」は漢字として
    %w[人々 ひとびと {人々|ひとびと}],
    %w[徐々に じょじょに {徐々|じょじょ}に],
    %w[霞ヶ関 かすみがせき {霞ヶ関|かすみがせき}],
    # 連濁は語の単位の読みのまま
    %w[山越え やまごえ {山越|やまご}え],
    %w[子供 こども {子供|こども}]
  ].freeze

  def test_should_align_reading_to_each_kanji_run
    ALIGNED.each do |surface, reading, expected|
      segments = Aligner.align(surface, reading)
      refute_nil segments, "#{surface}（#{reading}）が割り付けられない"
      assert_equal expected, Aligner.render(segments), "#{surface}（#{reading}）"
    end
  end

  def test_should_refuse_when_alignment_is_not_unique
    # 読みが表層の仮名と合わない
    assert_nil Aligner.align('食べる', 'のむ')
    assert_nil Aligner.align('取り敢えず', 'とあえず')
    # 漢字が無い
    assert_nil Aligner.align('ひらがな', 'ひらがな')
    # 当て方が 2 通り（「の」が読みの中に 3 つあり、「乃」の読みが の とも のの とも取れる）
    assert_nil Aligner.align('乃の乃', 'のののの')
  end

  def test_should_render_in_web_novel_notation
    segments = Aligner.align('取り敢えず', 'とりあえず')

    assert_equal '｜取《と》り｜敢《あ》えず', Aligner.render(segments, web_novel: true)
    assert_equal '{取り敢えず|とりあえず}', Aligner.render(Aligner.whole('取り敢えず', 'トリアエズ'))
  end

  def test_should_parse_written_forms_back_to_segments
    assert_equal [Segment.new('取り敢', 'とりあ'), Segment.new('えず', nil)], Aligner.parse('{取り敢|とりあ}えず')
    assert_equal [Segment.new('躊躇', 'ためら'), Segment.new('う', nil)], Aligner.parse('｜躊躇《ためら》う')
    assert_equal [Segment.new('お', nil), Segment.new('茶', 'ちゃ')], Aligner.parse('お{茶|ちゃ}')
    assert_nil Aligner.parse('記法の無い形')
    assert_nil Aligner.parse('{閉じていない|よみ')
  end

  def test_should_write_katakana_reading_with_long_vowels
    expected = { 'ライオン' => 'らいおん', 'ケーキ' => 'けえき', 'コーヒー' => 'こおひい',
                 'キュー' => 'きゅう', 'ショー' => 'しょお', 'ヴァイオリン' => 'ゔぁいおりん',
                 'ゴール' => 'ごおる', 'ガオーー' => 'がおおお' }
    assert_equal expected, expected.keys.to_h { [it, Aligner.katakana_reading(it)] }

    # 前が母音の無い字なら「ー」のまま
    assert_equal 'らんー', Aligner.katakana_reading('ランー')
  end
end
