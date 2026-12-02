# frozen_string_literal: true

# ================================================================
# Test: cli/lint/prose_checker_test.rb
# ================================================================
# テスト対象:
#   textlint では扱えない独自校正ルール（lib/vivlio_starter/cli/lint/prose_checker.rb）
#
# 検証内容（仕様: lint-japanese-prose-rules-spec.md §6）:
#   PC-01: 交ぜ書きを検出し、「誤 => 正」の形で示す
#   PC-02: コードブロック・インラインコードの中は検出しない
#   PC-03: --fix が交ぜ書きを置換し、コード領域と行数を保つ
#   PC-04: 誤検出を避ける制約が効く（囲んだ円／から致します／てしまい進める／行こう配る）
#   PC-05: 「A と同様に X しない」を二通りに読める対比として検出する
#   PC-06: 段落内改行で折り返した文も 1 文として読む
#   PC-07: 「のように」は検出しない（実測 10/10 が誤検出だったため対象から外した）
#   PC-08: 「少ない」を否定と取り違えない
#   PC-09: lint.disabled_rules でルール単位に切れる
#   PC-10: 辞書の修正後の語が、別の交ぜ書きとして再び指摘されない（--fix が収束する）
#   PC-11: 語の途中に強調記法が入っても対比を取りこぼさない
#   PC-12: 集約は畳むだけ（並べ替えは FindingRows。textlint の指摘と混ぜて並べるため）
#   PC-13: 和文どうしの空きなしスラッシュだけを指摘する（欧文の並列・単位・空きありの ` / `・`・` の並びの中は黙る）
#   PC-14: 康煕部首を指摘し、--fix で漢字（新字体）へ置換する
#   PC-15: 数と「つ」は漢数字、記号の個数は算用数字で書くよう指摘する（--fix しない）
#   PC-16: かっこの隣の空白を指摘する（区切り記号・強調の閉じ・記法の空白は黙る）
#   PC-17: 文末の句点の打ち忘れを指摘する（体言止め・小見出し・箇条書き・出力例は黙る）
#   PC-18: 一文の長さを和文で測る（インラインコード・丸かっこ・欧文は数えない）
#   PC-19: ふりがなの親文字は交ぜ書きとして指摘も置換もしない（読みを添えた時点で著者が字を選んでいる）
# ================================================================

require_relative '../../../test_helper'
require 'tmpdir'
require 'vivlio_starter/cli/lint/prose_checker'
require 'vivlio_starter/cli/lint/finding_rows'

