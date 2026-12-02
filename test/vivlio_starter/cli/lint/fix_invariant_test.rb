# frozen_string_literal: true

# ================================================================
# Test: cli/lint/fix_invariant_test.rb
# ================================================================
# テスト対象:
#   vs lint --fix の不変条件——「--fix が書き換えるのは、表示で指摘した箇所だけ」。
#
# なぜ要るか:
#   解析パス（表示）と修正パス（--fix）は経路が違う。表示の段でだけ抑止していたものを
#   --fix が直す食い違いが 6 回出た（lint-false-positive-notes.md §7）。単体テストは
#   textlint を差し替えて動かすので、この種の食い違いはここでしか捕まらない。
#
# 手口:
#   記法と抑止を網羅した見本原稿（fixtures/lint_fix_invariant/before.md）に、**出荷している
#   雛形の設定**（lib/project_scaffold/config）で実物の textlint を当て、結果を期待値
#   （after.md）と突き合わせる。期待値で変わるのは 3・29・45・57 行目だけ——表示される指摘のうち
#   直してよいもの（`(2026年)` → `（2026年）`、著者の規則 `ユーザ` → `ユーザー`、正しい綴りの後ろの `ruby`、
#   活用形の「気付い」→「気づい」、形式名詞の前の「と言う」→「という」）である。
#
#   見本原稿の各行が守りを確かめるもの:
#     5 行目  disabled_rules（一つ）・trim_long_vowel の上流項目（ディレクタ・ベンダ・メンバ）
#     7 行目  ふりがな（`{沢山|たくさん}`。「沢山 => たくさん」は表示されるが直さない）
#     9 行目  相互参照のラベル（`@ruby-sample`・`@pageref:javascript-intro`）
#     11 行目 数式の中の半角かっこ・値つきの属性記法
#     13-14   次行抑止の行の数式と属性記法（復元の順序）
#     16-18   出力例の囲み（ラベル・Ruby・交ぜ書き）
#     20 行目 クラス属性 / 22-23 番号付きリストの記号
#     25 行目 〘`〙 の後ろのコード・名前の一部の小文字（ruby/ruby.wasm・javascript.info。後者は prh にも当たる）（改善案 #170）
#     27 行目 英字の語の後ろのかっこの読み（**Unicode**（ユニコード））
#     29 行目 同じ段落の 2 つ目の当たり（上流の規則は最初の 1 か所しか照合しなかった）
#     31-45   改善案 #180: 語の途中の大小（WEBrick）・git のコマンド・剰余の %・訳語に添えた原語と
#             カギかっこの文言・「の時・分」「通り道」・算用数字の「2 通り」（指摘だけ）・データ展開の行・
#             「気付く」の活用形（直す）
#     47 行目 改善案 #181: 同じ段落の 2 つの「じゃんけん」（形態素解析が頭の「じゃ」を接続詞に切る）
#     49-67   改善案 #195: 同梱の辞書と規則が正しい書き方に当たっていた 13 件。「機械がある」は指摘だけ、
#             「と言うことは」は直す（期待値で変わるのは 57 行目）、「4キロバイト」は数を残して指摘する
#     69-71   改善案 #198: 後ろに漢字が続く「の時」「な事」（時給・時価・時系列・時限・時効・事象）は指摘しない
#
# 前提:
#   textlint とプリセットが入っていない環境（CI など）では skip する。
# ================================================================

require_relative '../../../test_helper'
require 'fileutils'
require 'open3'
require 'rbconfig'
require 'tmpdir'

