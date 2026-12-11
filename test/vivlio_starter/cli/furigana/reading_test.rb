# frozen_string_literal: true

# ================================================================
# Test: cli/furigana/reading_test.rb
# ================================================================
# テスト対象:
#   文ごとに、振る語の読みとレビューの節を決める（lib/vivlio_starter/cli/furigana/reading.rb）
#
# 検証内容（仕様: furigana-spec.md §4.1。§8.1 の足した条件を含む）:
#   RD-01: MeCab が 1 通りに読めた語は 1 節。振る字を含まない語は挙げない
#   RD-02: 著者の辞書の skip は 3 節、readings は MeCab より先に 1 語として当てる（1 節・辞書）。両方にある語は skip
#   RD-03: 補助辞書の語は、MeCab の読みが交ぜ書きの形に合えば 1 節・違えば 2 節・読めなければ 2 節
#   RD-04: 未知語・固有名詞・上位の解析で読みが割れる語・割り付けが決まらない語は 2 節
#   RD-05: 固有名詞としての別解では、読みが割れたことにしない
#   RD-06: 漢字 1 字だけの語は 2 節で、MeCab の読みを下書きにする
#   RD-07: 読みに漢字が残る語（「々」だけの語）は未知の語
#   RD-08: 実物の MeCab で、分かれてしまう語と読み違える語を補助辞書が拾う（MeCab がある環境だけ）
#   RD-09: 片仮名の語（kindergarten）は字から読みを作って 1 節（`片仮名`）。MeCab が読めない語にも振る。辞書の readings・skip が先に当たる
# ================================================================

require_relative '../../../test_helper'
require 'vivlio_starter/cli/furigana'

