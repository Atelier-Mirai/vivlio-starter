# frozen_string_literal: true

# ================================================================
# Test: cli/furigana/apply_test.rb
# ================================================================
# テスト対象:
#   vs furigana:apply の本体とレビューのファイルの読み取り
#   （lib/vivlio_starter/cli/furigana/apply.rb・review.rb の parse）
#
# 検証内容（仕様: furigana-spec.md §3）:
#   AP-01: 印と右側のとおりに書き込み、辞書に登録し、元の原稿を退避し、レビューのファイルを消す
#   AP-02: 「いいえ」なら原稿・辞書・レビューのファイルが 1 バイトも変わらない。--dry-run も同じ
#   AP-03: 書き込んだ後の auto は、1 節に何も挙げない（2 回走らせても増えない）
#   AP-04: 読みの無い語・親文字の合わない語・形の崩れた行は書き込まず、🟡 で行を示す
#   AP-05: 投稿サイトの記法の本では ｜親文字《よみ》 で書き込む
#   AP-06: 書き換えが 40 行を超えると、全部を _furigana_apply_preview.md に書く
#   AP-07: レビューのファイルが無い・MeCab が無いときは 🔴 で止める
#   AP-08: 要約値の行の katakana=true を読み、book.yml が false でも片仮名の語を書き込む。行の無い古いファイルは片仮名に振らない
# ================================================================

require_relative '../../../test_helper'
require 'stringio'
require 'tmpdir'
require 'yaml'
require 'vivlio_starter/cli/furigana'