class TestProseChecker < Minitest::Test
  PC = VivlioStarter::CLI::Lint::ProseChecker
  MazegakiDictionary = VivlioStarter::CLI::Lint::MazegakiDictionary

  # 原稿を一時ファイルへ書いて検査する（check はパスを受け取るため）
  def check(body, disabled_rules: [], parenthetical_max: nil, sentence_max: nil, index_terms: [], ten_max: nil)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'chapter.md')
      File.write(path, body)
      PC.check(path, disabled_rules: disabled_rules, parenthetical_max: parenthetical_max,
                     sentence_max: sentence_max, index_terms: index_terms, ten_max: ten_max)
    end
  end

  def labels(findings) = findings.map(&:label)

  # --- 交ぜ書き ---

  # PC-01: 常用漢字になった語・表外漢字の語の双方を拾い、置換先まで示す
  def test_should_detect_mazegaki_with_expected_form
    findings = check("だ円の面積を求めます。\n完ぺきな実装はぜい弱性を隠ぺいしません。\n")

    assert_includes labels(findings), 'だ円 => 楕円'
    assert_includes labels(findings), '完ぺき => 完璧'
    assert_includes labels(findings), 'ぜい弱 => 脆弱'
    assert_includes labels(findings), '隠ぺい => 隠蔽'
    assert(findings.all? { it.rule == PC::MAZEGAKI_RULE })
  end

  # 辞書のすべての語が、素の一文に置いたときに必ず拾えること。
  # 語を足すときに綴りを打ち間違えても、件数のテストでは気づけない
  def test_should_detect_every_word_in_the_dictionary
    plain = MazegakiDictionary::JOYO
            .merge(MazegakiDictionary::HYOGAI)
            .merge(MazegakiDictionary::KANJI_CHOICE)

    plain.each do |wrong, expected|
      findings = check("これは#{wrong}の例です。\n")

      assert_equal ["#{wrong} => #{expected}"], labels(findings), "#{wrong} を拾えていない"
    end
  end

  # PC-02: 記法や綴りを解説する行を壊さないため、コード領域は検査しない
  def test_should_ignore_mazegaki_inside_code
    body = <<~MD
      `だ円` という綴りを説明します。

      ```ruby
      puts 'ぜい弱'
      ```
    MD

    assert_empty check(body)
  end

  # PC-04: 短い綴りは無関係な文にたまたま含まれる。制約を外すと静かに誤検出へ戻る
  def test_should_not_flag_lookalike_phrases
    body = <<~MD
      囲んだ円の内側を塗ります。ここから致しますのでお待ちください。
      読み終えてしまい進めなくなります。あちらへ行こう配る予定です。
      予約すべき乗り換えを調べます。行くべき乗り場が分かりません。
      今日体調を崩したので休みます。今日体験した内容をまとめます。
      あちらへ行こう着いたら連絡します。この処理は動きません動作を見直します。
      とにかく乱暴な書き方です。せっかく乱れた行を直しました。
      引き損なうと聞き損じるが起きます。書き損じの紙は捨てます。
      紙を引き裂くと引き裂かれた跡が残ります。ひざ折りの姿勢をとります。
      この処理は動きません断続的に試します。せながい子が並びました。
      弟子どもを集めます。調子どもう一つでした。様子どもわからないままです。
      これは虫類ではありません。それは虫類の一種でした。
    MD

    assert_empty check(body)
  end

  # 「障がい者」の行は「障がい」にも当たる。1 箇所に 2 件並べず、長いほうを残す
  def test_should_report_only_the_longest_match_in_a_line
    assert_equal ['障がい者 => 障碍者'], labels(check("障がい者手帳を提示します。\n"))
    assert_equal ['障がい => 障碍'], labels(check("障がいのある方に配慮します。\n")), '短い語だけの行はそのまま出る'
  end

  # 「障害者 => 障碍者」は交ぜ書きではないが、同じ用字の選択として同居させている。
  # 「障害」全般へ広げると「システム障害」まで書き換わり、用字の選択でなく誤りになる
  def test_should_limit_the_kanji_choice_to_the_listed_word
    findings = check("障害者手帳を提示します。システム障害が発生し、障害物競走は中止です。\n")

    assert_equal ['障害者 => 障碍者'], labels(findings)
  end

  # 暦の語は複合語のまま持つ。「うるう」だけを登録すると「うるうる」に当たる
  def test_should_detect_calendar_words_as_compounds
    findings = check("うるう年とうるう秒を扱います。目がうるうるしています。\n")

    assert_equal ['うるう年 => 閏年', 'うるう秒 => 閏秒'], labels(findings).sort
  end

  # 制約を付けた語も、本来の用法では必ず拾えること（制約を強くしすぎると黙る）
  def test_should_still_detect_guarded_words_in_their_real_usage
    findings = check(<<~MD)
      2 のべき乗で増えます。きょう体を開けて基板を確認します。
      交渉はこう着状態です。世論をせん動する記事でした。
      かく乱攻撃で整合性のき損が起きます。疲労き裂が入りました。
      ボルトのせん断強さを求めます。日本のは虫類を調べます。
    MD

    assert_includes labels(findings), 'べき乗 => 冪乗'
    assert_includes labels(findings), 'きょう体 => 筐体'
    assert_includes labels(findings), 'こう着 => 膠着'
    assert_includes labels(findings), 'せん動 => 扇動'
    assert_includes labels(findings), 'かく乱 => 攪乱'
    assert_includes labels(findings), 'き損 => 毀損'
    assert_includes labels(findings), 'き裂 => 亀裂'
    assert_includes labels(findings), 'せん断 => 剪断'
    assert_includes labels(findings), 'は虫類 => 爬虫類'
  end

  # 同じ語に 2 つの交ぜ書きがある（新聞は「たんぱく質」、食品表示は「たん白質」）
  def test_should_detect_both_spellings_of_the_same_word
    assert_equal ['たんぱく質 => 蛋白質'], labels(check("高たんぱく質の食品です。\n"))
    assert_equal ['たん白質 => 蛋白質'], labels(check("動物性たん白質を含みます。\n"))
  end

  # PC-10: 「楕円」がまた別の語の交ぜ書きとして挙がると --fix が収束しない
  def test_should_not_flag_the_corrected_forms
    corrected = PC::MAZEGAKI.values.uniq.join('。')

    assert_empty check("#{corrected}。\n")
  end

  # --- 自動修正 ---

  # 出力例の囲み（`:::{.output}` など）の中は、指摘も修正もしない。出力例は機械が出した
  # 文字列で、実物と一字一句合っていなければならない。textlint 側は囲みを中和・退避するのに、
  # 独自校正だけが中を直していた（実測: 「だ円」→「楕円」）
  def test_should_leave_machine_data_blocks_alone
    body = <<~MD
      だ円を描きます。

      :::{.output}
      だ円を描きました（⽇時）
      :::
    MD

    assert_equal [1], check(body).map(&:line).uniq, '囲みの外だけを指摘する'

    fixed = PC.fix_kanji_lookalike(PC.fix_mazegaki(body))
    assert_includes fixed, '楕円を描きます。'
    assert_includes fixed, "だ円を描きました（⽇時）\n", '囲みの中は書き換えない'
  end

  # PC-03: 置換はするが、コード領域と行数には触れない
  def test_should_fix_mazegaki_outside_code_only
    body = <<~MD
      だ円を描きます。

      ```ruby
      puts 'だ円'
      ```

      完ぺきです。
    MD

    fixed = PC.fix_mazegaki(body)

    assert_includes fixed, '楕円を描きます。'
    assert_includes fixed, '完璧です。'
    assert_includes fixed, "puts 'だ円'", 'コードブロックの中は書き換えない'
    assert_equal body.lines.size, fixed.lines.size, '行数を変えてはならない'
  end

  # PC-19: ふりがなの親文字は指摘しない。ふりがなの外にある同じ語は指摘する
  # （指摘は行ごとにまとまるので、内と外を別の行に置いて見分ける）
  def test_should_not_flag_mazegaki_in_furigana_base
    findings = check("{子ども|こども}たちが遊びます。\n子どもの話をします。\n")

    assert_equal [2], findings.map(&:line), 'ふりがなの外の 2 行目だけを指摘する'
  end

  # PC-19: --fix も親文字を書き換えない（かつては {子ども|こども} が {子供|こども} になった）
  def test_should_not_rewrite_furigana_base
    fixed = PC.fix_mazegaki("{子ども|こども}たちと子どもの話をします。\n")

    assert_equal "{子ども|こども}たちと子供の話をします。\n", fixed
  end

  # 複数行の HTML コメント（章末の執筆メモ）の中は、どの規則でも見ない（改善案 #204）。
  # 区切り線を setext 見出しと取らず、句点の無い箇条書きを一文とみなさない。本文の指摘は今までどおり
  def test_should_not_check_inside_multiline_comments
    memo = <<~MD
      <!--
      ================================================================
      確認事項（執筆メモ。紙面には出さない）
      [ ] ベルヌーイ兄弟は1つの記事にする
      [ ] 子どもの頃の逸話は、出典を確かめてから#{'あ' * 200}書く
      -->
    MD

    assert_empty check("本文です。\n\n#{memo}"), 'メモの中は指摘しない'
    assert_equal [3], check("本文です。\n\n子どもの話をします。\n\n#{memo}").map(&:line),
                 '本文の指摘は残り、行番号も変わらない'
  end

  # --fix もコメントの中を書き換えない。`<!--` と `-->` の行も直さない（行の単位で外す）
  def test_should_not_fix_inside_multiline_comments
    body = "子どもの話をします。\n<!--\n子どもの頃のメモ\n-->\n"

    assert_equal "子供の話をします。\n<!--\n子どもの頃のメモ\n-->\n", PC.fix_mazegaki(body)
  end

  # 直すものが無ければ 1 文字も変えない（原稿の mtime を無用に動かさないため）
  def test_should_leave_clean_text_untouched
    body = "楕円の面積を求めます。\n"

    assert_equal body, PC.fix_mazegaki(body)
  end

  # --- 二通りに読める対比 ---

  # PC-05: 比較の格助詞「と」を伴う形は、否定がどちらに係るか読めない
  def test_should_detect_ambiguous_comparison
    findings = check("Ractor はスレッドと同様にメモリを共有しない。\n")

    assert_equal 1, findings.size
    assert_equal PC::AMBIGUOUS_RULE, findings.first.rule
    assert_includes findings.first.label, 'と同様に'
    assert_equal 1, findings.first.line
  end

  # 人物の言葉は見ない。引用（`>`）とカギかっこの中は、書き手が言い換えられない（改善案 #211）
  def test_should_not_flag_ambiguous_comparison_in_quotations
    quote = "> だが、あれと同じような頭は、百年たっても生まれないかもしれない。\n"
    speech = "ラグランジュは「あれと同じような頭は。百年たっても生まれない」と嘆いた。\n"

    assert_empty check(quote).select { it.rule == PC::AMBIGUOUS_RULE }
    assert_empty check(speech).select { it.rule == PC::AMBIGUOUS_RULE }, 'かっこの中の句点で文が分かれても外す'
    assert_equal [1], check("A は B と同じように速くない。\n").select { it.rule == PC::AMBIGUOUS_RULE }.map(&:line)
  end

  # 除外リストは、比較から否定までを覆う言い回しのときだけ効く。語句一つ（`と同じような`）では消えない
  def test_should_allow_ambiguous_comparison_only_with_the_whole_construction
    line = "だが、あれと同じような頭は、百年たっても生まれないかもしれない。\n"
    whole = [/#{Regexp.escape('あれと同じような頭は、百年たっても生まれない')}/]

    assert_empty check_with_allowlist(line, whole).select { it.rule == PC::AMBIGUOUS_RULE }
    refute_empty check_with_allowlist(line, [/と同じような/]).select { it.rule == PC::AMBIGUOUS_RULE }
  end

  # PC-11: `スレッド**と同様**に` は生の行では `と同様*` になって COMPARISON を
  # すり抜けていた。交ぜ書きと同じ穴で、こちらは取りこぼしだけが出る
  # （比較の型は構文なので、記号が紛れても誤検出は生まれない）。
  def test_should_detect_comparison_split_by_emphasis
    ['Ractor はスレッド**と同様**にメモリを共有しない。',
     'Ractor はスレッドと**同様に**メモリを共有しない。',
     'Ractor はスレッドと同じ**ように**共有しない。'].each do |body|
      findings = check("#{body}\n")

      assert_equal 1, findings.size, body
      assert_equal PC::AMBIGUOUS_RULE, findings.first.rule
      assert_equal 1, findings.first.line
    end
  end

  # PC-11: 記法を外しても段落内の位置と行番号の対応は崩れない。
  def test_should_keep_line_numbers_when_emphasis_is_stripped
    findings = check("前置きの行です。\n\nRactor はスレッド**と同様**に共有しない。\n")

    assert_equal 1, findings.size
    assert_equal 3, findings.first.line
  end

  # PC-06: 本書の原稿は 1 文が複数行にまたがる。行で切ると取りこぼす
  def test_should_read_across_soft_wrapped_lines
    body = "Ractor はスレッドと同じように\nメモリを共有しない。\n"

    findings = check(body)

    assert_equal 1, findings.size
    assert_equal 1, findings.first.line, '文の始まった行を指すこと'
  end

  # PC-07: 「のように」は例示・限定・様態に広く使われる。比較だけを切り出せない
  def test_should_not_flag_example_style_expressions
    body = <<~MD
      次のように書いても動作しない場合があります。
      `@titlepage` のように文字が続く場合は展開されません。
      金のように仕事関数が大きい金属では電子が飛び出しません。
    MD

    assert_empty check(body)
  end

  # 箇条書きの項目は独立している。連結すると、隣り合うだけの行で「比較 → 否定」が
  # 成立する（実測 5 件。比較表現を持たない行が前の項目の「と同様の」と繋がっていた）
  def test_should_not_join_separate_list_items
    body = <<~MD
      - 主要参照は先頭の章と同様の書式で書きます
      - 複数章はカンマ区切りで、行数の上限はありません
    MD

    assert_empty check(body)
  end

  # 表も同じ。1 行の中で隣り合うだけのセルを 1 文として読んではいけない
  def test_should_not_join_separate_table_cells
    body = "| EPUB も画像化 | Kindle と同じく PDF を切り出す | 文字が選択できず、拡大で劣化する |\n"

    assert_empty check(body)
  end

  # PC-08: 「少ない」「違いない」は「ない」で終わるが否定ではない
  def test_should_not_treat_adjectives_as_negation
    body = "Ruby と同様に書ける言語は少ない。\n設定は他と同じように動くに違いない。\n"

    assert_empty check(body)
  end

  # 比較が否定より後ろにある場合は対象外（順序が意味を決める）
  def test_should_require_negation_after_the_comparison
    assert_empty check("共有しないことは、スレッドと同様に扱える理由である。\n")
  end

  # --- 無効化 ---

  # 校正について書いた章は自らの例文が指摘される。textlint と同じコメントで抑止できること
  def test_should_honour_vs_lint_disable_comments
    body = <<~MD
      <!-- no-lint -->
      だ円は交ぜ書きです。
      完ぺきは交ぜ書きです。

      <!-- no-lint-start -->
      Ractor はスレッドと同様に共有しない。
      ばん回もここでは指摘されません。
      <!-- no-lint-end -->
    MD

    assert_equal ['完ぺき => 完璧'], labels(check(body))
  end

  # フェンスの中のコメントは記法の例示であって指示ではない
  def test_should_not_treat_comments_inside_code_fences_as_directives
    body = <<~MD
      ````markdown
      <!-- no-lint-start -->
      ````

      だ円を描きます。
    MD

    assert_equal ['だ円 => 楕円'], labels(check(body))
  end

  # 抑止した行は --fix の置換対象からも外れる（指摘しないものを直すのは筋が通らない）
  def test_should_not_fix_disabled_lines
    body = "<!-- no-lint -->\nだ円は交ぜ書きです。\n完ぺきです。\n"

    fixed = PC.fix_mazegaki(body)

    assert_includes fixed, 'だ円は交ぜ書きです。'
    assert_includes fixed, '完璧です。'
  end

  # PC-09: 「表外漢字は開く」方針の著者は交ぜ書きの指摘だけを切りたい
  def test_should_honour_disabled_rules
    body = "だ円について、Ractor はスレッドと同様に共有しない。\n"

    assert(check(body, disabled_rules: ['mazegaki']).all? { it.rule == PC::AMBIGUOUS_RULE })
    assert(check(body, disabled_rules: ['ambiguous-comparison']).all? { it.rule == PC::MAZEGAKI_RULE })
    assert_empty check(body, disabled_rules: %w[mazegaki ambiguous-comparison])
  end

  # --- 除外リスト ---

  # 語単位で黙らせる窓口は config/textlint_allowlist.yml に一本化されている。
  # 辞書は gem 側にあり著者が触れないので、この道が無いと語ごとの拒否ができない
  def test_should_silence_words_listed_in_the_allowlist
    Dir.mktmpdir do |dir|
      list = File.join(dir, 'allow.yml')
      File.write(list, ['かぎ括弧', '/ひな(型|形)/'].to_yaml)
      allowlist = PC.allowlist_from(list)
      path = File.join(dir, 'chapter.md')
      File.write(path, "かぎ括弧とひな型とだ円を使います。\n")

      labels = PC.check(path, allowlist: allowlist).map(&:label)

      assert_equal ['だ円 => 楕円'], labels, '除外した語以外は残ること'
    end
  end

  # 黙らせた語を --fix が書き換えては、著者から見て最も分かりにくい壊れ方になる
  def test_should_not_fix_words_listed_in_the_allowlist
    Dir.mktmpdir do |dir|
      list = File.join(dir, 'allow.yml')
      File.write(list, ['かぎ括弧'].to_yaml)

      fixed = PC.fix_mazegaki("かぎ括弧とだ円を使います。\n", PC.allowlist_from(list))

      assert_equal "かぎ括弧と楕円を使います。\n", fixed
    end
  end

  # 部分一致で黙らせると、「括弧」の 1 行が「かぎ括弧」の指摘まで消してしまう。
  # 本書の除外リストには実際に「括弧」がある（「括弧 => カッコ」を止めるためのもの）
  def test_should_require_the_allowlist_entry_to_cover_the_whole_word
    Dir.mktmpdir do |dir|
      list = File.join(dir, 'allow.yml')
      File.write(list, ['括弧'].to_yaml)
      path = File.join(dir, 'chapter.md')
      File.write(path, "かぎ括弧を使います。\n")

      labels = PC.check(path, allowlist: PC.allowlist_from(list)).map(&:label)

      assert_equal ['かぎ括弧 => 鉤括弧'], labels
    end
  end

  # allowlist の 1 行から、本文を検査する。語句を指摘する規則は allowlist で許可できる
  def check_allowing(body, entries, index_terms: [])
    Dir.mktmpdir do |dir|
      list = File.join(dir, 'allow.yml')
      File.write(list, entries.to_yaml)
      path = File.join(dir, 'chapter.md')
      File.write(path, body)
      PC.check(path, allowlist: PC.allowlist_from(list), index_terms: index_terms)
    end
  end

  # 指摘より長い語句でも、指摘の範囲を覆えば許可する（textlint の allowlist と同じ判定）
  def test_should_allow_a_longer_phrase_that_covers_the_finding
    assert_empty check_allowing("だ円形の窓です。\n", ['だ円形'])
    assert_equal ['だ円 => 楕円'], check_allowing("だ円形とだ円の窓です。\n", ['だ円形']).map(&:label),
                 '覆っていない別の箇所は指摘する'
  end

  # 語句を指摘する規則は、どれも同じ判定で許可できる
  def test_should_allow_phrases_for_every_phrase_rule
    cases = {
      PC::SLASH_RULE => ["前書き/後書きを付けます。\n", '前書き/後書き'],
      PC::KANSUJI_COUNTER_RULE => ["手順は 2 つです。\n", '2 つ'],
      PC::WEAK_PHRASE_RULE => ["雨になるかもしれません。\n", 'かもしれません'],
      PC::KANJI_LOOKALIKE_RULE => ["⽇本の本です。\n", '⽇本'],
      PC::AFFIX_SPACING_RULE => ["EPUB用の設定です。\n", 'EPUB用'],
      PC::HIRAGANA_SPACING_RULE => ["IDの一覧です。\n", 'IDの']
    }
    cases.each do |rule, (body, entry)|
      refute_empty check_allowing(body, []).select { it.rule == rule }, "#{rule}: allowlist が空なら指摘する"
      assert_empty check_allowing(body, [entry]).select { it.rule == rule }, "#{rule}: #{entry} で許可できる"
    end
    assert_empty check_allowing("Type3 フォントを使います。\n", ['Type3 フォント'], index_terms: ['Type 3 フォント'])
  end

  # 文や記法を見る規則は、文の中の語句を許可しても消えない（その語句を含む文の組み立ての指摘なので）
  def test_should_not_allow_sentence_rules_by_a_phrase
    findings = check_allowing("この節で説明する\n", ['説明する'])
    assert_equal [PC::MISSING_PERIOD_RULE], findings.map(&:rule)
  end

  # 許可した語句は --fix でも書き換えない（表示と --fix を食い違わせない）
  def test_should_not_fix_allowed_phrases
    Dir.mktmpdir do |dir|
      list = File.join(dir, 'allow.yml')
      File.write(list, ['EPUB用', '⽇本', 'Type3 フォント', 'IDの', 'だ円形'].to_yaml)
      allowlist = PC.allowlist_from(list)

      assert_equal "EPUB用とPDF 用です。\n", PC.fix_affix_spacing("EPUB用とPDF用です。\n", allowlist)
      assert_equal "IDの値と ID が\n", PC.fix_hiragana_spacing("IDの値とIDが\n", allowlist)
      assert_equal "⽇本と日の出\n", PC.fix_kanji_lookalike("⽇本と⽇の出\n", allowlist)
      assert_equal "Type3 フォントと\n", PC.fix_index_term_spacing("Type3 フォントと\n", ['Type 3 フォント'], allowlist)
      assert_equal "だ円形と楕円\n", PC.fix_mazegaki("だ円形とだ円\n", allowlist)
    end
  end

  # 除外リストが無い・壊れていても検査は続く（校正が止まるほうが困る）
  def test_should_tolerate_a_missing_allowlist
    assert_empty PC.allowlist_from(nil)
    assert_empty PC.allowlist_from('/nonexistent/allow.yml')
  end

  # --- 記法の取り違え（markdown-notation-collision-spec.md §6・§7）---

  # 表の見出しの「幅 [mm]」は単位の表記で、索引の記法として扱わない（ビルドも本文に残す）。
  # 以前の stray-index-markup は「索引に載る」前提で指摘していたが、改善案 #99 で外した
  def test_should_not_report_short_ascii_brackets
    assert_empty check("幅 [mm] と解像度 [px] を書きます。\n")
  end

  # L-2: 字下げコードブロックはブロックの先頭 1 行だけ指摘する。
  def test_should_report_indented_code_block_once_per_block
    findings = check("段落です。\n\n    1 行目のコード\n    2 行目のコード\n\n次の段落。\n")

    assert_equal ['indented-code-block'], findings.map(&:rule)
    assert_equal 3, findings.first.line
    assert_match(/フェンスで囲んでください/, findings.first.label)
  end

  # リストの続きは指摘しない。空行を挟んでもリスト項目の一部でありうる。
  def test_should_not_report_indented_lines_inside_a_list
    assert_empty check("- 親の項目\n\n    リストの続きです。\n")
    assert_empty check("- 親の項目\n    - 子の項目\n")
  end

  # 実行結果の囲みの中の字下げは、書き写した結果の一部（Ruby のエラーの `^^^^` の行・改善案 #153）
  def test_should_not_report_indented_lines_inside_output_boxes
    error = "$ ruby check.rb\n/Users/mirai/rpg/characters.rb:161:in 'Hero#buy': undefined method '[]' for nil (NoMethodError)\n\n" \
            "    price = ITEMS[id][:price]\n                     ^^^^^^^^\n\tfrom check.rb:113:in '<main>'\n"
    %w[terminal output].each do |box|
      findings = check("段落です。\n\n:::{.#{box}}\n#{error}:::\n")
      refute_includes findings.map(&:rule), 'indented-code-block', box
    end
    assert_equal ['indented-code-block'], check("段落です。\n\n    price = ITEMS[id][:price]\n").map(&:rule), '囲みの外は今までどおり'
  end

  # L-3: 直前に文が続く `---` / `===` は改ページではなく見出しになる。
  def test_should_report_setext_underline_after_a_paragraph
    findings = check("本文の途中です\n---\n\n見出しにしたい\n===\n")

    assert_equal %w[setext-heading setext-heading], findings.map(&:rule)
    assert_match(/第 2 レベルの見出しになります/, findings.first.label)
    assert_match(/第 1 レベルの見出しになります/, findings.last.label)
  end

  # `===` は空行を挟んでも改ページにならない。改ページの書き方として `---` を示す
  def test_should_suggest_dashes_for_a_pagebreak_after_equals_underline
    finding = check("見出しにしたい\n===\n").first

    assert_match(/前後に空行を置いて --- と書く/, finding.label)
    refute_match(/改ページではなく/, finding.label)
  end

  # 前を空行で挟んだ `---` は正しい改ページ。叩いてはいけない。
  def test_should_not_report_a_proper_pagebreak
    assert_empty check("段落です。\n\n---\n\n次の段落。\n")
  end

  # 章番号はファイルごとに振られるので、2 つ目の `#` は新しい章にならない。
  # 1 つ目の場所を添えて、2 つ目以降を指摘する
  def test_should_report_second_chapter_heading_in_one_file
    findings = check("# git について\n\n## 基本\n\n---\n\n# github について\n\n## 基本\n")
                 .select { it.rule == 'multiple-chapter-headings' }

    assert_equal [7], findings.map(&:line)
    assert_match(/1 つ目は 1 行目の「git について」/, findings.first.label)
  end

  # コードの中のシェルのコメント・フロントマターの YAML コメント・## 以下は章見出しではない
  def test_should_not_report_hash_lines_that_are_not_chapter_headings
    body = "---\ntitle: 資料\n# 下書き\n---\n# 章\n\n## 節\n\n```bash\n# コメント\n```\n\n#タグ\n"

    assert_empty(check(body).select { it.rule == 'multiple-chapter-headings' })
  end

  # 2 ルールとも lint.disabled_rules で黙る。
  def test_should_respect_disabled_rules_for_notation_findings
    body = "本文です。\n\n    字下げコード\n\n本文の途中\n---\n"
    rules = %w[indented-code-block setext-heading]

    refute_empty check(body)
    assert_empty check(body, disabled_rules: rules)
  end

  # --- 和文どうしの並列スラッシュ（PC-13）---

  # 和文どうしを空きなしのスラッシュで並べたら指摘する。片側だけ空いた形も詰まって見えるので拾う
  def test_should_report_slash_between_japanese
    ['有効/無効', '有効 /無効', '有効/ 無効'].each do |body|
      labels = check("#{body}を選びます。\n").map(&:label)

      assert labels.any? { it.include?('和文どうしの並列') }, body
    end
  end

  # 前後に空きのある ` / ` は指摘しない。本書では「・」が「と」、「 / 」が「どれか一つ」を表し
  # （実測: 中黒 544 件、空きありスラッシュは全件が「どれか一つ」）、`・` に直すと意味が変わる。
  # 空きがあれば半角でも字幅が足りる——欧文の `EPUB / Kindle` を見逃すのと同じ理由
  def test_should_not_report_spaced_slash_between_japanese
    body = "直後に続くブロック要素（コードブロック / テーブル / 画像）が対象です。\n"

    assert_empty check(body).select { it.rule == 'slash-between-japanese' }
  end

  # 直し方は意味で分かれるので、見出しで両方を示す
  def test_should_explain_both_fixes_for_slash
    label = check("有効/無効を選びます。\n").find { it.rule == 'slash-between-japanese' }.label

    assert_includes label, '並べるなら `・`'
    assert_includes label, 'どれか一つなら'
  end

  # `・` の並びの中の `/` は、`・` より強く結ぶ書き分け（「文字数」「行数」「文/節統計」の 3 項目）
  def test_should_not_report_slash_inside_nakaguro_list
    ['文字数・行数・文/節統計を出します。',
     '`book.yml`・索引/用語集辞書・ユーザー辞書は対象外です。',
     '記法を足す・設定キーを足す/やめる・章名を保持するときの規範です。'].each do |body|
      assert_empty check("#{body}\n").select { it.rule == 'slash-between-japanese' }, body
    end
  end

  # 判定は左右 6 字の窓に限る。文単位に広げると、無関係な `・` と同居しただけの `/` まで
  # 黙る——この文の `リンク・画像` は「基本検証」に掛かるだけで、`有効/無効` とは関係が無い
  def test_should_report_slash_near_an_unrelated_nakaguro
    findings = check("リンク・画像の基本検証を有効/無効にします。\n").select { it.rule == 'slash-between-japanese' }

    assert_equal 1, findings.size
  end

  # 窓の外にある `・` の並びは見えないので指摘する。**意図した誤検出**である——
  # 見逃すより検出して著者に委ね、まれな誤検出は no-lint で受ける。
  # 文単位の判定へ「直す」前に、上の見逃しが生じることを確かめること
  def test_should_report_slash_when_nakaguro_is_beyond_the_window
    body = "運転免許・IT資格（基本情報技術者/応用情報技術者）などを持っています。\n"

    assert_equal 1, check(body).count { it.rule == 'slash-between-japanese' }
  end

  # 欧文の並列は日本語の技術書で広く使われる書き方なので叩かない（本書で 270 件）
  def test_should_not_report_slash_between_latin
    assert_empty check("EPUB / Kindle 形式で出力します。\n").select { it.rule == 'slash-between-japanese' }
  end

  # `しきい周波数 / Hz` は単位を表す除算。`・` にすると意味が変わる
  def test_should_not_report_slash_used_as_a_unit
    findings = check("| しきい周波数 / Hz | 6.0 |\n").select { it.rule == 'slash-between-japanese' }

    assert_empty findings, '片側が欧文なら黙る（単位の除算を壊さないため）'
  end

  # 記法を解説する行を壊さない（コードは検査の対象外）
  def test_should_not_report_slash_inside_code
    assert_empty check("`有効/無効` と書きます。\n").select { it.rule == 'slash-between-japanese' }
  end

  # 表のセル境界をまたいで拾わない
  def test_should_not_cross_table_cell_boundaries
    findings = check("| 画像 | / | 本文 |\n").select { it.rule == 'slash-between-japanese' }

    assert_empty findings
  end

  # ルール単位で切れる（他の独自ルールと同じ窓口）
  def test_should_respect_disabled_rules_for_slash
    findings = check("有効/無効を切り替えます。\n", disabled_rules: ['slash-between-japanese'])

    assert_empty findings.select { it.rule == 'slash-between-japanese' }
  end

  # --- かっこの隣の空白（PC-16）---

  def bracket_labels(body, **)
    check(body, **).select { it.rule == 'space-around-brackets' }.map(&:label)
  end

  # かっこの内側の空白と、和文の中でかっこの外側に入った空白は指摘する
  def test_should_report_space_beside_brackets_in_prose
    assert_equal ['これは（ 補足 => これは（補足（かっこの隣の空白）', '補足 ）です。 => 補足）です。（かっこの隣の空白）'],
                 bracket_labels("これは（ 補足 ）です。\n")
    assert_equal ['ここで 「引用」と書く。 => ここで「引用」と書く。（かっこの隣の空白）'],
                 bracket_labels("ここで 「引用」と書く。\n")
    assert_equal ['文の（補足） です。 => 文の（補足）です。（かっこの隣の空白）'], bracket_labels("文の（補足） です。\n")
  end

  # 区切り記号の隣の空白は、区切りのために置いたものとして黙る（本書 11・24・31・33・91 章の実例）
  def test_should_allow_space_between_bracket_and_separator
    body = <<~MD
      - **DTP ソフト**（InDesign） — 紙面を自由に設計できます。
      - `@prop-list` → 「表 4-2」へのリンク
      - **五十音順ソート** - 「あ行」「か行」などでグループ化
      **文体の統一**: 「です・ます調」の混在をチェック
      高品質 / 標準（既定） / 軽量品質プリセットを使う
    MD

    assert_empty bracket_labels(body)
  end

  # 強調の閉じの後ろは許容し、強調の開きの手前は指摘する
  def test_should_allow_space_after_closing_emphasis_only
    assert_empty bracket_labels("**参照:** 「インストール詳細」\n")
    assert_empty bracket_labels("**語ごとに 1 回だけ。** 「〜とは」の文です。\n")
    assert_equal ['「引用」 **太字** => 「引用」**太字**（かっこの隣の空白）'], bracket_labels("「引用」 **太字** です。\n")
  end

  # 行頭のブロック記法・表のセル境界・行末（ハード改行）の空白は記法の一部
  def test_should_not_report_space_from_markdown_structure
    body = "- 「あ行」\n1. 「か行」\n> 「引用」\n| 「セル」 | 値 |\n「改行」  \n本文。\n"

    assert_empty bracket_labels(body)
  end

  # 空白だけを囲んだかっこは空白そのものを示している。コードの中も見ない
  def test_should_not_report_space_shown_in_brackets_or_code
    assert_empty bracket_labels("全角空白「　」を入れます。\n")
    assert_empty bracket_labels("`（ a ）` と書きます。\n")
  end

  # 本で「このまま」と決めた空白は textlint_allowlist の語で黙らせる。覆わない空白は今までどおり指摘する（改善案 #220）
  def test_should_silence_bracket_spaces_listed_in_the_allowlist
    body = "表のマス数は（a の長さ + 1） × （b の長さ + 1）です。\n" \
           "- 「円積問題は不可能」　（正しい）\n" \
           "これは 「解釈」の誤りです。\n"
    allowlist = ['/） × （/', '/」　（/'].filter_map { PC.compile_allowlist_entry(it) }
    found = check_with_allowlist(body, allowlist).select { it.rule == PC::BRACKET_SPACE_RULE }

    assert_equal [3], found.map(&:line)
  end

  # 閉じかっこと URL の間（出典・脚注の題と URL の区切り）と、見出しの番号・全角で区切ったラベルの後ろは
  # どの本でも誤りにならない（改善案 #220）。半角で区切った見出しの語と、開きかっこの後ろの URL は指摘する
  def test_should_allow_space_before_url_and_after_heading_number_or_label
    assert_empty bracket_labels("- 国立天文台「1月1日はどうやって決まったの」　https://www.nao.ac.jp/faq/\n")
    assert_empty bracket_labels("[^note]: 「クムドールの剣」 https://ja.wikipedia.org/wiki/x\n")
    assert_empty bracket_labels("参照（公式） <https://example.com/>\n")
    assert_empty bracket_labels("### B.2 「超越数である」を式で書き直す\n")
    assert_empty bracket_labels("## 第3章 「動く」とは\n")
    assert_empty bracket_labels("## コラム　「動いた」は「正しい」ではない\n")
    refute_empty bracket_labels("## 使い方 「vs lint」の出力\n")
    refute_empty bracket_labels("## 題（補足）　つづき\n")
    refute_empty bracket_labels("出典は「 https://example.com/ 」です。\n")
    refute_empty bracket_labels("コラム　「動いた」は地の文では指摘する。\n")
  end

  def test_should_respect_disabled_rules_for_space_around_brackets
    assert_empty bracket_labels("ここで 「引用」と書く。\n", disabled_rules: ['space-around-brackets'])
  end

  # --- 長すぎる補足（PC-17）---

  def parenthetical_labels(body, **)
    check(body, **).select { it.rule == 'long-parenthetical' }.map(&:label)
  end

  # 和文が 60 字を超える補足を指摘する（本書の最長は 39 字）
  def test_should_report_long_parenthetical
    long = 'ここで指定した値はあとから変えると版面が動いてしまうので、最初に決めておくほうが安全ですが、迷ったときは既定のままにしておいても構いません'
    labels = parenthetical_labels("本文です（#{long}）。\n")

    assert_equal 1, labels.size
    assert_includes labels.first, '補足として長すぎます'
    assert_includes labels.first, "和文 #{long.length} 字"
  end

  # 句点で区切って数える。短い文が並んでいるだけの補足は黙る
  def test_should_count_each_sentence_in_parenthetical
    body = "単位を選べます（`lh` は行の高さ、`mm` や `rem` も使えます。省略すると `mm` として扱います。" \
           "負の値を書くと詰まります。例は次の節にあります）。\n"

    assert_empty parenthetical_labels(body)
  end

  # 値の列挙は補足ではないので、欧文とインラインコードは字数に数えない
  def test_should_not_count_latin_enumeration_in_parenthetical
    body = "色を選べます（yellow / orange / red / magenta / purple / indigo / navy / blue / green / lime / teal / cyan）。\n"

    assert_empty parenthetical_labels(body)
  end

  def test_should_respect_disabled_rules_for_long_parenthetical
    long = 'あ' * 80

    assert_empty parenthetical_labels("本文（#{long}）。\n", disabled_rules: ['long-parenthetical'])
  end

  # book.yml lint.parenthetical_length_max で上限を変えられる（0 は :off として渡る）
  def test_should_accept_parenthetical_limit_from_config
    body = "本文（#{'あ' * 30}）。\n"

    assert_empty parenthetical_labels(body), '既定の 60 字では黙る'
    assert_equal 1, parenthetical_labels(body, parenthetical_max: 20).size, '上限を下げると指摘する'
    assert_empty parenthetical_labels("本文（#{'あ' * 80}）。\n", parenthetical_max: :off), '0（:off）で検査しない'
  end

  # --- 康煕部首（PC-14）---

  # 字形が漢字と同じ康煕部首を、対応する漢字とともに示す
  def test_should_report_kanji_lookalikes
    labels = check("⽇本語の⽂章です。\n").select { it.rule == 'kanji-lookalike' }.map(&:label)

    assert(labels.any? { it.start_with?('⽇ => 日') })
    assert(labels.any? { it.start_with?('⽂ => 文') })
  end

  # NFKC は旧字体を返す 2 字（戶・黑）を、日本語の字形へ寄せる
  def test_should_suggest_japanese_forms_for_kanji_lookalikes
    labels = check("⼾棚と⿊板。\n").select { it.rule == 'kanji-lookalike' }.map(&:label)

    assert(labels.any? { it.start_with?('⼾ => 戸') })
    assert(labels.any? { it.start_with?('⿊ => 黒') })
  end

  def test_should_not_report_kanji_lookalikes_inside_code
    assert_empty check("`⽇` と書きます。\n").select { it.rule == 'kanji-lookalike' }
  end

  # --fix は地の文だけを置換し、インラインコードと行数を保つ
  def test_should_fix_kanji_lookalike_radicals_outside_code
    fixed = PC.fix_kanji_lookalike("⽇本の`⽇`。\n\n```\n⽇\n```\n")

    assert_equal "日本の`⽇`。\n\n```\n⽇\n```\n", fixed
  end

  def test_should_respect_disabled_rules_for_kanji_lookalike
    assert_empty check("⽇本。\n", disabled_rules: ['kanji-lookalike']).select { it.rule == 'kanji-lookalike' }
  end

  # --- 数と助数詞「つ」（PC-15）---

  def counter_labels(body, **)
    check(body, **).select { it.rule == 'kansuji-counter-suffix' }.map(&:label)
  end

  # 算用数字（空きの有無を問わない）とひらがなは、漢数字を薦める
  def test_should_suggest_kansuji_for_counts
    assert_equal ['2 つ => 二つ（数は漢数字で）'], counter_labels("由来は 2 つあります。\n")
    assert_equal ['5つ => 五つ（数は漢数字で）'], counter_labels("5つの論文です。\n")
    assert_equal ['ひとつ => 一つ（数は漢数字で）'], counter_labels("ひとつ前の節です。\n")
  end

  def test_should_accept_kansuji_counts
    assert_empty counter_labels("一つ一つ積み重ね、もう一つ、二つ目の手がかりを足します。\n")
  end

  # 数でない「ひとつ」、数え方でない数字は拾わない
  def test_should_not_treat_other_words_as_counts
    assert_empty counter_labels("すべての章がひとつづきの流れとして組まれます。\n")
    assert_empty counter_labels("12つ、1.5つとは書きません。\n")
  end

  # 記号の名前が数の前にある形
  def test_should_keep_arabic_counts_of_symbols_named_before
    ['半角スペースを 1 つ以上空けます。', 'マーカーの後に空白 2 つを置きます。',
     'バッククォートを 2 つ重ねます。', '`---` を 2 つ重ねてください。',
     '**バッククォート**を 2 つ重ねます。'].each do |body|
      assert_empty counter_labels("#{body}\n"), body
    end
  end

  # 記号の名前が数の後ろにある形
  def test_should_keep_arabic_counts_of_symbols_named_after
    ['3 つのバッククォートで囲みます。', '3 つ以上のハイフンを並べます。'].each do |body|
      assert_empty counter_labels("#{body}\n"), body
    end
  end

  # 記号の個数を漢数字やひらがなで書いたら、算用数字を薦める
  def test_should_suggest_arabic_for_counts_of_symbols
    assert_equal ['二つ => 2 つ（記号の個数は算用数字で）'], counter_labels("空白二つを置きます。\n")
    assert_equal ['ひとつ => 1 つ（記号の個数は算用数字で）'], counter_labels("バッククォートひとつで囲みます。\n")
  end

  # 英数字を含むインラインコード（ファイル名など）は記号ではない
  def test_should_not_treat_code_with_letters_as_symbols
    assert_empty counter_labels("`_index_glossary_review.md` は四つのセクションで構成されます。\n")
    assert_equal ['4 つ => 四つ（数は漢数字で）'], counter_labels("`review.md` は 4 つのセクションです。\n")
  end

  # バッククォートそのものを書いたコード（`` ``` ``）も、記号だけのコード。
  # 助詞「と」で数につなぐ形も、記号の個数（改善案 #154）
  def test_should_treat_backtick_only_code_and_to_as_symbol_counts
    ['`` ``` `` を 2 つ並べます。', '`##` と 2 つ書くと h2 になります。', '`` ` `` を 3 つ重ねます。'].each do |body|
      assert_empty counter_labels("#{body}\n"), body
    end
  end

  # 記号の個数を「か」「や」で並べた数も、記号の個数（「空白を 2 つか 4 つ」・改善案 #154）
  def test_should_carry_symbol_counts_across_ka_and_ya
    assert_empty counter_labels("行の頭に空白を 2 つか 4 つ置きます。\n")
    assert_empty counter_labels("`#` を 1 つや 2 つ書きます。\n")
    assert_equal ['四つ => 4 つ（記号の個数は算用数字で）'], counter_labels("空白を 2 つか四つ置きます。\n")
  end

  # 並べ方が「か」「や」でなければ引き継がない（主語を省いた形はふつうの数として指摘する）
  def test_should_not_carry_symbol_counts_beyond_ka_and_ya
    assert_equal ['2 つ => 二つ（数は漢数字で）'], counter_labels("`#` が 1 つで `h1`、2 つで `h2` です。\n")
    assert_equal ['2 つ => 二つ（数は漢数字で）'], counter_labels("`#` を 1 つ書き、見出しを 2 つ作ります。\n")
    assert_equal ['4 つ => 四つ（数は漢数字で）'], counter_labels("`foo.md` は 4 つのセクションです。\n")
    assert_equal ['2 つ => 二つ（数は漢数字で）'], counter_labels("見出しを 2 つ作ります。\n")
  end

  # 記号以外の意味を持つ名前（ハッシュ＝Ruby の Hash）は登録していないので、数として扱う
  def test_should_not_treat_ambiguous_names_as_symbols
    assert_equal ['1 つ => 一つ（数は漢数字で）'], counter_labels("1 件のデータは 1 つのハッシュです。\n")
  end

  # 主題の「は」の後ろの数と、ブラウザのタブの数は、記号の個数ではない（改善案 #181）。
  # 「を」「と」で書いた記号の個数と、タブ文字の個数は今までどおり算用数字を薦める
  def test_should_not_read_counts_after_wa_or_browser_tabs_as_symbols
    assert_empty counter_labels("| `..` は一つ上のフォルダ |\n")
    assert_empty counter_labels("本格版を二つのタブで開きます。\n")
    assert_equal ['二つ => 2 つ（記号の個数は算用数字で）'], counter_labels("`..` を二つ書きます。\n")
    assert_equal ['二つ => 2 つ（記号の個数は算用数字で）'], counter_labels("行の頭にタブ文字を二つ置きます。\n")
  end

  # lint の出力を書き写したインラインコードは検査しない
  def test_should_not_report_counts_inside_code
    assert_empty counter_labels("`arabic-kanji-numbers`（`一つ → 1つ`）を切ります。\n")
  end

  # 判定が名前の隣接だけに頼るので、自動修正の対象にしない
  def test_should_not_make_counter_suffix_fixable
    refute_includes PC::FIXABLE_RULES, 'kansuji-counter-suffix'
  end

  def test_should_respect_disabled_rules_for_counter_suffix
    assert_empty counter_labels("由来は 2 つあります。\n", disabled_rules: ['kansuji-counter-suffix'])
  end

  # --- 抑止コメント（no-lint / 旧 vs-lint-*）---

  # 短い形が正典。いちばん書く「次の行だけ」をいちばん短い形にした
  def test_should_honour_the_short_suppression_markers
    assert_empty check("<!-- no-lint -->\nだ円を描きます。\n")
    assert_empty check("<!-- no-lint-start -->\nだ円を描きます。\n<!-- no-lint-end -->\n")
  end

  # 1.0 の前の記法（vs-lint-*）は廃止した。指摘は止めない（案内は LintRunner が出す）
  def test_should_not_honour_the_retired_suppression_markers
    refute_empty check("<!-- vs-lint-disable-next-line -->\nだ円を描きます。\n")
    refute_empty check("<!-- vs-lint-disable -->\nだ円を描きます。\n<!-- vs-lint-enable -->\n")
  end

  # **記法を説明した文で lint を止めない。** 部分一致で見ていた頃は、インラインコードの
  # 例示を本物と取り違え、31 章の 201 行から先で独自ルールが黙っていた（実測）
  def test_should_ignore_markers_written_inside_prose
    findings = check("`<!-- no-lint-start -->` と書きます。\nだ円を描きます。\n")

    assert_equal [2], findings.select { it.rule == 'mazegaki' }.map(&:line)
  end

  # 閉じ忘れは、そこから原稿の終わりまで指摘を黙らせる。黙っていることは指摘が
  # 出ないという形でしか現れないので、開いた行を挙げて知らせる
  def test_should_report_an_unclosed_range
    findings = check("本文です。\n\n<!-- no-lint-start -->\nだ円を描きます。\n")
                 .select { it.rule == 'unclosed-suppression' }

    assert_equal [3], findings.map(&:line), '開いた行を指す'
    assert_includes findings.first.label, '閉じられていません'
  end

  def test_should_not_report_a_closed_range
    assert_empty check("<!-- no-lint-start -->\n本文です。\n<!-- no-lint-end -->\n")
                   .select { it.rule == 'unclosed-suppression' }
  end

  def test_should_respect_disabled_rules_for_unclosed_suppression
    assert_empty check("<!-- no-lint-start -->\n本文です。\n", disabled_rules: ['unclosed-suppression'])
  end

  # --- 弱い表現（上流 ja-no-weak-phrase の置き換え）---

  def weak_labels(body, **)
    check(body, **).select { it.rule == 'ja-no-weak-phrase' }.map(&:label)
  end

  # **上流が落とす形をここで拾う。** MeCab は「したかもしれません」を `かも`（副助詞）と
  # 切るが、「するかもしれません」は `か`＋`も` に割る。1 語の `かも` を探す上流の規則は
  # 後者から漏れ、同じ言い回しなのに章によって指摘が出たり出なかったりしていた
  def test_should_catch_weak_phrases_regardless_of_the_preceding_form
    assert_equal ['「かもしれない」は弱い表現です（言い切れるなら言い切る）'],
                 weak_labels("将来的に正式対応するかもしれません。\n")
    assert_equal ['「かもしれない」は弱い表現です（言い切れるなら言い切る）'],
                 weak_labels("本書は生まれていなかったかもしれません。\n")
  end

  def test_should_catch_the_other_weak_phrases
    assert_equal ['「思います」は弱い表現です（言い切れるなら言い切る）'], weak_labels("よい本になると思います。\n")
  end

  # 「かも」だけの形は指摘しない。会話文や言いさしで書き手が選ぶ言い方で、
  # 文字列で探すと「しかも、」「どこにいるかも、」の「か＋も」まで拾っていた（改善案 #152）
  def test_should_not_treat_bare_kamo_as_weak
    ["明日は雨かも。\n", "雨かも、と思って傘を持った。\n", "しかも、なんだか怒られているみたいだ。\n",
     "今どこにいるかも、二つの数で表せそうね。\n", "どこにあるのかも、分からなくて。\n"].each do |line|
      assert_empty weak_labels(line), line
    end
    assert_equal ['「かもしれない」は弱い表現です（言い切れるなら言い切る）'], weak_labels("動くかもしれない、と思った。\n")
  end

  # 「思うように動かない」の「思う」は弱い表現ではない。句点か読点が続く形だけを見る
  def test_should_not_treat_other_uses_of_omou_as_weak
    assert_empty weak_labels("思うように動かないときは設定を見直します。\n")
  end

  # 判断は書き手にしかできない（謝辞の「かもしれません」のように、弱さが意図された文もある）
  def test_should_not_make_weak_phrase_fixable
    refute_includes PC::FIXABLE_RULES, 'ja-no-weak-phrase'
  end

  def test_should_respect_disabled_rules_for_weak_phrase
    assert_empty weak_labels("対応するかもしれません。\n", disabled_rules: ['ja-no-weak-phrase'])
  end

  # 除外リストの言い回しは、かぎかっこを含めて書いても効く（改善案 #208）。
  # 引用を空けた行で照らしていたので、`『算術』…` が `『  』…` と一致しなかった
  def test_should_allow_weak_phrases_listed_with_quotes
    line = "ただし、仕事の跡は、『算術』そのものに残っているかもしれない。\n"
    allowlist = [/#{Regexp.escape('『算術』そのものに残っているかもしれない')}/]

    assert_empty check_with_allowlist(line, allowlist).select { it.rule == 'ja-no-weak-phrase' }
    refute_empty check_with_allowlist(line, [/『幾何』そのもの/]).select { it.rule == 'ja-no-weak-phrase' }
  end

  def check_with_allowlist(body, allowlist)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'chapter.md')
      File.write(path, body)
      PC.check(path, allowlist: allowlist)
    end
  end

  # --- 文末の句点（PC-17）---

  def period_lines(body, **)
    check(body, **).select { it.rule == 'missing-period' }.map(&:line)
  end

  # 用言（動詞・形容詞・助動詞）の終止形はひらがなで終わる。句点の打ち忘れを拾う
  def test_should_report_a_sentence_that_forgot_its_period
    body = "スクリーンショットでは示せない図は、自分で描くことになります\n"

    assert_equal [1], period_lines(body)
  end

  # 体言止めには句点を求めない。名詞で終わるので漢字・カタカナ・英数字・閉じかっこになる
  def test_should_stay_silent_on_a_noun_ending
    body = <<~MD
      **用途**: PDF閲覧、電子配布

      **用途**: 電子書籍（EPUB）

      対応する形式は WebP

      小さな余白（0.5rem）で配置
    MD

    assert_empty period_lines(body)
  end

  # 長音記号で終わるカタカナ語を用言と読み違えない（`ー` は U+30FC でひらがなではない）
  def test_should_not_mistake_a_long_vowel_for_a_verb
    assert_empty period_lines("担当するのはプロジェクトマネージャー\n")
  end

  # 句点で終わっていれば黙る。感嘆符・疑問符・閉じかっこも文末として扱う
  def test_should_stay_silent_when_the_sentence_is_closed
    body = <<~MD
      図は自分で描くことになります。

      本当にそれでよいのでしょうか？

      詳しくは「図版の作り方」を参照してください（91 章）
    MD

    assert_empty period_lines(body)
  end

  # 箇条書き・見出し・表・引用は項目であって文ではない。句点を付けないのが一般の作法で、
  # textlint 側も ListItem を最初から除外している
  def test_should_skip_list_and_heading_blocks
    body = <<~MD
      ## 図版の作り方

      - **サイズ**: 判型に合わせる
      1. 画像を用意する

      | ヘッダー | 値 |
      | --- | --- |
      | 余白 | 広げる |

      > 引用した文を置く
    MD

    assert_empty period_lines(body)
  end

  # 段落全体が強調ひとつの行は小見出しとして組まれる（strong-heading）。見出しに句点は付けない
  def test_should_skip_strong_heading_paragraphs
    body = "**独自の装飾を追加する**\n\n本章で紹介していない装飾も実現できます。\n"

    assert_empty period_lines(body)
  end

  # 実行結果・ターミナルの中身は機械が出した文字列なので、句点を求めても直しようがない
  def test_should_skip_machine_output_containers
    body = ":::{.output}\n✅ ビルドが完了しました\n:::\n"

    assert_empty period_lines(body)
  end

  # 小さな挿絵の吹き出し（spot の囲みの一つ目の段落）には句点を求めない（改善案 #158・中央の絵は #168）。
  # 1 行・行末の \ で折った 2 行・width= つき・画像との間に空行が無い形
  def test_should_skip_spot_balloons
    body = <<~MD
      :::{.spot-left}
      すてきな世界だわ

      ![笑顔](a.webp)
      :::

      :::{.spot-right}
      大魔王を出したら、\\
      どうなるかしら

      ![考える](b.webp)
      :::

      :::{.spot-right width=35%}
      楽しみにしているわ
      ![待つ](c.webp)
      :::

      :::{.spot-center width=50%}
      自分だけのゲームを作ろうね

      ![二人](d.webp)
      :::
    MD

    assert_empty period_lines(body)
  end

  # 囲みの外の同じ文と、囲みの二つ目より後の段落は、今までどおり指摘する
  def test_should_still_check_text_outside_balloons
    body = <<~MD
      :::{.spot-left}
      すてきな世界だわ

      ![笑顔](a.webp)

      絵の後ろに書いた地の文も調べることになります
      :::

      すてきな世界だわ
    MD

    assert_equal [6, 9], period_lines(body)
  end

  # 複数行にわたる段落は、句点を置くべき最後の行を指す
  def test_should_point_at_the_last_line_of_a_paragraph
    body = "図版の作り方はいくつかあります。スクリーンショットで\n示せないものは、自分で描くことになります\n"

    assert_equal [2], period_lines(body)
  end

  # PC-09: ルール単位で切れる
  def test_should_respect_disabled_rules_for_missing_period
    assert_empty period_lines("自分で描くことになります\n", disabled_rules: ['missing-period'])
  end

  # 句点を足すのか体言止めに直すのかは著者しか決められないので、自動修正の対象にしない
  def test_should_not_make_missing_period_fixable
    refute_includes PC::FIXABLE_RULES, 'missing-period'
  end

  # --- 一文の長さ（PC-18）---

  def length_lines(body, **)
    check(body, **).select { it.rule == 'sentence-length' }.map(&:line)
  end

  # 上限を超える文だけを指摘する
  def test_should_report_only_the_sentence_over_the_limit
    body = "#{'あ' * 40}。#{'い' * 120}。#{'う' * 30}。\n"

    assert_equal [1], length_lines(body)
    assert_empty length_lines("#{'あ' * 99}。\n")
  end

  # インラインコードは読む負担が字数に比例しないので数えない。
  # textlint の sentence-length はバッククォートだけを落として中身を数えていた
  def test_should_not_count_inline_code
    body = "これは`:::{.sideimage-right}`と`:::{.sideimage-left}`と`--color-figure-border`を#{'あ' * 60}並べた文です。\n"

    assert_empty length_lines(body)
  end

  # 丸かっこの中も数えない（読者は補足を読み飛ばして本筋を追える）
  def test_should_not_count_parentheticals
    body = "#{'あ' * 80}（#{'い' * 60}）#{'う' * 15}。\n"

    assert_empty length_lines(body)
  end

  # 欧文の連なりも数えない（値の列挙が字数を占めても読みにくさとは別）
  def test_should_not_count_latin_runs
    body = "色は yellow orange red magenta cyan blue green violet indigo を#{'あ' * 60}指定します。\n"

    assert_empty length_lines(body)
  end

  # book.yml の lint.sentence_length_max で上限を変えられる
  def test_should_honor_the_configured_limit
    body = "#{'あ' * 70}。\n"

    assert_empty length_lines(body)
    assert_equal [1], length_lines(body, sentence_max: 50)
  end

  # 0（:off）は「一文の長さを検査しない」。上限を変えるのも切るのも同じキーで済ませる約束で、
  # parenthetical_length_max・index.max_sub_references と揃えたもの
  def test_should_treat_off_as_no_check
    assert_empty length_lines("#{'あ' * 200}。\n", sentence_max: :off)
  end

  # PC-09: ルール単位で切れる
  # --- 一文の読点の数（max-ten の置き換え）---

  def ten_labels(body, **)
    check(body, **).select { it.rule == PC::TEN_RULE }.map(&:label)
  end

  # 丸かっこの外と中を別に数える。本筋に 2 つ・補足に 2 つは、どちらも上限 3 に収まる
  def test_should_count_tens_outside_and_inside_parentheses_separately
    body = "コミットし、章を指定して実行したら、すぐに確かめます（説明する文で、例を示すときは、囲みます）。\n"
    assert_empty ten_labels(body)
    assert_equal ['一文の読点が 4 個あります（上限 3 個。文を分けるか、読点を減らしてください）'],
                 ten_labels("コミットし、実行し、確かめ、直し、閉じます。\n")
  end

  # 補足の中だけで上限を超えても指摘する（補足の読点を数えない規則にはしない）
  def test_should_report_tens_inside_a_parenthetical
    labels = ten_labels("赤を使います（青を使い、黄を使い、緑を使い、白を使い、黒も使います）。\n")
    assert_equal 1, labels.size
    assert_match(/\A丸かっこの中の読点が 4 個あります/, labels.first)
  end

  # インラインコードの中の読点は数えない
  def test_should_not_count_tens_in_inline_code
    assert_empty ten_labels("`a、b、c、d、e` の値を、順に、読みます。\n")
  end

  # 名詞に挟まれた読点は数えない（上流の strict: false と同じ）。判定に MeCab を使う
  def test_should_not_count_tens_between_nouns
    skip 'MeCab が無い環境では名詞の判定をしない' unless VivlioStarter::CLI::Lint::MazegakiScanner.available?

    assert_empty ten_labels("赤、青、黄、緑、白の五色を使います。\n")
  end

  # 数式も名詞と同じく扱う。数式を並べた読点（`$x$、$y$、$z$`）は数えない（改善案 #207）
  def test_should_treat_inline_math_as_a_noun_when_counting_tens
    skip 'MeCab が無い環境では名詞の判定をしない' unless VivlioStarter::CLI::Lint::MazegakiScanner.available?

    assert_empty ten_labels("正の整数 $x$、$y$、$z$、$w$ は存在しない。\n")
    assert_equal 1, ten_labels("ここで、$x$ は、正なので、明らかに、成り立つ。\n").size, '数式の隣でも、名詞に挟まれなければ数える'
  end

  # 上流と同じく、見出し・表・引用・画像の代替テキスト・複数行の HTML コメントは数えない
  def test_should_count_tens_only_where_upstream_does
    tens = 'コミットし、実行し、確かめ、直し、閉じます'
    assert_empty ten_labels("## #{tens}\n")
    assert_empty ten_labels("| #{tens} | 値 |\n| --- | --- |\n")
    assert_empty ten_labels("> #{tens}。\n")
    assert_empty ten_labels("![図。#{tens}。](a.webp)\n"), '代替テキストに句点があっても画像ごと数えない'
    assert_empty ten_labels("<!--\nメモ：#{tens}\n-->\n")
    assert_equal 1, ten_labels("- #{tens}。\n").size, '箇条書きの項目は数える'
  end

  # 指摘の行は、上限を超えた読点の行（上流と同じ）。文の頭の行ではない
  def test_should_report_the_line_of_the_exceeding_ten
    findings = check("文の頭です\nコミットし、実行し、\n確かめ、直し、閉じます。\n").select { it.rule == PC::TEN_RULE }
    assert_equal [3], findings.map(&:line)
  end

  # 上限は .textlintrc.yml の max-ten.max から渡される。:off なら数えない
  def test_should_follow_the_ten_limit
    body = "コミットし、実行し、閉じます。\n"
    assert_empty ten_labels(body)
    assert_equal 1, ten_labels(body, ten_max: 1).size
    assert_empty ten_labels("コミットし、実行し、確かめ、直し、閉じます。\n", ten_max: :off)
    assert_empty ten_labels("コミットし、実行し、確かめ、直し、閉じます。\n", disabled_rules: ['max-ten'])
  end

  def test_should_respect_disabled_rules_for_sentence_length
    assert_empty length_lines("#{'あ' * 200}。\n", disabled_rules: ['sentence-length'])
  end

  # 段落内改行で折り返した文も 1 文として測り、指摘は文の**始まり**の行を指す。
  # 長い文は頭から読み直して切り所を探すため（`ambiguous-comparison` と同じ指し方。
  # 句点の打ち忘れは直す場所が末尾なので、あちらだけ終わりの行を指す）
  def test_should_read_across_soft_wrapped_lines_and_point_at_the_start
    body = "#{'あ' * 60}\n#{'い' * 60}。\n"

    assert_equal [1], length_lines(body)
  end

  # 文を切るかどうかは著者が決めることなので、自動修正の対象にしない
  def test_should_not_make_sentence_length_fixable
    refute_includes PC::FIXABLE_RULES, 'sentence-length'
  end

  # --- 表示 ---

  # 著者が lint.disabled_rules へ書く名前を、集約表示からそのまま読み取れること
  def test_should_prefix_labels_with_the_rule_id
    findings = check("だ円を描きます。\nだ円を測ります。\n")
    rows = PC.aggregate(findings)

    assert_equal 1, rows.size, '同じ指摘は 1 行へ畳む'
    assert_equal '[mazegaki] だ円 => 楕円', rows.first[:label]
    assert_equal 2, rows.first[:count]
    assert_equal [1, 2], rows.first[:lines], '出現行は整形せず、行番号のまま返す'
  end

  # 独自校正の指摘は textlint の指摘と混ぜて 1 つの表に並べる。順序を決めるのは
  # 両方が揃ったあとの FindingRows なので、集約した行がそれとかみ合うことを確かめる。
  # 件数が同じ指摘は、最初の出現行の早い順に並ぶ（著者は原稿を上から直すため）
  def test_should_leave_ordering_to_finding_rows
    findings = [
      PC::Finding.new(line: 30, rule: 'mazegaki', label: 'だ円 => 楕円'),
      PC::Finding.new(line: 5,  rule: 'mazegaki', label: 'かぎ括弧 => 鉤括弧'),
      PC::Finding.new(line: 17, rule: 'mazegaki', label: 'あい昧 => 曖昧')
    ]
    rows = VivlioStarter::CLI::Lint::FindingRows.arrange(PC.aggregate(findings))

    assert_equal [1, 1, 1], rows.map { it[:count] }, '3 つとも同数'
    assert_equal %w[5 17 30], rows.map { it[:lines] }, '同数なら出現行の早い順'
  end

  # --- 辞書の語と空白だけ違う書き方（index-term-spacing・改善案 #102）---

  TERMS = ['Type 3 フォント', 'Type 3', '閲覧用 PDF', 'PDF'].freeze

  # 空白だけ違う書き方を、辞書の綴りと直し方を添えて知らせる
  def test_should_report_spacing_mismatches_with_dictionary_terms
    findings = check("Type3 フォント対策と閲覧用PDF を作ります。\n", index_terms: TERMS)

    assert_equal %w[index-term-spacing index-term-spacing], findings.map(&:rule)
    assert_equal 'Type3 フォント => Type 3 フォント（索引・用語集の綴り）', findings.first.label
    assert_equal '閲覧用PDF => 閲覧用 PDF（索引・用語集の綴り）', findings.last.label
  end

  # 長い語の揺れの範囲の中は、短い語（Type 3）で 2 度数えない
  def test_should_report_overlapping_terms_once
    findings = check("Type3 フォントです。\n", index_terms: TERMS)

    assert_equal 1, findings.size
  end

  # 辞書どおりの書き方・コードの中・英字の語の途中は指摘しない
  def test_should_not_report_matching_terms_code_or_word_parts
    body = "Type 3 フォントと閲覧用 PDF です。`Type3 フォント` はコード。XType3 フォントは別の語。\n"

    assert_empty check(body, index_terms: TERMS)
  end

  # --fix は辞書の綴りへ直す。コードの中は直さない
  def test_should_fix_spacing_to_the_dictionary_term
    fixed = PC.fix_index_term_spacing("Type3 フォント対策と閲覧用PDF。`Type3 フォント`\n", TERMS)

    assert_equal "Type 3 フォント対策と閲覧用 PDF。`Type3 フォント`\n", fixed
  end

  def test_index_term_spacing_is_fixable_and_can_be_disabled
    assert_includes PC::FIXABLE_RULES, 'index-term-spacing'
    assert_empty check("Type3 フォント\n", index_terms: TERMS, disabled_rules: ['index-term-spacing'])
  end

  # --- 英字の語に付く和文の語（affix-spacing・改善案 #105）---

  # 一覧の語と英字の語が空白なしで接した箇所を、直す形を添えて知らせる
  def test_should_report_affixes_attached_to_alphabet_words
    findings = check("EPUB用とKindle 用、A案、Newton法、付録Aを見ます。\n", disabled_rules: ['hiragana-spacing'])

    assert_equal ['EPUB用 => EPUB 用', 'A案 => A 案', 'Newton法 => Newton 法', '付録A => 付録 A'],
                 findings.map { it.label.delete_suffix('（英字の語と和文の間の空白）') }
    assert(findings.all? { it.rule == 'affix-spacing' })
  end

  # 一覧の語が長い語の一部のとき・一覧に無い語・数字・ひらがなとの境目は見ない
  def test_should_not_report_words_outside_the_affix_list
    body = "API用語、構図A、自動ID、50ページ、図1-1、IDの扱い、Markdownで書く。\n"

    assert_empty check(body, disabled_rules: ['hiragana-spacing'])
  end

  # 参照名・リンク先・URL・脚注の名前・コードには空白を入れない
  def test_should_not_touch_references_links_or_code
    body = "@ch-build用 を見る。[EPUB](https://example.com/a用) と[^fn用]と `PDF用` と <span class=\"x用\">。\n"

    assert_empty check(body)
    assert_equal body, PC.fix_affix_spacing(body)
  end

  # 裸 URL は全角の記号の手前で終わる。その先の文には空白を入れる
  def test_should_fix_spacing_after_url_and_full_width_symbol
    fixed = PC.fix_hiragana_spacing("公式（https://example.com/）とAIの話。\n")

    assert_equal "公式（https://example.com/）と AI の話。\n", fixed
  end

  # --fix は英字の語と一覧の語の間に空白を入れる。リンクの文字は直し、リンク先は残す
  def test_should_fix_affix_spacing
    fixed = PC.fix_affix_spacing("[EPUB用](https://example.com/a用)とRe:VIEW用、Node.js版。\n")

    assert_equal "[EPUB 用](https://example.com/a用)とRe:VIEW 用、Node.js 版。\n", fixed
  end

  def test_affix_spacing_is_fixable_and_can_be_disabled
    assert_includes PC::FIXABLE_RULES, 'affix-spacing'
    assert_empty check("EPUB用\n", disabled_rules: ['affix-spacing'])
  end

  # --- 英字の語とひらがなの間（hiragana-spacing・改善案 #106）---

  # 英字の語とひらがなが空白なしで接した箇所を、両側とも知らせる
  def test_should_report_hiragana_attached_to_alphabet_words
    findings = check("ラベル IDの扱い。著者独自デザインのsvg 画像。Markdown で書く。\n")

    assert_equal ['IDの => ID の', 'のsvg => の svg'],
                 findings.map { it.label.delete_suffix('（英字の語とひらがなの間の空白）') }
    assert(findings.all? { it.rule == 'hiragana-spacing' })
  end

  # 数字・漢字やカタカナとの境目（affix-spacing の受け持ち）・参照名・コードは見ない
  def test_should_not_report_hiragana_next_to_numbers_kanji_references_or_code
    body = "50ページの、自動IDの、@ch-buildを見る。`IDの` と [リンク](https://example.com/aの)。\n"

    assert_equal ['IDの => ID の'], check(body).map { it.label.delete_suffix('（英字の語とひらがなの間の空白）') }
  end

  # --fix はひらがなとの間に空白を入れる。affix-spacing と合わせて、両側が空く
  def test_should_fix_hiragana_spacing
    fixed = PC.fix_hiragana_spacing(PC.fix_affix_spacing("著者独自デザインのsvg画像を用いるHTMLタグ。`IDの`\n"))

    assert_equal "著者独自デザインの svg 画像を用いる HTML タグ。`IDの`\n", fixed
  end

  def test_hiragana_spacing_is_fixable_and_can_be_disabled
    assert_includes PC::FIXABLE_RULES, 'hiragana-spacing'
    assert_empty check("IDの話です。\n", disabled_rules: ['hiragana-spacing'])
  end

  # --- accidental-emphasis（改善案 #128） ---

  def emphasis_labels(body) = check(body).select { it.rule == 'accidental-emphasis' }.map { [it.line, it.label] }

  # 英字の直後の `*` が次の `*` と対になると、間が強調になって `*` が消える（spiral-ruby の 61 章）。
  # 行をまたいでも同じ段落なら対になる。知らせるのは開きの行
  def test_should_report_asterisk_after_a_letter_that_pairs_into_emphasis
    labels = emphasis_labels("課題60と同じです。A*も骨格は同じです。\nダイクストラ法に、A*はここに見積もりを足します。\n")

    assert_equal 1, labels.size
    assert_equal 1, labels.first.first
    assert_includes labels.first.last, '「A*も骨格は同じ'
    assert_includes labels.first.last, '字として書くなら `A\*`'
  end

  # VFM では語の途中の `_` も開く（CommonMark と違う）。閉じは後ろに英数字が続かないもの
  def test_should_report_underscore_inside_a_word_that_pairs_into_emphasis
    labels = emphasis_labels("近似分数はp_k = a_k*p_(k-1)+p_(k-2)という漸化式です。\n")

    assert_equal 1, labels.size
    assert_includes labels.first.last, '「p_k = a_k*p_」の `_`'
    assert_includes labels.first.last, '式なら `$…$`'
  end

  # 強調にならないもの・意図した強調は知らせない（VFM 2.7.2 の出力で確かめた形）
  def test_should_not_report_emphasis_that_vfm_does_not_form_or_that_is_intended
    ['x_k = y_k です', 'snake_case_name と foo_bar', 'これは*重要*です', '*Elements*, と *Anthology*,',
     'A\*探索とA\*は', '`A*` と `A*`', '$a_k$ と $b_k$', "A*探索。\n\nA*は別の段落", "* A*探索\n* A*は",
     '| A*x | A*y |', '[図](images/a_b_c.png) と d_e', '**太字**とA*だけ', 'a*b だけ'].each do |body|
      assert_empty emphasis_labels("#{body}\n"), body
    end
  end

  def test_accidental_emphasis_can_be_disabled
    refute_includes PC::FIXABLE_RULES, 'accidental-emphasis'
    assert_empty check("A*探索とA*は\n", disabled_rules: ['accidental-emphasis']).select { it.rule == 'accidental-emphasis' }
  end

  # --- accidental-index-term（改善案 #136） ---

  def index_term_labels(body) = check(body).select { it.rule == 'accidental-index-term' }.map { [it.line, it.label] }

  # 地の文の [arm64-darwin27] は索引の語の印と読まれる。直し方（囲み・文字参照）を添える
  def test_should_report_machine_string_read_as_index_markup
    labels = index_term_labels("Ruby の版を確かめます。\nruby 4.0.9 +PRISM [arm64-darwin27] と出ます。\n")

    assert_equal 1, labels.size
    assert_equal 2, labels.first.first
    assert_includes labels.first.last, '`[arm64-darwin27]` は索引の語の印と読まれ'
    assert_includes labels.first.last, '`&#91;arm64-darwin27&#93;`'
    assert_includes labels.first.last, '索引に載せるなら `[arm64-darwin27|よみ]` と読みを添える'
  end

  # 実行結果の囲み・コード・コメント・読みを添えた印・ふつうの語の印・キーの記法は知らせない
  def test_should_not_report_brackets_that_are_not_read_as_index_markup
    body = <<~MD
      :::{.output}
      ruby 4.0.9 +PRISM [arm64-darwin27]
      :::

      コードの `[x86_64-linux]` と、<!-- メモ [arm64-darwin27] --> です。
      [UTF-8|ゆーてぃーえふえいと] と [Ruby] と 〘⌘〙 + 〘[〙・〘]〙 です。
    MD

    assert_empty index_term_labels(body)
  end

  def test_accidental_index_term_can_be_disabled
    assert_empty check("[arm64-darwin27] です。\n", disabled_rules: ['accidental-index-term'])
      .select { it.rule == 'accidental-index-term' }
  end

  # --- 引用・出典・記法の所を見ない（改善案 #196）---

  # 出典の囲みの中は、文体の規則が見ない。記法の誤読と康煕部首（字の誤り）は見る
  def test_should_skip_style_rules_inside_references
    body = <<~MD
      :::{.references}
      - 名著「題」 かもしれない、2つの楕円のだ円、あれを、これを、それを、どれを、見た
      - ⽇本の題
      :::
    MD

    assert_equal %w[kanji-lookalike], check(body).map(&:rule).uniq
  end

  # --fix も、出典の中の文体を書き換えない（康煕部首は直す）
  def test_should_not_fix_style_inside_references
    body = ":::{.references}\n- だ円の⽇本\n:::\n\nだ円です。\n"

    assert_equal ":::{.references}\n- だ円の⽇本\n:::\n\n楕円です。\n", PC.fix_mazegaki(body)
    assert_includes PC.fix_kanji_lookalike(body), 'だ円の日本'
  end

  # 人物の言葉と考えは弱い表現として見ない。書き手自身の推量は残す
  def test_should_not_report_weak_phrases_of_other_people
    ["> 計算は公共事業になるかもしれない。\n", "彼は「信じられないかもしれないが、『思う。』と言う」と書いた。\n",
     "大切な道具になるかもしれないと考え、参加を決めた。\n", "偶然ではないかもしれない、と本人は語っている。\n",
     "取り返しがつかないかもしれない、とベンジオは言う。\n"].each { assert_empty weak_labels(it), it }

    ["本当に「よい」という意味ではないかもしれない。\n", "動くかもしれない、と思った。\n",
     "それは「よい」かもしれないと思います。\n"].each { refute_empty weak_labels(it), it }
  end

  # 同じ行に伝聞と書き手の推量があれば、推量を指摘する
  def test_should_report_weak_phrase_next_to_a_reported_one
    assert_equal 1, weak_labels("来るかもしれないと考えた。しかし、来ないかもしれない。\n").size
  end

  # カギかっこの中の読点は、地の文と分けて、同じ上限で数える
  def test_should_count_tens_inside_quotes_separately
    assert_empty ten_labels("彼は、「走って、転んで、また走って」と、静かに書いた。\n")
    assert_match(/\Aカギかっこの中の読点が 4 個あります/,
                 ten_labels("彼は「走って、転んで、起きて、また走って、休んだ」と書いた。\n").first)
    assert_match(/\A一文の読点が 4 個あります/,
                 ten_labels("彼は、走って、転んで、起きて、「休んだ」と書いた。\n").first)
  end

  # 引いた言葉の句点で開きと閉じが別の文に分かれても、カギかっこの中と分かる
  def test_should_keep_quote_ranges_across_sentence_breaks
    assert_empty ten_labels("彼は、「走って、転んだ。起きて、また走って、休んだ」と、静かに、書いた。\n")
  end

  # 文が数式をはさんで続くときは句点を求めない。次がふつうの段落なら求める
  def test_should_not_require_period_before_display_math
    assert_empty period_lines("$x^2 = x$ を変形した\n\n$$\nx(1 - x) = 0\n$$\n\nは、解を持つ。\n")
    assert_equal [1], period_lines("式を変形した\n\n次の段落である。\n")
  end

  # 記法が求める空白（見出しのラベルの手前・行末の強調の閉じの手前）と、HTML コメントの中は見ない
  def test_should_allow_spaces_required_by_notation
    assert_empty bracket_labels("## GoF（四人組） @Gang-of-Four\n")
    assert_empty bracket_labels("**<br>賞を渡した人（右） **\n")
    assert_empty bracket_labels("** 船までの距離を測る（復元案） @ship-distance **\n"), '図の題のラベルの手前（改善案 #205）'
    assert_empty bracket_labels("** ステヴィンの「数珠の輪」 @stevin **\n")
    assert_empty bracket_labels("本文です。<!-- メモ「題」 の残り -->\n")
    assert_empty bracket_labels("<!--\nメモ「題」 の残り\n-->\n")
    refute_empty bracket_labels("本文（補足） **太字**です。\n")
    refute_empty bracket_labels("## 題（補足） つづき\n")
    refute_empty bracket_labels("本文（補足） @label のあとに続く文です。\n"), '閉じの ** が無ければ題ではない'
  end

  # 「かもしれない」の「ない」は否定ではない
  def test_should_not_read_kamo_shirenai_as_negation
    ambiguous = ->(body) { check(body).select { it.rule == 'ambiguous-comparison' } }

    assert_empty ambiguous.call("電話と同じように運営されるかもしれない。\n")
    refute_empty ambiguous.call("電話と同じように運営されないかもしれない。\n")
  end
end
