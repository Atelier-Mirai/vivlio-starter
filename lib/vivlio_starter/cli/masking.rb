# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/masking.rb
# ================================================================
# 責務:
#   Markdown のコード領域（フェンス／インライン）解釈の「唯一の実装」。
#   索引・校正・メトリクス・画像パス検証など横断的に必要となる
#   「コードブロックを処理対象から外す」ニーズを、ただ一つの状態機械に集約する。
#   同じく処理対象から外す URL の範囲（URL）と、複数行の HTML コメント（blank_comment_blocks）もここに置く。
#
# なぜ状態機械なのか:
#   素朴な /```...```/ の対消しや単純トグルは、地の文に現れるインライン ```
#   や、可変長フェンスの入れ子（```` の中の ``` など）で内外が反転する潜在バグを
#   持つ。行頭フェンスだけを数える状態機械に揃えることで、可変長フェンス
#   （```/````/~~~）と入れ子に一貫して耐える。IndexCommands::CodeBlockStripper の
#   意味論を移植・一般化した原器。
#
# 仕様: vivlioverso-foundation-workplans.md P1
# ================================================================

module VivlioStarter
  module CLI
    # Markdown のコード領域解釈の唯一実装。
    module Masking
      module_function

      # 行頭フェンス（``` または ~~~ を 3 連以上）のマーカー。
      FENCE = /\A(?:`{3,}|~{3,})/

      # 引用（`>`）の行頭記号。CommonMark はブロック引用の中のフェンスドコード
      # ブロックを認めており、GitHub 等も描画する。剥がさないと `> ```html` が
      # 地の文と見なされ、索引付与などがコード内へ食い込む（実測: 引用で示した
      # AI との対話例のコードに `<span class="index-term">` が注入された）。
      # 入れ子引用（`> >`）と、`>` 前の 3 文字までの字下げを許す。
      BLOCKQUOTE_PREFIX = /\A[ ]{0,3}(?:>[ ]?)+/

      # protect_code が用いるプレースホルダの接頭辞（既存 MarkdownUtils と互換）。
      CODE_SPAN_PLACEHOLDER_PREFIX = '__VS_CODE_SPAN__'

      # キーの記法の中のバッククォート（〘`〙・〘Ctrl + `〙）。バッククォートのキーを示す字で、
      # インラインコードの区切りではない。区切りと見なすと、後ろのコードの開きと対になり、
      # その間の端末の枠や地の文がコードとして退避される（改善案 #167: 〘⌃〙 + 〘`〙 の後ろの
      # :::{.terminal} が変換されず、中の URL が段落の自動リンクになった）。
      # 後読みは固定長しか書けないので、〘 からバッククォートまでを 0〜12 字の選択肢で並べる。
      # キーの名前（⌃・Ctrl + ・Shift + Ctrl + ）は 12 字に収まる
      KEYCAP_INNER_CHAR = '[^〘〙\n`]'
      KEYCAP_TICKS = "(?<=#{(0..12).map { "〘#{KEYCAP_INNER_CHAR}{#{it}}" }.join('|')})`+#{KEYCAP_INNER_CHAR}{0,12}〙"

      # インラインコードスパン（N 個の連続バッククォート同士の対）。
      # (?<!`) / (?!`) で開き・閉じの両端が「ちょうど N 個のラン」であることを担保し、
      # ``foo`bar`` のように内部にバッククォートを含むケースも 1 スパンとして保護する。
      # キーの記法の中のバッククォート（KEYCAP_TICKS）は、開きにも閉じにもしない
      INLINE_CODE_SPAN = /(?<!`)(?!#{KEYCAP_TICKS})(`+)(?!`).+?(?<!`)(?!#{KEYCAP_TICKS})\1(?!`)/m

      # HTML 化されたインラインコード（<code>…</code>）。
      # 前処理が表やコンテナを生 HTML へ変換したあとはバッククォートが残らないため、
      # INLINE_CODE_SPAN では保護できない——索引スキャンは変換の**後**に走るので、
      # 早見表のセルに書いた `[用語|読み]` が裸のマークアップに見えてしまう
      # （index-html-code-protection-spec.md §1）。属性つきも受ける。
      #
      # **非貪欲であること。** 貪欲だと 1 行に複数ある <code> の最初の開始から
      # 最後の終了までを 1 つと見なし、間の地の文まで保護して索引が静かに減る。
      HTML_INLINE_CODE = %r{<code\b[^>]*>.*?</code>}m

      # キーの記法（〘Cmd〙・〘[〙）。中身はキーの名前で、角かっこのキー（〘[〙・〘]〙）を書く
      # ことがある。一行に 〘[〙・〘]〙 と並ぶと、間の `[〙・〘]` が索引の語の記法 [用語] に
      # 見えるので、索引の走査では中身ごと退避する（改善案 #133）。<kbd> への置き換えは後処理
      KEYCAP = /〘[^〘〙\n]*〙/

      # URL の終わりとみなす全角の記号（句読点・括弧・かぎ括弧など）。URL に全角の記号は
      # 入らないので、「（https://example.com/）を使う」の「）」から先は URL ではない。
      # 和文の文字（漢字・かな）は止めない。日本語のパスを持つ URL があるため
      URL_TERMINATORS = "\u3000-\u303F\uFF01-\uFF0F\uFF1A-\uFF20\uFF3B-\uFF40\uFF5B-\uFF65"

      # 本文に書かれた URL の範囲。校正・相互参照・索引・裸 URL の検出が URL を処理から外すときに使う。
      # 空白の手前までとすると、上の例の「）を使う」が URL に呑まれ、校正にかからない
      # 半角の `)` `]` `>` でも止める（`[文字](URL)を参照` の「)を参照」、`<URL>は` の「>は」）。
      # ただし URL の中で対になった `( )` は URL に含める（`…/File:Alan_Kay_(cropped).jpg`）
      # バッククォートでも止める。URL に生のバッククォートは書けない（`%60` になる）。止めないと
      # インラインコードの URL（`` `https://github.com/yuru7/HackGen` ``）が閉じのバッククォートまで
      # 取り、その行のインラインコードの対が一つずつずれる。索引の照合では、コードの中の
      # `HackGen35-Regular.ttf` が地の文になり、索引の印の HTML が紙面に出た（改善案 #176）
      URL = %r{https?://(?:[^\s()\]>`#{URL_TERMINATORS}]|\([^\s()\]>`#{URL_TERMINATORS}]*\))+}

      # リンク・画像の `[文字](…)` の括弧の中身（URL とタイトル）。`\(#{LINK_DESTINATION}\)` と使う。
      # URL の中で対になった `( )` は中身に含める（CommonMark と同じ。`…/File:Karen_(2008).jpg`）。
      # `[^)]*` で読むと最初の `)` で切れ、`.jpg)` が地の文に残る
      LINK_DESTINATION = /(?:[^()\n]|\([^()\n]*\))*/

      # --- (a) コード外の行だけを走査する -----------------------------------

      # コード（フェンス区切り行・フェンス内容行）を除いた「地の文」の行だけを
      # 行番号（1 始まり）つきで yield する。ブロック未指定なら Enumerator を返す。
      # 行番号は入力テキスト全体に対する通し番号で、コード行を飛ばしても維持される。
      def each_prose_line(text)
        return enum_for(:each_prose_line, text) unless block_given?

        scan_lines(text) do |line, lineno, in_code|
          yield line, lineno unless in_code
        end
      end

      # コード（フェンス区切り行・内容行）とみなす行番号（1 始まり）の集合を返す。
      # 各所のフェンス追跡（自前の状態機械）をここへ一元化するための述語。
      # 可変長フェンス・入れ子・~~~・```include: 除外に一貫して追従する。
      def code_lines(text)
        prose = Set.new
        each_prose_line(text) { |_line, lineno| prose << lineno }
        total = text.each_line.count
        (1..total).reject { prose.include?(it) }.to_set
      end
      
      # --- (b) コードを除去したテキストを返す（行数維持） -------------------

      # フェンス・インラインコードを取り除いたテキストを返す。
      # フェンス（区切り行・内容行）は空行に置換して行数を保つため、周辺文脈の
      # 行対応は崩れない。インラインコードは空白 1 文字へ潰す。
      def strip_code(text)
        stripped = +''
        scan_lines(text) do |line, _lineno, in_code|
          stripped << (in_code ? "\n" : line)
        end
        strip_inline_code(stripped)
      end

      # インラインコード（1 行の中の N 個のバッククォートの対）を空白に置き換える。
      # 囲みの長さは INLINE_CODE_SPAN と同じく数える。`[^`]+` の 1 個囲みだけを見ていた頃は、
      # 2 個で囲んだ `` `[g]` `` の中身が地の文に残り、索引の走査が `[g]` を
      # 索引の記法と見なしていた（改善案 #99）。
      INLINE_CODE_SPAN_IN_LINE = /(?<!`)(?!#{KEYCAP_TICKS})(`+)(?!`)[^\n]+?(?<!`)(?!#{KEYCAP_TICKS})\1(?!`)/
      def strip_inline_code(text) = text.gsub(INLINE_CODE_SPAN_IN_LINE, ' ')

      # URL を空白 1 つにしたテキストを返す。行数は保つ。
      # 語を数える処理が、URL の中の綴り（`https://ja.wikipedia.org/wiki/Ruby`）を語と数えないように
      def strip_urls(text) = text.gsub(URL, ' ')

      # --- (c) トップレベルのフェンスブロックを選択的に置換する -------------

      # トップレベルのフェンスドコードブロック（開始区切り〜終了区切り）を 1 つずつ
      # yield し、戻り値で置き換える。nil を返したブロックは原文のまま残す。
      # yield には開始フェンス行の行番号（1 始まり）も渡す——著者向け警告に
      # 「ファイル:行」を添えるため（warning-messages の流儀）。
      #
      # コード保護（protect_code）より前段で特定言語のフェンスを横取りする変換
      # （例: ```mermaid の図化）のための公開 API。フェンス解釈（可変長・入れ子・
      # ~~~・include: 除外・未終了は素通し）はこのモジュールの状態機械に一元化され、
      # 独自の再実装を作らせないための入り口でもある（P1「唯一の実装」）。
      #
      # @param text [String] 処理対象テキスト
      # @yieldparam block [String] フェンスブロック全体（開始行〜終了行。末尾改行は含まない）
      # @yieldparam lineno [Integer] 開始フェンス行の行番号（1 始まり）
      # @yieldreturn [String, nil] 置換文字列（nil なら置換しない）
      # @return [String] 置換後のテキスト
      def replace_top_level_fences(text, &) = replace_fenced_blocks(text, &)

      # --- (d) コード退避 → 処理 → 復元（プレースホルダ方式） ---------------

      # コードフェンスブロックとインラインコードスパンを一時プレースホルダへ退避し、
      # 後続のテキスト変形処理から除外できるようにする。
      # フェンス判定は状態機械へ統一（可変長・入れ子に追従）。
      # @return [Array(String, Hash)] 退避後テキストと { placeholder => 原文 } の対応表
      def protect_code(text)
        spans = {}
        counter = 0

        # 第 2 引数はフェンス経由でのみ渡る行番号（gsub 経由の呼び出しでは省略される）
        alloc = lambda do |chunk, _lineno = nil|
          key = "#{CODE_SPAN_PLACEHOLDER_PREFIX}#{counter}__"
          spans[key] = chunk
          counter += 1
          key
        end

        # まずフェンスドコードブロック全体を退避（インラインコードより先に処理）。
        protected_text = replace_fenced_blocks(text, &alloc)

        # 次にインラインコードスパンを退避。
        protected_text = protected_text.gsub(INLINE_CODE_SPAN, &alloc)

        [protected_text, spans]
      end

      # protect_code で退避したコードを元に戻す。
      # 後から退避したインラインの原文が、先に退避したフェンスのプレースホルダを
      # 内包しうる（行を跨ぐバッククォート対がフェンス置換後のプレースホルダを
      # 巻き込むケース）。この入れ子を正しく巻き戻すため、挿入の逆順（LIFO /
      # reverse_each）で外側→内側の順に開く。FIFO だと未復元のプレースホルダが残留する。
      #
      # 本文は 1 回なめるだけにし、開いた原文の中だけを、それより先に退避した目印で開き直す
      # （上の逆順と同じ結果になる）。目印ごとに本文全体を gsub すると、コードの多い章では
      # 目印の数 × 本文の長さになり、spiral-ruby の前処理の 3 分の 2 をここが占めていた。
      # 長い目印を先に試すのは、ほかの退避（目印の形が違う）で一方が他方の頭になっても
      # 取り違えないため
      def restore_code(text, spans)
        restored = text.to_s
        return restored if spans.empty?

        order = spans.keys.each_with_index.to_h
        pattern = Regexp.union(spans.keys.sort_by { -it.size })
        open = lambda do |str, limit|
          str.gsub(pattern) do |key|
            index = order[key]
            index < limit ? open.(spans[key], index) : key
          end
        end
        open.(restored, spans.size)
      end

      # --- (d) 強調記法を外した文字列を返す ---------------------------------

      # 強調・打ち消し線の記号（記号のすぐ内側に非空白がある対だけ）。
      # 長い記号を先に置く（順序が逆だと `***強***` が `*強*` になって内側が残る）。
      #
      # アンダースコアだけ前後に **ASCII の** 英数字を許さない。`snake_case_name` を
      # 壊さないためで、和文は制限しない——**判断の根拠は VFM の実際の出力**である。
      # 厳密な CommonMark なら `__太字__の語` は強調にならないが、VFM は
      # `<strong>太字</strong>の語` を出す。仕様書ではなくレンダラに合わせる。
      #
      # 記号の内側に空白がある形（`2 * 3 * 4`）は外さない。VFM はここも強調と解釈するが、
      # markdown-it の flanking 規則の再実装になるうえ、外さなくても失うのは
      # 「まれな取りこぼし」だけで、誤って外すより安全側に倒れる。
      EMPHASIS_PAIR = /
        (?:(\*\*\*|\*\*|\*|~~)(?=\S)(.+?)(?<=\S)\1
        |(?<![A-Za-z0-9_])(___|__|_)(?=\S)(.+?)(?<=\S)\3(?![A-Za-z0-9_]))
      /xm

      # 強調記法を外した文字列と、元の行への添字表を返す。
      #
      # **なぜ要るのか。** 校正の辞書は「読者が見る文字列」に当てなければならない。
      # 生の行に当てると、語の途中に入った強調で両方向に壊れる——
      # `結**合し**直した` は `合` の直前が `*` なのでガード `(?<![一-龥])合し` を
      # すり抜けて誤検出になり、`だ**円**` は語が割れて当たらなくなる。
      # 仕様: inline-emphasis-word-split-spec.md
      #
      # @param line [String] 1 行（コードは protect_code で退避済みであること）
      # @return [Array(String, Array<Integer>)] 記法を外した文字列と、
      #   plain[i] が元の行の何文字目だったかを表す添字の配列
      def strip_emphasis(line)
        plain = +''
        map = []
        pos = 0
        while (matched = EMPHASIS_PAIR.match(line, pos))
          head = matched.begin(0)
          plain << line[pos...head]
          map.concat((pos...head).to_a)
          inner_group = matched[2] ? 2 : 4
          inner_start = matched.begin(inner_group)
          inner, inner_map = strip_emphasis(matched[inner_group])
          plain << inner
          map.concat(inner_map.map { it + inner_start })
          pos = matched.end(0)
        end
        plain << line[pos..].to_s
        map.concat((pos...line.size).to_a)
        [plain, map]
      end

      # --- (e) 複数行の HTML コメント -------------------------------------------

      # 複数行にわたる HTML コメント（章末の執筆メモなど）。紙面に出ないので、校正もスペルチェックも
      # 中を見ない（改善案 #204）。1 行で閉じるコメント（`<!-- no-lint -->` などの指示・`<!-- vs-lead-start -->`
      # などの目印）は含めない。抑止の判定が使う
      COMMENT_BLOCK = /<!--(?:(?!-->).)*\n.*?-->/m

      # 複数行の HTML コメントを空白にしたテキスト。行数と、各行の文字の位置は保つ。
      # コード（フェンス・インラインコード）の中の `<!--` `-->` は、コメントの開き・閉じと見ない。
      # 書き方を説明する原稿が `` `<!--` `` と書くと、その先の本文までがコメントになるため
      def blank_comment_blocks(text)
        comment_block_ranges(text).reduce(text.dup) do |blanked, range|
          blanked[range] = text[range].gsub(/[^\n]/, ' ')
          blanked
        end
      end

      # 複数行の HTML コメントがかかる行の番号（1 始まり）。`<!--` の行と `-->` の行も含める。
      # 原稿を書き換える --fix が、コメントにかかる行を丸ごと直さないために使う
      # （空白にした写しでは、元の行のどこまでがコメントかを行の単位で返せない）
      def comment_block_lines(text)
        comment_block_ranges(text).each_with_object(Set.new) do |range, lines|
          first = text[0...range.begin].count("\n") + 1
          last  = first + text[range].count("\n")
          lines.merge(first..last)
        end
      end

      # コードを同じ長さの空白に伏せた写しの上で、コメントの範囲（文字の位置）を探す
      def comment_block_ranges(text)
        return [] unless text.include?('<!--')

        masked = +''
        scan_lines(text) { |line, _lineno, in_code| masked << (in_code ? line.gsub(/[^\n]/, ' ') : line) }
        masked = masked.gsub(INLINE_CODE_SPAN_IN_LINE) { ' ' * it.length }
        masked.to_enum(:scan, COMMENT_BLOCK).map { Regexp.last_match.then { it.begin(0)...it.end(0) } }
      end
      private_class_method :comment_block_ranges

      # --- 内部: 行単位の状態機械 -------------------------------------------

      # 各行を「コード（in_code=true）／地の文（false）」に分類しつつ走査する中核。
      # フェンス区切り行（開始・終了とも）と、その内側の行を in_code=true とする。
      # 閉じ判定は「開始と同じ種類・同じ長さ以上」（短い入れ子フェンスでは閉じない）。
      # yields (line, lineno, in_code)
      def scan_lines(text)
        return enum_for(:scan_lines, text) unless block_given?

        fence = nil        # 開いているフェンスのマーカー（nil = コード外）
        fence_quoted = nil # そのフェンスが引用の内側で開かれたか
        text.each_line.with_index(1) do |line, lineno|
          marker = fence_marker(line)
          quoted = blockquoted?(line)

          if fence.nil?
            if marker
              fence = marker
              fence_quoted = quoted
              yield line, lineno, true # 開始フェンス
            else
              yield line, lineno, false # 地の文
            end
          elsif marker && quoted == fence_quoted && closing_fence?(marker, fence)
            fence = nil
            yield line, lineno, true # 終了フェンス
          else
            yield line, lineno, true # フェンス内本文（短い入れ子フェンス含む）
          end
        end
      end
      private_class_method :scan_lines

      # 行頭（先頭空白許容）のフェンスマーカーを返す（フェンスでなければ nil）。
      # ```include: は単一行のインクルード指令でありフェンスではないので除外する。
      def fence_marker(line)
        stripped = line.sub(BLOCKQUOTE_PREFIX, '').lstrip
        return nil if stripped.start_with?('```include:')

        stripped[FENCE]
      end
      private_class_method :fence_marker

      # 引用の内側の行か。開始フェンスと同じ深さの行だけを閉じフェンスとして認めるため、
      # scan_lines が開始時の値を覚えて突き合わせる。これが無いと、フェンスの中に
      # 書いた「引用つきフェンス」の解説（```markdown … > ``` … ```）が、外側の
      # フェンスを途中で閉じてしまう。
      def blockquoted?(line) = line.match?(BLOCKQUOTE_PREFIX)
      private_class_method :blockquoted?

      # 閉じフェンスとして妥当か（同種・同連長以上）。
      def closing_fence?(marker, opener) = marker[0] == opener[0] && marker.length >= opener.length
      private_class_method :closing_fence?

      # フェンスドコードブロック（開始区切り〜同種・同連長以上の終了区切りまで）を
      # 1 チャンクとして yield の戻り値で置き換える。nil が返ったブロックは原文のまま
      # 残す（replace_top_level_fences の選択的置換）。未終了のフェンスは（正規表現方式の
      # 従来挙動に合わせ）退避せずそのまま残す。
      #
      # 終了区切り行の改行はチャンクへ含めず、プレースホルダの外側に残す。
      # 改行ごと退避すると後続行がプレースホルダと同一行に癒着し（例: `__VS_CODE_SPAN__13__:::`）、
      # 行頭 `:::` を前提とするコンテナ変換などの行アンカー処理が退避中テキストで誤動作する
      # （book-card がコンテナごと `.output` の中身として飲み込まれた実バグの原因）。
      # 復元はプレースホルダ→チャンクの置換なので、改行を外に置いても原文と同一に戻る。
      def replace_fenced_blocks(text)
        out = +''
        block = nil # 蓄積中のフェンスブロック（nil = ブロック外）
        fence = nil
        block_lineno = nil # 蓄積中ブロックの開始行番号（反復間で保持するためループ前に宣言）
        lineno = 0

        text.each_line do |line|
          lineno += 1
          marker = fence_marker(line)

          if fence.nil?
            if marker
              fence = marker
              block = +line
              block_lineno = lineno
            else
              out << line
            end
          else
            block << line
            if marker && closing_fence?(marker, fence)
              trailing = block.chomp!("\n") ? "\n" : ''
              out << (yield(block, block_lineno) || block) << trailing
              fence = nil
              block = nil
            end
          end
        end

        out << block if block # 未終了フェンスは退避せず原文のまま
        out
      end
      private_class_method :replace_fenced_blocks
    end
  end
end
