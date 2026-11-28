# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/pre_process/markdown_transformer.rb
# ================================================================
# 責務:
#   Markdown の特殊記法を変換し、コードブロックの処理を行う。
#
# 変換処理:
#   - コードインクルード: ```ruby:codes/sample.rb → ファイル内容を埋め込み
#   - terminal: :::{.terminal} → ~~~vs-terminal フェンス（中身をリテラル化）
#   - book-card: :::book-card → 書籍紹介カード HTML
#   - リンク脚注化: [text](url) → text[^n] + 脚注定義
#
# コードブロック:
#   - 言語指定から Prism.js クラスを生成
#   - 行番号表示用の data-line 属性を付与
#   - ファイル名表示用のヘッダーを生成
#
# 依存:
#   - Common: 設定読み込み・ログ出力
#   - MarkdownUtils: 共通ユーティリティ
#   - CrossReferenceProcessor: クロスリファレンス処理
# ================================================================

require_relative '../common'
require_relative '../masking'
require_relative 'markdown_utils'
require_relative 'cross_reference_processor'
require_relative 'link_image_validator'
require_relative 'talk_registry'
require_relative 'talk_avatar_generator'

module VivlioStarter
  module CLI
    module PreProcessCommands
      # Markdown 特殊記法変換モジュール
      module MarkdownTransformer
        module_function

        # :::{.terminal} … ::: の検出パターン（開始・終了とも独立行）。
        TERMINAL_BLOCK_PATTERN = /^:{3,}[ \t]*\{\.terminal\}[ \t]*\n(.*?)^:{3,}[ \t]*$\n?/m

        # 前処理で terminal ブロックを退避するチルダフェンスの言語名。
        # 後処理の TerminalBlockConverter が pre.language-vs-terminal を拾う。
        TERMINAL_FENCE_LANG = 'vs-terminal'

        # :::{.terminal} を独自言語名のチルダフェンスへ書き換える。
        #
        # `.terminal` は「端末の逐語転写」であり、中身は Markdown ではない。
        # 素の Markdown として VFM に渡すと `*.png` が斜体化し、`` `date` `` の
        # バッククォートが消え、桁揃えの連続空白が HTML 生成の時点で失われ、
        # `---` の行は `<hr class="pagebreak">`（改ページ）に化ける。
        # フェンス化してしまえば以降の前処理ステップは Masking.protect_code で
        # 中身を退避し、VFM が HTML エスケープと空白保持を引き受ける。
        # 専用のプレースホルダ機構を持たず既存のコード保護機構へ相乗りする形。
        #
        # 記法解説フェンス（```markdown 内の :::{.terminal}）は変換しない。
        def convert_terminal_blocks(content)
          protected_text, spans = MarkdownUtils.extract_code_spans(content)

          converted = protected_text.gsub(TERMINAL_BLOCK_PATTERN) do
            body = ::Regexp.last_match(1)
            fence = '~' * terminal_fence_length(body)
            "\n#{fence}#{TERMINAL_FENCE_LANG}\n#{body}#{fence}\n\n"
          end

          MarkdownUtils.restore_code_spans(converted, spans)
        end

        # バッククォートを含むキーの記法（〘`〙・〘Ctrl + `〙）。
        KEYCAP_WITH_BACKTICK = /〘[^〘〙\n]*`[^〘〙\n]*〙/

        # キーの記法の中のバッククォートを文字参照 `&#96;` にする（改善案 #167）。
        # VFM（CommonMark）は 〘`〙 の `` ` `` をインラインコードの開きと読み、後ろのコードの
        # 開きと対にして、間の地の文を <code> にする。文字参照なら VFM は字の `` ` `` として
        # 出すので、後処理の置換規則が <kbd>`</kbd> にできる。コードの中の 〘`〙
        # （``` ``〘`〙`` ```）は退避して触らない。端末の枠がフェンスになった後に呼ぶこと
        # （枠の中の 〘`〙 は端末の文字どおりに見せる）
        def escape_keycap_backticks(content)
          protected_text, spans = Masking.protect_code(content)
          escaped = protected_text.gsub(KEYCAP_WITH_BACKTICK) { it.gsub('`', '&#96;') }
          Masking.restore_code(escaped, spans)
        end

        # フェンスの長さ。本文に `~~~` が現れても閉じ位置がずれないよう、
        # 本文中の最長のチルダ連続 + 1 と 3 の大きい方を採る。
        def terminal_fence_length(body)
          longest = body.to_s.scan(/~+/).map(&:length).max.to_i
          [3, longest + 1].max
        end

        # =================================================================
        # コードブロックの言語名の読み替え
        # =================================================================

        # Prism（VFM が使う refractor）に定義が無く、そのままでは色分けされない言語名と、
        # 読み替え先。`zsh` は Prism に言語定義が無く、`sh` は `bash` の別名に入っていない
        # （別名は `shell` だけ）。どちらも著者が普通に書く名前なので、bash として色を付ける。
        LANGUAGE_ALIASES = { 'zsh' => 'bash', 'sh' => 'bash' }.freeze

        # フェンスの開始行の言語名。`zsh:setup.sh`（ファイル名つき）・`zsh {…}`（属性つき）も拾う。
        ALIASED_FENCE_OPENER = /\A([ \t]*(?:`{3,}|~{3,})[ \t]*)(#{LANGUAGE_ALIASES.keys.join('|')})(?=[:\s{]|\z)/i

        # 言語名を Prism が色分けできる名前へ読み替える。
        # 最上位のフェンスだけを見るので、記法の説明（```markdown の中の ```zsh）は書き換えない。
        def normalize_code_languages(content)
          Masking.replace_top_level_fences(content) do |block, _lineno|
            block.sub(ALIASED_FENCE_OPENER) { "#{::Regexp.last_match(1)}#{LANGUAGE_ALIASES[::Regexp.last_match(2).downcase]}" }
          end
        end

        # =================================================================
        # コードブロックの見出し（`言語名:見出し`）の空白
        # =================================================================

        # 見出しの空白の代わりに VFM へ渡す字。後処理（PrismLinesCommands.restore_caption_spaces!）が
        # figcaption の中で普通の空白へ戻す。戻し損ねても紙面では空白に見えるよう、改行しない空白を使う。
        CAPTION_SPACE = " "

        # フェンスの開始行の `言語名:見出し`。キャプチャ 1 = 見出しの前まで、キャプチャ 2 = 見出し。
        CAPTIONED_FENCE_OPENER = /\A([ \t]*(?:`{3,}|~{3,})[ \t]*[^\s:`{]+:)([^\n]*?)[ \t]*$/

        # 見出しの空白を CAPTION_SPACE に置き換える（改善案 #137）。
        # VFM 2.7.2 は情報文字列の最初の語（空白まで）だけを `言語名:見出し` と読み、残りを捨てるので、
        # `ruby:field.rb（arrive に足したところ）` の見出しが「field.rb（arrive」で切れる。
        # `title="…"` へ書き換える案は、VFM が見出しの中の `"`・`=` でも切るので採らない。
        # 空白の無い `言語名:見出し` なら、VFM は `"`・`=`・`{…}`・`#L22-L25` もそのまま figcaption に残す。
        # 最上位のフェンスだけを見るので、記法の説明（```markdown の中のフェンス）は書き換えない。
        def protect_code_caption_spaces(content)
          Masking.replace_top_level_fences(content) do |block, _lineno|
            block.sub(CAPTIONED_FENCE_OPENER) do
              "#{::Regexp.last_match(1)}#{::Regexp.last_match(2).tr(" \t", CAPTION_SPACE * 2)}"
            end
          end
        end

        # =================================================================
        # 会話文（対話）記法 :::{.talk}
        # characters-dialogue-spec.md §2.2 / talk-display-options-spec.md §2.2-2.3
        # =================================================================

        # :::{.talk [オプション]} … ::: の検出（開始・終了とも独立行）。
        # キャプチャ 1 = オプション文字列（`{.talk}` なら空）、キャプチャ 2 = ブロック本文。
        TALK_BLOCK_PATTERN = /^:{3,}[ \t]*\{\s*\.talk((?:[ \t][^}]*)?)\}[ \t]*\n(.*?)^:{3,}[ \t]*$\n?/m

        # 行頭の「キー: 発話」（半角キー＋半角コロン＋空白）で話者を切り替える。
        # 発話が空（キーのみ）で継続行に続けるケースも許すため、本文はオプショナル。
        TALK_SPEAKER_PATTERN = /\A([A-Za-z0-9][A-Za-z0-9_-]*):(?:[ \t]+(.*))?\z/

        # ブロック単位で指定できるオプションキー。
        TALK_OPTION_KEYS = %w[style name avatar separator].freeze

        # :::{.talk} ブロックを会話文 HTML へ変換する。
        # 発話内のインライン Markdown（強調・コード・リンク）は生 HTML 内では VFM が処理
        # しないため、book-card と同じく発話部分だけ Kramdown でインライン変換して埋め込む。
        #
        # 記法解説フェンス（```markdown 内の :::{.talk}）を巻き込まないようコードスパンを退避する。
        #
        # @param registry [TalkRegistry::Registry] 表示設定と話者定義
        # @param source_filename [String] 警告に添える原稿ファイル名
        def convert_talk_blocks(content, registry:, source_filename:)
          # コードスパン退避で ```markdown フェンス内の :::{.talk} 作例を巻き込まないようにする。
          # 退避にはインラインコード（`code`）も含まれるため、発話内インライン Markdown を
          # Kramdown へ渡す前に spans を使ってその発話ぶんだけ復元する（render_talk_body）。
          text, spans = MarkdownUtils.extract_code_spans(content)
          return content unless text.match?(TALK_BLOCK_PATTERN)

          # talk.yml 不在のまま .talk を使っている場合は作成を促す。
          warn_talk_missing_file(source_filename) unless registry.present?

          converted = text.gsub(TALK_BLOCK_PATTERN) do
            args = ::Regexp.last_match(1)
            body = ::Regexp.last_match(2)
            options, extra_classes = parse_talk_options(args, registry.display, source_filename:)
            render_talk_block(body, registry:, source_filename:, spans:, options:, extra_classes:)
          end
          MarkdownUtils.restore_code_spans(converted, spans)
        end

        # ブロック引数（`style=inline name=off .foo`）を解析し、talk.yml の表示設定へ重ねる。
        # @return [Array(TalkRegistry::TalkDisplay, Array<String>)] 確定した表示設定と追加クラス
        def parse_talk_options(args, display, source_filename:)
          options = display
          extra_classes = []
          avatar_requested = false

          args.to_s.split.each do |token|
            if token.start_with?('.')
              extra_classes << token.delete_prefix('.')
              next
            end

            key, value = token.split('=', 2)
            unless TALK_OPTION_KEYS.include?(key) && value
              warn_talk_unknown_option(token, source_filename)
              next
            end

            avatar_requested = true if key == 'avatar' && %i[on auto].include?(TalkRegistry.parse_avatar_mode(value))
            options = apply_talk_option(options, key, value, source_filename:)
          end

          warn_talk_option_conflicts(options, avatar_requested, source_filename)
          [options, extra_classes]
        end

        # オプション 1 つを表示設定へ反映する（未知の値は 🟡 で現状維持）。
        def apply_talk_option(options, key, value, source_filename:)
          case key
          when 'style'
            style = value.strip.downcase.to_sym
            unless TalkRegistry::STYLES.include?(style)
              warn_talk_unknown_style(value, source_filename)
              return options
            end
            options.with(style:)
          when 'name'      then options.with(name: Common.truthy?(value))
          when 'avatar'
            mode = TalkRegistry.parse_avatar_mode(value)
            unless mode
              warn_talk_unknown_avatar(value, source_filename)
              return options
            end
            options.with(avatar: mode)
          when 'separator' then options.with(separator: value)
          end
        end

        # 組み合わせとして無意味・危険な指定を知らせる（§1.6）。
        def warn_talk_option_conflicts(options, avatar_requested, source_filename)
          return unless options.style == :inline

          warn_talk_inline_avatar(source_filename) if avatar_requested
          warn_talk_inline_nameless(source_filename) unless options.name
        end

        # ブロック 1 つ分を <div class="talk"> … </div> へ。発話が 1 つも無ければ空文字。
        # 区切り文字は data-talk-sep として容器に持たせる——Kindle 劣化（Transforms::Kindle::DecorateTalk）が
        # talk.yml を読み直さずに inline 形式へ組み替えられるようにするため（§2.3）。
        def render_talk_block(body, registry:, source_filename:, spans:, options:, extra_classes:)
          utterances = parse_talk_utterances(body, source_filename:)
          return '' if utterances.empty?

          items = utterances.map do
            render_talk_item(it, registry:, source_filename:, spans:, options:)
          end
          classes = ['talk', "talk-style-#{options.style}", *extra_classes].join(' ')
          "\n\n<div class=\"#{classes}\" data-talk-sep=\"#{escape_html(options.separator)}\">\n" \
            "#{items.join("\n")}\n</div>\n\n"
        end

        # ブロック本文を発話（{key, lines}）の配列へ。空行は無視、字下げ行は継続、
        # 「キー:」に一致しない非字下げ行は 🔴（話者キーなし）。
        def parse_talk_utterances(body, source_filename:)
          utterances = []
          body.each_line do |raw|
            line = raw.chomp
            next if line.strip.empty?

            if line.start_with?(' ', "\t")
              if utterances.empty?
                warn_talk_orphan_continuation(line, source_filename)
              else
                utterances.last[:lines] << line.strip
              end
            elsif (m = line.match(TALK_SPEAKER_PATTERN))
              first = m[2].to_s.strip
              utterances << { key: m[1], lines: first.empty? ? [] : [first] }
            else
              warn_talk_missing_speaker(line, source_filename)
            end
          end
          utterances
        end

        # 発話 1 つを .talk-item へ。未定義キーは 🔴 で追記例を提示し、
        # 表示名＝キー・色なしのフォールバックで組む（ビルドは止めない）。
        def render_talk_item(utterance, registry:, source_filename:, spans:, options:)
          key = utterance[:key]
          char = registry[key]
          warn_talk_undefined_key(key, source_filename) unless char

          name = char&.name || key
          body = render_talk_body(utterance[:lines], spans:)
          if options.style == :inline
            render_talk_item_inline(key, name, body, options:)
          else
            render_talk_item_chat(key, char, name, body, options:, source_filename:)
          end
        end

        # chat: 話者の見せ方はアバターの有無で変わる。
        #   アバターあり … 吹き出しの外側に話者列を立て、アバターの下へ名前を積む
        #   アバターなし … 名前だけの列は幅を持て余すため、吹き出し上部のラベルにする
        # name=off でも .talk-name は出力し talk-name-off で隠す——Kindle 劣化が
        # この要素を段落内へ移して話者名を見せるため、DOM から消してはならない（§2.3）。
        def render_talk_item_chat(key, char, name, body, options:, source_filename:)
          side = char&.side || 'left'
          avatar = talk_avatar_tag(char, options:, source_filename:)
          name_span = "<span class=\"#{talk_name_classes(options)}\">#{escape_html(name)}</span>"

          parts = ["<div class=\"talk-item talk-#{side} talk-c-#{key}\">"]
          if avatar
            parts << '<div class="talk-speaker">'
            parts << avatar
            parts << name_span
            parts << '</div>'
          end
          parts << '<div class="talk-body">'
          parts << name_span unless avatar
          parts << body
          parts << '</div>'
          parts << '</div>'
          parts.join("\n")
        end

        # inline: 「名前＋区切り＋発話」を 1 段落に収める。アバターと左右振り分けは行わない。
        def render_talk_item_inline(key, name, body, options:)
          klass = talk_name_classes(options)
          prefix = "<span class=\"#{klass}\">#{escape_html(name)}</span>" \
                   "<span class=\"talk-sep#{options.name ? '' : ' talk-name-off'}\">" \
                   "#{escape_html(options.separator)}</span>"
          "<div class=\"talk-item talk-c-#{key}\">\n#{inject_talk_prefix(body, prefix)}\n</div>"
        end

        # 話者名 span のクラス（name=off は隠す。Kindle 劣化時にこのクラスを外す）。
        def talk_name_classes(options) = options.name ? 'talk-name' : 'talk-name talk-name-off'

        # レンダリング済みの発話 HTML の先頭 <p> の内側へ名前＋区切りを差し込む。
        # <p> で始まらない出力（リスト等）になった場合は段落を前置してフォールバックする。
        def inject_talk_prefix(body, prefix)
          return body.sub(/\A<p([^>]*)>/) { "<p#{::Regexp.last_match(1)}>#{prefix}" } if body.match?(/\A<p[ >]/)

          "<p>#{prefix}</p>\n#{body}"
        end

        # アバター画像として探す拡張子（talk.yml の指定が実体と食い違うときの変種）。
        TALK_AVATAR_EXTENSIONS = %w[.webp .png .jpg .jpeg].freeze

        # アバター <img>（吹き出し外側の丸抜き）。出せない場合は nil を返す（ビルドは止めない）。
        # 解決順は talk-auto-avatar-spec.md §1.3:
        #   1. avatar=off なら何もしない
        #   2. 話者が画像を指定 → その画像。見つからなければ 🟡（auto なら自動生成へ落とす）
        #   3. 話者が `auto`、または avatar=auto かつ話者の指定なし → 簡易アバターを自動生成
        def talk_avatar_tag(char, options:, source_filename:)
          return nil if char.nil? || options.avatar == :off

          spec = char.avatar.to_s.strip
          auto = options.avatar == :auto
          return auto_talk_avatar_tag(char, source_filename:) if spec.casecmp?(TalkRegistry::AVATAR_AUTO)
          return auto ? auto_talk_avatar_tag(char, source_filename:) : nil if spec.empty?

          resolved = resolve_talk_avatar(spec)
          return image_talk_avatar_tag("#{Common.asset_prefix}images/characters/#{resolved}") if resolved

          warn_talk_missing_avatar(char.key, spec, source_filename)
          auto ? auto_talk_avatar_tag(char, source_filename:) : nil
        end

        # 著者が用意した画像の <img>。
        # src には asset_prefix を前置する。アバターは images/ 配下の**著者資産**であり、
        # ワークスペース内に実体を持つ生成物（数式 SVG・showcase・mermaid）とは違って
        # pdf/ ミラーへコピーされないため、prefix 無しの相対では PDF 側で解決できない
        # （ImagePathNormalizer が通常画像へ付けるのと同じ規約）。EPUB では Epub::Workspace が
        # prefix を剥がし、localize_assets! が images/ を同梱するのでそのまま解決する。
        def image_talk_avatar_tag(src)
          "<img class=\"talk-icon\" src=\"#{escape_html(src)}\" alt=\"\" />"
        end

        # 自動生成した簡易アバターの <img>。生成物はワークスペース内実体のため
        # asset_prefix を付けない（数式 SVG・showcase と同じ規約）。
        def auto_talk_avatar_tag(char, source_filename:)
          src = TalkAvatarGenerator.generate(char, source_filename:)
          src ? image_talk_avatar_tag(src) : nil
        end

        # avatar 指定から images/characters/ 配下の実在ファイル名を解決する（無ければ nil）。
        # 著者が書いた拡張子をまず尊重し、次に .webp/.png/.jpg/.jpeg の変種を探す。
        # ImagePathNormalizer.image_exists_for? は「正規化済み .webp パス」を前提に .webp だけを
        # 剥がすため、`avatar: a.png` を渡すと `a.png.webp` 等を探して実在する a.png を取りこぼし、
        # 逆に `avatar: a.webp`（実体は a.png）では実在しない .webp を src に出してしまう。
        # ここは著者の生の指定を受けるので、常に「実在するファイル」を src にする。
        def resolve_talk_avatar(avatar)
          base = avatar.sub(/\.[A-Za-z0-9]+\z/, '')
          [avatar, *TALK_AVATAR_EXTENSIONS.map { "#{base}#{it}" }]
            .uniq
            .find { File.exist?(File.join(Common::IMAGES_DIR, 'characters', it)) }
        end

        # 発話本文（継続行を含む）を単一段落 HTML へ。継続行は本書の hardLineBreaks に揃え <br> 化する。
        # インラインコード等は退避済みのため、Kramdown へ渡す前に spans でこの発話ぶんを復元する。
        def render_talk_body(lines, spans:)
          return '<p></p>' if lines.empty?

          md = MarkdownUtils.restore_code_spans(lines.join("  \n"), spans)
          html = MarkdownUtils.render_markdown_to_html(md).strip
          html.empty? ? '<p></p>' : html
        end

        # 生 HTML 属性・テキストへ差し込む文字列を最小エスケープする。
        def escape_html(str)
          str.to_s.gsub('&', '&amp;').gsub('<', '&lt;').gsub('>', '&gt;').gsub('"', '&quot;')
        end

        # --- 会話文の警告（§1.2・warning-messages-actionable: 修正例＋出現位置を添える）---

        def warn_talk_missing_file(source_filename)
          Common.log_error(
            "#{source_filename}: 会話文（:::{.talk}）が使われていますが config/talk.yml がありません",
            detail: "→ config/talk.yml を作成し、話者を定義してください（例）:\n" \
                    "    sensei: indigo        # 色だけの簡易形\n" \
                    '    hanako: teal'
          )
        end

        def warn_talk_unknown_option(token, source_filename)
          Common.log_warn(
            %(#{source_filename}: 会話文の不明な指定です: "#{token}"),
            detail: "→ 指定できるのは #{TALK_OPTION_KEYS.join(' / ')} です（例: :::{.talk style=inline name=off}）"
          )
        end

        def warn_talk_unknown_style(value, source_filename)
          Common.log_warn(
            "#{source_filename}: 会話文の style '#{value}' は不明な表示形式です。既定のまま続行します",
            detail: "→ 指定できるのは #{TalkRegistry::STYLES.join(' / ')} です"
          )
        end

        # 綴り間違いを黙って :off へ倒すと、アバターが理由も示されず消える（§1.6）。
        def warn_talk_unknown_avatar(value, source_filename)
          Common.log_warn(
            "#{source_filename}: 会話文の avatar '#{value}' は不明な表示モードです。既定のまま続行します",
            detail: "→ 指定できるのは #{TalkRegistry::AVATAR_MODES.join(' / ')} です" \
                    '（例: :::{.talk avatar=auto}）'
          )
        end

        def warn_talk_inline_avatar(source_filename)
          Common.log_warn(
            "#{source_filename}: style=inline ではアバターを表示しません（avatar=on の指定は無視されます）",
            detail: '→ アバターを見せたい場合は style=chat にしてください'
          )
        end

        # inline かつ name=off はアバター・左右・話者色のいずれも出ないため、
        # 発話が地の文と区別できず誰の台詞か判別不能になる（§1.6）。
        def warn_talk_inline_nameless(source_filename)
          Common.log_warn(
            "#{source_filename}: style=inline かつ name=off では話者を判別できません",
            detail: "→ name=on に戻すか、style=chat にしてください\n" \
                    '→ inline は話者名だけが手がかりのため、名前を消すと地の文と区別が付きません'
          )
        end

        def warn_talk_missing_speaker(line, source_filename)
          Common.log_error(
            %(#{source_filename}: 会話文に話者キーがありません: "#{line}"),
            detail: "→ 各行は「キー: 発話」で書きます（例: sensei: こんにちは）\n" \
                    '→ 前の発話の続きなら行頭を空白で字下げしてください'
          )
        end

        def warn_talk_orphan_continuation(line, source_filename)
          Common.log_error(
            %(#{source_filename}: 継続行の前に発話がありません: "#{line.strip}"),
            detail: '→ 継続行（字下げ行）の前に「キー: 発話」の行が必要です'
          )
        end

        def warn_talk_undefined_key(key, source_filename)
          Common.log_error(
            "#{source_filename}: 未定義の話者キー '#{key}' が使われています",
            detail: "→ config/talk.yml に追記してください:\n" \
                    "    #{key}: indigo        # 色だけの簡易形\n" \
                    "  または詳細形:\n" \
                    "    #{key}:\n" \
                    "      name: 表示名\n" \
                    "      color: indigo\n" \
                    "      avatar: #{key}.webp"
          )
        end

        def warn_talk_missing_avatar(key, avatar, source_filename)
          Common.log_warn(
            "#{source_filename}: 話者 '#{key}' のアバター images/characters/#{avatar} が見つかりません。" \
            'アバターなしで表示します',
            detail: '→ images/characters/ に画像を置くか、talk.yml の avatar 指定を見直してください'
          )
        end

        # 参照リンクの定義の行（`[vs]: https://vivliostyle.org/ "タイトル"`）。URL は `< >` で囲んでもよい。
        LINK_REFERENCE_DEFINITION = /^ {0,3}\[([^\]^][^\]]*)\]:[ \t]*<?(https?:[^\s>]+)>?/
        # 参照リンクの使う側（`[Vivliostyle][vs]` と、文字をそのまま ID にする `[Vivliostyle][]`）。
        # `[vs]` だけの省略形は、索引の `[用語]` と見分けられないので扱わない。
        LINK_REFERENCE_USE = /(?<!!)\[([^\]]+)\]\[([^\]]*)\]/

        # インラインリンク `[文字](URL)`。URL の中の対になった括弧は URL の一部として読む
        # （CommonMark と同じ。Wikimedia の `File:…_(2008).jpg` など）。最初の `)` で切ると、
        # 紙面に `.jpg)` が漏れ、脚注の URL も途中で切れる。
        # 脚注を付け終えたリンク（`[文字](URL) [^url1]`）は除く（`\^` は文字の `^`。`^` だと行頭の意味になる）
        INLINE_LINK = /(?<!!)\[(?<label>.+?)\]\((?<url>https?:(?<url_part>[^\s()]|\(\g<url_part>*\))+)\)(?!\s*\[\^url\d+\])/

        # Markdown内のリンク記法を脚注化
        #
        # 印刷した本ではリンクをたどれないので、URL を脚注に書き出す。参照リンクは、先に
        # インラインリンクの形へ直してから同じ処理に通す（改善案.md #62）。同じ URL は同じ
        # 脚注を共有する。自動リンク `<https://…>` は紙面に URL がそのまま出るので脚注にしない。
        def transform_links_to_footnotes(md_text)
          original = md_text.to_s
          text, code_spans = MarkdownUtils.extract_code_spans(original)
          text = inline_reference_links(text)

          max_n = 0
          text.scan(/\[\^url(\d+)\]:/).each do |m|
            n = m[0].to_i
            max_n = n if n > max_n
          end

          url_id = {}
          replacements = []

          replaced = text.gsub(INLINE_LINK) do |_match|
            label = ::Regexp.last_match(:label)
            url   = ::Regexp.last_match(:url)
            id = (url_id[url] ||= begin
              max_n += 1
              "url#{max_n}"
            end)
            replacements << [id, url]
            "[#{label}](#{url}) [^#{id}]"
          end

          existing_defs = {}
          text.scan(/\[\^(url\d+)\]:\s*(\S+)/) { |id, u| existing_defs[id] = u }

          new_defs = url_id.filter_map do |u, id|
            next nil if existing_defs.key?(id)

            "[^#{id}]: #{u}"
          end

          result = if new_defs.empty?
                     replaced
                   elsif replaced.strip.end_with?("\n")
                     "#{replaced}\n#{new_defs.join("\n")}\n"
                   else
                     "#{replaced}\n\n#{new_defs.join("\n")}\n"
                   end

          MarkdownUtils.restore_code_spans(result, code_spans)
        end

        # 参照リンク `[文字][id]` を、定義の URL を使ってインラインリンク `[文字](URL)` に直す。
        # ID の照合は CommonMark と同じく大文字・小文字と空白の違いを区別しない。定義が
        # 見つからない（または http(s) でない）参照は書いたとおりに残す。
        def inline_reference_links(text)
          definitions = {}
          text.scan(LINK_REFERENCE_DEFINITION) { |id, url| definitions[normalize_link_id(id)] ||= url }
          return text if definitions.empty?

          text.gsub(LINK_REFERENCE_USE) do |whole|
            label, id = Regexp.last_match.captures
            url = definitions[normalize_link_id(id.empty? ? label : id)]
            url ? "[#{label}](#{url})" : whole
          end
        end

        def normalize_link_id(id) = id.strip.gsub(/\s+/, ' ').downcase

        # 全角の記号がすぐ後に続く裸 URL。自動リンク `<…>` と HTML の属性値の中は除く
        DELIMITABLE_BARE_URL = /(?<![<"'=])#{LinkImageValidator::BARE_URL}(?=[#{Masking::URL_TERMINATORS}])/

        # 全角の記号がすぐ後に続く裸 URL を自動リンク `<URL>` で囲む。
        # 囲まないと、空白の手前までがリンクになる。「（https://example.com/）を使います。」の
        # リンク先は `https://example.com/）を使います。` になり、たどっても開けない
        def delimit_bare_urls(md_text)
          protected_text, spans = Masking.protect_code(md_text.to_s)
          Masking.restore_code(protected_text.gsub(DELIMITABLE_BARE_URL) { "<#{it}>" }, spans)
        end

        # book-card 内のMarkdownを事前整形
        def normalize_book_card_md(md_text)
          lines = md_text.to_s.split(/\r?\n/, -1)
          out = []
          lines.each_with_index do |line, i|
            next_line = lines[i + 1]
            next_nonblank = next_line && next_line.strip != ''
            is_image = line.match?(/^\s*!\[[^\]]*\]\([^)]+\)\s*$/)
            is_title = line.match?(/^\s*\*\*[^*].*\*\*\s*$/)

            if (is_image || is_title) && next_nonblank
              # 画像・タイトルの後は段落を分ける（独立した <p> にする）
              out << line
              out << ''
            elsif !line.strip.empty? && next_nonblank
              # 説明部の連続行（著者・説明など）は本書全体の hardLineBreaks に合わせて
              # 行ごとに改行させる。Kramdown のソフト改行はそのままだと半角空白へ潰れて
              # 1 行に連結されるため、Markdown のハード改行（末尾2スペース）を補って <br> 化する。
              out << "#{line.rstrip}  "
            else
              out << line
            end
          end
          out.join("\n")
        end

        # <div class="book-card"> ... </div> の内側MarkdownをHTMLへ
        def convert_book_card_inner_markdown(content)
          content.gsub(%r{<div class="book-card">\n(.*?)\n</div>}m) do
            inner = ::Regexp.last_match(1)
            normalized = normalize_book_card_md(inner)
            html = MarkdownUtils.render_markdown_to_html(normalized)
            formatted = format_book_card_inner_html(html)
            "<div class=\"book-card\">\n#{formatted}\n</div>"
          end
        end

        # book-card の内側を整形
        def format_book_card_inner_html(inner_html)
          html = inner_html.to_s.strip

          img_match = html.match(/<img[^>]*>/i)
          return inner_html unless img_match

          img_tag = img_match[0].gsub(%r{\s*/?>}i) { '>' }

          if html.sub!(%r{<p>\s*#{Regexp.escape(img_match[0])}\s*</p>}i, '')
            # removed wrapped <p> with img
          else
            html.sub!(img_match[0], '')
          end

          title_match = html.match(%r{<p>\s*<strong>(.*?)</strong>\s*</p>}im)
          return inner_html unless title_match

          title_text = title_match[1].strip
          html.sub!(title_match[0], '')

          meta_html, description_html = split_book_meta(html.strip)

          parts = []
          parts << "  #{img_tag}"
          parts << '  <div class="book-info">'
          parts << "    <p class=\"book-title\">#{title_text}</p>"
          parts << "    <p class=\"book-meta\">#{meta_html}</p>" if meta_html
          parts << '    <div class="book-description">'
          parts << "      #{description_html}"
          parts << '    </div>'
          parts << '  </div>'
          parts.join("\n")
        end

        # 書名の後に段落が 2 つ以上あれば、最初の段落を書誌（著者・出版社・発行年など）として分ける
        # （book-card-bibliography-spec.md §3.1）。段落が 1 つだけのカードは、今までどおり全部を説明にする。
        # @param html [String] 書名を除いた残りの HTML
        # @return [Array(String, String), Array(nil, String)] [書誌の中身 or nil, 説明の HTML]
        def split_book_meta(html)
          first = html.match(%r{\A<p>(.*?)</p>\s*}m)
          return [nil, html] unless first

          rest = first.post_match
          rest.empty? ? [nil, html] : [first[1].strip, rest.strip]
        end

        # ::: {.class ...} 記法で囲まれたコンテナを div に変換。
        # コードブロック内の ::: 記法は変換対象外とする。
        def convert_container_blocks(content, class_name:)
          opened_count = 0
          closed_count = 0

          # --- Phase: コードブロック退避 ---
          protected_text, spans = MarkdownUtils.extract_code_spans(content)

          # 開きは行頭（字下げは可）の `:::` ちょうど 3 つに限る。行頭に固定しないと、
          # 入れ子の外枠 `::::{.output}` の 2 文字目からの `:::{.output}` に当たり、対象外の
          # クラスとして素通しする一致が内側の閉じ `:::` まで文字を食って、内側の
          # `:::{.book-card}` を飛ばしていた（23 章の表示例）。閉じも `::::` には当たらない
          pattern = /^[ \t]*:::\s*\{\.([^}]+)\}\s*\n(.*?)\n[ \t]*:::\s*(?:\n|$)/m

          converted = protected_text.gsub(pattern) do
            raw_token_str = ::Regexp.last_match(1)
            inner         = ::Regexp.last_match(2)

            raw_tokens = raw_token_str.split
            first_class = raw_tokens.first
            additional_tokens = raw_tokens.drop(1)
            additional_classes = additional_tokens.select { |t| t.start_with?('.') }.map { |c| c.delete_prefix('.') }
            param_tokens = additional_tokens.reject { |t| t.start_with?('.') }

            next ::Regexp.last_match(0) unless first_class == class_name || additional_classes.include?(class_name)

            opened_count += 1
            closed_count += 1

            all_classes = [first_class] + additional_classes
            class_attr = all_classes.join(' ')

            style_parts = []
            param_tokens.each do |token|
              if (m_scale = token.match(/^scale=(.+)$/))
                raw = m_scale[1].strip
                scale_percent = raw.end_with?('%') ? raw.to_f : raw.to_f * 100.0
                scale_int = scale_percent.round
                style_parts << "--rotate-table-scale:#{scale_int}%;"
              end

              next unless (m_shift = token.match(/^shift-y=(.+)$/))

              raw = m_shift[1].strip
              shift_percent = raw.end_with?('%') ? raw.to_f : raw.to_f * 100.0
              shift_int = shift_percent.round
              sign = shift_int.negative? ? '' : '+'
              style_parts << "--rotate-table-shift-y:#{sign}#{shift_int}%;"
            end

            style_attr = style_parts.empty? ? '' : " style=\"#{style_parts.join(' ')}\""

            "<div class=\"#{class_attr}\"#{style_attr}>\n#{inner}\n</div>\n\n"
          end

          # --- Phase: コードブロック復元 ---
          converted = MarkdownUtils.restore_code_spans(converted, spans)

          [converted, opened_count, closed_count]
        end

        # 定義リストの「字下げした継続行」に印を付ける。
        #
        # 組み立てるのは後処理（DefinitionListConverter）だが、**字下げの情報だけは
        # ここでしか残せない**——VFM は行頭の空白を落とすため、HTML になった時点では
        #
        #     Ruby              用語A
        #     : 説明            : 説明A
        #       続きの行        用語B          ← 字下げの有無が消え、
        #     : 別の説明        : 説明B           どちらも <br> 区切りの 1 行になる
        #
        # の左右が見分けられなくなる。「次の行が定義行かどうか」では決められない
        # （左の「続きの行」も右の「用語B」も、次は定義行）。
        #
        # 印は WORD JOINER（U+2060・幅ゼロ・改行禁止）。後処理が取りこぼしても
        # 紙面には何も出ない側に倒してある。HTML 化はしないので、行の中の記法
        # （ルビ・索引・強調）はこのあと VFM と索引スキャナが通常どおり処理する。
        CONTINUATION_MARK = Common::DEFINITION_CONTINUATION_MARK

        def mark_definition_continuations(content)
          lines = content.lines
          code_lines = Masking.code_lines(content)
          in_definition = false

          lines.each_with_index.map do |line, index|
            next line if code_lines.include?(index + 1)

            if definition_def_line?(line)
              in_definition = true
              next line
            end

            unless in_definition && definition_continuation_line?(line)
              in_definition = false
              next line
            end

            "#{CONTINUATION_MARK}#{line.lstrip}"
          end.join
        end

        # 定義行: 行頭が「: 」（コロン＋空白）で内容が続くもの
        def definition_def_line?(line)
          line.to_s.match?(/\A:[ \t]+\S/)
        end

        # 継続行: 字下げされた非空行（直前の定義の続き）
        def definition_continuation_line?(line)
          return false if line.to_s.strip.empty?

          line.to_s.start_with?(' ', "\t")
        end

        # 非空行の末尾を Markdown のハード改行（半角スペース2つ）へ正規化する。
        # 既存の末尾空白は一度除いてから2つに揃えるため冪等。空行はそのまま返す。
        def hard_break_line(line)
          return line if line.strip.empty?

          "#{line.chomp.sub(/[ \t]+\z/, '')}  \n"
        end

        # =================================================================
        # fancy list（Pandoc fancy_lists 互換サブセット）
        # nested-list-notation-spec.md §2（記法）/ §4（実装設計）
        # =================================================================

        # リストマーカー 1 行ぶんの解析結果。
        # token はマーカー中身の原文（'a' / 'IV' / '3'）、gap はマーカー直後の空白
        # （2 スペース規則の判定に使う）、body は項目本文。
        # ul マーカー（- * +）は style / separator / token / value が nil。
        FancyMarker = Data.define(:indent, :list_type, :style, :separator, :token, :value, :gap, :body)

        # ローマ数字 1 文字の値（小文字で引く）
        ROMAN_DIGIT_VALUES = { 'i' => 1, 'v' => 5, 'x' => 10, 'l' => 50, 'c' => 100, 'd' => 500, 'm' => 1000 }.freeze

        # 出力 <ol> クラス名の様式部・区切り部（§2.1 対応表。vs-list-<様式><区切り接尾辞>）
        FANCY_STYLE_CSS = {
          decimal: 'decimal', lower_alpha: 'lower-alpha', upper_alpha: 'upper-alpha',
          lower_roman: 'lower-roman', upper_roman: 'upper-roman'
        }.freeze
        FANCY_SEPARATOR_SUFFIX = { period: '', paren: '-paren', paren2: '-paren2' }.freeze

        # <ol type="…"> へ写せる様式（decimal は HTML 既定のため付けない）
        FANCY_TYPE_ATTR = { lower_alpha: 'a', upper_alpha: 'A', lower_roman: 'i', upper_roman: 'I' }.freeze

        # Pandoc fancy_lists 互換マーカー（A. / (a) / i. 等）を含むリストブロックを
        # Kramdown で HTML 化し、<ol> へ様式クラス・type・start を付与して生 HTML として
        # インライン展開する（定義リスト convert_definition_lists と同方式）。
        # fancy マーカーを 1 つも含まないブロックはバイト一致で素通しし、標準リストは
        # VFM の機能（ルビ・脚注等）を維持する。コードフェンス/インラインコード内は対象外。
        # 行頭 \ でエスケープされた fancy マーカー行は \ を除去して地の文にする。
        def convert_fancy_lists(content, source_filename: nil)
          lines = content.lines
          code_lines = Masking.code_lines(content)
          out = []
          i = 0
          while i < lines.size
            if code_lines.include?(i + 1)
              out << lines[i]
              i += 1
            elsif fancy_block_start?(lines[i])
              block_end, replacement = convert_list_block(lines, i, code_lines, source_filename:)
              out << replacement
              i = block_end
            else
              out << unescape_fancy_marker(lines[i])
              i += 1
            end
          end
          out.join
        end

        # 行をリストマーカーとして解析する（マーカーでなければ nil）。
        # `aa.` のような複数英字は様式に該当せずマーカーにしない（§2.2-4）。
        def parse_list_marker(line)
          s = line.chomp
          if (m = s.match(/\A( *)([-*+])([ \t]+)(\S.*)?\z/))
            return FancyMarker.new(indent: m[1].length, list_type: :ul, style: nil, separator: nil,
                                   token: nil, value: nil, gap: m[3], body: m[4].to_s)
          end
          if (m = s.match(/\A( *)\(([0-9a-zA-Z]{1,9})\)([ \t]+)(\S.*)?\z/))
            return build_ol_marker(m[1], :paren2, m[2], m[3], m[4])
          end
          if (m = s.match(/\A( *)([0-9a-zA-Z]{1,9})([.)])([ \t]+)(\S.*)?\z/))
            return build_ol_marker(m[1], m[3] == '.' ? :period : :paren, m[2], m[4], m[5])
          end
          nil
        end

        # ol マーカーを組み立てる（トークンが様式に分類できなければ nil ＝マーカーでない）
        def build_ol_marker(indent_str, separator, token, gap, body)
          style, value = classify_fancy_token(token)
          return nil unless style

          FancyMarker.new(indent: indent_str.length, list_type: :ol, style:, separator:,
                          token:, value:, gap:, body: body.to_s)
        end

        # マーカー中身のトークンを [様式, 開始値] へ分類する（§2.2 の判定順）。
        # 単文字の i / v / x 等はローマ数字を優先する（Pandoc 準拠。c 始まりの英字リストは書けない）。
        def classify_fancy_token(token)
          case token
          when /\A\d{1,9}\z/    then [:decimal, token.to_i]
          when /\A[ivxlcdm]+\z/ then [:lower_roman, roman_to_int(token)]
          when /\A[IVXLCDM]+\z/ then [:upper_roman, roman_to_int(token)]
          when /\A[a-z]\z/      then [:lower_alpha, token.ord - 96]
          when /\A[A-Z]\z/      then [:upper_alpha, token.ord - 64]
          end
        end

        # ローマ数字文字列を整数へ（iv → 4）。減算則: 次の桁より小さい桁は引く。
        def roman_to_int(token)
          digits = token.downcase.chars.map { ROMAN_DIGIT_VALUES.fetch(it) }
          digits.each_cons(2).sum { |a, b| a < b ? -a : a } + digits.last
        end

        # fancy マーカーか（標準＝数字＋ピリオド/片括弧。ul は fancy でない）
        def fancy_marker?(marker)
          marker.list_type == :ol && (marker.separator == :paren2 || marker.style != :decimal)
        end

        # 大文字様式＋ピリオドのリスト開始行は空白 2 つ以上を要求する（`B. Russell` 誤爆防止・§2.2）
        def acceptable_list_start?(marker)
          return true unless marker.list_type == :ol && marker.separator == :period
          return true unless %i[upper_alpha upper_roman].include?(marker.style)

          marker.gap.length >= 2
        end

        # リストブロックの開始行か（インデント 0-3 のマーカー行）
        def fancy_block_start?(line)
          marker = parse_list_marker(line)
          !marker.nil? && marker.indent <= 3 && acceptable_list_start?(marker)
        end

        # start 行から始まるリストブロックを走査し、[終端 index（排他的）, 置換文字列] を返す。
        # fancy マーカーを含まないブロックは原文のまま（バイト一致）返す。
        def convert_list_block(lines, start, code_lines, source_filename:)
          # --- Phase: 走査（レベル追跡・マーカー受理・正規化行の生成）---
          stack = []      # 開いているリスト（末尾が最内）
          ol_queue = []   # <ol> 出現順（＝リスト開始イベント順）の属性キュー
          original = []
          normalized = []
          fancy_found = false
          pending_blank_at = nil
          j = start

          while j < lines.size
            break if code_lines.include?(j + 1)

            line = lines[j]
            if line.strip.empty?
              break unless pending_blank_at.nil? # 空行 2 連続はブロック終端

              pending_blank_at = j
              j += 1
              next
            end

            marker = parse_list_marker(line)
            accepted = marker && accept_marker!(marker, stack, ol_queue,
                                                line:, source_filename:, after_blank: !pending_blank_at.nil?)
            if accepted
              fancy_found ||= fancy_marker?(marker)
              # :split（空行を挟んだ様式変更＝別リスト）は Kramdown の EOB マーカー ^ で
              # 前のリストを閉じ、連番どうしでも 1 つのルーズリストに併合されないようにする。
              # ^ の前に空行を入れると直前のリストがルーズ化（li が <p> 包み）するため入れない。
              normalized << (accepted == :split ? "^\n\n" : "\n") unless pending_blank_at.nil?
              normalized << normalized_marker_line(marker, stack)
            elsif stack.any? && line.match?(/\A {2,}\S/)
              # 字下げ継続行（2 スペース規則で受理されなかった入れ子マーカー含む）は現在項目の続き
              normalized << "\n" unless pending_blank_at.nil?
              normalized << normalized_continuation_line(line, stack)
            else
              break
            end

            original << lines[pending_blank_at] unless pending_blank_at.nil?
            original << line
            pending_blank_at = nil
            j += 1
          end

          block_end = pending_blank_at || j
          return [block_end, original.join] unless fancy_found

          # --- Phase: Kramdown レンダリングと <ol> 属性パッチ ---
          html = MarkdownUtils.render_markdown_to_html(normalized.join).strip
          patched = patch_fancy_ol_attributes(html, ol_queue, source_filename:)
          return [block_end, original.join] if patched.nil?

          [block_end, "#{patched}\n\n"]
        end

        # マーカー行を現在のリスト文脈で受理できるか判定し、受理時はスタック・キューを更新する。
        # 戻り値: true（項目/新リスト）/ :split（空行を挟んだ様式変更＝EOB で別リストに分ける）/
        # false（不受理。大文字＋ピリオド 1 スペースの新規リスト等。呼び出し側が継続行または
        # ブロック終端として扱う）。
        def accept_marker!(marker, stack, ol_queue, line:, source_filename:, after_blank: false)
          if stack.empty?
            open_fancy_list!(marker, stack, ol_queue)
            return true
          end

          # 浅いインデントへ戻ったら、そのレベルまで内側のリストを閉じる
          stack.pop while stack.size > 1 && marker.indent < stack.last[:indent]

          top = stack.last
          if marker.indent >= top[:indent] + 2 # 2 スペース以上深ければ入れ子の新規リスト
            return false unless acceptable_list_start?(marker)

            open_fancy_list!(marker, stack, ol_queue)
            return true
          end

          # 同一レベルで ul ⇔ ol が変われば新しいリストを開く（CommonMark と同じ分裂挙動）
          if marker.list_type != top[:list_type]
            return false unless acceptable_list_start?(marker)

            stack.pop
            open_fancy_list!(marker, stack, ol_queue)
            return true
          end

          # 同一レベル・同一種別: 様式一致なら次項目
          if same_list_style?(marker, top)
            top[:counter] += 1
            return true
          end
          return false unless acceptable_list_start?(marker)

          # 空行を挟んだトップレベルの様式変更は別リストの開始（Pandoc と同じ分裂挙動）。
          # ネスト中は EOB マーカーが外側のリストまで閉じてしまうため分裂させない。
          if after_blank && stack.size == 1
            stack.pop
            open_fancy_list!(marker, stack, ol_queue)
            return :split
          end

          # 空行なしの様式変更は非サポート: 警告して先頭様式のまま続行（§2.2）
          warn_fancy_style_change(top, line, source_filename)
          top[:counter] += 1
          true
        end

        # マーカーが現在のリストの様式（先頭項目で確定）と一致するか
        def same_list_style?(marker, top)
          return true if marker.list_type == :ul

          if fancy_marker?(marker)
            marker.style == top[:style] && marker.separator == top[:separator]
          else
            top[:style].nil?
          end
        end

        # 新しいリストを開く（スタックへ push・ol なら属性キューへ登録）
        def open_fancy_list!(marker, stack, ol_queue)
          fancy = fancy_marker?(marker)
          entry = {
            indent: marker.indent, depth: stack.size, list_type: marker.list_type,
            style: fancy ? marker.style : nil,
            separator: fancy ? marker.separator : nil,
            start: marker.value || 1, counter: 1,
            head_literal: fancy_marker_literal(marker), warned: false
          }
          stack.push(entry)
          ol_queue << entry if marker.list_type == :ol
        end

        # マーカーの原文表記（警告メッセージの修正例に使う）
        def fancy_marker_literal(marker)
          case marker.separator
          when :paren2 then "(#{marker.token})"
          when :paren  then "#{marker.token})"
          when :period then "#{marker.token}."
          else '-'
          end
        end

        # マーカー行を「4 スペース/レベルの字下げ＋連番 1. 2. …（ul は -）」へ正規化する。
        # 開始値はここでは反映せず、patch_fancy_ol_attributes が start 属性で与える（§4.1-3）。
        # hard_break_line は本書全体の hardLineBreaks: true と改行挙動を揃える措置。
        def normalized_marker_line(marker, stack)
          top = stack.last
          head = top[:list_type] == :ul ? '-' : "#{top[:counter]}."
          hard_break_line("#{' ' * (4 * top[:depth])}#{head} #{marker.body}\n")
        end

        # 継続行を現在項目の本文開始位置（マーカー行の字下げ + 4 スペース）へ揃える
        def normalized_continuation_line(line, stack)
          hard_break_line("#{' ' * ((4 * stack.last[:depth]) + 4)}#{line.strip}\n")
        end

        # 生成 HTML の <ol>（出現順＝ソース順）へ様式クラス・type・start・counter-reset を注入する。
        # キューと <ol> 出現数が食い違ったら nil を返し、呼び出し側は原文のまま埋め戻す
        # （防御・ビルドは止めない）。
        def patch_fancy_ol_attributes(html, ol_queue, source_filename:)
          occurrences = html.scan('<ol>').size
          unless occurrences == ol_queue.size
            where = source_filename ? "#{source_filename}: " : ''
            Common.log_warn(
              "#{where}fancy list の <ol> 対応付けに失敗したため、このブロックは変換せずそのまま出力します" \
              "（検出 #{ol_queue.size} 件 / 生成 #{occurrences} 件）"
            )
            return nil
          end

          queue = ol_queue.dup
          html.gsub('<ol>') do
            attrs = fancy_ol_attributes(queue.shift)
            attrs.empty? ? '<ol>' : "<ol #{attrs.join(' ')}>"
          end
        end

        # 1 つの <ol> に付与する属性のリスト。標準様式（style nil）は start 以外無加工。
        def fancy_ol_attributes(entry)
          style, separator, start = entry.values_at(:style, :separator, :start)
          attrs = []
          if style
            attrs << %(class="vs-fancy-list #{fancy_list_class(style, separator)}")
            type = FANCY_TYPE_ATTR[style]
            attrs << %(type="#{type}") if type
          end
          attrs << %(start="#{start}") if start != 1
          # 括弧付き様式は CSS カウンタで自前描画するため、開始値を counter-reset のインライン指定で
          # 常に与える（start 属性からカウンタ開始値を読む標準手段が無い・§4.1-5）
          attrs << %(style="counter-reset: vs-fancy #{start - 1}") if style && separator != :period
          attrs
        end

        # 出力 <ol> のクラス名（§2.1 対応表のセル値）
        def fancy_list_class(style, separator)
          "vs-list-#{FANCY_STYLE_CSS.fetch(style)}#{FANCY_SEPARATOR_SUFFIX.fetch(separator)}"
        end

        # 同一リスト途中の様式変更を警告する（リストごとに 1 回・先頭様式で続行）
        def warn_fancy_style_change(top, line, source_filename)
          return if top[:warned]

          top[:warned] = true
          where = source_filename ? "#{source_filename}: " : ''
          Common.log_warn(
            "#{where}リストの途中でマーカー様式が変わっています。" \
            "先頭項目の様式（#{top[:head_literal]}）のまま採番を続行します",
            detail: "該当行: #{line.strip} → 修正例: マーカーを #{top[:head_literal]} と同じ様式に揃えるか、" \
                    '空行を挟んで別のリストに分けてください'
          )
        end

        # 行頭マーカーの \ エスケープ（\(1) 等）を解除して地の文にする（§2.2）。
        # fancy マーカーの形をした行だけが対象（標準リスト・ul の \ は VFM に委ねる）。
        def unescape_fancy_marker(line)
          m = line.match(/\A( *)\\(\S.*)\z/m)
          return line unless m

          candidate = "#{m[1]}#{m[2]}"
          marker = parse_list_marker(candidate)
          marker && fancy_marker?(marker) ? candidate : line
        end

        # 1 行に単独で書くブロックのマクロ（後処理で <div> になるもの）
        STANDALONE_BLOCK_MACRO = /\A@(?:vspace:-?[\d.]+(?:lh|rem|em|mm|cm|pt|px)?|pagebreak(?::(?:recto|verso))?)\z/

        # 単独行の {.aki} / {.aki2} を縦余白マクロ @vspace に置換する。
        # {.aki} は本来「段落末に付けて段落へ class を与える」インライン記法のため、
        # それ自身だけを 1 行に書くと（付与先の本文が無いので）VFM が "{.aki}" を
        # そのまま文字として出力してしまう。空行用途（<br> のように 1 行空ける）で
        # 書かれた単独行は @vspace:1lh（aki2 は 2lh）へ置き換え、独立段落となるよう
        # 直後に空行を補う。段落末に付いた {.aki} は対象外（後処理の組み込み置換ルールでクラス化）。
        #
        # @vspace / @pagebreak だけの行も、前後に空行を補って独立段落にする。どちらも後処理で
        # <div> に置き換わるので、空行なしで本文の行の間に書くと（hardLineBreaks で 1 つの <p> に
        # なり）<div> が段落を途中で閉じる。行末の <br> が空の行として残り、後ろの行は <p> の外に
        # 出て字下げと段落の余白を失っていた。空行は段落の区切りを示すだけなので、既にある空行に
        # 足しても空きは増えない。コードフェンス内は対象外。
        def convert_standalone_spacing(content)
          lines = content.lines
          code_lines = Masking.code_lines(content)
          out = []
          lines.each_with_index do |line, i|
            if code_lines.include?(i + 1)
              out << line
              next
            end
            m = line.strip.match(/\A\{\.(aki2?)\}\z/)
            prev_blank = out.empty? || out.last.strip.empty?
            if m && prev_blank
              out << "@vspace:#{m[1] == 'aki2' ? 2 : 1}lh\n"
              next_line = lines[i + 1]
              out << "\n" unless next_line.nil? || next_line.strip.empty?
            elsif line.strip.match?(STANDALONE_BLOCK_MACRO)
              out << "\n" unless prev_blank
              out << line
              next_line = lines[i + 1]
              out << "\n" unless next_line.nil? || next_line.strip.empty?
            else
              out << line
            end
          end
          out.join
        end


        # :::{.class} コンテナの開始行直後・終了行直前に空行を補い、開始/終了行を独立段落にする。
        # VFM は hardLineBreaks のため、空行が無いと開始 ":::{.output}" 行を直後の本文行と
        # 1 つの <p> に結合してしまう。その状態で後処理の置換ルールが ":::{.class}" を <div> へ
        # 置換すると <p> が分割され、先頭の本文（クロスリファレンスのキャプション <strong> 等）が
        # コンテナ直下に取り残されて wrap されず、見出しが素の強調表示になる不具合が起きる。
        # 開始直後・終了直前に空行を挟むことで、内側の各ブロックが独立段落になり正しく整形される。
        # コードフェンス内の ::: は対象外。既に空行がある場合は二重に入れない。
        def normalize_container_fence_spacing(content)
          lines = content.lines
          code_lines = Masking.code_lines(content)
          out = []
          lines.each_with_index do |line, i|
            if code_lines.include?(i + 1)
              out << line
              next
            end

            stripped = line.lstrip
            if stripped.match?(/\A:{3,}\s*\{/) # 開始 :::{.class}
              out << line
              nxt = lines[i + 1]
              out << "\n" if nxt && !nxt.strip.empty?
            elsif line.strip.match?(/\A:{3,}\z/) # 終了 :::
              out << "\n" unless out.empty? || out.last.strip.empty?
              out << line
            else
              out << line
            end
          end
          out.join
        end

        # インラインコード内の HTML 予約文字をエスケープする
        def escape_inline_code_html(line)
          MarkdownUtils.escape_inline_code_html(line)
        end

        # ```include:path[:start-end]``` を検出し、codes/ または絶対パスから読込。
        # マークダウンのコードブロックおよびインラインコード内に記述された
        # include 記法は記法の説明例であるためスキップする。
        # @param content [String] 処理対象の Markdown テキスト
        # @param source_filename [String, nil] エラーメッセージに表示するソースファイル名
        # @param source_path [String, nil] 元ファイルのパス（行番号補正用）
        def process_code_include(content, source_filename: nil, source_path: nil)
          matches_found = 0
          line_number_map = build_line_number_map(content)
          occurrence = Hash.new(0)
          skippable_lines = lines_inside_code_blocks(content)
          inline_code_lines = lines_with_inline_code_include(content)
          source_line_map = build_source_include_line_map(source_path)

          content.gsub!(/```include:([^:`\s]+)(?::(\d+)-(\d+))?\s*```/) do |match|
            # 同一 include 文字列が複数回現れても行番号を取り違えないよう、出現順に
            # 対応する行番号を消費する（例: 記法説明フェンス内の例文と、:::{.output} 等に
            # 置いた本物の include が同一文字列のとき、前者の行番号で後者まで誤スキップするのを防ぐ）。
            # ln=前処理後コンテンツ内の行（スキップ判定用）、report_ln=著者向けに原稿ファイルの行を優先。
            idx = occurrence[match]
            occurrence[match] += 1
            ln = line_number_map[match][idx]
            report_ln = source_line_map[match][idx] || ln

            # コードブロック内の include 記法はスキップ（記法説明用の例文）
            next match if ln && skippable_lines.include?(ln)

            # インラインコード内の include 記法はスキップ
            # `` ```include:file.rb``` `` のようにバッククォートで囲まれた場合
            next match if ln && inline_code_lines.include?(ln)

            matches_found += 1
            original_path = ::Regexp.last_match(1)
            start_line = ::Regexp.last_match(2)&.to_i
            end_line = ::Regexp.last_match(3)&.to_i

            Common.log_action("マッチ発見: #{match.strip}")
            Common.log_info("元のパス: #{original_path}")

            file_path = if original_path.start_with?('/')
                          original_path
                        else
                          File.join(Common::CODES_DIR, original_path)
                        end
            Common.log_info("解決されたパス: #{file_path}")

            if File.exist?(file_path)
              source_content = File.read(file_path)
              lines = source_content.lines

              # 範囲 include が成立したときだけ #L<開始>-L<実効終了> マーカーをフェンス情報文字列へ
              # 付与し、post_process（prism_lines）が元ファイルの行番号で採番できるようにする。
              # 全文取り込み（範囲指定なし・救済不能フォールバック）ではマーカーを付けない。
              line_marker = ''
              code_content =
                if start_line && end_line
                  selected_lines = extract_line_range(lines, start_line, end_line)
                  warn_prefix = "#{source_filename || '(不明)'}#{report_ln ? ":#{report_ln}" : ''} - "
                  if selected_lines.nil?
                    # 開始行がファイル末尾を超える／逆順など、救済不能な不正指定。全文取り込みへフォールバック。
                    Common.log_warn(
                      "#{warn_prefix}include の範囲指定が不正です" \
                      "（#{original_path} は #{lines.size} 行、指定は #{start_line}-#{end_line}）。全文を取り込みます。"
                    )
                    "#{source_content}\n"
                  else
                    # 開始は有効で終了だけがファイル末尾を超える場合は、末尾までにクランプして取り込む。
                    if end_line > lines.size
                      Common.log_warn(
                        "#{warn_prefix}include の終了行がファイル末尾を超えています" \
                        "（#{original_path} は #{lines.size} 行、指定は #{start_line}-#{end_line}）。" \
                        "#{start_line}-#{lines.size} 行を取り込みます。"
                      )
                    end
                    # 終了行は extract_line_range のクランプと同値の実効値を書く（GitHub パーマリンク風）。
                    line_marker = "#L#{start_line}-L#{[end_line, lines.size].min}"
                    selected_lines.join
                  end
                else
                  "#{source_content}\n"
                end

              language = MarkdownUtils.detect_language(file_path)
              replacement = "```#{language}:#{original_path}#{line_marker}\n#{code_content}```"
              Common.log_success("置換完了: #{original_path} (#{language})")

              replacement
            else
              code_name = File.basename(original_path)
              # 元ファイルの行番号があればそちらを使う
              source_ln = report_ln
              if source_filename && source_ln
                Common.log_error(
                  "#{source_filename}:#{source_ln} - ソースコード '#{code_name}' が見つかりません",
                  detail: "コードの場所: #{file_path}"
                )
                LinkImageValidator.record_code_include_error(source_filename, source_ln, code_name)
              else
                Common.log_error(
                  "ソースコード '#{code_name}' が見つかりません",
                  detail: "コードの場所: #{file_path}"
                )
                LinkImageValidator.record_code_include_error(source_filename || '(不明)', 0, code_name)
              end
              match
            end
          end

          Common.log_info("#{matches_found}個のinclude記法を処理") if matches_found.positive?
          content
        end

        # content 内の各 include 記法マッチ文字列 → 行番号のマップを構築する
        # 1 始まりの行範囲 [start_line, end_line] の行配列を返す。
        # 終了行がファイル末尾を超える場合はファイル末尾までにクランプする（開始が有効な限り取り込む）。
        # 開始行がファイル末尾を超える・開始 < 1・逆順（end < start）のように救済不能な場合は nil を返し、
        # 呼び出し側は全文取り込みへフォールバックする（lines[(s-1)..(e-1)] は範囲外で nil を返し
        # `nil.join` で落ちるため、ここで明示的に弾く）。
        def extract_line_range(lines, start_line, end_line)
          return nil if start_line < 1 || end_line < start_line
          return nil if start_line > lines.size

          effective_end = [end_line, lines.size].min
          lines[(start_line - 1)..(effective_end - 1)]
        end

        # include 文字列 → その文字列が出現する行番号の配列（出現順）。
        # 同一文字列が複数行に現れても各出現を取りこぼさないよう配列で保持する。
        def build_line_number_map(content)
          map = Hash.new { |h, k| h[k] = [] }
          content.lines.each_with_index do |line, idx|
            line.scan(/```include:[^`\s]+(?::\d+-\d+)?\s*```/) do |match|
              map[match] << (idx + 1)
            end
          end
          map
        end
        private_class_method :build_line_number_map

        # インラインコード内に include 記法を含む行番号の Set を返す。
        # `` ```include:file.rb``` `` のようにバッククォートで囲まれた場合を検出する。
        def lines_with_inline_code_include(content)
          result = Set.new
          content.lines.each_with_index do |line, idx|
            # 行がフェンス開始/終了でない場合のみチェック
            stripped = line.lstrip
            next if stripped.match?(/\A`{3,}/)

            # インラインコード内に include 記法があるか
            # `` `...```include:file.rb```...` `` のパターンを検出
            if line.match?(/`[^`]*```include:[^`\s]+(?::\d+-\d+)?\s*```[^`]*`/)
              result << (idx + 1)
            end
          end
          result
        end
        private_class_method :lines_with_inline_code_include

        # 元ファイルから include 記法のパス → 行番号のマップを構築する。
        # pre_process で行数が変わる前の正しい行番号を取得するため。
        # include 文字列 → 原稿ファイル（前処理前）での出現行番号の配列（出現順）。
        # build_line_number_map（前処理後コンテンツ）と同じフルマッチ文字列キー・全出現走査にして
        # 出現インデックスを一致させ、同一文字列・同一パスが複数回現れても取り違えないようにする。
        # 著者向けメッセージは前処理でずれる前処理後の行ではなく、この原稿ファイルの行を優先する。
        def build_source_include_line_map(source_path)
          map = Hash.new { |h, k| h[k] = [] }
          return map unless source_path && File.exist?(source_path)

          File.readlines(source_path, encoding: 'utf-8').each_with_index do |line, idx|
            line.scan(/```include:[^`\s]+(?::\d+-\d+)?\s*```/) do |match|
              map[match] << (idx + 1)
            end
          end
          map
        end
        private_class_method :build_source_include_line_map

        # マークダウンのコードブロック内にある行番号の Set を返す。
        # コード判定は Masking（唯一の実装）へ委ねる。```include: 行はフェンスとみなさない
        # （実際の include 記法であるため）点も Masking が保証する。
        # 消費側（process_code_include）は ```include:...``` 行の行番号でのみ参照するため、
        # フェンス区切り行が集合へ含まれても判定結果は変わらない。
        def lines_inside_code_blocks(content) = Masking.code_lines(content)
        private_class_method :lines_inside_code_blocks
      end
    end
  end
end