class TestFuriganaApply < Minitest::Test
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

  CHAPTER = "真琴は、駅前の喫茶店で躊躇う。\n"

  def in_book(chapter = CHAPTER)
    Dir.mktmpdir('vs-furigana-') do |dir|
      Dir.chdir(dir) do
        FileUtils.mkdir_p(%w[config contents])
        File.write('config/catalog.yml', { 'CHAPTERS' => ['12-mori.md'] }.to_yaml)
        File.write('contents/12-mori.md', chapter)
        yield
      end
    end
  end

  def analyzer = FakeAnalyzer.new(WORDS)

  def auto(web_novel: false)
    capture_io { Furigana::Auto.run([], level: 'grade4', analyzer:, web_novel:) }
  end

  # レビューのファイルの行を書き換える（著者が直す代わり）
  def edit_review(from, to)
    text = File.read(Furigana::Review::PATH)
    assert_includes text, from
    File.write(Furigana::Review::PATH, text.sub(from, to))
  end

  def apply(answer: 'y', dry_run: false, web_novel: false, analyzer: self.analyzer)
    status = nil
    out, = capture_io do
      status = Furigana::Apply.run(dry_run:, analyzer:, web_novel:, input: StringIO.new("#{answer}\n"))
    end
    [status, out]
  end

  def test_should_write_register_back_up_and_remove_review
    in_book do
      auto
      edit_review('- [f] **喫茶店**', '- [n] **喫茶店**')
      edit_review('- [ ] **真琴** → {真琴|？}', '- [f] **真琴** → {真琴|まこと}')

      status, out = apply

      assert_equal 0, status
      assert_equal "{真琴|まこと}は、駅前の喫茶店で{躊躇|ためら}う。\n", File.read('contents/12-mori.md')
      assert_includes out, '    1: 真琴は、駅前の喫茶店で躊躇う。'
      assert_includes out, '     → {真琴|まこと}は、駅前の喫茶店で{躊躇|ためら}う。'
      assert_includes out, '❓ 1 行を書き換え、config/furigana.yml に 2 語を登録します。よろしいですか？'
      assert_match %r{✅ 1 行を書き換えました（元のファイル: \.vs-backup/furigana/\d{8}-\d{6}/）}, out

      dictionary = YAML.safe_load_file('config/furigana.yml')
      assert_equal({ '真琴' => 'まこと' }, dictionary['readings'])
      assert_equal ['喫茶店'], dictionary['skip']
      refute File.exist?(Furigana::Review::PATH)
      assert_equal [CHAPTER], Dir['.vs-backup/furigana/*/contents/12-mori.md'].map { File.read(it) }
    end
  end

  def test_should_change_nothing_when_declined_or_dry_run
    in_book do
      auto
      edit_review('- [f] **喫茶店**', '- [n] **喫茶店**')
      review = File.read(Furigana::Review::PATH)

      status, out = apply(answer: 'n')
      assert_equal 0, status
      assert_includes out, '原稿と config/furigana.yml は変えていません'

      status, out = apply(dry_run: true)
      assert_equal 0, status
      refute_includes out, '❓'
      assert_includes out, '💡 --dry-run なので、原稿と config/furigana.yml は変えていません'

      assert_equal CHAPTER, File.read('contents/12-mori.md')
      assert_equal review, File.read(Furigana::Review::PATH)
      refute File.exist?('config/furigana.yml')
      refute Dir.exist?('.vs-backup')
    end
  end

  def test_should_not_list_written_words_again
    in_book("駅前の喫茶店で躊躇う。\n\n喫茶店を出た。\n") do
      auto
      apply

      out, = auto
      assert_includes out, '✅ 振り仮名を振る語はありませんでした（基準 grade4・範囲 chapter）'
      refute File.exist?(Furigana::Review::PATH)
      assert_equal "駅前の{喫茶店|きっさてん}で{躊躇|ためら}う。\n\n喫茶店を出た。\n", File.read('contents/12-mori.md')
    end
  end

  def test_should_skip_unread_mismatched_and_malformed_lines
    in_book do
      auto
      edit_review('- [ ] **真琴** → {真琴|？}', '- [f] **真琴** → {真琴|？}')
      edit_review('- [f] **喫茶店** → {喫茶店|きっさてん}', '- [f] **喫茶店** → {喫茶|きっさ}')
      edit_review('- [f] **躊躇う** → ', '- [x] **躊躇う** → ')

      _, out = apply(answer: 'n')

      assert_match(/🟡 形の崩れた行があります（その語は書き込みません）\n +_furigana_review\.md:\d+  - \[x\] \*\*躊躇う\*\*/, out)
      assert_match(/🟡 右側の親文字が語と合わない行があります（書き込みません）\n +_furigana_review\.md:\d+  喫茶店 → \{喫茶\|きっさ\}/, out)
      assert_match(/🟡 読みが書かれていない語が 1 語あります（書き込みません）\n +_furigana_review\.md:\d+  真琴/, out)
      assert_includes out, '💡 印が [f] か [n] の語がありません。'
    end
  end

  def test_should_write_web_novel_notation
    in_book do
      auto(web_novel: true)
      apply(web_novel: true)

      assert_equal "真琴は、駅前の｜喫茶店《きっさてん》で｜躊躇《ためら》う。\n", File.read('contents/12-mori.md')
    end
  end

  def test_should_write_long_listing_to_preview_file
    in_book("駅前の喫茶店。\n" * 41) do
      auto
      edit_review('repeat=chapter', 'repeat=all')

      _, out = apply(answer: 'n')

      assert_includes out, 'contents/12-mori.md（41 行）'
      assert_includes out, '最初の 10 行:'
      assert_includes out, '💡 書き換える 41 行の全部は _furigana_apply_preview.md にあります'
      assert_equal 10, out.scan('  contents/12-mori.md:').size
      assert_equal 41, File.read(Furigana::Apply::PREVIEW_PATH).scan('→ 駅前の{喫茶店|きっさてん}。').size
    end
  end

  def test_should_stop_without_review_or_mecab
    in_book do
      status, out = apply
      assert_equal 1, status
      assert_includes out, '🔴 _furigana_review.md がありません'

      auto
      status, out = apply(analyzer: FakeAnalyzer.new(WORDS, available: false))
      assert_equal 1, status
      assert_includes out, '🔴 vs furigana:apply には MeCab が要ります'
      assert_equal CHAPTER, File.read('contents/12-mori.md')
    end
  end

  def test_should_parse_review_marks_and_footer
    content = <<~MD
      ## 1. 自動で読みを決めた語

      - [f] **喫茶店** → {喫茶店|きっさてん}　1 か所（12-mori.md:1「…」）
      - [N] **挿絵** → {挿絵|さしえ}
      - [] **躊躇う** → ｜躊躇《ためら》う 2 か所

      ## 3. 振らない語（config/furigana.yml の skip）

      - [f] **私** → {私|わたし}

      <!-- vs:furigana level=grade4 repeat=all chapters=12-mori,13-yoru digest=0123456789ab -->
    MD

    parsed = Furigana::Review.parse(content)

    assert_equal [[3, :write, '喫茶店', '{喫茶店|きっさてん}'], [4, :never, '挿絵', '{挿絵|さしえ}'],
                  [5, :hold, '躊躇う', '｜躊躇《ためら》う']],
                 parsed.entries.map { [it.line_number, it.mark, it.surface, it.form] }
    assert_empty parsed.malformed
    assert_equal ['grade4', 'all', %w[12-mori 13-yoru]], [parsed.level, parsed.repeat, parsed.chapters]
  end

  def test_should_follow_katakana_setting_in_footer
    words = { 'ライオン' => %w[名詞 一般 * ライオン] }
    in_book("あれは何？「ライオン」\n") do
      capture_io { Furigana::Auto.run([], level: 'grade4', analyzer: FakeAnalyzer.new(words), katakana: true) }
      out, = capture_io do
        Furigana::Apply.run(analyzer: FakeAnalyzer.new(words), input: StringIO.new("y\n"), katakana: false)
      end

      assert_includes out, '1 行を書き換えました'
      assert_equal "あれは何？「{ライオン|らいおん}」\n", File.read('contents/12-mori.md')
    end

    parsed = Furigana::Review.parse("<!-- vs:furigana level=grade4 repeat=all digest=0123456789ab -->\n")
    assert_equal false, parsed.katakana
    assert_nil Furigana::Review.parse("- [f] **語** → 語\n").katakana
  end
end
