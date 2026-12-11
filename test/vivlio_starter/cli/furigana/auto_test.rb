# frozen_string_literal: true

# ================================================================
# Test: cli/furigana/auto_test.rb
# ================================================================
# テスト対象:
#   vs furigana:auto の本体とレビューのファイル（lib/vivlio_starter/cli/furigana/auto.rb・review.rb）
#
# 検証内容（仕様: furigana-spec.md §2.3〜§2.5）:
#   AU-01: レビューのファイルを §2.3 の形で書き、原稿は変えない
#   AU-02: 投稿サイトの記法の本では、右側を ｜親文字《よみ》 で載せる
#   AU-03: 基準が無い・知らない値・MeCab が無いときは 🔴 で止め、ファイルを書かない
#   AU-04: 著者が直したレビューのファイルは上書きしない。--force で作り直す
#   AU-05: 要約値の行を消したファイルも、直したものと見る
#   AU-06: katakana: true なら片仮名の語を 1 節に載せ、案内の行と要約値の行に katakana=true を書く。true・false 以外は 🔴
# ================================================================

require_relative '../../../test_helper'
require 'tmpdir'
require 'yaml'
require 'vivlio_starter/cli/furigana'

class TestFuriganaAuto < Minitest::Test
  Furigana = VivlioStarter::CLI::Furigana

  # 決めた語だけを解析する MeCab の代わり。words は 表層 => [品詞, 細分類 1, 細分類 2, 読み]
  class FakeAnalyzer
    def initialize(words, available: true)
      @words = words
      @available = available
    end

    def available? = @available

    def analyze(sentence)
      tokens = @words.flat_map do |surface, (pos, sub1, sub2, reading)|
        start = sentence.index(surface) or next []
        [Furigana::Token.new(surface:, start:, features: [pos, sub1, sub2, '*', '*', '*', surface, reading, reading])]
      end
      [tokens.sort_by(&:start)]
    end
  end

  WORDS = {
    '喫茶店' => %w[名詞 一般 * キッサテン],
    '躊躇う' => %w[動詞 自立 * タメラウ],
    '真琴' => %w[名詞 固有名詞 人名 マコト]
  }.freeze

  def in_book(chapter = "真琴は、駅前の喫茶店で躊躇う。\n")
    Dir.mktmpdir('vs-furigana-') do |dir|
      Dir.chdir(dir) do
        FileUtils.mkdir_p(%w[config contents])
        File.write('config/catalog.yml', { 'CHAPTERS' => ['12-mori.md'] }.to_yaml)
        File.write('contents/12-mori.md', chapter)
        yield
      end
    end
  end

  def run_auto(analyzer: FakeAnalyzer.new(WORDS), **options)
    status = nil
    out, = capture_io { status = Furigana::Auto.run([], analyzer:, **options) }
    [status, out]
  end

  def test_should_write_review_file_without_touching_manuscript
    in_book do
      status, out = run_auto(level: 'grade4')

      assert_equal 0, status
      review = File.read(Furigana::Review::PATH)
      assert_includes review, "- 基準: grade4（小学 4 年以上で習う漢字を含む語に振ります）\n"
      assert_includes review, "- [f] **喫茶店** → {喫茶店|きっさてん}　1 か所（12-mori.md:1「…は、駅前の喫茶店で躊躇う。」）\n"
      assert_includes review, "- [f] **躊躇う** → {躊躇|ためら}う　1 か所（12-mori.md:1「…の喫茶店で躊躇う。」）\n"
      assert_includes review, "- [ ] **真琴** → {真琴|？}　1 か所（12-mori.md:1「真琴は、駅前の…」）`人名`\n"
      assert_match(/^<!-- vs:furigana level=grade4 repeat=chapter digest=\h{12} -->\n\z/, review)
      assert_equal "真琴は、駅前の喫茶店で躊躇う。\n", File.read('contents/12-mori.md')
      assert_includes out, '✅ _furigana_review.md を書きました（基準 grade4・範囲 chapter）'
      assert_includes out, '自動で読みを決めた語: 2 語・2 か所'
      assert_includes out, '🟡 読みを書いてほしい語が 1 語あります'
    end
  end

  def test_should_render_web_novel_notation
    in_book do
      run_auto(level: 'grade4', web_novel: true)

      review = File.read(Furigana::Review::PATH)
      assert_includes review, '→ ｜躊躇《ためら》う　'
      assert_includes review, '→ ｜真琴《？》　'
    end
  end

  def test_should_stop_without_level_or_mecab
    in_book do
      status, out = run_auto(level: nil)
      assert_equal 1, status
      assert_includes out, '🔴 振り仮名の基準が決まっていません'

      status, out = run_auto(level: 'kids')
      assert_equal 1, status
      assert_includes out, '🔴 振り仮名の基準「kids」は使えません'

      status, out = run_auto(level: 'grade4', analyzer: FakeAnalyzer.new(WORDS, available: false))
      assert_equal 1, status
      assert_includes out, 'brew install mecab mecab-ipadic'

      refute File.exist?(Furigana::Review::PATH)
    end
  end

  def test_should_keep_edited_review_file_unless_forced
    in_book do
      run_auto(level: 'grade4')
      edited = File.read(Furigana::Review::PATH).sub('- [f] **喫茶店**', '- [n] **喫茶店**')
      File.write(Furigana::Review::PATH, edited)

      status, out = run_auto(level: 'grade4')
      assert_equal 1, status
      assert_includes out, '🔴 _furigana_review.md は編集されています。上書きしませんでした'
      assert_equal edited, File.read(Furigana::Review::PATH)

      status, = run_auto(level: 'grade4', force: true)
      assert_equal 0, status
      assert_includes File.read(Furigana::Review::PATH), '- [f] **喫茶店**'
    end
  end

  def test_should_treat_review_without_footer_as_edited
    in_book do
      run_auto(level: 'grade4')
      untouched = File.read(Furigana::Review::PATH)

      refute Furigana::Review.edited?(untouched)
      assert Furigana::Review.edited?(untouched.sub(/^<!-- vs:furigana.*\n/, ''))
    end
  end

  def test_should_list_katakana_words_when_asked
    words = { 'ライオン' => %w[名詞 一般 * ライオン], 'ケーキ' => %w[名詞 一般 * ケーキ] }
    in_book("あれは何？「ライオン」\n\nケーキもあります。\n") do
      # 漢字の無い行（3 行目）も読む
      status, out = run_auto(level: 'grade4', analyzer: FakeAnalyzer.new(words), katakana: true)

      assert_equal 0, status
      review = File.read(Furigana::Review::PATH)
      assert_includes review, "- 片仮名: 片仮名だけの語にも、平仮名で振ります（長音「ー」は前の音の母音で書きます。ケーキ → けえき）\n"
      assert_includes review, "- [f] **ライオン** → {ライオン|らいおん}　1 か所（12-mori.md:1「…れは何？「ライオン」」）`片仮名`\n"
      assert_includes review, "- [f] **ケーキ** → {ケーキ|けえき}　1 か所（12-mori.md:3「ケーキもあります…」）`片仮名`\n"
      assert_match(/^<!-- vs:furigana level=grade4 repeat=chapter katakana=true digest=\h{12} -->\n\z/, review)
      assert_includes out, '（基準 grade4・範囲 chapter・片仮名にも振る）'

      status, out = run_auto(level: 'grade4', analyzer: FakeAnalyzer.new(words), katakana: false, force: true)
      assert_equal 0, status
      assert_includes out, '振り仮名を振る語はありませんでした（基準 grade4・範囲 chapter）'

      status, out = run_auto(level: 'grade4', analyzer: FakeAnalyzer.new(words), katakana: 'yes', force: true)
      assert_equal 1, status
      assert_includes out, '🔴 furigana.katakana の値「yes」は使えません'
    end
  end
end
