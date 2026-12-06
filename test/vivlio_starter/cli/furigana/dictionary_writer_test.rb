# frozen_string_literal: true

# ================================================================
# Test: cli/furigana/dictionary_writer_test.rb
# ================================================================
# テスト対象:
#   著者の辞書への書き足し（lib/vivlio_starter/cli/furigana/dictionary_writer.rb）
#
# 検証内容（仕様: furigana-spec.md §2.3・§4.4）:
#   DW-01: 辞書が無ければ、見出しのコメントつきで作る。書き込む形の値は引用符で囲む
#   DW-02: 著者のコメントと並びを残し、ブロックの終わりへ足す。同じ語は置き換える
#   DW-03: 空の流れの形（skip: []）はブロックに直して足す
#   DW-04: 行を足して思った中身にならない形は、全体を書き出し直す（中身は失わない）
# ================================================================

require_relative '../../../test_helper'
require 'tmpdir'
require 'yaml'
require 'vivlio_starter/cli/furigana'

class TestFuriganaDictionaryWriter < Minitest::Test
  Furigana = VivlioStarter::CLI::Furigana

  def with_dictionary(content = nil)
    Dir.mktmpdir('vs-furigana-dict-') do |dir|
      path = File.join(dir, 'config/furigana.yml')
      if content
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, content)
      end
      yield path
    end
  end

  def test_should_create_dictionary_with_header
    with_dictionary do |path|
      Furigana::DictionaryWriter.register!(path, readings: { '取り敢えず' => '{取り敢|とりあ}えず' }, skip: ['私'])

      text = File.read(path)
      assert text.start_with?(Furigana::DictionaryWriter::HEADER)
      assert_equal({ '取り敢えず' => '{取り敢|とりあ}えず' }, Furigana::Dictionary.load(path).readings)
      assert Furigana::Dictionary.load(path).skip?('私')
    end
  end

  def test_should_keep_comments_and_replace_same_word
    original = <<~YAML
      # 私の辞書
      readings:   # 語 → 読み
        碍子: がいし   # 電柱の
        真琴: まこ
      # ここから振らない語
      skip:
        - 僕
    YAML
    with_dictionary(original) do |path|
      Furigana::DictionaryWriter.register!(path, readings: { '真琴' => 'まこと', '躊躇う' => 'ためらう' }, skip: ['私'])

      assert_equal <<~YAML, File.read(path)
        # 私の辞書
        readings:   # 語 → 読み
          碍子: がいし   # 電柱の
          真琴: まこと
          躊躇う: ためらう
        # ここから振らない語
        skip:
          - 僕
          - 私
      YAML
    end
  end

  def test_should_open_empty_flow_collection_into_block
    with_dictionary("readings: {}\nskip: []\n") do |path|
      Furigana::DictionaryWriter.register!(path, readings: { '碍子' => 'がいし' }, skip: ['私'])

      assert_equal "readings:\n  碍子: がいし\nskip:\n  - 私\n", File.read(path)
    end
  end

  def test_should_rewrite_whole_file_when_lines_cannot_be_added
    with_dictionary("readings: { 碍子: がいし }\n") do |path|
      Furigana::DictionaryWriter.register!(path, readings: { '真琴' => 'まこと' })

      dictionary = Furigana::Dictionary.load(path)
      assert_equal({ '碍子' => 'がいし', '真琴' => 'まこと' }, dictionary.readings)
      assert File.read(path).start_with?(Furigana::DictionaryWriter::HEADER)
    end
  end
end
