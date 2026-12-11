# frozen_string_literal: true

# ================================================================
# Test: cli/furigana/target_test.rb
# ================================================================
# テスト対象:
#   振る字と振る語の判定（lib/vivlio_starter/cli/furigana/target.rb）
#
# 検証内容（仕様: furigana-spec.md §1.3・§1.4、furigana-level-spec.md §3.1）:
#   TG-01: gradeN は小学 N 年生以上で習う教育漢字と、教育漢字の外の字に振る。grade1 はすべての漢字に振る
#   TG-02: junior_high は教育漢字の外、high_school は常用漢字の外だけに振る
#   TG-03: 漢字でない字には振らない。「々」は直前の字として見る
#   TG-04: 知らない水準は受け付けない
#   TG-05: kindergarten はすべての漢字と片仮名だけの語に振る（grade1 は片仮名に振らない）。「ー」だけ・「ヶ」・漢字と混ざる語は片仮名の語にしない
# ================================================================

require_relative '../../../test_helper'
require 'vivlio_starter/cli/furigana'

class TestFuriganaTarget < Minitest::Test
  Target = VivlioStarter::CLI::Furigana::Target

  def test_should_choose_chars_from_the_grade_up
    grade5 = Target.new('grade5')

    refute grade5.char?('城')  # 4 年
    refute grade5.char?('賀')  # 4 年（都道府県名。2020 年度の配当表）
    assert grade5.char?('態')  # 5 年
    assert grade5.char?('換')  # 中学
    assert grade5.char?('碍')  # 常用漢字の外
    assert Target.new('grade4').char?('城')

    # grade1 は、1 年生で習う字を含め、すべての漢字に振る
    grade1 = Target.new('grade1')
    assert(%w[山 人 月 虎 換 碍].all? { grade1.char?(it) })
    refute grade1.char?('あ')
  end

  def test_should_choose_chars_outside_school_or_joyo
    junior_high = Target.new('junior_high')
    high_school = Target.new('high_school')

    refute junior_high.char?('態')
    assert junior_high.char?('換')
    refute high_school.char?('換')
    assert high_school.char?('碍')
    assert high_school.char?('閾')
  end

  def test_should_judge_words_by_their_chars
    grade4 = Target.new('grade4')

    refute grade4.char?('あ')
    refute grade4.char?('A')
    assert grade4.word?('喫茶店')
    refute grade4.word?('学校')
    assert grade4.word?('堂々')              # 堂は 5 年
    assert grade4.word?('々', '堂')          # 語が「々」で始まるとき、直前の字を見る
    refute grade4.word?('人々')
  end

  def test_should_reject_unknown_level
    assert Target.valid?('grade6')
    refute Target.valid?('grade7')
    assert_raises(ArgumentError) { Target.new('kids') }
  end

  def test_should_choose_katakana_words_only_for_kindergarten
    on = Target.new('kindergarten')
    off = Target.new('grade1')

    assert on.char?('山')
    assert on.char?('碍')

    assert on.word?('ライオン')
    assert on.word?('コーヒー')
    refute off.word?('ライオン')
    refute on.word?('ーー')
    refute on.word?('ヶ')
    assert on.word?('アメリカ人')       # 片仮名の語ではないが、人に振る（漢字の判定に任せる）
    assert on.word?('ペンギン', '何')
    assert on.katakana_word?('ガオー')
    refute off.katakana_word?('ガオー')
  end
end
