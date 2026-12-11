# frozen_string_literal: true

# ================================================================
# Test: cli/furigana/plan_test.rb
# ================================================================
# テスト対象:
#   出現の集め方と、書き込む出現・語ごとのまとめ（lib/vivlio_starter/cli/furigana/plan.rb）
#
# 検証内容（仕様: furigana-spec.md §2.2・§3.2）:
#   PL-01: chapter は章ごとに最初の本文の出現だけに書く。見出しの出現は初出に数えない
#   PL-02: その章に既にルビのある語は、振り済みとして書かない（2 回走らせても増えない）
#   PL-03: all はルビの無い本文の出現の全部に書く
#   PL-04: 見出し・表などの出現は 💡 の数に入り、skip の語は 3 節の名前だけになる
#   PL-05: 1 つでも 2 節の判定があれば 2 節。1 節どうしで形が違えば「読みが複数」
# ================================================================

require_relative '../../../test_helper'
require 'vivlio_starter/cli/furigana'

class TestFuriganaPlan < Minitest::Test
  Furigana = VivlioStarter::CLI::Furigana

  # 決めた語を、文の中の出るたびに候補として返す Reading の代わり。
  # words は 語 => [節, 読み]（読みが nil なら下書きの「？」）
  class FakeReading
    def initialize(words) = @words = words

    def worth_reading?(text) = text.match?(/\p{Han}/)

    def candidates(sentence)
      @words.flat_map do |word, (section, reading)|
        segments = reading ? Furigana::Aligner.align(word, reading) : Furigana::Reading.unknown_draft(word)
        starts = []
        offset = 0
        while (start = sentence.index(word, offset))
          starts << start
          offset = start + 1
        end
        starts.map { Furigana::Candidate.new(surface: word, start: it, segments:, section:, label: nil) }
      end.sort_by(&:start)
    end
  end

  def scan(words, chapters)
    scanner = Furigana::Scanner.new(FakeReading.new(words))
    chapters.flat_map { |name, text| scanner.scan(name, text) }
  end

  def test_should_write_first_body_occurrence_per_chapter
    occurrences = scan({ '碍子' => [:auto, 'がいし'] },
                       '12-a.md' => "# 碍子の話\n\n白い碍子と黒い碍子。\n", '13-b.md' => "碍子が並ぶ。\n")
    plan = Furigana::Plan.new(occurrences, repeat: 'chapter')

    word = plan.words.first
    assert_equal ['碍子'], plan.words.map(&:surface)
    assert_equal [['12-a.md', 3, 2], ['13-b.md', 1, 0]], word.writes.map { [it.chapter, it.line, it.column] }
    assert_equal 1, plan.hidden_count
  end

  def test_should_not_write_where_the_chapter_already_has_ruby
    occurrences = scan({ '碍子' => [:auto, 'がいし'] },
                       '12-a.md' => "白い碍子と{碍子|がいし}。\n", '13-b.md' => "碍子が並ぶ。\n")

    assert_equal ['13-b.md'], Furigana::Plan.new(occurrences, repeat: 'chapter').words.first.writes.map(&:chapter)
    assert_equal ['12-a.md', '13-b.md'], Furigana::Plan.new(occurrences, repeat: 'all').words.first.writes.map(&:chapter)
  end

  def test_should_list_skipped_words_without_writing
    occurrences = scan({ '私' => [:skip, nil], '碍子' => [:auto, 'がいし'] }, '12-a.md' => "私の碍子。\n")
    plan = Furigana::Plan.new(occurrences, repeat: 'chapter')

    assert_equal ['私'], plan.skipped
    assert_equal ['碍子'], plan.words.map(&:surface)
  end

  def test_should_ask_when_decisions_disagree
    reading = FakeReading.new({ '上手' => [:auto, 'じょうず'] })
    def reading.candidates(sentence)
      reading = sentence.include?('舞台') ? 'かみて' : 'じょうず'
      start = sentence.index('上手')
      [Furigana::Candidate.new(surface: '上手', start:, segments: Furigana::Aligner.align('上手', reading),
                               section: :auto, label: nil)]
    end
    scanner = Furigana::Scanner.new(reading)
    occurrences = scanner.scan('12-a.md', "上手に描く。\n舞台の上手から。\n")

    word = Furigana::Plan.new(occurrences, repeat: 'all').words.first
    assert_equal :ask, word.section
    assert_equal '読みが複数: じょうず・かみて', word.label
    assert_equal '{上手|？}', Furigana::Aligner.render(word.segments)
  end

  def test_should_reject_unknown_repeat
    assert_raises(ArgumentError) { Furigana::Plan.new([], repeat: 'page') }
  end
end
