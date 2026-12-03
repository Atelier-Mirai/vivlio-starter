# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/lint/prose_checker.rb
# ================================================================
# 責務:
#   textlint のルールでは扱えない指摘を、原稿へ直接当てる。
#     - mazegaki             交ぜ書き（「だ円」→「楕円」）。1 対 1 の置換なので --fix できる
#     - ambiguous-comparison 二通りに読める対比（「B は A と同じように X しない」）
#     - indented-code-block  非対応の 4 スペース字下げコードブロック（同 §6）
#     - setext-heading       改ページのつもりが見出しになる `---` / `===`（同 §7）
#     - multiple-chapter-headings 1 つの章ファイルに 2 つ目の章見出し（`#`）
#     - slash-between-japanese 和文どうしを空きなしの半角スラッシュで並べた箇所
#     - space-around-brackets  かっこの隣の空白。区切り記号（`） — `）や強調の閉じの隣は許容
#     - long-parenthetical   長すぎる補足（丸かっこの中の和文が 60 字を超える）
#     - kanji-lookalike      漢字に見える康煕部首（`⽇本` の `⽇`）。1 対 1 の置換なので --fix できる
#     - kansuji-counter-suffix 数と「つ」の表記。数は漢数字（`2 つ` → `二つ`）、記号の個数は算用数字
#     - ja-no-weak-phrase    断定を避ける言い回し（「かもしれません」「思います」）
#     - index-term-spacing   索引・用語集の辞書の語と空白だけ違う書き方。--fix できる（改善案 #102）
#     - accidental-emphasis  英数字の直後の `*`・`_` が強調の記号と読まれ、次の記号までが強調になる箇所（改善案 #128）
#     - accidental-index-term 実行結果の `[arm64-darwin27]` のような、索引の語の印と読まれる角かっこ（改善案 #136）
#
# なぜ prh 辞書ではなく Ruby なのか:
#   交ぜ書きは 1 対 1 の置換なので config/textlint_rewrite.yml（prh）へ書けば
#   済むように見えるが、(1) config/ は著者が編集するファイルで vs upgrade が
#   上書きできず、既刊の原稿を抱えた著者へ届かない、(2) prh の指摘はすべて
#   ruleId: prh なので lint.disabled_rules で切ると表記揺れ辞書ごと死ぬ、
#   (3) 対比の書き換えは文脈依存で、prh の expected は --fix が機械的に当てて
#   しまう——の 3 点で採れない。gem 本体に置けば gem の更新だけで届く。
#   仕様: lint-japanese-prose-rules-spec.md §2
#
# 「ら抜き言葉」はここにない:
#   preset-ja-technical-writing の no-dropping-the-ra が既に検出している（textlint 側）。
#
# 依存:
#   - Masking: コード領域の判定（辞書をコード例へ当てないため）
#   - TermPattern: 索引・用語集の語の空白の揺れの照合（綴りを直すときの原稿の書き換えと共有）
#   - MazegakiDictionary: 交ぜ書きの語（採否の基準と、落とした語の理由もあちら側）
#   - MazegakiScanner: MeCab があるときだけ足す第 2 層（mazegaki-two-tier-spec.md）
# ================================================================

require 'yaml'

require_relative '../common'
require_relative '../masking'
require_relative '../math_delimiters'
require_relative '../index_markup'
require_relative '../index/term_pattern'
require_relative 'notation_guard'
require_relative '../pre_process/spot_transformer'
require_relative 'mazegaki_dictionary'
require_relative 'mazegaki_scanner'
require_relative 'novel_checker'