class TestFuriganaReading < Minitest::Test
  Furigana = VivlioStarter::CLI::Furigana

  # 決めた解析を返す MeCab の代わり。analyses は [[表層, 品詞, 細分類 1, 細分類 2, 読み], …] の並びの並び
  class FakeAnalyzer
    def initialize(*analyses) = @analyses = analyses

    def analyze(sentence)
      @analyses.map do |analysis|
        cursor = 0
        analysis.map do |surface, pos, sub1, sub2, reading|
          start = sentence.index(surface, cursor)
          cursor = start + surface.length
          features = [pos, sub1 || '一般', sub2 || '*', '*', '*', '*', surface, reading, reading].compact
          Furigana::Token.new(surface:, start:, features:)
        end
      end
    end
  end

  def reading(*analyses, level: 'grade4', dictionary: Furigana::Dictionary.empty, mazegaki: {})
    Furigana::Reading.new(target: Furigana::Target.new(level), dictionary:,
                          analyzer: FakeAnalyzer.new(*analyses), mazegaki:)
  end

  def summary(candidates)
    candidates.map { [it.surface, it.section, Furigana::Aligner.render(it.segments), it.label] }
  end

  def test_should_put_unambiguous_mecab_words_in_section_one
    # 駅・前は 2 年までに習う字なので、grade4 では「駅前」を挙げない
    analysis = [%w[駅前 名詞 一般 * エキマエ], %w[の 助詞], %w[喫茶店 名詞 一般 * キッサテン], %w[で 助詞],
                %w[躊躇う 動詞 自立 * タメラウ]]

    assert_equal [['喫茶店', :auto, '{喫茶店|きっさてん}', nil], ['躊躇う', :auto, '{躊躇|ためら}う', nil]],
                 summary(reading(analysis).candidates('駅前の喫茶店で躊躇う'))
  end

  def test_should_apply_author_dictionary_before_mecab
    dictionary = Furigana::Dictionary.new(readings: { '真琴' => 'まこと' }, skip: Set['僕'])
    # MeCab は「真琴」を「真」と「琴」に分けるが、辞書の語は 1 語として当てる
    analysis = [%w[真 名詞 固有名詞 人名 マ], %w[琴 名詞 固有名詞 人名 コト], %w[と 助詞], %w[僕 名詞 代名詞 * ボク]]

    assert_equal [['真琴', :auto, '{真琴|まこと}', '辞書'], ['僕', :skip, '', nil]],
                 summary(reading(analysis, level: 'grade1', dictionary:).candidates('真琴と僕'))

    # apply は [n] の語を skip へ足すだけなので、readings に残っていても skip を先にする（§4.1 の順）
    both = Furigana::Dictionary.new(readings: { '真琴' => 'まこと' }, skip: Set['真琴'])
    assert_equal [['真琴', :skip, '', nil]],
                 summary(reading(analysis.first(2), level: 'grade1', dictionary: both).candidates('真琴'))
  end

  def test_should_check_mecab_reading_against_auxiliary_dictionary
    mazegaki = { '碍子' => ['がい子'], '筐体' => ['きょう体'], '閾値' => ['しきい値'] }

    agreed = reading([%w[碍子 名詞 一般 * ガイシ]], mazegaki:).candidates('碍子')
    assert_equal [['碍子', :auto, '{碍子|がいし}', '補助辞書']], summary(agreed)

    # MeCab は「筐体」を「筐〈かたみ〉」と「体」に分ける。補助辞書の「きょう」に合わない
    split = reading([%w[筐 名詞 一般 * カタミ], %w[体 名詞 接尾 * タイ]], mazegaki:).candidates('筐体')
    assert_equal [['筐体', :ask, '{筐体|？}', '読みの食い違い: 補助辞書 きょう体・MeCab かたみたい']], summary(split)

    unknown = reading([%w[閾値 名詞 固有名詞 組織]], mazegaki:).candidates('閾値')
    assert_equal [['閾値', :ask, '{閾値|？}', '未知の語（補助辞書: しきい値）']], summary(unknown)
  end

  def test_should_ask_for_words_mecab_cannot_settle
    unknown = reading([%w[碍 名詞 一般]]).candidates('碍')
    person = reading([%w[真琴 名詞 固有名詞 人名 マコト]], level: 'grade1').candidates('真琴')
    place = reading([%w[霞ヶ関 名詞 固有名詞 地域 カスミガセキ]], level: 'grade1').candidates('霞ヶ関')
    # 読みが送り仮名と合わない（MeCab の読みが表層とずれた）語は、全体に当てた形を下書きにする
    taken = reading([%w[取り敢えず 副詞 一般 * トアエズ]]).candidates('取り敢えず')

    assert_equal ['碍', :ask, '{碍|？}', '未知の語'], summary(unknown).first
    assert_equal ['真琴', :ask, '{真琴|？}', '人名'], summary(person).first
    assert_equal ['霞ヶ関', :ask, '{霞ヶ関|？}', '地名'], summary(place).first
    assert_equal ['取り敢えず', :ask, '{取り敢えず|とあえず}', '割り付けが決まらない'], summary(taken).first
  end

  def test_should_ask_when_top_analyses_disagree_on_reading
    first = [%w[盗人 名詞 一般 * ヌスビト]]
    second = [%w[盗人 名詞 一般 * ヌスット]]

    assert_equal ['盗人', :ask, '{盗人|？}', '読みが複数: ぬすびと・ぬすっと'],
                 summary(reading(first, second, level: 'grade1').candidates('盗人')).first
  end

  def test_should_ignore_proper_noun_alternatives
    best = [%w[正義 名詞 一般 * セイギ]]
    person = [%w[正義 名詞 固有名詞 人名 マサヨシ]]

    assert_equal ['正義', :auto, '{正義|せいぎ}', nil],
                 summary(reading(best, person, level: 'grade4').candidates('正義')).first
  end

  def test_should_ask_for_single_kanji_words_with_mecab_draft
    candidates = reading([%w[扉 名詞 一般 * トビラ], %w[を 助詞], %w[開け 動詞 自立 * アケ]], level: 'grade1')
                 .candidates('扉を開け')

    assert_equal [['扉', :ask, '{扉|とびら}', '1 字の語'], ['開け', :auto, '{開|あ}け', nil]], summary(candidates)
  end

  def test_should_treat_repeat_mark_reading_as_unknown
    candidates = reading([%w[潺 名詞 一般], %w[々 記号 一般 * 々]], level: 'junior_high').candidates('潺々')

    assert_equal [['潺', :ask, '{潺|？}', '未知の語'], ['々', :ask, '{々|？}', '未知の語']], summary(candidates)
  end

  def test_should_catch_words_mecab_splits_or_misreads_with_real_mecab
    analyzer = Furigana::Analyzer.new
    skip 'MeCab が無い環境では実物の解析を確かめられない' unless analyzer.available?

    reader = Furigana::Reading.new(target: Furigana::Target.new('grade4'), analyzer:)
    result = reader.candidates('白い碍子と筐体と閾値。').to_h { [it.surface, [it.section, it.label]] }

    assert_equal [:auto, '補助辞書'], result['碍子']
    assert_equal :ask, result['筐体'].first
    assert_equal :ask, result['閾値'].first
  end

  def test_should_read_katakana_words_from_their_letters
    analysis = [%w[あれ 名詞 代名詞 * アレ], %w[は 助詞], %w[何 名詞 代名詞 * ナニ], %w[？ 記号],
                %w[ライオン 名詞 一般 * ライオン], %w[と 助詞], ['ガオー', '名詞', '一般', '*', nil],
                %w[と 助詞], %w[ヴァイオリン 名詞 一般 * ヴァイオリン], %w[と 助詞], %w[ページ 名詞 一般 * ページ]]
    sentence = 'あれは何？ライオンとガオーとヴァイオリンとページ'
    dictionary = Furigana::Dictionary.new(readings: { 'ヴァイオリン' => 'ばいおりん' }, skip: Set['ページ'])

    assert_equal [['何', :ask, '{何|なに}', '1 字の語'], ['ライオン', :auto, '{ライオン|らいおん}', '片仮名'], ['ガオー', :auto, '{ガオー|がおお}', '片仮名'],
                  ['ヴァイオリン', :auto, '{ヴァイオリン|ばいおりん}', '辞書'], ['ページ', :skip, '', nil]],
                 summary(reading(analysis, dictionary:, level: 'kindergarten').candidates(sentence))

    # grade1 なら、片仮名の語は挙げない（辞書にあっても）。漢字の「何」だけ
    assert_equal ['何'], summary(reading(analysis, dictionary:, level: 'grade1').candidates(sentence)).map(&:first)
  end
end
