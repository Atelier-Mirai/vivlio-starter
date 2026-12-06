# frozen_string_literal: true

# ================================================================
# Test: cli/furigana/dictionary_test.rb
# ================================================================
# テスト対象:
#   著者の振り仮名の辞書 config/furigana.yml（lib/vivlio_starter/cli/furigana/dictionary.rb）と、
#   補助辞書 MazegakiDictionary.readings（lib/vivlio_starter/cli/lint/mazegaki_dictionary.rb）
#
# 検証内容（仕様: furigana-spec.md §4.4）:
#   DC-01: 読みだけの値は割り付けて、書き込む形の値はそのまま区切りにする
#   DC-02: 書き込む形の親文字が語と合わない値・割り付けが決まらない値は nil
#   DC-03: ファイルが無ければ空の辞書。形の崩れたファイルは DictionaryError
#   DC-04: 補助辞書は 漢字表記 → 交ぜ書きの形。形が 2 つの語は両方を持ち、漢字どうしの対応は入れない
# ================================================================

require_relative '../../../test_helper'
require 'tmpdir'
require 'vivlio_starter/cli/furigana'

class TestFuriganaDictionary < Minitest::Test
  Furigana = VivlioStarter::CLI::Furigana
  Segment = Furigana::Segment

  def write_dictionary(dir, yaml)
    path = File.join(dir, 'furigana.yml')
    File.write(path, yaml)
    path
  end

  def test_should_segment_plain_readings_and_written_forms
    Dir.mktmpdir do |dir|
      dictionary = Furigana::Dictionary.load(write_dictionary(dir, <<~YAML))
        readings:
          碍子: がいし
          躊躇う: ためらう
          取り敢えず: "{取り敢|とりあ}えず"
          真琴: "｜真琴《まこと》"
        skip:
          - 私
      YAML

      assert_equal [Segment.new('碍子', 'がいし')], dictionary.segments('碍子')
      assert_equal [Segment.new('躊躇', 'ためら'), Segment.new('う', nil)], dictionary.segments('躊躇う')
      assert_equal [Segment.new('取り敢', 'とりあ'), Segment.new('えず', nil)], dictionary.segments('取り敢えず')
      assert_equal [Segment.new('真琴', 'まこと')], dictionary.segments('真琴')
      assert dictionary.skip?('私')
      refute dictionary.skip?('僕')
    end
  end

  def test_should_return_nil_for_values_that_do_not_fit_the_word
    Dir.mktmpdir do |dir|
      dictionary = Furigana::Dictionary.load(write_dictionary(dir, <<~YAML))
        readings:
          取り敢えず: "{取敢|とりあ}えず"
          食べる: のむ
      YAML

      assert_nil dictionary.segments('取り敢えず')
      assert_nil dictionary.segments('食べる')
      assert_nil dictionary.segments('辞書に無い語')
    end
  end

  def test_should_load_empty_or_reject_broken_files
    Dir.mktmpdir do |dir|
      empty = Furigana::Dictionary.load(File.join(dir, 'missing.yml'))
      assert_empty empty.readings
      assert_empty empty.skip

      broken = write_dictionary(dir, "readings:\n  - 碍子\n")
      error = assert_raises(Furigana::DictionaryError) { Furigana::Dictionary.load(broken) }
      assert_match(/readings: は「語: 読み」の形/, error.message)

      unreadable = write_dictionary(dir, "readings: [\n")
      assert_raises(Furigana::DictionaryError) { Furigana::Dictionary.load(unreadable) }
    end
  end

  def test_should_build_auxiliary_readings_from_mazegaki_dictionary
    readings = VivlioStarter::CLI::Lint::MazegakiDictionary.readings

    assert_equal ['がい子'], readings['碍子']        # GUARDED（前後の制約を外した綴り）
    assert_equal ['しきい値'], readings['閾値']
    assert_equal ['だ円'], readings['楕円']
    assert_equal %w[隠ぺい いん蔽].sort, readings['隠蔽'].sort
    assert_equal ['障がい者'], readings['障碍者'] # KANJI_CHOICE の「障害者」は読みでないので入らない
    assert(readings.values.flatten.none? { it.match?(/[()?<!=]/) }, '正規表現の制約が残っている')
  end
end