module VivlioStarter
  module CLI
    module Lint
      # 日本語の文へ当てる独自校正ルール（textlint の外側）。
      module ProseChecker
        module_function

        # 1 件の指摘。rule は book.yml の lint.disabled_rules に書く名前と同じ。
        Finding = Data.define(:line, :rule, :label)

        MAZEGAKI_RULE  = 'mazegaki'
        AMBIGUOUS_RULE = 'ambiguous-comparison'
        INDENTED_CODE_RULE   = 'indented-code-block'
        SETEXT_RULE          = 'setext-heading'
        MULTIPLE_CHAPTER_HEADINGS_RULE = 'multiple-chapter-headings'
        SLASH_RULE           = 'slash-between-japanese'
        BRACKET_SPACE_RULE   = 'space-around-brackets'
        LONG_PARENTHETICAL_RULE = 'long-parenthetical'
        KANJI_LOOKALIKE_RULE = 'kanji-lookalike'
        KANSUJI_COUNTER_RULE = 'kansuji-counter-suffix'
        MISSING_PERIOD_RULE  = 'missing-period'
        SENTENCE_LENGTH_RULE = 'sentence-length'
        TEN_RULE             = 'max-ten'
        UNCLOSED_SUPPRESSION_RULE = 'unclosed-suppression'
        WEAK_PHRASE_RULE     = 'ja-no-weak-phrase'
        INDEX_TERM_SPACING_RULE = 'index-term-spacing'
        AFFIX_SPACING_RULE   = 'affix-spacing'
        HIRAGANA_SPACING_RULE = 'hiragana-spacing'
        ACCIDENTAL_EMPHASIS_RULE = 'accidental-emphasis'
        ACCIDENTAL_INDEX_TERM_RULE = 'accidental-index-term'

        # --fix で直せるルール。どれも「この文字列はこう書く」が 1 つに決まる。
        FIXABLE_RULES = [MAZEGAKI_RULE, KANJI_LOOKALIKE_RULE, INDEX_TERM_SPACING_RULE, AFFIX_SPACING_RULE,
                         HIRAGANA_SPACING_RULE].freeze

        # --- 記法の取り違え -----------------------------------------------------

        # 4 スペース以上の字下げで始まる行。CommonMark では字下げコードブロックだが、
        # Vivlio Starter は非対応（§6）。
        INDENTED_LINE = /\A {4,}\S/

        # リスト項目の先頭。字下げ行がリストの続きなら指摘しない。
        LIST_ITEM_HEAD = /\A[ \t]*(?:[-*+]|\d{1,9}[.)])[ \t]/

        # Setext 見出しの下線。`=` なら h1、`-` なら h2 になる。
        # **行末の改行まで見込む。** prose_lines が渡すのは chomp していない生の行で、
        # `\z` だけで閉じると "---\n" に当たらず、指摘が 1 件も出ない（実測で踏んだ）。
        SETEXT_UNDERLINE = /\A {0,3}(=+|-+)[ \t]*\r?\n?\z/

        # 章見出し（ATX の `#` 1 つ）。`##` 以下や `#タグ` は含めない。
        CHAPTER_HEADING = /\A {0,3}\#[ \t]+(\S.*?)[ \t]*\r?\n?\z/

        # 先頭のフロントマター。YAML の `# コメント` を章見出しと読まないために除く
        FRONT_MATTER = /\A---\r?\n.*?^---\r?\n/m

        # 交ぜ書き辞書の第 1 層。MeCab が無くても動く語だけが入っている。
        # 語の採否と、誤検出で落とした語の理由は辞書側に置く。
        # 第 2 層（MeCab 必須の 1,921 語）は MazegakiScanner が持つ。
        MAZEGAKI = MazegakiDictionary::ALL

        # --- 二通りに読める対比 -----------------------------------------------

        # 比較を表す表現。この後ろに否定が来ると「比較対象も否定側なのか」が読めない。
        #
        # **「のように」を入れてはならない。** 実測で 10 件検出し、10 件すべてが誤検出だった
        # （2026-08-18・本書 27 ファイル）。「`@titlepage` のように文字が続く場合は展開され
        # ません」「金のように仕事関数が大きい金属は…」のように、日本語の「のように」は例示・
        # 限定・様態に広く使われ、比較の意味だけを正規表現で切り出す手立てがない。
        # ここに残した 3 つは比較の格助詞「と」を伴うため、構文として比較であることが確定する。
        # 「スレッドのように共有しない」のような形は見逃すが、無視される lint になるよりよい。
        COMPARISON = /と同じよう[にな]|と同様[にのな、]|と同じく/

        # 否定。文末に限らないのは「共有しないため、〜」のように文中へ来るため。
        NEGATION = /ない|ませ[んぬ]|ずに|ず[、。」）]|ぬ[。」）]/

        # Markdown のブロックが始まる行（箇条書き・番号付き・表・見出し・引用）。
        #
        # **段落の切れ目として要る。** これが無いと箇条書きの項目どうしが 1 文へ連結され、
        # 隣り合うだけの行で「比較 → 否定」が成立して誤検出になる（実測で 5 件。
        # 「複数章は `主要参照: …`（カンマ区切り）」という比較表現の無い行が、前の項目の
        # 「と同様の」と繋がって挙がっていた）。表のセルどうしでも同じことが起きる。
        BLOCK_START = /\A[ \t]*(?:[-*+][ \t]|\d+[.)][ \t]|\||\#+[ \t]|>)/

        # --- 文末の句点 ---------------------------------------------------------

        # 段落がひらがなで終わっている＝用言（動詞・形容詞・助動詞）の終止形で終わっている。
        #
        # 日本語の用言は終止形が必ずひらがなになる（`…する` `…ない` `…した` `…です` `…ます`）。
        # 逆に体言止めは名詞で終わるので、漢字・カタカナ・英数字・閉じかっこになる。
        # **末尾 1 文字の種類だけで、句点を求めるべき文と、求めてはいけない書き方が分かれる。**
        #
        # 長音記号 `ー` を入れてはならない——`…のメンバー` のようなカタカナ語の末尾に付き、
        # 体言止めを用言と読み違える。範囲は U+3041〜U+3096 に限る。
        HIRAGANA_END = /[ぁ-ゖ]\z/

        # 小見出しとして書かれた段落（`**独自の装飾を追加する**` のように、段落全体が強調ひとつ）。
        # 組版でも小見出しとして組まれるもので（`PostProcess.mark_strong_headings!` が
        # strong-heading クラスを付ける。本書で 98 件）、見出しに句点は付けない。
        # **強調を外す前の行で判定する**——外すと地の文と見分けが付かなくなる。
        STRONG_HEADING = /\A\*\*[^*\n]+\*\*\z/

        # 文の区切り。句点のほかに表のセル境界（`|`）でも切る——1 行の中で隣り合う
        # だけのセルが 1 文として読まれ、「Kindle と同じく PDF ページを切り出す」と
        # 「文字が選択できず…」が繋がって挙がっていた（実測 1 件）。
        SENTENCE_BREAK = /(?<=。)|(?<=\|)/

        # 指摘を抑止するコメント。正典は NotationGuard 側に一本化してある。
        DISABLE_NEXT_LINE   = NotationGuard::SUPPRESS_NEXT_LINE
        DISABLE_RANGE_OPEN  = NotationGuard::SUPPRESS_START
        DISABLE_RANGE_CLOSE = NotationGuard::SUPPRESS_END

        # 「ない」で終わるが否定ではない語。先に落としてから NEGATION を当てる。
        NOT_NEGATION = /少ない|危ない|もったいない|情けない|切ない|はかない|あどけない|
                        だらしない|とんでもない|さりげない|何気ない|違いない|他ならない|
                        かもしれない|かもしれません/x

        # --- 除外リスト（config/textlint_allowlist.yml） ------------------------

        # 正規表現で書かれたエントリ（`"/(プロジェクト|プロダクト)マネージャ/"`）。
        ALLOWLIST_REGEXP_FORM = %r{\A/(.+)/([imx]*)\z}

        # 除外リストを読んで正規表現の配列にする。
        #
        # **窓口を増やさないために textlint と同じファイルを読む。** 語単位で指摘を
        # 黙らせる窓口はここに一本化されており（`book.yml` の `lint.disabled_terms` は
        # 「指摘したくない語句は config/textlint_allowlist.yml に書きます」という理由で
        # 廃止済み）、独自ルールだけ別の場所を見ると著者が二度学ぶことになる。
        # @return [Array<Regexp>]
        def allowlist_from(path)
          return [] unless path && File.file?(path)

          raw     = YAML.safe_load_file(path, aliases: true)
          entries = raw.is_a?(Hash) ? Array(raw['allow']) : Array(raw)
          entries.filter_map { compile_allowlist_entry(it) }
        rescue StandardError => e
          Common.log_warn("[lint] 除外リストを読み込めませんでした: #{path} (#{e.message})")
          []
        end

        # 除外リストの 1 行を正規表現へ。壊れた正規表現は黙って捨てる
        # （textlint 側が同じファイルを読んで別途エラーにするので、二重に騒がない）。
        def compile_allowlist_entry(entry)
          text = entry.to_s.strip
          return nil if text.empty?

          if (matched = text.match(ALLOWLIST_REGEXP_FORM))
            Regexp.new(matched[1], matched[2].include?('i') ? Regexp::IGNORECASE : nil)
          else
            Regexp.new(Regexp.escape(text))
          end
        rescue RegexpError
          nil
        end

        # 指摘した語句（line の start...finish）を、allowlist に当たる範囲が覆うか。
        #
        # **指摘の範囲をまるごと覆ったときだけ許可する**（textlint の allowlist と同じ判定）。
        # 指摘より長い語句も書ける——「レビューアイコン」と書けば、その中の「レビューア」の
        # 指摘が消える。一部しか覆わない語句では許可しない。allowlist には実際に「括弧」があり、
        # あれは「括弧 => カッコ」を止めるためのもので、「かぎ括弧 => 鉤括弧」まで止める意図ではない。
        #
        # 照らすのは指摘を探したのと同じ文字列（コードを伏せた行・強調を外した行）なので、
        # 位置がずれない。
        def allowed_at?(line, start, finish, patterns)
          patterns.any? do |pattern|
            pos = 0
            covered = false
            # 指摘の始まりより前から始まる当たりだけが覆いうる。重なった当たりも拾うよう 1 字ずつ進める
            while !covered && (matched = pattern.match(line, pos)) && matched.begin(0) <= start
              covered = matched.end(0) >= finish
              pos = matched.begin(0) + 1
            end
            covered
          end
        end

        # 行の中で pattern に当たり、allowlist に覆われていない最初の当たり
        # @return [MatchData, nil]
        def first_unallowed_match(line, pattern, allowlist)
          line.to_enum(:scan, pattern).map { ::Regexp.last_match }
              .find { !allowed_at?(line, it.begin(0), it.end(0), allowlist) }
        end

        # --- 検査 -------------------------------------------------------------

        # 1 ファイルを検査する。
        # @param path [String] 対象の原稿パス
        # @param disabled_rules [Array<String>] book.yml lint.disabled_rules
        # @param allowlist [Array<Regexp>] allowlist_from が返す除外パターン
        # @param parenthetical_max [Integer, :off, nil] book.yml lint.parenthetical_length_max
        # @return [Array<Finding>]
        # @param index_terms [Array<String>] 索引・用語集の辞書の語（index-term-spacing に使う）
        # @param ten_max [Integer, :off, nil] .textlintrc.yml の max-ten の max（読点の上限）
        # @param web_novel [Boolean] notation.web_novel（小説の規則が投稿サイトの記法を読み替えた字で見る）
        # @param vertical [Boolean] 縦書きの本か（小説の規則の半角の数字）
        def check(path, disabled_rules: [], allowlist: [], parenthetical_max: nil, sentence_max: nil, index_terms: [],
                  ten_max: nil, web_novel: false, vertical: false)
          # 複数行の HTML コメント（章末の執筆メモなど）は、どの規則でも見ない（改善案 #204）。
          # 紙面に出ず、上流の textlint も検査しない。メモの中の区切り線 `====` を setext 見出しと取り、
          # 句点を打たない箇条書きを一文とみなしていた。行数と位置は保つので、行番号はそのまま
          text  = Masking.blank_comment_blocks(File.read(path, encoding: 'UTF-8'))
          rules = Array(disabled_rules).map(&:to_s)
          # 文体の規則は、出典の囲み（`:::{.references}`）を見ない（改善案 #196）。記法の誤読を見る規則と
          # 康煕部首（字の誤り。題を PDF から引き写すと紛れ込む）は、出典の中も見るので text を渡す
          prose = NotationGuard.blank_sources(text)

          findings = []
          findings.concat(mazegaki_findings(prose, allowlist)) unless rules.include?(MAZEGAKI_RULE)
          findings.concat(ambiguous_findings(prose, allowlist)) unless rules.include?(AMBIGUOUS_RULE)
          findings.concat(indented_code_findings(text))        unless rules.include?(INDENTED_CODE_RULE)
          findings.concat(setext_findings(text))               unless rules.include?(SETEXT_RULE)
          findings.concat(multiple_chapter_heading_findings(text)) unless rules.include?(MULTIPLE_CHAPTER_HEADINGS_RULE)
          findings.concat(slash_findings(prose, allowlist))    unless rules.include?(SLASH_RULE)
          findings.concat(accidental_emphasis_findings(text))  unless rules.include?(ACCIDENTAL_EMPHASIS_RULE)
          findings.concat(accidental_index_term_findings(text)) unless rules.include?(ACCIDENTAL_INDEX_TERM_RULE)
          findings.concat(bracket_space_findings(prose, allowlist)) unless rules.include?(BRACKET_SPACE_RULE)
          findings.concat(missing_period_findings(text))       unless rules.include?(MISSING_PERIOD_RULE)
          unless rules.include?(LONG_PARENTHETICAL_RULE) || parenthetical_max == :off
            findings.concat(long_parenthetical_findings(text, parenthetical_max || PARENTHETICAL_MAX))
          end
          unless rules.include?(SENTENCE_LENGTH_RULE) || sentence_max == :off
            findings.concat(sentence_length_findings(text, sentence_max || SENTENCE_LENGTH_MAX))
          end
          unless rules.include?(TEN_RULE) || ten_max == :off
            findings.concat(ten_findings(text, ten_max || TEN_MAX))
          end
          findings.concat(kanji_lookalike_findings(text, allowlist)) unless rules.include?(KANJI_LOOKALIKE_RULE)
          findings.concat(kansuji_counter_findings(prose, allowlist)) unless rules.include?(KANSUJI_COUNTER_RULE)
          findings.concat(weak_phrase_findings(prose, allowlist)) unless rules.include?(WEAK_PHRASE_RULE)
          findings.concat(unclosed_suppression_findings(text)) unless rules.include?(UNCLOSED_SUPPRESSION_RULE)
          unless rules.include?(INDEX_TERM_SPACING_RULE)
            findings.concat(index_term_spacing_findings(prose, index_terms, allowlist))
          end
          findings.concat(affix_spacing_findings(prose, allowlist)) unless rules.include?(AFFIX_SPACING_RULE)
          findings.concat(hiragana_spacing_findings(prose, allowlist)) unless rules.include?(HIRAGANA_SPACING_RULE)
          # 小説の規則（規則の組 novel だけ）は、読者が見る字で見るので、記法を読み替えた行を渡す。
          # ほかの組は全部を切っているので、読み替えの手間を掛けない
          unless (NovelChecker::RULES - rules).empty?
            guarded = prose_lines(NotationGuard.strip_notation(text, web_novel:))
            findings.concat(NovelChecker.findings(text, guarded, disabled_rules: rules, web_novel:, vertical:))
          end
          findings
        rescue Errno::ENOENT => e
          Common.log_warn("[lint] ファイルを読み込めませんでした: #{path} (#{e.message})")
          []
        end

        # 交ぜ書きの指摘。コード領域は Masking が除くので、コード例の中の語は拾わない。
        #
        # allowlist は「この語句はこのままでよい」という語彙の宣言なので、**語句を指摘する
        # 規則**（交ぜ書き・康煕部首・空白・数の表記・スラッシュ・弱い表現）に効かせる。
        # 文や記法を見る規則（句点・文の長さ・字下げなど）には効かせない。
        # 一つの語句を書いても、文の組み立ての指摘は消えるべきでないため。
        # それらを外すときは `<!-- no-lint -->` か `lint.disabled_rules` を使う。
        # 二通りに読める対比は、比較から否定までを覆う言い回しを書いたときだけ効かせる
        # （語句一つでは消えない・改善案 #211・ambiguous_comparison）。
        def mazegaki_findings(text, allowlist = [])
          authored_prose_lines(text).flat_map do |lineno, line|
            protected_line, = protect_furigana(Masking.protect_code(line).first)
            # 辞書は**読者が見る文字列**に当てる。生の行に当てると、語の途中に入った
            # 強調で両方向に壊れる（`結**合し**直した` の誤検出、`だ**円**` の取りこぼし）。
            # 仕様: inline-emphasis-word-split-spec.md
            body, = Masking.strip_emphasis(protected_line)
            hits = MAZEGAKI.filter_map do |pattern, expected|
              matched = first_unallowed_match(body, pattern, allowlist) or next

              [matched[0], expected]
            end
            hits.concat(scanner_hits(body, allowlist))

            drop_subsumed(hits.uniq).map do |found, expected|
              Finding.new(line: lineno, rule: MAZEGAKI_RULE, label: "#{found} => #{expected}")
            end
          end
        end

        # 第 2 層（MeCab の形態素境界を見る語）の指摘。MeCab が無ければ常に空になり、
        # 第 1 層だけで動く。仕様: mazegaki-two-tier-spec.md §2
        def scanner_hits(body, allowlist)
          MazegakiScanner.scan(body).filter_map do |found, expected, start, finish|
            [found, expected] unless allowed_at?(body, start, finish, allowlist)
          end
        end

        # 同じ行で長い語が当たっているなら、その一部でしかない語は出さない。
        # 「障がい者」の行は「障がい」にも当たるので、放っておくと 1 箇所に 2 件並ぶ。
        # 残すのは長いほう——「障がい者 => 障碍者」のほうが、著者が直す形に近い。
        #
        # 限界: 「障がい者手帳。障がいのある方」のように 1 行へ両方が出ると、
        # 短いほうの指摘まで畳まれる（検出は語ごとに行 1 件なので、2 つ目の
        # 「障がい」を別に数える術がない）。`--fix` は両方とも置換するため実害は小さい。
        def drop_subsumed(hits)
          hits.reject do |(word, _)|
            hits.any? { |(other, _)| other != word && other.include?(word) }
          end
        end

        # --- 和文どうしの並列スラッシュ ----------------------------------------

        # 和文の 1 文字。並列の両側が和文かどうかの判定に使う。
        JAPANESE_CHAR = /[ぁ-んァ-ヴー々〆一-龥]/

        # スラッシュで隣り合う 2 語。表のセル境界（`|`）と、括弧・句読点は越えない——
        # 越えると地の文を巻き込み、`生成された扉絵/装飾などの画像を削除` のように
        # どこが問題なのか読み取れない見出しになる（実測）。
        SLASH_BOUNDARY = %r{[^\s/|（）()「」『』【】、。，．]}
        SLASH_PAIR = /(#{SLASH_BOUNDARY}{1,6})([ \t]*\/[ \t]*)(#{SLASH_BOUNDARY}{1,6})/

        # 前後の両方に空きのある区切り（`コードブロック / テーブル`）
        SPACED_SLASH = %r{\A[ \t]+/[ \t]+\z}

        # 和文どうしを、空きなしの半角スラッシュで並べた箇所（`有効/無効`）。
        #
        # **両側が和文のときだけ**を見る。片側でも欧文なら黙る理由は 2 つあり、どちらも
        # 本書の原稿から出た実例である。
        #   - `EPUB / Kindle` のような欧文の並列は、詰めると一語に見えて読みにくい。
        #     日本語の技術書で広く使われる書き方なので、叩くべきではない（実測 270 件）。
        #   - `しきい周波数 / Hz` は**単位を表す除算**で、`・` に置き換えると意味が変わる。
        # textlint の `ja-no-space-around-slash` はこの区別を持たず、空きの有無だけで
        # 叩くため、本ルールで置き換えている（切り替えは lint.rb の SUPERSEDED_TEXTLINT_RULES）。
        #
        # **前後に空きのある ` / ` も黙る。** 本書では「・」が「と」、「 / 」が「どれか一つ」を
        # 表している（実測: 和文の並列は中黒 544 件、空きありのスラッシュは全件が
        # 「どれか一つ」——`（コードブロック / テーブル / 画像）` は直後に来るどれかが対象）。
        # `・` に直すと「全部」の意味に変わってしまう。全角 `／` との違いは字幅だけで、
        # 前後に空きがあれば半角でも間合いが取れる。欧文の `EPUB / Kindle` を見逃すのと
        # 同じ理由である。詰まって見えるのは空きのない形（片側だけ空いた形を含む）に限る。
        #
        # **この「どれか一つ」は和文の並列についての話である。** 欧文どうしの並びは
        # `HTML / CSS / JavaScript` のように一式を指すこともあり、意味を縛っていない。
        #
        # **`・` の並びの中の `/` も黙る。** `文字数・行数・文/節統計` は「文字数」「行数」
        # 「文/節統計」の 3 項目で、`・` より `/` を強く結ぶ書き分けである（`索引/用語集辞書`・
        # `設定キーを足す/やめる` も同じ形）。判定は左右の捕獲（各 6 字まで）に `・` があるか
        # だけを見る。文単位に広げると「リンク・画像の基本検証を有効/無効にする」のように
        # 無関係な `・` と同居しただけの `/` まで黙ってしまう。窓の外にある `・`
        # （`運転免許・IT資格（基本情報技術者/応用情報技術者）`）は指摘されるが、
        # **検出して著者に委ねる**ほうを採る——lint の役目は候補を示すことで、まれな誤検出は
        # `<!-- no-lint -->` で受ければよい（本書での誤検出は 0 件）。
        #
        # 直し方を著者に委ねる（`--fix` しない）のは、`・` と ` / ` のどちらが合うかが
        # 意味で決まるため。見出しで両方を示す。
        def slash_findings(text, allowlist = [])
          prose_lines(text).flat_map do |lineno, line|
            protected_line, = Masking.protect_code(line)
            slash_pairs(protected_line).filter_map do |left, separator, right, start, finish|
              next if allowed_at?(protected_line, start, finish, allowlist)

              Finding.new(line: lineno, rule: SLASH_RULE,
                          label: "#{left}#{separator}#{right} は和文どうしの並列です" \
                                 '（並べるなら `・`、どれか一つなら前後に空きを入れた ` / ` か全角 `／` に）')
            end
          end
        end

        # 1 行から、両側が和文で、空きなしで、`・` の並びの外にあるスラッシュだけを拾う
        # @return [Array<Array(String, String, String, Integer, Integer)>] 左・区切り・右と、allowlist で覆う範囲
        def slash_pairs(line)
          pairs = []
          line.scan(SLASH_PAIR) do
            matched = ::Regexp.last_match
            left, separator, right = matched[1], matched[2], matched[3]
            next unless left[-1].match?(JAPANESE_CHAR) && right[0].match?(JAPANESE_CHAR)
            next if separator.match?(SPACED_SLASH)
            next if "#{left}#{right}".include?('・')

            # allowlist で覆う範囲は、スラッシュと両隣の 1 字（左右 6 字の窓まで含めると、
            # 「前書き/後書き」と書いても「前書き/後書きを付け」を覆えない）
            slash_at = matched.begin(0) + left.length
            pairs << [left, separator, right, slash_at - 1, slash_at + separator.length + 1]
          end
          pairs
        end
        private_class_method :slash_pairs

        # --- 意図しない強調になる `*`・`_` ----------------------------------------

        # 地の文の `A*探索` の `*` は、Markdown では強調の記号にもなれる。同じ段落に次の `*` があると、
        # その間が強調（本の CSS では下線）になり、`*` は 2 つとも消える（改善案 #128。spiral-ruby の
        # 61 章で「A*も骨格は同じです。…A*はここに」が「A も骨格…A はここに」と下線付きで組まれた）。
        #
        # 対の作り方は VFM（2.7.2）の実測に合わせる。CommonMark の決まりとは違うところがある:
        #   - `*`・`_` とも、後ろに空白でない字が続けば開く。語の途中の `_` も開く
        #     （`p_k = a_k+p_(k-1)` → `p<em>k = a_k+p</em>(k-1)`）
        #   - `*` は前が空白でなければ閉じる。`_` はさらに、後ろに英数字が続くと閉じない
        #     （`x_k = y_k` も `snake_case_name` も強調にならない）
        #
        # 知らせるのは、対になって強調ができ、しかも開きの記号の直前が英数字のものだけ。
        # 意図した強調（`*Elements*,`・`これは*重要*です`）は、開きの前が空白・約物・和文になる。
        # 対にならない `*`（掛け算の `a*b` が 1 つだけ）は紙面に害がないので知らせない。
        def accidental_emphasis_findings(text)
          emphasis_units(text).flat_map do |start, raw|
            masked = mask_for_emphasis(raw)
            %w[* _].flat_map { emphasis_pairs(masked, it) }.filter_map do |open, close|
              next unless open.positive? && masked[open - 1].match?(/[A-Za-z0-9]/)

              char = raw[open]
              excerpt = raw[open - 1..close].gsub(/\s+/, ' ')
              excerpt = "#{excerpt[0, 12]}…#{excerpt[-6..]}" if excerpt.length > 20
              Finding.new(line: start + raw[0, open].count("\n"), rule: ACCIDENTAL_EMPHASIS_RULE,
                          label: "「#{excerpt}」の `#{char}` が強調の記号と読まれ、間が強調になります" \
                                 "（字として書くなら `#{raw[open - 1]}\\#{char}`#{'、式なら `$…$`' if char == '_'}）")
            end
          end
        end

        # --- 索引の語の印と読まれる角かっこ -------------------------------------

        # 実行結果や識別子の角かっこ。英字・数字に `-`・`_`・`/`・`:` が混じる綴りは、語ではなく
        # 機械の文字列（`[arm64-darwin27]`・`[x86_64-linux]`・`[ruby-talk:00382]`）。
        INDEX_TERM_LIKE_DATA = %r{\A(?=[^\s]*\d)(?=[^\s]*[-_/:])[\x21-\x7e]+\z}

        # 地の文の `[…]` は索引の語の印 `[用語]` で、角かっこが消えて語が索引に載る（改善案 #136）。
        # 読みの無い印で、中身が機械の文字列に見えるものを知らせる。`[UTF-8]` のように索引に
        # 載せたい語にも当たるが、読みを添えた印（`[UTF-8|ゆーてぃーえふえいと]`）は知らせない。
        # 実行結果の囲み（:::{.output}・:::{.terminal}）の中は印と読まないので、authored_prose_lines
        # が除くまま知らせない。HTML コメントの中は組まれないので見ない。手元の本で当たったのは、実行結果の 4 件と、リンクの文字の
        # `[[ruby-talk:00382] Re: …](URL)` の 2 件だけだった（2026-11-15）。
        def accidental_index_term_findings(text)
          labels = IndexMarkup.link_labels(text)
          authored_prose_lines(text).flat_map do |lineno, line|
            visible = line.gsub(/<!--.*?-->/) { ' ' * it.length }.gsub(Masking::KEYCAP) { "\u0001" * it.length }
            protected_line, = Masking.protect_code(visible)
            protected_line, = IndexMarkup.protect_math(protected_line)
            protected_line.to_enum(:scan, IndexMarkup::TERM_ONLY_PATTERN).filter_map do
              match = ::Regexp.last_match
              inner = match[1]
              next if IndexMarkup.skip_term?(inner) || IndexMarkup.other_notation?(match, labels)
              next unless inner.match?(INDEX_TERM_LIKE_DATA)

              Finding.new(line: lineno, rule: ACCIDENTAL_INDEX_TERM_RULE,
                          label: "`[#{inner}]` は索引の語の印と読まれ、角かっこが消えて索引に載ります" \
                                 "（実行結果なら :::{.output} に入れる。地の文で角かっこを見せるなら " \
                                 "`&#91;#{inner}&#93;`。索引に載せるなら `[#{inner}|よみ]` と読みを添える）")
            end
          end
        end

        # 強調が閉じる範囲（段落・リストの項目・見出し・表のセル）ごとの原稿。
        # @return [Array(Integer, String)] 先頭の行番号と、行をつないだ原稿
        def emphasis_units(text)
          units = []
          authored_prose_lines(text).each do |lineno, line|
            body = line.chomp
            if body.strip.empty?
              units << nil
              next
            end

            last = units.last
            if last && !body.match?(BLOCK_START) && last[:next] == lineno && !last[:table]
              last[:raw] << "\n" << body
            elsif body.lstrip.start_with?('|')
              # 表のセルどうしでは強調は閉じない。セルを空白に替えた区切りで分ける
              body.split('|').each { units << { start: lineno, raw: +it, table: true } }
              units << nil
              next
            else
              units << { start: lineno, raw: +body, table: false }
            end
            units.last[:next] = lineno + 1
          end
          units.compact.map { [it[:start], it[:raw]] }
        end
        private_class_method :emphasis_units

        # 強調の対に関わらない所を、長さを変えずに伏せる（位置を原稿と合わせたまま数えるため）。
        # 伏せる字は空白でも英数字でもない字にする——空白にすると、隣の記号が開けなくなる
        EMPHASIS_NEUTRAL = "\u0001"
        EMPHASIS_MASKS = [
          /\A[ \t]*(?:[-*+]|\d{1,9}[.)])[ \t]/,   # リストの記号（`* 項目`）
          /\A[ \t]*(?:\#{1,6}[ \t]|>[ \t]?)/,     # 見出し・引用の記号
          Masking::INLINE_CODE_SPAN,
          *MathDelimiters::ALL,
          Masking::URL,
          /\]\([^()\n]*\)/,                       # リンク・画像の行き先（`images/a_b.png`）
          /\{[^{}\n]*\}/,                         # 属性・振り仮名（`{#fig:a_b}`）
          /<[^>\n]*>/,                            # HTML のタグとコメント
          /@[a-z]+:[^\s　、。）]+/,               # 書籍の指示（`@chapref:ch-a_b`）
          /\\[*_]/,                               # 字として書いた記号（`A\*`）
          /\*\*|__/                               # 太字の記号
        ].freeze

        def mask_for_emphasis(raw)
          EMPHASIS_MASKS.reduce(raw.dup) do |masked, pattern|
            masked.gsub(pattern) { it.gsub(/[^\n]/, EMPHASIS_NEUTRAL) }
          end
        end
        private_class_method :mask_for_emphasis

        # VFM と同じ順で記号の対を作る。開いた記号は、閉じられる記号が来るまで持ち越す
        # @return [Array(Integer, Integer)] 開きと閉じの位置
        def emphasis_pairs(masked, char)
          pairs = []
          open = nil
          masked.each_char.with_index do |current, i|
            next unless current == char

            before = i.positive? ? masked[i - 1] : nil
            after = masked[i + 1]
            if open.nil?
              open = i if after && !after.match?(/\s/)
            elsif before && !before.match?(/\s/) && (char == '*' || after.nil? || !after.match?(/[A-Za-z0-9]/))
              pairs << [open, i]
              open = nil
            end
          end
          pairs
        end
        private_class_method :emphasis_pairs

        # --- 長すぎる補足 -----------------------------------------------------

        # 丸かっこの中身（入れ子は追わない。原稿では入れ子のかっこを使わない）
        PARENTHETICAL = /（([^（）]*)）/

        # 補足として許す和文の長さの既定値（book.yml の lint.parenthetical_length_max で変えられる）。
        # **本書での最長は 39 字**なので、60 字は「読みながら本筋を見失う」ほど
        # 伸びた補足だけに当たる高さである。
        PARENTHETICAL_MAX = 60

        # 和文の長さを測るときに落とすもの。インラインコードの目印と、欧文の連なり。
        # `（yellow / orange / red / magenta / …）` のような値の列挙は**補足ではなく一覧**で、
        # 字数で叩いても直しようがない（実測: 生の長さで並べると上位はすべてこの形だった）。
        LATIN_RUN = %r{[A-Za-z0-9_.:#@%\-/ ]+}

        # 一文として許す和文の長さの既定値（book.yml の lint.sentence_length_max で変えられる）。
        # 本書 3041 文の和文の長さは中央 27 字・平均 29 字・最大 94 字なので、100 字は
        # 「これまで書いてきたどの文よりも長い」ところに立つ歯止めになる。
        SENTENCE_LENGTH_MAX = 100

        # 長すぎる補足の指摘。
        #
        # `sentence-length` は丸かっこの中を数えない設定にしてある（`.textlintrc.yml`）。
        # 読者はかっこを読み飛ばして本筋を追えるので、一文の読みにくさを測るには外すのが
        # 実態に合う——本書では 66 件の指摘のうち 30 件が、補足のぶんで上限を超えていた。
        # そのぶん「かっこの中だけが伸びる」書き方を見張る役がいるので、こちらで受ける。
        #
        # **句点で区切って数える。** `（…など。単位を省略すると mm 扱い）` のように、
        # 補足の中に 2 文入ることがある。まとめて数えると、短い文の集まりが長い補足に見える。
        def long_parenthetical_findings(text, limit = PARENTHETICAL_MAX)
          prose_lines(text).flat_map do |lineno, line|
            protected_line, spans = Masking.protect_code(line)
            long_parentheticals(protected_line, limit).map do |part, length|
              snippet = Masking.restore_code(part, spans).strip[0, 20]
              Finding.new(line: lineno, rule: LONG_PARENTHETICAL_RULE,
                          label: "（#{snippet}…）は補足として長すぎます" \
                                 "（和文 #{length} 字。文を分けるか、かっこの外へ出してください）")
            end
          end
        end

        # 文末に句点が無い段落を指摘する。textlint の `ja-no-mixed-period` の置き換え。
        #
        # **体言止めは指摘しない。** あちらは段落の末尾が句点でなければ一律に叩くが、
        # 日本語には句点を付けない書き方がある。実測（本書 39 件）では 12 件がそれで、
        # `**用途**: PDF閲覧、電子配布` のような定義、図に添えるキャプション、読点で
        # 終えて次のブロックへ続ける書き方まで「句点を付けよ」と言っていた。見分けは
        # 末尾 1 文字で付く（HIRAGANA_END）。
        #
        # 記法を先に中和するのは、`:::{.output}` の実行結果を文として読ませないため
        # （G1。機械が出した文字列に句点を求めても著者は直しようがない）。行数は
        # 保存されるので、指摘の行番号は原稿のままになる。
        #
        # 箇条書き・見出し・表・引用で始まる段落は見ない。項目や見出しに句点を付けない
        # のは一般の作法で、textlint 側も `ListItem` を最初から除外している。
        #
        # 助詞で終わる形（`…という自然な習慣で` `…用語集へ`）は残る。文ではないので
        # 指摘は正しくないが、助詞の一覧を抱えるより `<!-- no-lint -->`
        # で抑えるほうが軽いと判断した（実測で本書 2 件）。
        #
        # 小さな挿絵の吹き出し（`:::{.spot-right}`・`.spot-left`・`.spot-center` の一つ目の段落）も見ない
        # （改善案 #158・#168）。
        # 吹き出しは漫画と同じく句点を付けないのがふつうの書き方で、「！」「？」で終わる
        # 吹き出しとそろえるため、著者は直さない。外すのは句点の点検だけで、表記ゆれなどは
        # 地の文と同じに調べる。囲みの二つ目より後の段落も、今までどおり調べる。
        #
        # 次の塊がディスプレイ数式の段落も見ない（改善案 #196）。「`x^2 = x` を変形した」「すなわち」のように、
        # 文が数式をはさんで続く書き方である。
        #
        # `--fix` はしない——句点を足すのか体言止めに直すのかは、著者にしか決められない。
        def missing_period_findings(text)
          guarded = NotationGuard.strip_notation(text)
          original = text.lines
          sources = prose_lines(guarded).to_h { |lineno, line| [lineno, line.strip] }
          paragraphs = prose_paragraphs(guarded)
          balloons = balloon_starts(text, paragraphs)

          paragraphs.filter_map do |paragraph|
            body = paragraph[:text]
            next if body.match?(BLOCK_START) || !body.match?(HIRAGANA_END)
            next if strong_heading?(paragraph, sources) || balloons.include?(paragraph[:start])
            next if continues_into_display_math?(original, paragraph[:last])

            Finding.new(line: paragraph[:last], rule: MISSING_PERIOD_RULE,
                        label: '文末に句点「。」がありません')
          end
        end

        # 行 lineno の次の塊（空行を飛ばした最初の行）がディスプレイ数式か。数式は strip_notation が
        # 消しているので、原文を見る
        def continues_into_display_math?(original, lineno)
          original.drop(lineno).find { !it.strip.empty? }.to_s.match?(/\A[ \t]*\$\$/)
        end
        private_class_method :continues_into_display_math?

        # 小さな挿絵の囲みごとに、一つ目の段落の開始行。囲みの見分けは前処理
        # （PreProcessCommands::SpotTransformer）と同じものを使う。strip_notation は行数を
        # 保つので、原文の行番号と段落の行番号はそろっている。
        # @return [Set<Integer>]
        def balloon_starts(text, paragraphs)
          PreProcessCommands::SpotTransformer.each_block(text).filter_map do |block, close_line|
            inside = (block.line + 1)...close_line
            paragraphs.find { inside.cover?(it[:start]) }&.fetch(:start)
          end.to_set
        end
        private_class_method :balloon_starts

        # 段落が小見出し（`**…**` 1 行）か。強調を外す前の原文で見る。
        def strong_heading?(paragraph, sources)
          paragraph[:start] == paragraph[:last] &&
            STRONG_HEADING.match?(sources[paragraph[:last]].to_s)
        end
        private_class_method :strong_heading?

        # 1 行から、上限を超える補足を [文, 和文の長さ] で拾う
        def long_parentheticals(line, limit)
          line.to_enum(:scan, PARENTHETICAL).flat_map do
            ::Regexp.last_match(1).split('。').filter_map do |part|
              length = japanese_length(part)
              [part, length] if length > limit
            end
          end
        end
        private_class_method :long_parentheticals

        # 和文としての長さ。インラインコード・丸かっこの中・欧文は、読む負担が字数に
        # 比例しないので数えない。退避済みの目印（`long-parenthetical` の経路）と、
        # 生のバッククォート（`sentence-length` の経路）の両方を落とす。
        # 数式の代わりに置いた字（NotationGuard::MATH_STAND_IN）も、欧文と同じく数えない（改善案 #207）
        def japanese_length(part)
          part.gsub(/#{Masking::CODE_SPAN_PLACEHOLDER_PREFIX}\d+__/, '')
              .gsub(Masking::INLINE_CODE_SPAN, '')
              .gsub(PARENTHETICAL, '')
              .gsub(LATIN_RUN, '')
              .delete(NotationGuard::MATH_STAND_IN)
              .length
        end
        private_class_method :japanese_length

        # --- 一文の長さ ---------------------------------------------------------

        # 上限を超える文を指摘する。textlint の `sentence-length` の置き換え。
        #
        # **あちらは記法を外したあとの素の文字数を数える。** バッククォートは落ちるのに
        # 中身は残るため、`:::{.sideimage-right}` のような記法が 21 字として効いていた。
        # 設定の `skipPatterns` では届かない——数えられる時点でコードだった痕跡が無いため、
        # ルールごとこちらへ移した（実測: 本書の指摘 24 件を和文で測り直すと 69・65・52…
        # で、どれも読んで長い文ではなかった）。
        #
        # 丸かっこの中を数えないのは textlint 側の設定から引き継いだもの。読者は補足を
        # 読み飛ばして本筋を追えるので、一文の読みにくさを測るには外すほうが実態に合う
        # （かっこの中だけが伸びる書き方は `long-parenthetical` が受ける）。
        #
        # `--fix` はしない（どこで文を切るかは著者が決めること）。
        def sentence_length_findings(text, limit = SENTENCE_LENGTH_MAX)
          prose_paragraphs(NotationGuard.strip_notation(text)).flat_map do |paragraph|
            offset = 0

            paragraph[:text].split(SENTENCE_BREAK).filter_map do |sentence|
              start   = offset
              offset += sentence.length
              next if japanese_length(sentence) <= limit

              Finding.new(line: line_at(paragraph, start), rule: SENTENCE_LENGTH_RULE,
                          label: "一文が長すぎます（和文 #{limit} 字を超過）")
            end
          end
        end

        # --- 一文の読点の数 ---------------------------------------------------

        TEN = '、'
        TEN_MAX = 3

        # 読点の前後で、名詞に挟まれているかを見るときに飛ばす記号（上流と同じく括弧は見ない）
        TEN_BRACKETS = %w[（ ） ( ) 「 」 『 』 ［ ］ [ ]].freeze

        # 読点を数えない段落（表・見出し・引用）。箇条書きの項目は数える
        TEN_SKIPPED_BLOCK = /\A[ \t]*(?:\||\#+[ \t]|>)/

        # 文の切れ目。句点・疑問符・感嘆符と、表のセル境界
        TEN_SENTENCE_BREAK = /(?<=[。？！?!])|(?<=\|)/

        # 画像（代替テキストごと数えない）
        TEN_IMAGE = /!\[[^\]]*\]\([^)]*\)/

        # 一文の読点の数。上流の max-ten の置き換え（lint.rb の SUPERSEDED_TEXTLINT_RULES）。
        #
        # **丸かっこの外と中を別に数える。** 上流は一文の読点をすべて数えるので、本筋の文に
        # 2 つ、補足に 2 つでも「4 つ」と指摘していた。sentence-length が丸かっこの中を数えない
        # のと同じ理由で、読者は補足を読み飛ばして本筋を追える。ただし補足の中を数えないと、
        # 補足にいくら読点を打っても指摘されない（長さと違い、補足の読点を別に見る規則が無い）。
        # そこで丸かっこの中は、一つずつ別の文として同じ上限で数える。
        #
        # **名詞に挟まれた読点は数えない**（上流の strict: false と同じ）。「赤、青、黄」のような
        # 並列は、文を読みにくくしない。判定には MeCab を使う（交ぜ書きの第 2 層と同じ解析）。
        # MeCab が無い環境では挟まれた読点も数える——指摘が増える側に倒し、見逃さない。
        #
        # **カギかっこの中も別に数える**（改善案 #196）。引いた言葉の読点は引いた人の文の区切りで、書き手は
        # 地の文を切れても引用の中は変えられない。数えないと、引用に読点をいくら打っても、また
        # 地の文の考えをカギかっこで長く書いても指摘されないので、外さずに別の文として数える。
        #
        # **数える範囲は上流と同じにする。** 段落と箇条書きの項目だけを見て、見出し・表・引用は
        # 見ない（上流は Paragraph だけを見て、引用の中は飛ばす）。画像の代替テキストも数えない
        # （上流の指摘は .textlintrc.yml の node-types フィルタが Image の範囲で消していた）。
        # 文は句点のほか「？」「！」でも切る（上流の sentence-splitter と同じ）。
        #
        # 上限は `.textlintrc.yml` の `max-ten.max` を読む（31 章の説明どおりの場所）。
        # `--fix` はしない（どこで文を切るかは著者が決めること）。
        def ten_findings(text, limit = TEN_MAX)
          prose_paragraphs(NotationGuard.strip_notation(text)).flat_map do |paragraph|
            next [] if paragraph[:text].match?(TEN_SKIPPED_BLOCK)

            # 画像は文に分ける前に伏せる（代替テキストの句点で画像が途中から切れ、伏せ損なう）
            body = paragraph[:text].gsub(TEN_IMAGE) { 'x' * it.length }
            # カギかっこの範囲も文に分ける前に取る（引いた言葉の句点で、開きと閉じが別の文に分かれる）
            quotes = quote_ranges(body)
            offset = 0
            body.split(TEN_SENTENCE_BREAK).flat_map do |sentence|
              start   = offset
              offset += sentence.length
              ten_counts(sentence, quotes.map { (it.begin - start)..(it.end - start) }).filter_map do |where, positions|
                count = positions.size
                next if count <= limit

                # 行は上限を超えた読点の行にする（上流と同じ）。文の頭の行だと、段落の頭の
                # 記法（`@vspace` の行など）や、何行も前の行を指してしまう
                Finding.new(line: line_at(paragraph, start + positions[limit]), rule: TEN_RULE,
                            label: "#{where}が #{count} 個あります（上限 #{limit} 個。文を分けるか、読点を減らしてください）")
              end
            end
          end
        end

        # 文の読点を、かっこの外と、丸かっこ・カギかっこごとに数える。入れ子なら内側のかっこに数える。
        # インラインコードの中は数えない（字数を保ったまま伏せるので、位置はずれない）。
        # @param quotes [Array<Range>] カギかっこの範囲（文の中の位置。文の外にはみ出してよい）
        # @return [Array<Array(String, Array<Integer>)>] [数えた所の呼び名, 数えた読点の文の中の位置]
        def ten_counts(sentence, quotes = [])
          masked = sentence.gsub(Masking::INLINE_CODE_SPAN) { 'x' * it.length }
          parentheticals = masked.to_enum(:scan, PARENTHETICAL).map { ::Regexp.last_match.then { it.begin(0)..(it.end(0) - 1) } }
          enclosures = (parentheticals.map { ['丸かっこの中の読点', it] } + quotes.map { ['カギかっこの中の読点', it] })
                       .sort_by { |_, range| range.size }
          sandwiched = noun_sandwiched_tens(masked)

          counted = Hash.new { |hash, key| hash[key] = [] }
          masked.each_char.with_index do |char, index|
            next unless char == TEN && !sandwiched.include?(index)

            counted[enclosures.find { |_, range| range.cover?(index) }] << index
          end
          counted.map { |enclosure, positions| [enclosure&.first || '一文の読点', positions] }
        end
        private_class_method :ten_counts

        # いちばん外側のカギかっこ（「」『』）の範囲。閉じの無い開きは範囲にしない
        QUOTE_PAIRS = { '「' => '」', '『' => '』' }.freeze

        # @return [Array<Range>] かっこ自身を含む範囲
        def quote_ranges(text)
          ranges = []
          index = 0
          while (open = text.index(/[「『]/, index))
            close = closing_quote_index(text, open)
            ranges << (open..close) if close
            index = (close || open) + 1
          end
          ranges
        end
        private_class_method :quote_ranges

        def closing_quote_index(text, open)
          stack = []
          text[open..].each_char.with_index(open) do |char, index|
            if QUOTE_PAIRS.key?(char) then stack.push(QUOTE_PAIRS[char])
            elsif char == stack.last
              stack.pop
              return index if stack.empty?
            end
          end
          nil
        end
        private_class_method :closing_quote_index

        # カギかっこの中を空白にする（位置は保つ）
        def blank_quotes(line)
          quote_ranges(line).reduce(line.dup) do |blanked, range|
            blanked[range] = blanked[range.begin] + (' ' * (range.size - 2)) + blanked[range.end]
            blanked
          end
        end
        private_class_method :blank_quotes

        # 名詞と名詞に挟まれた読点の位置（括弧は飛ばして隣を見る）。MeCab が無ければ空。
        def noun_sandwiched_tens(sentence)
          return Set.new unless MazegakiScanner.available?

          morphemes = MazegakiScanner.morphemes_of(sentence)
                                     .reject { |start, finish, _| TEN_BRACKETS.include?(sentence[start...finish]) }
          morphemes.each_with_index.filter_map do |(start, finish, _), index|
            next unless sentence[start...finish] == TEN && index.positive?

            before = morphemes[index - 1]
            after  = morphemes[index + 1]
            start if noun_like?(sentence, before) && noun_like?(sentence, after)
          end.to_set
        end

        # 数式の代わりに置いた字（`少年時代 $\frac{x}{6}$、ひげが…`）は、数や式を名指す名詞として扱う
        # （改善案 #207）。MeCab は記号と読むので、名詞として扱わないと数式を並べた読点まで数えてしまう
        def noun_like?(sentence, morpheme)
          return false unless morpheme

          start, finish, pos = morpheme
          pos == '名詞' || sentence[start...finish] == NotationGuard::MATH_STAND_IN
        end
        private_class_method :noun_like?
        private_class_method :noun_sandwiched_tens

        # --- かっこの隣の空白 -------------------------------------------------

        OPENING_BRACKETS = %w[（ ［ 「 『].freeze
        CLOSING_BRACKETS = %w[） ］ 」 』].freeze

        # 空白の反対側にあれば、その空白は区切りのために置いたものと見なす記号。
        # `**DTP ソフト**（InDesign） — 紙面を…` のダッシュ、`` `@prop-list` → 「表 4-2」 `` の矢印、
        # `**五十音順ソート** - 「あ行」` のハイフン、`**文体の統一**: 「です・ます調」` のコロン、
        # `高品質 / 標準（既定） / 軽量` の並列のスラッシュ（`EPUB / Kindle` と同じ書き方）。
        # `|` は表のセル境界で、textlint（セルの文字列を切り出して見る）も指摘しなかった。
        BRACKET_SPACE_SEPARATORS = %w[— – → - : ： / |].freeze

        # 強調記法の記号。空白の手前にあれば閉じ（`**参照:** 「…」`）なので許容する。
        # 空白の後ろにあるのは開き（`「引用」 **太字**`）で、こちらは許容しない。
        EMPHASIS_MARKS = %w[* _ ~].freeze

        # 行頭のブロック記法（字下げ・箇条書き・番号・引用・見出し・定義リスト）。
        # ここに含まれる空白は記法の一部で、かっこの隣でも指摘しない（`- 「あ行」`）。
        BLOCK_PREFIX = /\A[ \t　]*(?:(?:[-*+>:]|\d{1,9}[.)]|\#{1,6})[ \t　]+)*/

        BRACKET_SPACE = /[ \t　]+/

        # 閉じかっこと URL の間の空白は、出典・脚注の題と URL の区切り
        # （`- 国立天文台「…」　https://…`・`[^note]: 「題」 https://…`）。誤りになる書き方ではない（改善案 #220）
        BRACKET_URL_AHEAD = %r{\A<?https?://}

        # 見出しの先頭の番号やラベルと題の間の空白（`### B.2 「…」`・`## 第3章 「…」`・`## コラム　「…」`）。
        # ラベルは全角の空きで区切ったものだけを許す——半角の `## 使い方 「vs lint」` は地の文と同じく指摘する（改善案 #220）
        HEADING_LEAD_LABEL = /\A {0,3}\#{1,6}[ \t]+
                              (?:(?:(?:[A-Za-z][.-]?)?\d+(?:[.-]\d+)*\.?|第[\d一二三四五六七八九十百]+[章節部])[ \t　]+
                                |[^ \t　（）［］「」『』]{1,8}　+)/x

        # 空白の後ろがこれなら、記法が求める空白。行末の強調の閉じと、見出しの行では末尾のラベル。
        # 図・表の題（`** 題（右） @label **`）は、ラベルの後ろに閉じの `**` が続く（改善案 #205）
        HEADING_LINE         = /\A {0,3}\#{1,6}[ \t]/
        BRACKET_LINE_TAIL    = /\A(?:@[-\w]+[ \t]*)?[*_~]+[ \t]*\z/
        BRACKET_HEADING_TAIL = /\A(?:[*_~]+|@[-\w]+)[ \t]*\z/

        # インラインコードを埋める文字。私用領域の 1 文字なので原稿には現れず、
        # コードの長さぶん並べるので、行の中の位置は元の行とずれない。
        BRACKET_CODE_MARK = 0xE001.chr(Encoding::UTF_8)

        # かっこの隣に入った空白の指摘。
        #
        # textlint の `ja-no-space-around-parentheses` は「かっこの隣に空白があれば指摘」
        # としか言えず、本書では 18 件すべてが区切りのために置いた空白だった（`） — ` `**参照:** 「`
        # など）。しかも textlint は自動修正を持つので、`vs lint --fix` がその空白を削って
        # `（Word・Pages）— 画面で` のように詰めてしまう。そこで本ルールで置き換え、
        # 空白の反対側が区切り記号・強調の閉じ・行末のときは黙る（切り替えは lint.rb の
        # SUPERSEDED_TEXTLINT_RULES）。
        #
        # 半角の `[` `]` は見ない。Markdown ではリンク・脚注・タスクリスト・索引語の記法で、
        # 前後に空白が入るのが正しい書き方である。
        #
        # 空白を詰めるか区切り記号を足すかは文脈で決まるので、`--fix` しない。
        # 記法が求める空白も見ない（改善案 #196）。見出しのラベル（`## 題（補足） @label`）の手前と、
        # 行末の強調の閉じ（`** …（右） **`）の手前。HTML コメント（紙面に出ないメモ）の中も見ない。
        #
        # 本で「このまま」と決めた空白（数式の `） × （`、対比の行の揃えの空き）は、他の規則と同じく
        # config/textlint_allowlist.yml で黙らせる（改善案 #220）。no-lint は段落の他の検査まで止めてしまう。
        def bracket_space_findings(text, allowlist = [])
          prose_lines(text).flat_map do |lineno, line|
            original = line.chomp
            masked   = original.gsub(Masking::INLINE_CODE_SPAN) { BRACKET_CODE_MARK * it.length }
                               .gsub(/<!--.*?-->/) { BRACKET_CODE_MARK * it.length }
            bracket_spaces(masked).reject { |start, finish| allowed_at?(masked, start, finish, allowlist) }
                                  .map do |start, finish|
              before = original[0...start][/\S{1,8}\z/]
              after  = original[finish..][/\A\S{1,8}/]
              Finding.new(line: lineno, rule: BRACKET_SPACE_RULE,
                          label: "#{before}#{original[start...finish]}#{after} => #{before}#{after}" \
                                 '（かっこの隣の空白）')
            end
          end
        end

        # 1 行から、指摘すべき空白を [開始, 終了] で拾う
        def bracket_spaces(line)
          prefix_end = line[BLOCK_PREFIX].length
          label_end  = line[HEADING_LEAD_LABEL]&.length
          spaces = []
          line.to_enum(:scan, BRACKET_SPACE).each do
            matched = ::Regexp.last_match
            rest    = line[matched.end(0)..]
            next if matched.begin(0) < prefix_end || matched.end(0) == label_end
            next if rest.match?(line.match?(HEADING_LINE) ? BRACKET_HEADING_TAIL : BRACKET_LINE_TAIL)

            left  = matched.begin(0).positive? ? line[matched.begin(0) - 1] : nil
            right = line[matched.end(0)]
            next if CLOSING_BRACKETS.include?(left) && rest.match?(BRACKET_URL_AHEAD)

            spaces << [matched.begin(0), matched.end(0)] if bracket_space?(left, right)
          end
          spaces
        end
        private_class_method :bracket_spaces

        # 空白の左右の文字から、指摘すべきかを決める。行末の空白（改行の手前）は見ない。
        def bracket_space?(left, right)
          return false if right.nil?

          case [OPENING_BRACKETS.include?(left), CLOSING_BRACKETS.include?(right)]
          in [true, true] then false # `「 」` は空白そのものを示している
          in [true, _] | [_, true] then true # かっこの内側
          else
            (OPENING_BRACKETS.include?(right) && !spacing_left?(left)) ||
              (CLOSING_BRACKETS.include?(left) && !BRACKET_SPACE_SEPARATORS.include?(right))
          end
        end
        private_class_method :bracket_space?

        # 開きかっこの手前の空白を許容する左側の文字（区切り記号か強調の閉じ）
        def spacing_left?(left) = BRACKET_SPACE_SEPARATORS.include?(left) || EMPHASIS_MARKS.include?(left)
        private_class_method :spacing_left?

        # --- 数と助数詞「つ」 -------------------------------------------------

        # 漢数字（添字が数）
        KANSUJI = %w[〇 一 二 三 四 五 六 七 八 九].freeze

        # ひらがなで開いた数。4 以上は書かれることがまず無く、`やっつける` `むっつり` の
        # ように別の語へ紛れるので拾わない。`ひとつづき` は「一続き」という別の語。
        WAGO_NUMERALS = { 'ひとつ' => 1, 'ふたつ' => 2, 'みっつ' => 3 }.freeze

        # 数＋「つ」。算用数字（`2つ` `2 つ`）・漢数字（`二つ`）・ひらがな（`ふたつ`）の 3 通り。
        # 直前が数字や小数点のもの（`12つ` `1.5つ`）は数え方の「つ」ではないので除く。
        COUNTER_SUFFIX = /
          (?<![0-9０-９.])(?<arabic>[1-9])[ \t]?つ
          | (?<![一二三四五六七八九十〇])(?<kansuji>[一二三四五六七八九])つ
          | (?<wago>ひとつ(?!づき)|ふたつ|みっつ)
        /x

        # 記号の名前。数の隣にあれば「記号をいくつ書くか」の話なので、算用数字で書く。
        #
        # **記号の意味しか持たない名前だけを載せる。** `ハッシュ`（Ruby の Hash）・`パイプ`
        # （Unix のパイプ）・`ドット`（ドット記法）・`文字`・`記号` は、載せると記号でない
        # 数まで黙らせる——「1 つのハッシュで」を実際に黙らせた（本書 25 章）。
        # 文脈で決まる箇所（「直前の 1 つだけ」が `---` を指すなど）は判定できないので、
        # 著者が `<!-- no-lint -->` で黙らせる。
        # 「タブ」はブラウザのタブにも当たるので載せず、「タブ文字」を載せる（「二つのタブで開き」を
        # 記号の個数と読んでいた。4 冊で、タブ文字の個数として当たっていた所は無かった。改善案 #181）
        COUNTER_SYMBOL_NAMES = %w[
          空白 空行 改行 タブ文字 スペース 半角スペース 全角スペース
          バッククォート バックティック ダブルクォート シングルクォート 引用符
          かっこ 括弧 丸かっこ 角かっこ 波かっこ 山かっこ かぎかっこ
          丸括弧 角括弧 波括弧 山括弧 かぎ括弧 ブレース ブラケット
          縦棒 ハイフン アスタリスク アンダースコア アンダーバー チルダ キャレット
          コロン セミコロン スラッシュ バックスラッシュ イコール 等号
          シャープ 感嘆符 疑問符 アットマーク
        ].sort_by { -it.length }.freeze

        # 記号だけを書いたインラインコード（`---` `**`）。記号の名前と同じく扱う。
        # 中身に英数字があるもの（`_index_glossary_review.md`）はファイル名などなので、
        # 「`foo.md` は 4 つのセクション」を記号の個数と取らないよう除く（本書 33 章で実際に誤った）。
        #
        # 区切りのバッククォートを外してから中身を見る（改善案.md #154）。バッククォートそのものを
        # 書くコード（`` ``` ``）は、区切りを 2 つにして中身の両端に空白を 1 つずつ置くので、
        # 区切りごと 1 つの文字の組で見ると当たらなかった。
        INLINE_CODE_PARTS = /\A(?<fence>`+)(?<body>.+?)\k<fence>\z/m

        def symbol_only_code?(code)
          parts = code.match(INLINE_CODE_PARTS) or return false
          body = parts[:body]
          body = body[1...-1] if body.length > 2 && body.start_with?(' ') && body.end_with?(' ')
          !body.strip.empty? && !body.match?(/\p{Alnum}/)
        end
        private_class_method :symbol_only_code?

        # 記号だけのコードを置き換える目印。私用領域の 1 文字なので原稿には現れず、
        # 強調記法の除去（strip_emphasis）にも削られない。
        SYMBOL_CODE_MARK = 0xE000.chr(Encoding::UTF_8)

        COUNTER_SYMBOL = /(?:#{COUNTER_SYMBOL_NAMES.join('|')}|#{SYMBOL_CODE_MARK})/

        # 名前が数の前にある形（`空白 2 つ` `バッククォートを 2 つ`）と、後ろにある形
        # （`3 つのバッククォート` `3 つ以上のハイフン`）
        # 助詞の「と」は「`##` と 2 つ書く」の形（改善案.md #154）。
        # 「は」は入れない。「`..` は一つ上のフォルダ」のように、主題の後ろの数は記号の個数でないことがある。
        # 4 冊で「は」を挟んで記号の個数と読んでいたのはこの 1 か所で、正しい当たりは無かった（改善案 #181）
        SYMBOL_BEFORE_COUNT = /#{COUNTER_SYMBOL}[ \t]*[をがと]?[ \t]*\z/
        SYMBOL_AFTER_COUNT  = /\A(?:以上の|以上|の)?[ \t]*#{COUNTER_SYMBOL}/

        # 数と「つ」の表記の指摘。本書の方針（数は漢数字、記号の個数は算用数字）に
        # 合わない書き方を拾う。
        #
        # **--fix しない。** 記号の個数かどうかは名前が隣にあるかで見ているだけで、文の
        # 意味は読んでいない。自動で直すと、判定を外した箇所に「空白二つ」が黙って入る。
        #
        # 文体の選択なので、別の方針（JTF の「1つ」など）を採る著者は `disabled_rules` で切る。
        def kansuji_counter_findings(text, allowlist = [])
          prose_lines(text).flat_map do |lineno, line|
            protected_line, spans = Masking.protect_code(line)
            spans.each do |placeholder, code|
              protected_line = protected_line.sub(placeholder, SYMBOL_CODE_MARK) if symbol_only_code?(code)
            end
            body, = Masking.strip_emphasis(protected_line)
            counter_suffixes(body).filter_map do |found, value, symbol, start, finish|
              next if allowed_at?(body, start, finish, allowlist)

              kansuji_counter_finding(lineno, found, value, symbol)
            end
          end
        end

        # 記号の個数を「か」「や」で並べた形（「空白を 2 つか 4 つ」の「4 つ」・改善案.md #154）。
        # 前の数が記号の個数なら、並べた数も同じものの個数。並べ方をこの形だけに絞るのは、
        # 「`#` が 1 つで `h1`、2 つで `h2`」のような主語の省略まで広げると、同じ文のふつうの
        # 数まで黙らせるため（ユーザーの判断）。
        COUNT_JOINED = /\A[ \t]*[かや][ \t]*\z/

        # 1 行から [書かれた形, 数, 記号の個数か, 行の中の始まり, 終わり] を拾う
        def counter_suffixes(body)
          hits = []
          body.to_enum(:scan, COUNTER_SUFFIX).each do
            matched = ::Regexp.last_match
            value = counter_value(matched)
            previous = hits.last
            symbol = body[0...matched.begin(0)].match?(SYMBOL_BEFORE_COUNT) ||
                     body[matched.end(0)..].match?(SYMBOL_AFTER_COUNT) ||
                     (previous && previous[2] && body[previous[4]...matched.begin(0)].match?(COUNT_JOINED))
            hits << [matched[0], value, symbol, matched.begin(0), matched.end(0)]
          end
          hits
        end
        private_class_method :counter_suffixes

        def counter_value(matched)
          return matched[:arabic].to_i if matched[:arabic]
          return KANSUJI.index(matched[:kansuji]) if matched[:kansuji]

          WAGO_NUMERALS.fetch(matched[:wago])
        end
        private_class_method :counter_value

        # 方針どおりなら nil。記号の個数は算用数字、それ以外は漢数字が正しい形。
        def kansuji_counter_finding(lineno, found, value, symbol)
          arabic = found.match?(/\A[1-9]/)
          if symbol
            return nil if arabic

            Finding.new(line: lineno, rule: KANSUJI_COUNTER_RULE,
                        label: "#{found} => #{value} つ（記号の個数は算用数字で）")
          else
            return nil if found.start_with?(*KANSUJI)

            Finding.new(line: lineno, rule: KANSUJI_COUNTER_RULE,
                        label: "#{found} => #{KANSUJI[value]}つ（数は漢数字で）")
          end
        end
        private_class_method :kansuji_counter_finding

        # --- 抑止コメントの閉じ忘れ -------------------------------------------

        # `<!-- no-lint-start -->` を閉じ忘れると、そこから先の指摘が**すべて黙る**。
        # 黙っていることは指摘が出ないという形でしか現れないので、著者は気づけない。
        # 開いたまま原稿が終わっていたら、開いた行を挙げる。
        #
        # 抑止された区間の中にあっても報告する——prose_lines は抑止行を落とすので、
        # この検査だけは原文を直接数える。
        def unclosed_suppression_findings(text)
          open_line = nil
          Masking.each_prose_line(text) do |line, lineno|
            open_line = lineno if NotationGuard::SUPPRESS_START.match?(line)
            open_line = nil    if NotationGuard::SUPPRESS_END.match?(line)
          end
          return [] unless open_line

          [Finding.new(line: open_line, rule: UNCLOSED_SUPPRESSION_RULE,
                       label: '`<!-- no-lint-start -->` が閉じられていません' \
                              '（`<!-- no-lint-end -->` を置くまで、以降の指摘がすべて止まります）')]
        end

        # --- 弱い表現 ---------------------------------------------------------

        # 断定を避ける言い回し。上流の ja-no-weak-phrase を置き換える（lint.rb の
        # SUPERSEDED_TEXTLINT_RULES）。上流は形態素の並びで見るため、**同じ
        # 「かもしれません」でも直前の語形で当たったり外れたりする**——MeCab は
        # 「したかもしれません」を `かも`（副助詞）と切るが、「するかもしれません」は
        # `か`＋`も` に割るので、1 語の `かも` を探す上流の規則から漏れる（実測）。
        # 文字列で見れば語形に左右されない。
        #
        # **--fix しない。** 言い切れるかどうかは書き手にしか分からない。謝辞の
        # 「生まれていなかったかもしれません」のように、弱さが意図されている文もある。
        #
        # **「かも」だけの形は見ない**（改善案.md #152）。「明日は雨かも。」「雨かも、と思って」は
        # 会話文や言いさしで書き手が選ぶ言い方で、指摘すると lint が信頼されなくなる。
        # 文字列で探すと「しかも、」「どこにいるかも、」の「か＋も」まで拾っていた。
        WEAK_PHRASES = [
          [/かもしれ/,        'かもしれない'],
          [/思います/,        '思います'],
          [/思う[。、]/,      '思う'],
          [/可能性を示唆/,    '可能性を示唆している']
        ].freeze

        # **人物の言葉と考えは見ない**（改善案 #196）。引用（`>`）とカギかっこの中、後ろに「と考えた」
        # 「、と本人は語っている」などが続く形は、書き手が言い切らない文ではない。
        # 「と思った」は書き手自身の推量にも使うので入れない（4 冊の実例でも、伝聞の「かもしれないと思…」は
        # 無かった）。形で見分けられないものは、指摘して著者に委ねる。
        QUOTE_LINE = /\A[ \t]*>/
        REPORTED_TAIL = /\A(?:ない|ません)?、?と[^。、]{0,8}?(?:考え|語|言|述べ|問|書|答)/

        def weak_phrase_findings(text, allowlist = [])
          prose_lines(text).flat_map do |lineno, line|
            next [] if line.match?(QUOTE_LINE)

            # 指摘の場所は引用を空けた行で探し、除外リストとは元の行で照らす（改善案 #208）。
            # 空けた行で照らすと、`『算術』そのものに残っているかもしれない` のように、かぎかっこを
            # 含めて書いた除外の言い回しが一致しない。blank_quotes は長さを変えないので、位置はそのまま使える
            protected_line = Masking.protect_code(line).first
            body = blank_quotes(protected_line)
            WEAK_PHRASES.filter_map do |pattern, name|
              hits = body.to_enum(:scan, pattern).map { ::Regexp.last_match }
              next if hits.all? do
                allowed_at?(protected_line, it.begin(0), it.end(0), allowlist) || it.post_match.match?(REPORTED_TAIL)
              end

              Finding.new(line: lineno, rule: WEAK_PHRASE_RULE,
                          label: "「#{name}」は弱い表現です（言い切れるなら言い切る）")
            end
          end
        end

        # --- 康煕部首 --------------------------------------------------------

        # 康煕部首（U+2F00〜U+2FD5）。字形は漢字と見分けがつかないが別の文字で、
        # 検索・索引・読み上げで漢字として扱われない。PDF からコピーした文に紛れ込む。
        KANGXI_RADICAL = /[\u2F00-\u2FD5]/

        # 対応する漢字は NFKC 正規化で得られるが、2 字だけ旧字体（戶・黑）が返る。
        # 日本語の文では新字体が正しいので、そこだけ差し替える。
        KANGXI_JAPANESE_FORMS = { '⼾' => '戸', '⿊' => '黒' }.freeze

        # 康煕部首の指摘。もとは textlint の preset-japanese にあった no-kanji-lookalikes で、
        # そのプリセットを外した（残り 11 ルールは preset-ja-technical-writing と重複していた）
        # ときにこちらへ移した。単体の npm パッケージとして足さなかったのは、`vs upgrade` で
        # 設定だけが先に届くと、未導入のルールを読めずに textlint ごと止まるため。
        def kanji_lookalike_findings(text, allowlist = [])
          authored_prose_lines(text).flat_map do |lineno, line|
            protected_line, = Masking.protect_code(line)
            protected_line.to_enum(:scan, KANGXI_RADICAL).map { ::Regexp.last_match }
                          .reject { allowed_at?(protected_line, it.begin(0), it.end(0), allowlist) }
                          .map { it[0] }.uniq.map do |radical|
              Finding.new(line: lineno, rule: KANJI_LOOKALIKE_RULE,
                          label: "#{radical} => #{kangxi_ideograph(radical)}（漢字に見える康煕部首です）")
            end
          end
        end

        # 康煕部首を漢字へ置換したテキストを返す。行数は入力と必ず一致する。
        # 置換は 1 文字を 1 文字へ替えるだけなので、強調記法をまたぐ心配はない。
        # allowlist に覆われた字は置換しない（指摘しない字を直すと、表示と --fix が食い違う）。
        def fix_kanji_lookalike(text, allowlist = [])
          prose = authored_prose_lines(text).to_h

          text.each_line.with_index(1).map do |line, lineno|
            next line unless prose.key?(lineno)

            protected_line, spans = Masking.protect_code(line)
            fixed = protected_line.gsub(KANGXI_RADICAL) do
              matched = ::Regexp.last_match
              allowed_at?(protected_line, matched.begin(0), matched.end(0), allowlist) ? matched[0] : kangxi_ideograph(matched[0])
            end
            Masking.restore_code(fixed, spans)
          end.join
        end

        def kangxi_ideograph(radical) = KANGXI_JAPANESE_FORMS.fetch(radical) { radical.unicode_normalize(:nfkc) }
        private_class_method :kangxi_ideograph

        # --- 辞書の語と空白だけ違う書き方（改善案 #102）----------------------------

        # 索引・用語集の辞書は、空白も含めた綴りで本文を照合する。本文が空白だけ違うと
        # （「Type 3 フォント」に対する「Type3 フォント」）、その箇所は索引にもバックリンクにも
        # 拾われないが、著者には見えない。辞書の語から揺れを探し、直し方を添えて知らせる。
        #
        # 空白の有無を問うのは、辞書の語が空白を持つ位置と、英数字と和文の境目だけ。
        # 英字どうし・和文どうしの間は問わない（「PD F」「組 版」のような分け方は揺れではなく誤り）。
        def index_term_spacing_findings(text, terms, allowlist = [])
          variants = spacing_variants(terms)
          return [] if variants.empty?

          authored_prose_lines(text).flat_map do |lineno, line|
            protected_line, = Masking.protect_code(line)
            spacing_mismatches(protected_line, variants, allowlist).map do |term, written|
              # ほかのルールと同じ「書かれた形 => 直す形」の短い形
              Finding.new(line: lineno, rule: INDEX_TERM_SPACING_RULE, label: "#{written} => #{term}（索引・用語集の綴り）")
            end
          end
        end

        # 1 行の中の [辞書の語, 書かれた形] の組。長い語から照らし、その範囲の中は短い語で数えない
        # ——辞書に「Type 3 フォント」と「Type 3」があると、「Type3 フォント」を 2 度指摘していた。
        # allowlist に覆われた範囲も「照らし済み」に数える（中の短い語を改めて指摘しない）
        def spacing_mismatches(line, variants, allowlist = [])
          covered = []
          found = variants.flat_map do |term, pattern|
            line.to_enum(:scan, pattern).filter_map do
              match = ::Regexp.last_match
              range = match.begin(0)...match.end(0)
              next if covered.any? { it.cover?(range.begin) || range.cover?(it.begin) }

              covered << range
              next if allowed_at?(line, range.begin, range.end, allowlist)

              [term, match[0]] unless match[0] == term
            end
          end
          found.uniq
        end

        # 空白だけ違う書き方を辞書の綴りへ直したテキストを返す。行数は入力と必ず一致する。
        # allowlist に覆われた書き方は直さない
        def fix_index_term_spacing(text, terms, allowlist = [])
          variants = spacing_variants(terms)
          return text if variants.empty?

          prose = authored_prose_lines(text, keep_sources: false).to_h
          text.each_line.with_index(1).map do |line, lineno|
            next line unless prose.key?(lineno)

            protected_line, spans = Masking.protect_code(line)
            variants.each do |term, pattern|
              current = protected_line
              protected_line = current.gsub(pattern) do
                matched = ::Regexp.last_match
                allowed_at?(current, matched.begin(0), matched.end(0), allowlist) ? matched[0] : term
              end
            end
            Masking.restore_code(protected_line, spans)
          end.join
        end

        # 辞書の語 → 空白の有無だけを問う照合。問える位置が無い語（「PDF」「数式」）は除く。
        # 長い語を先に照らす——「閲覧用 PDF」を直す前に「PDF」側の照合が割り込まないように
        # @return [Array<Array(String, Regexp)>]
        def spacing_variants(terms)
          Array(terms).filter_map { |term| (pattern = IndexCommands::TermPattern.spacing_insensitive(term)) && [term, pattern] }
                      .sort_by { -it[0].length }
        end
        private_class_method :spacing_variants, :spacing_mismatches

        # --- 英字の語に付く和文の語（改善案 #105）-------------------------------

        # 英字の語に付く和文の語の一覧（`data/affixes.yml`）。「EPUB 用」「A 案」「Newton 法」の
        # ように、英字の語との間に空白を入れる。英字と和文の境目をすべて見ると「自動ID」の
        # ように意図して詰めた語まで指摘するので、いろいろな英字の語に付く語だけに絞る。
        # 長い語を先に照らす（「方式」を「式」として拾わない）
        AFFIXES = YAML.load_file(File.join(__dir__, 'data', 'affixes.yml'))
                      .transform_values { |words| words.sort_by { -it.length } }.freeze

        # 英字で始まる語。数字に付く語（「50ページ」「図1-1」）は、数字と助数詞の間という
        # 別の慣習なので見ない
        ALPHABET_WORD = '[A-Za-z](?:[A-Za-z0-9.+#-]*[A-Za-z0-9+#])?'
        # 一覧の語に続いて同じ語の一部になる字（「API用語」の「用」・「構図A」の「図」は拾わない）
        AFFIX_WORD_CHAR = '[\p{Han}\p{Katakana}ー]'
        # 英字の語の後ろに付く語・前に付く語。2 つ目のグループの頭が、空白を入れる位置
        AFFIX_AFTER_WORD = /(?<![A-Za-z0-9_])(#{ALPHABET_WORD})(#{Regexp.union(AFFIXES['suffixes']).source})(?!#{AFFIX_WORD_CHAR})/
        AFFIX_BEFORE_WORD = /(?<!#{AFFIX_WORD_CHAR})(#{Regexp.union(AFFIXES['prefixes']).source})(#{ALPHABET_WORD})(?![A-Za-z0-9])/

        AFFIX_PATTERNS = [AFFIX_AFTER_WORD, AFFIX_BEFORE_WORD].freeze

        # 英字の語と一覧の語が空白なしで接した箇所の指摘（「EPUB用 => EPUB 用」）
        def affix_spacing_findings(text, allowlist = [])
          spacing_findings(text, AFFIX_PATTERNS, AFFIX_SPACING_RULE, '英字の語と和文の間の空白', allowlist)
        end

        # 英字の語と一覧の語の間に空白を入れたテキストを返す。行数は入力と必ず一致する。
        def fix_affix_spacing(text, allowlist = []) = fix_spacing(text, AFFIX_PATTERNS, allowlist)

        # --- 英字の語とひらがなの間（改善案 #106）--------------------------------

        # 英字の語の後ろにひらがな（「IDの」）・前にひらがな（「のsvg」）。
        # affix-spacing と違って一覧で絞らない。「自動ID」のように意図して詰めた語は
        # 漢字・カタカナとの組でできるので、ひらがなの境目では生まれない。
        # 助詞の前に空白を入れない本もあるので、ルールを分けて切れるようにしてある
        HIRAGANA_PATTERNS = [
          /(?<![A-Za-z0-9_])(#{ALPHABET_WORD})(\p{Hiragana})/,
          /(\p{Hiragana})(#{ALPHABET_WORD})(?![A-Za-z0-9])/
        ].freeze

        # 英字の語とひらがなが空白なしで接した箇所の指摘（「IDの => ID の」）
        def hiragana_spacing_findings(text, allowlist = [])
          spacing_findings(text, HIRAGANA_PATTERNS, HIRAGANA_SPACING_RULE, '英字の語とひらがなの間の空白', allowlist)
        end

        # 英字の語とひらがなの間に空白を入れたテキストを返す。行数は入力と必ず一致する。
        def fix_hiragana_spacing(text, allowlist = []) = fix_spacing(text, HIRAGANA_PATTERNS, allowlist)

        # --- 空白を入れる 2 つのルールの共通の処理 ---------------------------------

        # 空白を入れてはいけない綴り。参照名（`@ch-build用` を `@ch-build 用` にすると参照が
        # 切れる）・リンク先・URL・脚注の名前・HTML タグ・コードを伏せた目印。
        # 位置を保つため、同じ長さの記号で伏せる
        SPACING_OPAQUE = %r{@[\w:./-]+|\]\(#{Masking::LINK_DESTINATION}\)|#{Masking::URL}|\[\^[^\]]*\]|<[^>]*>|#{Masking::CODE_SPAN_PLACEHOLDER_PREFIX}\d+__}

        # @param patterns [Array<Regexp>] 2 つ目のグループの頭が、空白を入れる位置
        def spacing_findings(text, patterns, rule, note, allowlist = [])
          authored_prose_lines(text).flat_map do |lineno, line|
            protected_line, = Masking.protect_code(line)
            spacing_gaps(protected_line, patterns, allowlist).map { it[1] }.uniq.map do |written|
              Finding.new(line: lineno, rule:, label: "#{written} => #{spaced_form(written, patterns)}（#{note}）")
            end
          end
        end

        def fix_spacing(text, patterns, allowlist = [])
          prose = authored_prose_lines(text, keep_sources: false).to_h
          text.each_line.with_index(1).map do |line, lineno|
            next line unless prose.key?(lineno)

            protected_line, spans = Masking.protect_code(line)
            fixed = spacing_gaps(protected_line, patterns, allowlist).map(&:first).sort.reverse
                                                                     .reduce(protected_line.dup) { |acc, gap| acc.insert(gap, ' ') }
            Masking.restore_code(fixed, spans)
          end.join
        end

        # 空白を入れる位置と、書かれた形の組。allowlist に覆われた書き方は除く
        # （指摘からも --fix からも外れる）。伏せる記号は同じ長さなので、位置は元の行のまま照らせる
        # @return [Array<Array(Integer, String)>]
        def spacing_gaps(protected_line, patterns, allowlist = [])
          masked = protected_line.gsub(SPACING_OPAQUE) { "\u0000" * it.length }
          patterns.flat_map do |pattern|
            masked.to_enum(:scan, pattern).filter_map do
              matched = ::Regexp.last_match
              next if allowed_at?(protected_line, matched.begin(0), matched.end(0), allowlist)

              [matched.begin(2), matched[0]]
            end
          end.uniq(&:first)
        end

        # 書かれた形に空白を入れた形（指摘の「直す形」）
        def spaced_form(written, patterns)
          patterns.each do |pattern|
            match = written.match(pattern) or next
            return "#{match[1]} #{match[2]}"
          end
          written
        end
        private_class_method :spacing_findings, :fix_spacing, :spacing_gaps, :spaced_form

        # --- 記法の取り違え（markdown-notation-collision-spec.md §6・§7）--------

        # 4 スペース字下げコードブロックの指摘（非対応・§6）。
        #
        # 報告するのは**ブロックの先頭 1 行だけ**にする。字下げが続くかぎり何行でも
        # 出すと、貼り付けた 30 行のコードに 30 件並んで読めなくなる。
        #
        # リストの続きは指摘しない。CommonMark で字下げコードかどうかを決めるには
        # リストの中にいるかを追う必要があり、行単位の走査では「4 スペース＝コード」と
        # 言い切れない（実測: 本書の 4 字下げ 2 行はどちらも非コードだった）。
        #
        # 実行結果の囲み（:::{.output}・:::{.terminal}）の中は見ない（改善案.md #153）。
        # 囲みの中は字下げをそのまま組むので、Ruby のエラーの `^^^^` の行のように、
        # 字下げは書き写した実行結果の一部である。
        def indented_code_findings(text)
          lines = text.lines

          authored_prose_lines(text).filter_map do |lineno, line|
            next unless line.match?(INDENTED_LINE)
            next if line.match?(/\A[ \t]+(?:[-*+]|\d{1,9}[.)])[ \t]/) # 字下げした箇条書き
            next unless lines[lineno - 2].to_s.strip.empty?             # ブロックの先頭だけ
            next if list_continuation?(lines, lineno)

            Finding.new(line: lineno, rule: INDENTED_CODE_RULE,
                        label: '4 スペースの字下げのコードブロックには対応していません' \
                               '（コードならバッククォート 3 つのフェンスで囲んでください）')
          end
        end

        # その字下げ行はリストの続きか。空行を挟んだ段落もリスト項目の一部になりうるので、
        # **空行を読み飛ばして**直近の中身のある行を見る。
        def list_continuation?(lines, lineno)
          index = lineno - 2
          index -= 1 while index >= 0 && lines[index].to_s.strip.empty?
          return false if index.negative?

          previous = lines[index].to_s
          previous.match?(LIST_ITEM_HEAD) || previous.match?(INDENTED_LINE)
        end

        # 改ページのつもりが見出しになる `---` / `===` の指摘（§7）。
        #
        # 本書は「`---` は改ページ」と教えているが、直前に文が続いていると
        # CommonMark の規則で Setext 見出しが優先される。`===` なら h1 になり、
        # 章題と同じ階層なので目次と PDF アウトラインまで汚れる。
        def setext_findings(text)
          lines = text.lines

          prose_lines(text).filter_map do |lineno, line|
            next if lineno < 2
            next unless (matched = line.match(SETEXT_UNDERLINE))
            next if lines[lineno - 2].to_s.strip.empty? # 前が空行なら改ページ（正しい書き方）

            # `===` は空行を挟んでも改ページにならない（文字のまま出る）。改ページの書き方は `---` を示す
            label = if matched[1].start_with?('=')
                      '直前の行に続いているため、第 1 レベルの見出しになります' \
                        '（改ページにするなら前後に空行を置いて --- と書く／見出しにするなら ## を使う）'
                    else
                      '直前の行に続いているため、改ページではなく第 2 レベルの見出しになります' \
                        '（改ページにするなら前に空行を入れる／見出しにするなら ## を使う）'
                    end
            Finding.new(line: lineno, rule: SETEXT_RULE, label:)
          end
        end

        # 1 つの章ファイルに 2 つ目の章見出し（`#`）がある箇所の指摘。
        #
        # 章番号はファイルごとに振られるので、2 つ目の `#` は新しい章にならない。章扉と同じ
        # 見た目の見出しにはなるが「第 N 章」が付かず、その下の節番号も前の章の続きになる
        # （1-1 のあとが 2-1 ではなく 1-2）。ビルドは通るので、紙面を見るまで気づけない。
        def multiple_chapter_heading_findings(text)
          front = text[FRONT_MATTER].to_s.count("\n")
          headings = prose_lines(text).filter_map do |lineno, line|
            next if lineno <= front
            next unless (matched = line.match(CHAPTER_HEADING))

            [lineno, matched[1]]
          end
          first_line, first_title = headings.first

          headings.drop(1).map do |lineno, _title|
            Finding.new(line: lineno, rule: MULTIPLE_CHAPTER_HEADINGS_RULE,
                        label: "章見出し（#）は 1 ファイルに一つです（1 つ目は #{first_line} 行目の「#{first_title}」）。" \
                               'この見出しは新しい章にならず、節番号も前の章の続きになります' \
                               '（章を分けるならファイルを分ける／章の中の見出しにするなら ## を使う）')
          end
        end

        # 二通りに読める対比の指摘。
        # 段落単位で見るのは、段落内改行で折り返した文を 1 文として読むため
        # （本書の原稿は 1 文が複数行にまたがる）。
        #
        # 人物の言葉は見ない（改善案 #211）。引用（`>`）の段落と、カギかっこの中は、書き手が言い換えられない
        # （弱い表現の規則と同じ扱い）。除外リストに書いた言い回しが比較の表現を覆えば、指摘しない
        def ambiguous_findings(text, allowlist = [])
          prose_paragraphs(text).flat_map do |paragraph|
            paragraph[:text].match?(QUOTE_LINE) ? [] : findings_in_paragraph(paragraph, allowlist)
          end
        end

        # --- 自動修正（--fix） ------------------------------------------------

        # 交ぜ書きを置換したテキストを返す。行数は入力と必ず一致する。
        # 書き込みは呼び出し元（LintRunner#atomic_write）が担う——原稿を掴むのは
        # 1 箇所に留めたい（中断時に半端な原稿を残さないため）。
        # @return [String] 置換後のテキスト（対象が無ければ入力と等しい）
        def fix_mazegaki(text, allowlist = [])
          prose = authored_prose_lines(text, keep_sources: false).to_h

          text.each_line.with_index(1).map do |line, lineno|
            prose.key?(lineno) ? replace_mazegaki(line, allowlist) : line
          end.join
        end

        # 行の中の交ぜ書きを置換する。
        # 地の文が記法を「解説している」インラインコード（`ろ過` の綴りを説明する行など）を
        # 壊さないよう、コードを退避してから置換する（NotationGuard と同じ流儀）。
        #
        # 除外リストの語は置換もしない。指摘しないと決めた語を直すのは筋が通らないうえ、
        # 「黙っているのに原稿が書き換わる」のは著者にとって最も分かりにくい壊れ方になる。
        # ふりがなの親文字を置換しないのも同じ理由（指摘もしない・protect_furigana）。
        def replace_mazegaki(line, allowlist = [])
          protected_line, spans = Masking.protect_code(line)
          protected_line, furigana = protect_furigana(protected_line)
          plain, map = Masking.strip_emphasis(protected_line)
          replaced = apply_edits(protected_line, map, mazegaki_edits(plain, allowlist))
          Masking.restore_code(Masking.restore_code(replaced, furigana), spans)
        end

        # ふりがな記法 `{親文字|よみ}` を目印へ退避する。読みを添えた時点で著者はその字を
        # 選んでいるので、交ぜ書きの指摘も置換もしない（textlint 側は NotationGuard が同じ
        # 扱いをする）。かつては `--fix` が `{子ども|こども}` を `{子供|こども}` に書き換えていた。
        # 目印は NotationGuard と同じ作り（辞書に当たらない英字＋固定幅の番号）。
        # @return [Array(String, Hash)] 退避後の行と { 目印 => 原文 }（Masking.restore_code で戻す）
        def protect_furigana(line)
          spans = {}
          masked = line.gsub(NotationGuard::FURIGANA) do
            key = format('%s%04d', NotationGuard::FURIGANA_PLACEHOLDER, spans.size)
            spans[key] = ::Regexp.last_match(0)
            key
          end
          [masked, spans]
        end
        private_class_method :protect_furigana

        # 記法を外した文字列の上で当たった [開始, 終了, 置換後, 見出し] を、
        # 重なりを解いて位置の昇順で返す。長い語を優先する（`障がい者` と `障がい`）。
        def mazegaki_edits(plain, allowlist)
          hits = []
          MAZEGAKI.each do |pattern, expected|
            plain.to_enum(:scan, pattern).each do
              matched = ::Regexp.last_match
              hits << [matched.begin(0), matched.end(0), expected, matched[0]]
            end
          end
          MazegakiScanner.scan(plain).each { |found, expected, start, finish| hits << [start, finish, expected, found] }

          hits.reject { |start, finish, _x, _found| allowed_at?(plain, start, finish, allowlist) }
              .sort_by { |start, finish, _x, _f| [start, start - finish] }
              .each_with_object([]) do |hit, chosen|
                chosen << hit unless chosen.any? { |kept| hit[0] < kept[1] && kept[0] < hit[1] }
              end
        end

        # 元の行へ置換を当てる。添字がずれないよう後ろから置く。
        #
        # **語の内側に強調記法があるときは置換しない。** `だ**円**` を `楕円` にすると
        # `**` が黙って消える——著者の書いた記法を lint が勝手に落とすのは、
        # 交ぜ書きを直さないより悪い。指摘は出るので、著者が手で直せばよい。
        # 仕様: inline-emphasis-word-split-spec.md §3
        def apply_edits(original, map, edits)
          edits.reverse_each.reduce(original.dup) do |text, (start, finish, expected, _found)|
            from = map[start]
            to   = map[finish - 1]
            next text if from.nil? || to.nil? || to - from != finish - start - 1

            text[0...from] + expected + text[(to + 1)..]
          end
        end

        # --- 表示 -------------------------------------------------------------

        # 指摘をルール・ラベル単位で集約する。
        # ラベル先頭の [ルール ID] は、著者が lint.disabled_rules へ書く名前をそのまま
        # 読み取れるようにするため（textlint 側の表示と揃える）。
        #
        # **並べ替えも行番号の整形もここではしない。** 著者から見れば textlint の指摘と
        # 区別する理由がないので、表示は 1 つの表へ混ぜる（LintRunner#print_prose_report）。
        # 順序が決まるのは両方が揃ってからで、それを決めるのは FindingRows.arrange。
        # @param findings [Array<Finding>]
        # @return [Array<Hash>] { count:, label:, lines: [Integer] }
        def aggregate(findings)
          findings.group_by { [it.rule, it.label] }.map do |(rule, label), items|
            { count: items.size, label: "[#{rule}] #{label}", lines: items.map(&:line) }
          end
        end

        # 対比の指摘は「どう直すか」が自明でないので、直し方を 1 度だけ添える。
        def print_ambiguous_hint(findings_by_file)
          return unless findings_by_file.each_value.any? { |fs| fs.any? { it.rule == AMBIGUOUS_RULE } }

          Common.log_always '💡 対比は文を分けて書きます:「A は X する。一方 B は X しない」'
          Common.log_always ''
        end

        # --- 内部 -------------------------------------------------------------

        # コード領域でない（＝地の文の）行を [行番号, 行] で返す。
        #
        # `<!-- no-lint-start -->` 系で抑止された行は落とす。textlint 側はコメントを
        # textlint 記法へ変換して渡している（LintRunner#rewrite_vs_lint_to_textlint）ので、
        # 独自ルールも同じ指示に従わないと、著者から見て「同じコメントが片方にしか効かない」
        # という不可解な振る舞いになる。校正について書いた章は自らの例文が指摘されるため、
        # 抑止の手段は実際に要る。
        #
        # 複数行の HTML コメントにかかる行も落とす（改善案 #204）。check は入口でコメントを空白にするので
        # ここでは何も落ちない。原稿をそのまま渡す --fix のためで、コメントの中のメモを書き換えない。
        def prose_lines(text)
          disabled  = false
          skip_next = false
          lines     = []
          comments  = Masking.comment_block_lines(text)

          Masking.each_prose_line(text) do |line, lineno|
            case line
            when DISABLE_NEXT_LINE   then skip_next = true
            when DISABLE_RANGE_OPEN  then disabled  = true
            when DISABLE_RANGE_CLOSE then disabled  = false
            else
              lines << [lineno, line] unless disabled || skip_next || comments.include?(lineno)
              skip_next = false
            end
          end

          lines
        end
        private_class_method :prose_lines

        # 地の文の行のうち、出力例の囲み（`:::{.output}` など・G1）の外にあるもの。
        #
        # **自動修正を持つ規則（交ぜ書き・康煕部首）はこちらを使う。** 出力例は機械が出した
        # 文字列で、実物の出力と一字一句合っていなければならない。textlint 側は NotationGuard が
        # 囲みを中和・退避するので指摘も修正もしないのに、独自校正だけが中を直していた
        # （実測: `:::{.output}` の中の「だ円」が --fix で「楕円」になった）。
        # 判定は NotationGuard と同じ答え（machine_data_lines）を使い、両者を食い違わせない。
        # @param keep_sources [Boolean] 出典の囲みの行を残すか。文体を直す --fix は false で呼ぶ
        #   （check が文体の規則に出典を空けた文を渡すのと同じ範囲にする）
        def authored_prose_lines(text, keep_sources: true)
          machine = NotationGuard.machine_data_lines(text)
          machine |= NotationGuard.source_lines(text) unless keep_sources
          prose_lines(text).reject { |lineno, _line| machine.include?(lineno) }
        end
        private_class_method :authored_prose_lines

        # 地の文を段落へまとめる。切れ目は空行・コード領域による行番号の飛び・
        # Markdown のブロック開始（箇条書き／表／見出し／引用）の 3 つ。
        # @return [Array<Hash>] { start:, text:, lines: [[段落内オフセット, 行番号], …] }
        def prose_paragraphs(text)
          paragraphs = []
          buffer = nil

          prose_lines(text).each do |lineno, line|
            # **行ごとに強調記法を外してから段落へ積む。** 交ぜ書きと同じ理由で、
            # 比較表現も読者の見る文字列に当てなければ当たらない——
            # `スレッド**と同様**にメモリを共有しない` は `と同様*` になって
            # COMPARISON をすり抜ける。行の中で外すので、段落内の位置と行番号の
            # 対応（paragraph[:lines]）はそのまま保たれる。
            # 仕様: inline-emphasis-word-split-spec.md §4
            body, = Masking.strip_emphasis(line.strip)
            if body.empty? || body.match?(BLOCK_START) || (buffer && lineno != buffer[:last] + 1)
              paragraphs << buffer if buffer
              buffer = nil
            end
            next if body.empty?

            buffer ||= { start: lineno, text: +'', lines: [], last: nil }
            buffer[:lines] << [buffer[:text].length, lineno]
            buffer[:text] << body
            buffer[:last] = lineno
          end

          paragraphs << buffer if buffer
          paragraphs
        end
        private_class_method :prose_paragraphs

        # 段落を文へ分け、比較 → 否定の順で現れる文を指摘にする。
        # カギかっこは段落で空けてから文へ分ける（かっこの中の句点で、開きと閉じが別の文に分かれる）。
        # 空けても長さは変わらないので、元の文と同じ位置で照らせる
        def findings_in_paragraph(paragraph, allowlist = [])
          visible = blank_quotes(paragraph[:text])
          offset = 0

          paragraph[:text].split(SENTENCE_BREAK).filter_map do |sentence|
            start = offset
            offset += sentence.length
            comparison = ambiguous_comparison(visible[start, sentence.length], sentence, allowlist)
            next unless comparison

            Finding.new(line: line_at(paragraph, start), rule: AMBIGUOUS_RULE,
                        label: "「〜#{comparison}…ない」は二通りに読めます")
          end
        end
        private_class_method :findings_in_paragraph

        # 文の中で「比較表現 → 否定」がこの順に現れれば、その比較表現を返す。
        # 探すのはカギかっこを空けた文（visible）、除外リストと照らすのは元の文（sentence）。
        # 除外リストは、比較から否定までを覆うときだけ効かせる。`と同じように` の語句一つで、
        # 本全体の対比の指摘が消えないようにするため（mazegaki_findings の説明のとおり、
        # 文の組み立ての指摘は語句では消さない）
        def ambiguous_comparison(visible, sentence, allowlist)
          match = visible.to_enum(:scan, COMPARISON).map { Regexp.last_match }.find do
            next false unless negative?(it.post_match)

            negation_end = it.end(0) + (it.post_match.match(NEGATION)&.end(0) || 0)
            !allowed_at?(sentence, it.begin(0), negation_end, allowlist)
          end
          match&.[](0)
        end
        private_class_method :ambiguous_comparison

        # 否定を含むか。「少ない」のような「ない」で終わる形容詞は先に落とす。
        def negative?(tail) = tail.gsub(NOT_NEGATION, '').match?(NEGATION)
        private_class_method :negative?

        # 段落内オフセットから、それを含む行の番号を引く。
        def line_at(paragraph, offset)
          entry = paragraph[:lines].reverse_each.find { |start, _| start <= offset }
          entry ? entry.last : paragraph[:start]
        end
        private_class_method :line_at
      end
    end
  end
end