class TestLintFixInvariant < Minitest::Test
  REPO     = File.expand_path('../../../..', __dir__)
  FIXTURES = File.join(REPO, 'test/vivlio_starter/fixtures/lint_fix_invariant')

  def test_fix_rewrites_only_what_the_analysis_reports
    skip 'textlint が見つかりません（この検査は実物の textlint が要る）' unless textlint_available?

    Dir.mktmpdir do |dir|
      FileUtils.cp_r(File.join(REPO, 'lib/project_scaffold/config'), File.join(dir, 'config'))
      FileUtils.mkdir_p(File.join(dir, 'contents'))
      chapter = File.join(dir, 'contents', '98-fixture.md')
      FileUtils.cp(File.join(FIXTURES, 'before.md'), chapter)

      # 指摘が残るので終了コードは 1 になる（`沢山 => たくさん` は表示されるが直さない）。見ない
      _out, err, = Open3.capture3(RbConfig.ruby, '-I', File.join(REPO, 'lib'), File.join(REPO, 'bin/vs'),
                                  'lint', '98', '--fix', chdir: dir)

      assert_equal File.read(File.join(FIXTURES, 'after.md')), File.read(chapter),
                   "--fix が表示と食い違う書き換えをした（lint-false-positive-notes.md §7）\n#{err}"
    end
  end

  # 31-45 行目（改善案 #180）は、表示でも指摘しない。「2 通り」だけは指摘を残し、--fix では直さない
  def test_analysis_leaves_the_lines_of_improvement_180_alone
    skip 'textlint が見つかりません（この検査は実物の textlint が要る）' unless textlint_available?

    Dir.mktmpdir do |dir|
      FileUtils.cp_r(File.join(REPO, 'lib/project_scaffold/config'), File.join(dir, 'config'))
      FileUtils.mkdir_p(File.join(dir, 'contents'))
      FileUtils.cp(File.join(FIXTURES, 'before.md'), File.join(dir, 'contents', '98-fixture.md'))

      out, = Open3.capture3(RbConfig.ruby, '-I', File.join(REPO, 'lib'), File.join(REPO, 'bin/vs'), 'lint', '98', chdir: dir)
      labels = out.lines.grep(/件\s+\[/).map(&:strip)

      %w[WEBr git ％ パス アクティビティ のとき とおり道 JavaScript].each do |word|
        assert labels.none? { it.include?(word) }, "#{word} を含む指摘が出た:\n#{labels.join("\n")}"
      end
      assert labels.any? { it.include?('2 通り => 二通り') }, "算用数字の「2 通り」は指摘を残す:\n#{labels.join("\n")}"
      assert labels.any? { it.include?('気付い => 気づい') }, "「気付く」の活用形も指摘する:\n#{labels.join("\n")}"
      assert labels.none? { it.include?('接続詞（じゃ）') }, "「じゃんけん」を接続詞の連続と読んだ（改善案 #181）:\n#{labels.join("\n")}"
    end
  end

  # 49-67 行目（改善案 #195）。正しい書き方への指摘は出さない。残すのは、指摘だけの「機械がある」、
  # 直す「と言うことは」、数を残した「4キロバイト => 4KB」の 3 件
  def test_analysis_leaves_the_lines_of_improvement_195_alone
    skip 'textlint が見つかりません（この検査は実物の textlint が要る）' unless textlint_available?

    Dir.mktmpdir do |dir|
      FileUtils.cp_r(File.join(REPO, 'lib/project_scaffold/config'), File.join(dir, 'config'))
      FileUtils.mkdir_p(File.join(dir, 'contents'))
      FileUtils.cp(File.join(FIXTURES, 'before.md'), File.join(dir, 'contents', '98-fixture.md'))

      out, = Open3.capture3(RbConfig.ruby, '-I', File.join(REPO, 'lib'), File.join(REPO, 'bin/vs'), 'lint', '98', chdir: dir)
      labels = findings_from_line(out, 49)

      assert_equal ['[prh] と言う => という', '[prh] 機械がある => 機会がある',
                    '[spellcheck-tech-word] 4キロバイト => 4KB'], labels.sort
    end
  end

  # 改善案 #219。16 進数（`0x60`）・ポーカーの役の「フラッシュ」・「ポリモーフィズム」「ポリモルフィズム」は
  # 指摘しない。寸法の `1920x1080` と `10x20` は、今までどおり掛け算の記号を勧める
  def test_tech_word_leaves_hex_literals_flush_and_polymorphism_alone
    skip 'textlint が見つかりません（この検査は実物の textlint が要る）' unless textlint_available?

    Dir.mktmpdir do |dir|
      FileUtils.cp_r(File.join(REPO, 'lib/project_scaffold/config'), File.join(dir, 'config'))
      FileUtils.mkdir_p(File.join(dir, 'contents'))
      File.write(File.join(dir, 'contents', '98-fixture.md'), <<~MD)
        # 技術用語

        「ア」と「あ」の文字コードの差はちょうど0x60（96）で、65（16進数で0x41）に対応しています。

        画面の大きさは1920x1080で、10x20の升目に分けます。

        ストレートとフラッシュは、同じ数字が2枚もそろっていません。ストレートフラッシュは強い役です。

        この仕組みを「多態性（ポリモーフィズム）」と呼びます。ポリモルフィズムとも書きます。
      MD

      out, = Open3.capture3(RbConfig.ruby, '-I', File.join(REPO, 'lib'), File.join(REPO, 'bin/vs'), 'lint', '98', chdir: dir)
      labels = out.lines.grep(/\[spellcheck-tech-word\]/).map { it.strip.sub(/\A\d+件\s+/, '') }

      assert_equal ['[spellcheck-tech-word] 0x1 => 0×1', '[spellcheck-tech-word] 0x2 => 0×2'], labels.sort
    end
  end

  # 改善案 #196。実物の textlint で、引用・出典・リードに当たらず、地の文の本物には当たることを見る。
  # 見本の原稿（before.md）は「です・ます」が混じるので、文体の混在は別の原稿で確かめる
  def test_analysis_reads_quotes_references_and_leads_apart_from_the_body
    skip 'textlint が見つかりません（この検査は実物の textlint が要る）' unless textlint_available?

    Dir.mktmpdir do |dir|
      FileUtils.cp_r(File.join(REPO, 'lib/project_scaffold/config'), File.join(dir, 'config'))
      FileUtils.mkdir_p(File.join(dir, 'contents'))
      File.write(File.join(dir, 'contents', '98-fixture.md'), <<~MD)
        # 文の規則

        :::{.chapter-lead}
        この章では、歴史を見ていきます。読み進めてください。順にたどります。
        :::

        これは道具である。彼女は「最善を尽くします」と書いたのである。「『そうです』と言います」と答えたのである。

        ここだけ混ざっています。

        大学院に進み、そこではじめて計算機に触れた。説明書は読めなかった。そこで友人と組み立てた。

        朝に起きた。しかし、走った。しかし、転んだ。

        > 私が持っているのは、それだけなので :-(

        会社は、マイクロソフトである。

        :::{.references}
        - J. Doe, E. Roe, "Title", Journal, 2004, London, Vol. 3
        :::
      MD

      out, = Open3.capture3(RbConfig.ruby, '-I', File.join(REPO, 'lib'), File.join(REPO, 'bin/vs'), 'lint', '98', chdir: dir)
      labels = findings_from_line(out, 1).grep_v(/spellcheck\z/)

      assert_equal ['[no-doubled-conjunction] 同じ接続詞（しかし）が連続して使われています。',
                    '[no-mix-dearu-desumasu] 「ます。」が「である」の中に混在しています',
                    '[spellcheck-tech-word] マイクロソフト => Microsoft'], labels.sort
    end
  end

  private

  # 出力の「N件 [規則] 見出し」と「行: …」を組にし、from 行目以降に当たった見出しを返す
  def findings_from_line(out, from)
    label = nil
    out.lines.each_with_object([]) do |line, found|
      case line
      when /件\s+(\[.+)$/ then label = Regexp.last_match(1).strip
      when /行: (.+)$/
        Regexp.last_match(1).split(', ').map(&:to_i).select { it >= from }.each { found << label }
      end
    end
  end

  def textlint_available?
    _out, status = Open3.capture2e(ENV.fetch('VIVLIO_TEXTLINT_BIN', 'textlint'), '--version')
    status.success?
  rescue SystemCallError
    false
  end
end
