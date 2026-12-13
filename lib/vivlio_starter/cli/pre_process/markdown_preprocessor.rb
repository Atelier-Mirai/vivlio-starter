# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/pre_process/markdown_preprocessor.rb
# ================================================================
# 責務:
#   Markdown ファイルの前処理パイプラインを実行する。
#   contents/ から展開した Markdown を変換可能な状態に整える。
#
# パイプライン処理:
#   1. フロントマター生成・更新
#   2. 画像パスの正規化（相対パス → 絶対パス）
#   3. コードインクルード展開
#   4. book-card / テーブル（コンテナ＋拡張テーブル）変換
#   5. リンクの脚注化
#
# コンテキスト:
#   PreProcessContext で処理対象の状態を管理
#   - source_path: 元ファイルパス
#   - output_path: 出力先パス
#   - file_type: chapter/appendix/titlepage 等
#   - chapter_number: 章番号
#   - content: 処理中の内容
# ================================================================

require 'fileutils'
require_relative '../common'
require_relative '../masking'
require_relative '../index_markup'
require_relative 'frontmatter_generator'
require_relative 'issue_registry'
require_relative 'qr_transformer'
require_relative 'video_transformer'
require_relative 'data_render'
require_relative 'image_path_normalizer'
require_relative 'image_trimmer'
require_relative 'markdown_transformer'
require_relative 'inline_span_transformer'
require_relative 'web_novel_mark_transformer'
require_relative 'table_converter'
require_relative 'math_span_detector'
require_relative 'math_letter_wrapper'
require_relative 'math_transformer'
require_relative 'glyph_coverage_check'
require_relative 'showcase_transformer'
require_relative 'spot_transformer'
require_relative '../css/legacy_tokens'
require_relative 'mermaid_transformer'
require_relative 'talk_registry'
require_relative 'markdown_utils'
require_relative 'link_image_validator'
require_relative '../build/plan'

module VivlioStarter
  module CLI
    module PreProcessCommands
      # 前処理パイプラインのコンテキスト
      PreProcessContext = Struct.new(
        :source_path,
        :output_path,
        :filename,
        :file_type,
        :chapter_number,
        :content,
        keyword_init: true
      )

      # Markdown 前処理を段階的に実行するクラス
      class MarkdownPreprocessor
        attr_reader :context, :plan

        # テーブルコンテナのクラス名（long-table との語順統一で rotate-table を採用）。
        TABLE_CONTAINER_CLASSES = %w[long-table rotate-table].freeze

        # @pagebreak の不正な引数（:recto / :verso 以外）。置換ルールはこの形に一切
        # マッチしないため、放置すると生テキストのまま紙面に出る（§2.2 の否定先読みの裏面）。
        INVALID_PAGEBREAK_PATTERN = /@pagebreak:(?!(?:recto|verso)\b)([\w-]*)/

        # 画像の属性ブロック `![…](…){…}`。1 = 画像、2 = 属性の中身
        IMAGE_WITH_ATTRIBUTES = /(!\[[^\]]*\]\([^)]*\))\{([^{}\n]*)\}/

        # 画像の枠 `border=on` / `border=off` の読み替え先（stylesheets/parts/figure.css）。
        # 著者が書くのは値つきの属性で、クラス名は内部のもの（vs- を付けて区別する）。
        BORDER_CLASSES = { 'on' => '.vs-bordered', 'off' => '.vs-borderless' }.freeze
        BORDER_ATTRIBUTE = /(?<!\S)border=(\S+)/

        # 画像の余白を詰める `trim=on` / `trim=off`（image-trim-spec.md）。
        TRIM_ATTRIBUTE = /(?<!\S)trim=(\S+)/
        TRIM_VALUES = %w[on off].freeze
        CROP_ATTRIBUTE = /(?<![\w-])crop=/

        # 画像を反転して載せる `flip=horizontal` / `flip=vertical`（改善案 #163）。
        FLIP_ATTRIBUTE = /(?<!\S)flip=(\S+)/
        # 反転するのは、段落に単独で置いた画像（図を組む CrossReferenceProcessor が扱うもの）だけ。
        STANDALONE_IMAGE = /\A\s*!\[[^\]]*\]\([^)]*\)\{[^{}\n]*\}\s*\z/
        # 中の画像を記法が自前で組み、反転を通さない囲み。
        FLIP_UNSUPPORTED_CONTAINERS = %w[showcase book-card].freeze
        # 書き間違いの値から、どちらの向きのつもりかを推す（直し方に添えるため）。
        FLIP_GUESSES = {
          'horizontal' => /\A(?:left|right|lr|x|h|horiz\w*|mirror|flop)\z/i,
          'vertical' => /\A(?:up|down|top|bottom|ud|y|v|vert\w*|flip)\z/i
        }.freeze

        # 撤去したクラス `.bordered`（画像の属性・囲みの両方）
        RETIRED_BORDERED = /(?<![\w-])\.bordered(?![\w-])/
        RETIRED_BORDERED_CONTAINER = /\A\s*:{3,}\s*\{[^}]*#{RETIRED_BORDERED.source}[^}]*\}\s*\z/

        # @param md_file [String] Markdown ファイルパス
        # @param entry [TokenResolver::Entry] 章情報を持つ Entry オブジェクト
        # @param plan [BuildPlan] 段の条件の材料。既定はビルド中のパイプラインが置いたもの
        def initialize(md_file, entry, plan: BuildPlan.current)
          @plan = plan
          filename = File.basename(md_file)
          @context = PreProcessContext.new(
            source_path: md_file,
            # 中間 .md はルートではなくワークスペースの html/ へ書く（P4 §3.4-1）
            output_path: File.join(Common::BUILD_HTML_DIR, filename),
            filename: filename,
            file_type: entry.kind.to_s,
            chapter_number: entry.number,
            content: File.read(md_file, encoding: 'utf-8')
          )
        end

        # 前処理の段の並び（v2-architecture-spec.md §3.4）。各行 = [メソッド, 種別, 条件]。
        #
        # **並びの順は意味を持つ。** 順序の理由は各メソッドのコメントに書く
        # （notation-implementation-guide.md §0 の 5）。種別は段の性格を示す。
        #   :check     … 原稿を点検して指摘するだけで、content を変えない
        #   :transform … content を書き換える
        #   :output    … 加工済みの content を書き出す
        # 条件は BuildPlan を受ける lambda で、nil の段は常に走る。記法を使っていなければ
        # 何もしない段（コード・数式・mermaid など）には条件を付けない。条件を付けるのは、
        # 有効にすると既存の本の出力が変わりうる段と、機能の有効・無効で走るかが決まる段だけ。
        STEPS = [
          # --- 原稿そのままの行番号で指摘する検査（加工の前に置く） ---
          [:validate_directives!,             :check,     nil],
          [:validate_image_borders!,          :check,     nil],
          [:validate_image_trims!,            :check,     nil],
          [:validate_image_flips!,            :check,     nil],
          [:validate_spot_blocks!,            :check,     nil],
          [:validate_qr_codes!,               :check,     nil],
          [:validate_videos!,                 :check,     nil],
          [:validate_links!,                  :check,     nil],
          # --- 書き換え ---
          [:apply_frontmatter!,               :transform, nil],
          [:strip_html_comments!,             :transform, nil],
          [:transform_terminal_blocks!,       :transform, nil],
          # キーの 〘`〙 を文字参照にしてから、コードを退避する段（次の読み替え）を走らせる
          [:escape_keycap_backticks!,         :transform, nil],
          [:rename_legacy_style_tokens!,      :transform, nil],
          [:process_data_streams!,            :transform, nil],
          [:transform_videos!,                :transform, nil],
          [:normalize_image_paths!,           :transform, nil],
          [:transform_spot_blocks!,           :transform, nil],
          [:transform_image_borders!,         :transform, nil],
          [:transform_qr_codes!,              :transform, nil],
          [:validate_images!,                 :check,     nil],
          [:transform_showcases!,             :transform, nil],
          [:delimit_bare_urls!,               :transform, nil],
          [:transform_mermaid!,               :transform, nil],
          # 投稿サイトの書き方（ルビ・傍点）。傍点を [文字]{.sesame} にするので、行内の属性の段の前
          [:transform_web_novel_marks!,       :transform, ->(plan) { plan.features.web_novel }],
          [:transform_inline_spans!,          :transform, nil],
          [:transform_talk!,                  :transform, nil],
          [:process_code_includes!,           :transform, nil],
          [:normalize_code_languages!,        :transform, nil],
          [:protect_code_caption_spaces!,     :transform, nil],
          [:detect_plain_math!,               :transform, nil],
          [:transform_math!,                  :transform, nil],
          [:normalize_html_block_boundaries!, :transform, nil],
          [:escape_inline_code_html!,         :transform, nil],
          [:transform_text_right_inlines!,    :transform, nil],
          [:transform_spacing_markers!,       :transform, nil],
          [:transform_text_align_containers!, :transform, nil],
          [:transform_book_cards!,            :transform, nil],
          [:transform_tables!,                :transform, nil],
          [:normalize_container_fences!,      :transform, nil],
          [:transform_fancy_lists!,           :transform, nil],
          [:mark_definition_continuations!,   :transform, nil],
          [:transform_links!,                 :transform, nil],
          [:expose_container_footnotes!,      :transform, nil],
          # 索引・用語集が有効な本では、索引の走査が [用語] にタグを付けるので剥がさない
          [:strip_index_markup!,              :transform, ->(plan) { !plan.features.index }],
          # --- 加工後の姿で調べる検査と、書き出し ---
          [:warn_missing_glyphs!,             :check,     nil],
          [:warn_stroked_figures!,            :check,     nil],
          [:write_output!,                    :output,    nil]
        ].freeze

        # 固定レイアウト（絵本）のページの文字に通す段（picture-book-spec.md §2.3・§10 の 6）。
        # ページの文字は段落と行内の記法だけなので、それに関わる段を STEPS から選ぶ（記法の実装を二重に
        # 持たない）。走る段が 10 以下なので、STEPS に印を足さず、別の並びにした。並びの順と条件は STEPS のもの。
        # 原稿の行で指摘する検査（validate_*）は載せない。ページの文字は build page spreads が箱ごとに
        # 切り出した写しで、行の番号が原稿と合わないため（ページの記法の検査は FixedPages::Manuscript が持つ）
        FIXED_LAYOUT_STEPS = %i[
          apply_frontmatter! strip_html_comments! escape_keycap_backticks! transform_web_novel_marks!
          transform_inline_spans! strip_index_markup! warn_missing_glyphs! write_output!
        ].freeze

        # この本で走らせる段の並び
        def steps = plan.traits.fixed? ? STEPS.select { FIXED_LAYOUT_STEPS.include?(it.first) } : STEPS

        # 指定Markdownの前処理パイプラインを順次実行する
        def run
          Common.log_info("#{context.source_path} → #{context.output_path}")
          steps.each do |method, _kind, condition|
            send(method) if condition.nil? || condition.call(plan)
          end
        end

        private

        # @ ディレクティブの書式ミスを、原稿そのままの行番号で指摘する。
        # パイプラインの最初に置くのは、この時点の content が加工前の原稿と 1 行ずつ
        # 一致しており、著者に示す行番号がずれないため。
        # 現在の対象は @pagebreak の不正引数のみ（裸の @pagebreak は正当な記法なので対象外）。
        def validate_directives!
          Masking.each_prose_line(context.content) do |line, line_number|
            # インラインコード内の例示（`@pagebreak:left` など）は対象外
            line.gsub(/`[^`]+`/, '').scan(INVALID_PAGEBREAK_PATTERN) do
              arg = ::Regexp.last_match(1).to_s
              Common.log_error(
                "#{context.filename}:#{line_number} - @pagebreak の引数が不正です（@pagebreak:#{arg}）",
                detail: "引数は :recto（奇数ページ開始）/ :verso（偶数ページ開始）です。\n" \
                        "→ @pagebreak:#{arg} を @pagebreak:recto に、" \
                        '単純な改ページなら引数なしの @pagebreak に直してください。'
              )
              IssueRegistry.record(
                chapter: context.filename, line: line_number, severity: :error,
                category: :notation, message: "@pagebreak の引数が不正です（@pagebreak:#{arg}）"
              )
            end
          end
        end

        # 画像の枠の書き方を点検する（validate_directives! と同じく、原稿そのままの行番号で）。
        #
        # `.bordered` は撤去した。値つきの属性（`{width=30% align=right}`）の中にクラスが
        # 混ざるのを避け、`border=on` / `border=off` にそろえたため。黙って効かなくなると
        # 著者は枠が消えた理由を探せないので、見つけたら直し方を添えて知らせる。
        # 画像には既定で枠が付く（VFM が単独の画像を figure で包む）ので、たいていは消すだけで済む。
        def validate_image_borders!
          Masking.each_prose_line(context.content) do |line, line_number|
            prose = line.gsub(/`[^`]+`/, '') # インラインコード内の例示は対象外
            warn_retired_bordered_container(line_number) if prose.match?(RETIRED_BORDERED_CONTAINER)

            prose.scan(IMAGE_WITH_ATTRIBUTES) do |_image, attributes|
              warn_retired_bordered(line_number, attributes) if attributes.match?(RETIRED_BORDERED)
              attributes.scan(BORDER_ATTRIBUTE) do |(value)|
                warn_invalid_border(line_number, value) unless BORDER_CLASSES.key?(value)
              end
            end
          end
        end

        # 画像の `trim` を点検し、preflight なら余白の多い画像の候補を集める（image-trim-spec.md）。
        # 原稿そのままの行番号が使えるこの時点で行う。trim=on の処理そのものは図を組むとき
        # （CrossReferenceProcessor・ShowcaseTransformer）に行う。
        def validate_image_trims!
          Masking.each_prose_line(context.content) do |line, line_number|
            prose = line.gsub(/`[^`]+`/, '')
            prose.scan(IMAGE_WITH_ATTRIBUTES) do |image, attributes|
              values = attributes.scan(TRIM_ATTRIBUTE).flatten
              values.reject { TRIM_VALUES.include?(it) }.each { warn_invalid_trim(line_number, it) }
              warn_trim_with_crop(line_number, image, attributes) if values.include?('on') && attributes.match?(CROP_ATTRIBUTE)
            end
          end
          ImageTrimmer.note_hint_candidates(context.content, chapter: context.filename)
        end

        def warn_invalid_trim(line_number, value)
          record_notation_warning(
            line_number, "画像の trim の値が不正です（trim=#{value}）",
            detail: '→ 余白を詰めるなら trim=on と書いてください（既定は trim=off）。'
          )
        end

        # crop は図の一部だけを見せる指定なので、trim で範囲を広げ直さず crop を使う（§3.6）。
        def warn_trim_with_crop(line_number, image, attributes)
          kept = attributes.sub(TRIM_ATTRIBUTE, '').squeeze(' ').strip
          record_notation_warning(
            line_number, '画像に crop と trim=on の両方があります。crop を使い、trim=on は使いません',
            detail: "→ 切り抜く範囲を自分で決めるなら trim=on を消してください: #{image}{#{kept}}"
          )
        end

        # 画像の `flip` を点検する（改善案 #163）。原稿そのままの行番号が使えるこの時点で行う。
        # 反転そのものは図を組むとき（ImageTrimmer.framed_image）に行う。反転できない置き方
        # （文中・表の中・showcase・book-card）では反転せずに組むので、黙って効かないことが無いよう知らせる。
        def validate_image_flips!
          containers = []
          Masking.each_prose_line(context.content) do |line, line_number|
            next if ImageTrimmer.track_container(containers, line)

            prose = line.gsub(/`[^`]+`/, '')
            prose.scan(IMAGE_WITH_ATTRIBUTES) do |_image, attributes|
              values = attributes.scan(FLIP_ATTRIBUTE).flatten
              next if values.empty?

              values.reject { ShowcaseSvgBuilder::FLIP_DIRECTIONS.include?(it) }.each { warn_invalid_flip(line_number, it) }
              next unless values.any? { ShowcaseSvgBuilder::FLIP_DIRECTIONS.include?(it) }

              if (container = containers.find { FLIP_UNSUPPORTED_CONTAINERS.include?(it) })
                warn_flip_in_container(line_number, container)
              elsif !prose.match?(STANDALONE_IMAGE)
                warn_flip_not_standalone(line_number)
              end
            end
          end
        end

        def warn_invalid_flip(line_number, value)
          guess = FLIP_GUESSES.find { |_direction, pattern| value.match?(pattern) }&.first
          fix = guess ? "flip=#{guess}" : '、左右に反転するなら flip=horizontal、上下に反転するなら flip=vertical'
          record_notation_warning(
            line_number, "画像の flip の値が不正です（flip=#{value}）。この画像は反転せずに組みます",
            detail: "→ flip=#{value} を#{guess ? ' ' : ''}#{fix} に直してください。"
          )
        end

        def warn_flip_in_container(line_number, container)
          record_notation_warning(
            line_number, ":::{.#{container}} の中の画像は反転できません。この画像は反転せずに組みます",
            detail: '→ flip= を消し、反転した画像を画像ソフトで作って使ってください。'
          )
        end

        def warn_flip_not_standalone(line_number)
          record_notation_warning(
            line_number, 'flip は、段落に単独で置いた画像にだけ効きます。この画像は反転せずに組みます',
            detail: "→ 画像を、前後に空行を置いた 1 行に移してください。\n" \
                    '  文中や表の中に置くときは、反転した画像を画像ソフトで作って使ってください。'
          )
        end

        # `@qr:URL{…}` の大きさの指定を点検する。変換（transform_qr_codes!）はフロントマターを
        # 足した後に動き、原稿の行番号を出せないので、読めない指定はここで知らせる。
        def validate_qr_codes!
          Masking.each_prose_line(context.content) do |line, line_number|
            prose = line.gsub(/`[^`]+`/, '')
            prose.scan(QrTransformer::UNCLOSED_ATTRIBUTE) do |(opening)|
              record_notation_warning(
                line_number, "QR コードの指定 #{opening} が } で閉じていません（#{opening} は文字のまま残ります）",
                detail: "→ @qr:URL{width=25mm} のように、指定の終わりに } を書いてください。"
              )
            end

            prose.scan(QrTransformer::QR_PATTERN) do |_url, attributes|
              next if attributes.nil? || QrTransformer.width_from(attributes)

              record_notation_warning(
                line_number, "QR コードの大きさの指定 {#{attributes}} を読めません（既定の大きさで出力します）",
                detail: "→ {#{attributes}} を {width=25mm} のように、width に単位つきの長さ（mm・em など）か % で書いてください。"
              )
            end
          end
        end

        def warn_retired_bordered(line_number, attributes)
          rewritten = attributes.sub(RETIRED_BORDERED, 'border=on').squeeze(' ').strip
          record_notation_warning(
            line_number, '画像の枠は {.bordered} ではなく border=on / border=off で指定します',
            detail: "画像には既定で枠が付くので、たいていは .bordered を消すだけで足ります。\n" \
                    "→ 文中の画像などに枠を付けるときは {#{attributes}} を {#{rewritten}} に直してください。"
          )
        end

        def warn_retired_bordered_container(line_number)
          record_notation_warning(
            line_number, ':::{.bordered} は撤去しました',
            detail: "中の画像には既定で枠が付きます。\n" \
                    '→ :::{.bordered} の行と、対応する閉じの ::: の行を消してください。'
          )
        end

        def warn_invalid_border(line_number, value)
          record_notation_warning(
            line_number, "画像の border の値が不正です（border=#{value}）",
            detail: '→ 枠を付けるなら border=on、既定の枠を外すなら border=off と書いてください。'
          )
        end

        def record_notation_warning(line_number, message, detail:)
          Common.log_warn("#{context.filename}:#{line_number} - #{message}", detail:)
          IssueRegistry.record(chapter: context.filename, line: line_number, severity: :warn,
                               category: :notation, message:)
        end

        # 動画の 🟡（url=・読めない align=・絵本だけの属性・ポスター画像と動画の縦横比。video-spec.md §6.1）。
        # 原稿そのままの行番号が使えるこの時点で行う。組めない書き方の 🔴 は、組む前に Guards::VideoCheck が止めている
        def validate_videos!
          targets = plan.targets
          url_used = targets.pdf || targets.print_pdf || targets.kindle
          chapter = File.basename(context.filename, '.md')
          VideoTransformer.warnings(context.content, url_used:, chapter:).each do |found|
            record_notation_warning(found[:line], found[:message], detail: found[:detail])
          end
        end

        # 動画の行を figure.vs-video にする（video-spec.md §3）。画像のパスを直す段より前でなければ、
        # .mp4 を画像として images/<章>/ から探し、代わりの画像にされる
        def transform_videos!
          context.content = VideoTransformer.transform(context.content, chapter: File.basename(context.filename, '.md'))
        end

        # 小さな挿絵の囲み（:::{.spot-right width=35%}）の属性を点検する（改善案 #157）。
        # 原稿そのままの行番号が使えるこの時点で行う。
        def validate_spot_blocks!
          SpotTransformer.validate(context.content, context.filename)
        end

        # 小さな挿絵の囲みを幅つきの <div> へ書き換え、中の画像に trim=on・border=off を足す。
        # 画像パスの正規化の後・transform_image_borders! の前に置く。足した border=off も
        # 内部クラスへの読み替えに載せるため。
        def transform_spot_blocks!
          context.content = SpotTransformer.transform(context.content)
        end

        # 画像の属性の `border=on` / `border=off` を、枠を付ける／外す内部クラスへ読み替える。
        # コード領域（記法を解説するフェンスやインラインコード）は書き換えない。
        # 読み替えたクラスは、キャプション付き画像なら CrossReferenceProcessor が figure へ、
        # それ以外は VFM が img へ載せる。不正な値は validate_image_borders! が知らせ、ここでは触らない。
        def transform_image_borders!
          protected_text, spans = Masking.protect_code(context.content)
          transformed = protected_text.gsub(IMAGE_WITH_ATTRIBUTES) do
            image = ::Regexp.last_match(1)
            attributes = ::Regexp.last_match(2).gsub(BORDER_ATTRIBUTE) do |original|
              BORDER_CLASSES.fetch(::Regexp.last_match(1), original)
            end
            "#{image}{#{attributes}}"
          end
          context.content = Masking.restore_code(transformed, spans)
        end

        # @qr:URL を QR コード SVG（ビルド生成物）の <img> へ変換する。
        # normalize_image_paths! の直後に置くのが要点: 変換後は HTML <img> になるため、
        # Markdown 画像記法しか見ない normalizer には掛からない。リンクの検証（validate_links!）は
        # これより前の原稿に当たり、@qr: の引数はリンク切れの確かめの対象から外している。
        def transform_qr_codes!
          before = context.content.dup
          context.content = QrTransformer.transform(context.content, source_filename: context.filename)
          Common.log_success('QR コードを生成しました') if context.content != before
        end

        # フロントマターを生成または併合して更新する
        def apply_frontmatter!
          context.content = FrontmatterGenerator.apply_frontmatter(
            context.content,
            context.file_type,
            context.chapter_number,
            path: context.source_path
          )
        end

        # :::{.terminal} をチルダフェンス（~~~vs-terminal）へ書き換え、中身をリテラル化する。
        # 以降のステップは Masking.protect_code でフェンス内を退避するため中身に触れない。
        # 数式の SVG 化（transform_math!）より前に走らせなければ `$ echo $A$B` が数式化される。
        # normalize_container_fences! が走る頃には :::{.terminal} は既に消えている。
        def transform_terminal_blocks!
          before = context.content.dup
          context.content = MarkdownTransformer.convert_terminal_blocks(context.content)
          Common.log_success('terminal ブロックをリテラル化しました') if context.content != before
        end

        # キーの記法の中のバッククォート（〘`〙）を文字参照にする（改善案 #167）。
        # 端末の枠がフェンスになった後（枠の中は触らない）、表・囲みを HTML へ起こす段より前
        def escape_keycap_backticks!
          context.content = MarkdownTransformer.escape_keycap_backticks(context.content)
        end

        # 原稿の HTML の style 属性に書いた 1.x の変数の名前（--spot-balloon-border など）を、新しい名前
        # （--book-*）へ読み替える。部品は新しい名前だけを読む（Css::LegacyTokens.rename_style_attributes）。
        # 端末の枠をフェンスにした後に置き、端末の枠とコードの中の例は読み替えない
        def rename_legacy_style_tokens!
          protected_text, spans = Masking.protect_code(context.content)
          renamed = Css::LegacyTokens.rename_style_attributes(protected_text)
          context.content = Masking.restore_code(renamed, spans) unless renamed == protected_text
        end

        # QueryStream 記法（= books | tags=ruby 等）をデータ展開する
        def process_data_streams!
          Common.log_action('QueryStream 記法をスキャンしています…')
          before = context.content.dup
          context.content = DataRender.process(
            context.content,
            source_filename: context.filename,
            chapter_slug: File.basename(context.output_path, '.md')
          )
          if context.content == before
            Common.log_info('QueryStream 記法はありません')
          else
            Common.log_success('QueryStream 記法を展開しました')
          end
        end

        # 画像パスを生成規約に従って正規化する
        def normalize_image_paths!
          context.content = ImagePathNormalizer.fix_image_paths(
            context.content, context.filename, source_path: context.source_path
          )
          Common.log_success("画像パスを修正しました: #{context.filename}")
        end

        # 原稿のリンクを検証する。
        # `validate_directives!` と同じ理由でパイプラインの手前に置く——この時点の
        # content は加工前の原稿と 1 行ずつ一致しており、著者に示す行番号がずれない。
        # 前処理を経たあとに検証すると、同じ URL が複数回出てくる原稿で「最初の
        # 出現」へ丸められてしまう（行番号の付け替えが URL 一致で行を探すため）。
        def validate_links!
          LinkImageValidator.validate_links(context.content, context.filename)
        end

        # 画像の存在を検証する。
        # 相対パスの解決（normalize_image_paths!）とデータ展開のあとでなければ、
        # 実ファイルの有無を判定できない。
        def validate_images!
          LinkImageValidator.validate_images(context.content, context.filename, source_path: context.source_path)
        end

        # 図解注釈記法 :::{.showcase} を「元画像＋注釈を焼き込んだ合成 SVG」へ変換する
        # （explanatory-diagram-spec.md §6.1）。ImagePathNormalizer が画像パスを正規化した
        # 後でなければ実ファイルを引き当てられず、かつ後続の変換がブロック内部の行
        # （{…} や […]）を壊す前でなければならないため、この位置に置く（§8）。
        # magick / rsvg-convert 不在時は注釈なしの通常画像へ縮退する。
        def transform_showcases!
          before = context.content.dup
          context.content = ShowcaseTransformer.transform(
            context.content,
            chapter_slug: File.basename(context.output_path, '.md'),
            source_filename: context.filename
          )
          Common.log_success('図解注釈（showcase）を合成画像へ変換しました') if context.content != before
        end

        # 全角の記号がすぐ後に続く裸 URL を `<URL>` で囲み、リンク先を URL だけにする。
        # 表・箇条書きなどを HTML へ起こす段より前でなければならない（HTML の中の `<URL>` は
        # リンクにならない）。showcase の後なのは、画像へ焼き込む注釈の文字に `< >` を残さないため
        def delimit_bare_urls!
          context.content = MarkdownTransformer.delimit_bare_urls(context.content)
        end

        # ```mermaid フェンスを mmdc で図（PDF=ベクタ SVG / EPUB・Kindle=ラスター）へ変換し
        # <figure class="vs-mermaid"><img> 化する（mermaid-diagram-spec.md §4.2）。
        # コード保護・Prism 化より前に横取りしなければ「行番号付きソース」が本文に載る。
        # showcase の直後に置くのは、画像パス正規化の後・コードインクルードや後続の
        # 行アンカー変換がブロック内部（graph 定義等）を壊す前であるため。
        # mmdc 不在時・生成失敗時は本文を変えず ```mermaid のまま残す（ビルドは止めない）。
        def transform_mermaid!
          before = context.content.dup
          context.content = MermaidTransformer.transform(
            context.content,
            chapter_slug: File.basename(context.output_path, '.md'),
            source_filename: context.filename
          )
          Common.log_success('mermaid 図を生成しました') if context.content != before
        end

        # 小説投稿サイトの書き方を vs の記法へ読み替える（novel-vertical-spec.md §5.4）。
        # 傍点を `[文字]{.sesame}` にするので、行内の属性を span にする段より前に置く。ルビの
        # `{漢字|かんじ}` は VFM が読む。行頭の全角空白は、会話（transform_talk!）の中身も含めて落とす
        def transform_web_novel_marks!
          context.content = WebNovelMarkTransformer.transform(context.content)
        end

        # 行内の属性 `[文字]{.class}`・`[文字]{color=…}` を span に、蛍光ペン `==文字==` を mark にする
        # （v2-architecture-spec.md §7.1 の D 型・inline-color-mark-spec.md §2）。
        # 中の Markdown を Kramdown で HTML にする段（会話・寄せ・fancy list・book-card・表）より前に置く。
        # Kramdown は `{.class}` も `==` も知らず、文字のまま紙面に出すため。行末の、段落に付けるクラス
        # （`…{.text-right}`）は読まないので、transform_text_right_inlines! より前でよい。
        # 数式（`$…$`）はこの段では字のままなので、変換器が自分で退避する
        def transform_inline_spans!
          context.content = InlineSpanTransformer.transform(context.content)
        end

        # 会話文記法 :::{.talk} を会話文 HTML へ変換する（characters-dialogue-spec.md §2.2 /
        # talk-display-options-spec.md）。表示設定と話者定義は config/talk.yml。
        # 画像パス正規化の後・コードインクルードやコンテナ整形がブロック内部を壊す前に置く。
        # 発話内インライン Markdown は Kramdown で変換するため、コード保護より前でよい。
        def transform_talk!
          before = context.content.dup
          context.content = MarkdownTransformer.convert_talk_blocks(
            context.content,
            registry: TalkRegistry.shared,
            source_filename: context.filename
          )
          Common.log_success('会話文（talk）を変換しました') if context.content != before
        end

        # include 記法によるソースコード取り込みを実行する
        def process_code_includes!
          Common.log_action('ソースコード読み込み記法をスキャンしています…')
          context.content = MarkdownTransformer.process_code_include(
            context.content, source_filename: context.filename, source_path: context.source_path
          )
          Common.log_success('ソースコード読み込み処理が完了しました')
        end

        # Prism が色分けできない言語名（zsh・sh）を bash へ読み替える。
        def normalize_code_languages!
          context.content = MarkdownTransformer.normalize_code_languages(context.content)
        end

        # コードブロックの見出し（`ruby:field.rb（arrive に足したところ）`）が VFM で空白のところで
        # 切れないよう、空白を改行しない空白にして渡す。include: が作るフェンスも対象にするため、
        # process_code_includes! より後に置く。
        def protect_code_caption_spaces!
          context.content = MarkdownTransformer.protect_code_caption_spaces(context.content)
        end

        # バッククォートで書かれた数式を `$…$` / `$$…$$` へ起こす
        # （plain-math-notation-spec.md §6）。数式記法を知らない著者は、等幅で本文と
        # 区別が付くという理由でバッククォートを数式デリミタの代用に使う。
        #
        # **transform_math! の直前でなければならない**——`$…$` を作る側なので。
        # process_code_includes! より後でもある（取り込んだソースを数式にしないため）。
        def detect_plain_math!
          before = context.content
          context.content = MathSpanDetector.transform(before)
          Common.log_info('バッククォートの数式を $…$ へ起こしました') unless context.content == before

          # 地の文の数学用英数字（`𝔽`・`ℝ`）も数式に包む（改善案 #130）。本の書体に無く、
          # 字のままでは組む PC の書体で代わりに組まれる
          wrapped = MathLetterWrapper.wrap(context.content)
          Common.log_info('地の文の数学用英数字を $…$ で包みました') unless wrapped == context.content
          context.content = wrapped
        end

        # LaTeX 数式（$…$ / $$…$$ / \(…\) / \[…\]）を SVG 画像へ変換し <img> 化する。
        # 前処理段階で SVG 化することで PDF・EPUB・表セルの数式を同一画像で解決する
        # （math-frontispiece-svg-spec.md §A）。node か mathjax-full が見つからないときは本文を
        # 変えず、生 LaTeX を VFM→MathJax 経路（PDF のみ）へ委ねる。
        def transform_math!
          unless MathTransformer.available?
            warn_math_renderer_missing
            return
          end

          Common.log_action('数式を SVG 化しています…')
          before = context.content.dup
          chapter_slug = File.basename(context.output_path, '.md')
          errors = []
          context.content = MathTransformer.transform(context.content, chapter_slug:, errors:)
          if context.content == before
            Common.log_info('SVG 化対象の数式はありません')
          else
            Common.log_success('数式の SVG 化を適用しました')
          end
          warn_math_errors(errors)
        end

        # MathJax の知らせ → 著者の次の一手。上から見て、最初に当たったものを使う
        MATH_ERROR_ADVICE = [
          [/\ADouble exponent/, '上付きが重なっています。{ } でまとめてください（例: x^a^b → x^{a^b}）'],
          [/\ADouble subscripts/, '下付きが重なっています。{ } でまとめてください（例: x_i_j → x_{i_j}）'],
          [/brace/i, '{ と } の数が合っていません。対になっているか確かめてください'],
          [/\AUndefined control sequence (\S+)/, '%s は使えない命令です。綴りを確かめてください']
        ].freeze

        # 知らせに載せる式の長さの上限
        MATH_EXCERPT_LENGTH = 60

        # MathJax が組めなかった式を、原稿の行で知らせる。
        # 組めない式も SVG にはなり、紙面には式の代わりに帯が出るだけなので、組んだ PDF を見ても
        # 気づきにくい。前処理で拾えば、build と preflight の両方で同じ知らせが出る。
        # 行番号は原稿から式を探して引く（この段の本文は include などで行がずれている）。
        # 同じ式が何か所にもあれば、その行ごとに知らせる
        def warn_math_errors(errors)
          return if errors.empty?

          source = File.read(context.source_path, encoding: 'utf-8')
          errors.uniq { it[:original] }.each do |error|
            formula = error[:original].gsub(/\s+/, ' ')
            formula = "#{formula[0, MATH_EXCERPT_LENGTH]}…" if formula.length > MATH_EXCERPT_LENGTH
            message = "数式が組めていません: #{formula}"
            detail = "→ #{math_error_advice(error[:reason])}"
            lines = []
            from = 0
            while (found = source.index(error[:original], from))
              lines << (source[0, found].count("\n") + 1)
              from = found + 1
            end
            if lines.empty?
              Common.log_warn("#{context.filename} - #{message}", detail:)
            else
              lines.each { record_notation_warning(it, message, detail:) }
            end
          end
        end

        # 本の書体に無い字を、原稿の行で知らせる（GlyphCoverageCheck）。PDF の Type 3 の確かめは全章の
        # build でしか走らないので、preflight と単章の build でも同じ字が分かるようにする。
        # 知らせた字は覚えておき、Type3FontCheck が重ねて言わない
        def warn_missing_glyphs!
          source = File.read(context.source_path, encoding: 'utf-8')
          GlyphCoverageCheck.scan(context.content, source:).each do |finding|
            GlyphCoverageCheck.remember(finding.chars)
            where = finding.where ? "（#{finding.where}）" : ''
            message = "本の書体にない字があります#{where}: #{finding.chars.join(' ')}"
            fixes = finding.chars.group_by { GlyphCoverageCheck.advice_for(it, where: finding.where) }.map { |advice, chars| "#{chars.join(' ')} → #{advice}" }
            detail = "→ #{fixes.join(' ／ ')}（組む PC の書体で代わりに組まれ、Type 3 になると入稿で断られることがあります）"
            if finding.line
              record_notation_warning(finding.line, message, detail:)
            else
              Common.log_warn("#{context.filename} - #{message}", detail:)
            end
          end
        rescue StandardError => e
          Common.log_debug("[preprocess] 書体にない字を調べられませんでした: #{e.message}")
        end

        # 図の縁取りした字のうち、PDF 用に組み替えられない字を、原稿の行で知らせる（Build::StrokedText）。
        # 知らせた字は覚えておき、Type3FontCheck が重ねて言わない
        def warn_stroked_figures!
          source = File.read(context.source_path, encoding: 'utf-8')
          GlyphCoverageCheck.stroked_figures(context.content, source:).each do |finding|
            GlyphCoverageCheck.remember(finding.labels.join.chars)
            message = "図の縁取りした字が Type 3 になります（図 #{finding.figure}）: #{finding.labels.join('・')}"
            detail = '→ <tspan>・dy・letter-spacing・dominant-baseline を外して 1 行の <text> にすると、組むときに直ります。' \
                     '縁取りをやめて字の下に白い <rect> を敷く手もあります（Type 3 は入稿で断られることがあります）'
            if finding.line
              record_notation_warning(finding.line, message, detail:)
            else
              Common.log_warn("#{context.filename} - #{message}", detail:)
            end
          end
        rescue StandardError => e
          Common.log_debug("[preprocess] 図の縁取りの字を調べられませんでした: #{e.message}")
        end

        def math_error_advice(reason)
          pattern, advice = MATH_ERROR_ADVICE.find { reason.match?(it.first) }
          return "式の書き方を直してください（MathJax: #{reason}）" unless advice

          format(advice, *reason.match(pattern).captures)
        end

        # HTML ブロック終了タグの直後に Markdown 記法が続く場合、空行を挿入する
        # VFM/CommonMark では、HTML ブロックの直後に空行がないと
        # Markdown として解釈されないため、この正規化が必要
        # 例:
        #   </small>## 見出し
        #   ->
        #   </small>
        #
        #   ## 見出し
        #
        # また、</small> の後に空白のみの行がある場合も真の空行に置換する
        # コードブロック・インラインコードは extract_code_spans で退避して除外する
        #
        # `</span>` は、行全体が HTML の行（`<` で始まる行）のときだけ対象にする。行内の色の記法
        # `**[注意]{.red}**`（inline-color-mark-spec.md）は文の途中に `</span>**` を作り、ここで割ると
        # 段落が二つに分かれて `**` が字のまま組まれていた
        def normalize_html_block_boundaries!
          html_closing_tags = %w[small div p blockquote pre table ul ol li dl dt dd
                                 figure figcaption aside article section header footer nav main]
          closing_tag_pattern = %r{</\s*(#{html_closing_tags.join('|')})\s*>}
          span_closing_pattern = %r{</\s*span\s*>}

          protected_text, spans = MarkdownUtils.extract_code_spans(context.content)

          lines = protected_text.lines
          out = []
          prev_was_html_closing = false

          lines.each do |line|
            # 前の行が HTML 閉じタグで、現在行が空白のみまたは Markdown 記法で始まる場合
            # 真の空行を挿入して Markdown として解釈されるようにする
            if prev_was_html_closing
              if line.strip.empty?
                # 空白のみの行を真の空行に置換
                out << "\n"
                prev_was_html_closing = false
                next
              elsif line.match?(/^\s*(#|\*|-|\d+\.)/)
                # Markdown 記法で始まる行の前に空行を追加
                out << "\n"
              end
            end

            # HTML 閉じタグの直後に Markdown 見出し(#)や段落が続く場合、空行を挿入
            # 例: </small>## 見出し → </small>\n\n## 見出し
            html_line = line.lstrip.start_with?('<')
            line_closing_pattern = html_line ? /#{closing_tag_pattern}|(#{span_closing_pattern})/ : closing_tag_pattern
            if line.match?(/#{line_closing_pattern}\s*(#|\*|-)/)
              modified = line.gsub(/(#{line_closing_pattern})\s*(#|\*|-)/) do
                "#{::Regexp.last_match(1)}\n\n#{::Regexp.last_match[-1]}"
              end
              out << modified
              prev_was_html_closing = false
            else
              out << line
              prev_was_html_closing = line.strip.match?(line_closing_pattern)
            end
          end

          context.content = MarkdownUtils.restore_code_spans(out.join, spans)
        end

        # インラインコード内の HTML 予約文字をエスケープする
        # - 著者は `` `<h1>` `` のように素直に書ける
        # - 前処理後の Markdown では `&lt;h1&gt;` のようにエスケープされた形になる
        # - フェンス付きコードブロック内部はそのまま残す
        #
        # コードブロック・インラインコードは extract_code_spans で退避してから処理し、
        # 最後に復元する。退避後の本文（コード外）に対してのみ変換を適用する。
        def escape_inline_code_html!
          protected_text, spans = MarkdownUtils.extract_code_spans(context.content)
          transformed = protected_text.lines.map { MarkdownTransformer.escape_inline_code_html(it) }.join
          context.content = MarkdownUtils.restore_code_spans(transformed, spans)
        end

        # 行末の `{.right}` / `{.text-right}` を VFM コンテナ `:::{.text-right}` に変換する
        # 例:
        #   **著者: Matz**{.right}
        #   ->
        #   ::: {.text-right}
        #   **著者: Matz**
        #   :::
        # コードブロック・インラインコードは extract_code_spans で退避して除外する。
        # 行末の `{.right}` / `{.text-right}` / `{.text-center}` / `{.text-left}` を
        # VFM コンテナ `:::{.text-*}` に変換する
        # 例:
        #   **著者: Matz**{.right}
        #   ->
        #   ::: {.text-right}
        #   **著者: Matz**
        #   :::
        # コードブロック・インラインコードは extract_code_spans で退避して除外する。
        def transform_text_right_inlines!
          protected_text, spans = MarkdownUtils.extract_code_spans(context.content)

          transformed = protected_text.lines.map do |line|
            if (m = line.match(/^(\s*)(.+)\{\.(right|text-right|text-center|text-left)\}\s*$/)) &&
               !line.lstrip.start_with?(':::')
              indent = m[1]
              inner  = m[2].rstrip
              klass  = m[3] == 'right' ? 'text-right' : m[3]
              "#{indent}:::{.#{klass}}\n#{indent}#{inner}\n#{indent}:::\n"
            else
              line
            end
          end.join

          context.content = MarkdownUtils.restore_code_spans(transformed, spans)
        end

        # :::{.text-right} / :::{.text-center} / :::{.text-left} コンテナを div に変換し、
        # 内側の Markdown を HTML に変換する
        def transform_text_align_containers!
          %w[text-right text-center text-left].each do |klass|
            context.content, = MarkdownTransformer.convert_container_blocks(
              context.content,
              class_name: klass
            )
          end

          # 変換後の <div class="text-*"> 内の Markdown を HTML に変換する。
          # 生 HTML 化で VFM のハード改行が効かなくなるため、Kramdown 側で改行を再現する
          context.content = context.content.gsub(%r{(<div class="text-(?:right|center|left)"[^>]*>)\n(.*?)\n(</div>)}m) do
            open_tag = ::Regexp.last_match(1)
            inner    = MarkdownUtils.apply_hard_line_breaks(::Regexp.last_match(2))
            close_tag = ::Regexp.last_match(3)
            html = MarkdownUtils.render_markdown_to_html(inner).strip
            "#{open_tag}\n#{html}\n#{close_tag}"
          end
        end

        # book-card 記法をHTMLに変換し、内部Markdownを整形する
        def transform_book_cards!
          context.content, opened, closed = MarkdownTransformer.convert_container_blocks(
            context.content,
            class_name: 'book-card'
          )
          Common.log_success("book-cardブロックの事前変換が完了しました（開始:#{opened}件 終了:#{closed}件）")

          Common.log_action('book-card内のMarkdownをHTMLへ変換しています…')
          context.content = MarkdownTransformer.convert_book_card_inner_markdown(context.content)
          Common.log_success('book-card内のMarkdownをHTMLへ変換しました')
        end

        # テーブルコンテナ（long-table / rotate-table）を div 化し内側テーブルを拡張変換する。
        # あわせてコンテナ外の拡張テーブル（colspan / 複数行ヘッダー）を横取り変換する（統合テーブル変換）。
        # rotate-table では版面自動フィット（scale/height）を TableConverter へ委ねる。
        def transform_tables!
          # --- Phase: コンテナ変換 ---
          TABLE_CONTAINER_CLASSES.each do |klass|
            context.content, opened, closed = MarkdownTransformer.convert_container_blocks(
              context.content,
              class_name: klass
            )
            next unless opened.positive?

            Common.log_success("#{klass}ブロックの事前変換が完了しました（開始:#{opened}件 終了:#{closed}件）")
            context.content = TableConverter.convert_container_inner(
              context.content, klass,
              page_cfg: resolved_page_cfg,
              source_basename: File.basename(context.filename, '.md')
            )
          end

          # --- Phase: 素テーブル横取り ---
          context.content, converted = TableConverter.intercept_extended_tables(context.content)
          Common.log_success("拡張テーブル（colspan/複数行ヘッダー）を#{converted}件変換しました") if converted.positive?
        end

        # rotate-table 自動フィットへ渡す page 設定（プリセット適用・単位正規化済み Hash）。
        # CONFIG 未ロード（プロジェクト外・単体テスト）では nil を返し、自動算出をスキップさせる。
        # 境界で .to_h する規約は Common#resolve_page_size のコメント準拠。
        def resolved_page_cfg
          return @resolved_page_cfg if defined?(@resolved_page_cfg)

          page = Common.configured? ? Common::CONFIG.page : nil
          @resolved_page_cfg = page&.to_h
        end

        # 定義リストの継続行に印を付ける（組み立ては後処理。印の意味は
        # MarkdownTransformer::CONTINUATION_MARK のコメントを参照）
        def mark_definition_continuations!
          context.content = MarkdownTransformer.mark_definition_continuations(context.content)
        end

        # fancy list（A. / (a) / i. 等・Pandoc fancy_lists 互換）を含むリストブロックを HTML 化する。
        # `A. 用語` が定義リストの用語行と両義になるため、定義リストより先に確定させる
        # （1 スペースの `A. 用語` は 2 スペース規則により fancy にならず、従来どおり定義リストへ流れる）。
        def transform_fancy_lists!
          before = context.content.dup
          context.content = MarkdownTransformer.convert_fancy_lists(
            context.content, source_filename: context.filename
          )
          Common.log_success('fancy list を変換しました') if context.content != before
        end

        # :::{.class} コンテナ開始直後・終了直前に空行を補い、独立段落として整形させる
        def normalize_container_fences!
          before = context.content.dup
          context.content = MarkdownTransformer.normalize_container_fence_spacing(context.content)
          Common.log_success('コンテナ記法（:::）の前後に空行を補いました') if context.content != before
        end

        # 単独行の {.aki} / {.aki2} を縦余白マクロ @vspace へ置換する
        def transform_spacing_markers!
          before = context.content.dup
          context.content = MarkdownTransformer.convert_standalone_spacing(context.content)
          Common.log_success('単独行の {.aki} を @vspace へ変換しました') if context.content != before
        end

        # 外部リンクを脚注化して本文を整える
        def transform_links!
          Common.log_action('リンク記法を脚注化しています…')
          before = context.content.dup
          context.content = MarkdownTransformer.transform_links_to_footnotes(context.content)
          if context.content == before
            Common.log_info('脚注化の対象リンクはありません')
          else
            Common.log_success('リンクの脚注化を適用しました')
          end
        end

        # sideimage などのコンテナ内の脚注参照を VFM が認識できるように露出する
        # VFM は :::{.class} コンテナ内の [^id] を認識しないため、
        # コンテナ外に非表示の <span> を追加して脚注定義を生成させる。
        # 脚注定義の直前に一括挿入し、番号の整合は後処理の
        # renumber_footnotes_by_document_order! に委ねる。
        def expose_container_footnotes!
          container_footnotes = []
          in_container = false

          context.content.lines.each do |line|
            if line.match?(/^:::\s*\{\.sideimage/)
              in_container = true
            elsif line.strip == ':::'
              in_container = false
            elsif in_container
              line.scan(/\[\^(url\d+|\d+)\]/).each do |match|
                container_footnotes << match[0]
              end
            end
          end

          return if container_footnotes.empty?

          hidden_refs = container_footnotes.uniq.map { |id| "[^#{id}]" }.join
          hidden_span = "<span class=\"footnote-anchor\" style=\"display:none\">#{hidden_refs}</span>\n\n"

          return unless context.content.match?(/^\[\^url\d+\]:/m)

          context.content = context.content.sub(/^(\[\^url\d+\]:)/m, "#{hidden_span}\\1")
          Common.log_success("コンテナ内脚注参照を露出しました（#{container_footnotes.uniq.size}件）")
        end

        # 索引記法 [用語|読み] を用語テキストのみに展開する。
        #
        # **索引・用語集が無効なときだけ**走らせる。有効なときは IndexMatchScanner が
        # <dfn> タグを付けるので、ここで括弧を外してはならない——前処理（Step 3）は
        # 索引スキャン（Step 4）より先に走るため、外すとスキャナが記法を見る前に
        # 消えてしまい、**著者が明示した索引語が 1 つも登録されない**
        # （index-markup-plain-fallback-spec.md §2.1。実測: [404] [!DOCTYPE]
        #  [基本情報技術者] がいずれも素通しになっていた）。
        #
        # 単章ビルドでもタグ付けは走る（build_target_sections_html が
        # IndexCommands.tag_chapters_for_build! を呼ぶ）ので、モードによる分岐は要らない。
        # コードブロック・インラインコード内はスキップする。
        #
        # 綴りの判定は IndexMarkup が唯一の定義元。インライン脚注 `^[本文]` を
        # 索引記法と誤認してブラケットだけ剥がすと、脚注本体が本文へ流れ込む
        # （inline-footnote-index-collision-spec.md §3.1）。
        #
        # 素のテキストへ落とす姿も IndexMarkup が持つ。ここで独自に剥がしていた
        # ころは `CGI.escapeHTML` を通しておらず、`[<h1>]` が生タグとして VFM へ
        # 渡って**本物の章見出しになっていた**（index-markup-plain-fallback-spec.md §2.2）。
        # 索引・用語集が無効の本でだけ走る（STEPS の条件）。
        def strip_index_markup!
          protected_text, spans = MarkdownUtils.extract_code_spans(context.content)
          # 数式の SVG 化が使えない環境では、数式が素のまま残る。単位の `[\Omega]` を
          # 印として剥がすと式が変わるので退避する（改善案.md #115）
          protected_text, maths = IndexMarkup.protect_math(protected_text)

          # 参照リンクのラベルは文書ごとに決まる（markdown-notation-collision-spec.md §3）。
          # 外さないと `[ref]: url` が `ref: url` に化けてリンク定義が静かに壊れる。
          labels = IndexMarkup.link_labels(protected_text)
          machine = IndexMarkup.machine_data_lines(protected_text)

          stripped = protected_text.gsub(IndexMarkup::TERM_PATTERN) do
            match = ::Regexp.last_match
            inner = match[1]
            # 脚注参照 [^id]・参照リンク・タスクリスト・単位の表記（「幅 [mm]」）・
            # 実行結果の囲みの中（改善案 #136）はそのまま残す
            if IndexMarkup.skip_term?(inner) || IndexMarkup.other_notation?(match, labels) ||
               IndexMarkup.short_ascii_term?(inner) ||
               IndexMarkup.in_machine_data?(protected_text, match.begin(0), machine)
              match[0]
            else
              IndexMarkup.plain_text(inner)
            end
          end

          context.content = MarkdownUtils.restore_code_spans(IndexMarkup.restore_math(stripped, maths), spans)
        end

        # 数式の SVG 化を飛ばすことを、数式のある章に当たったときに 1 度だけ知らせる。
        #
        # 以前は「mathematical gem が無いため」と出していたが、SVG 化はとうに Node 上の
        # mathjax-full へ移っており、著者は何を入れればよいか分からなかった。しかも章ごとに
        # 出るので、全章ビルドでは数式の無い章の数まで同じ行が並んだ。
        # 起こりうるのは、Node の版を切り替えて mathjax-full を入れていない版で動かしたとき
        # （グローバルの npm の置き場所が版ごとに違う）。
        def warn_math_renderer_missing
          return if self.class.math_renderer_warned
          return unless MathDelimiters::ALL.any? { Masking.strip_code(context.content).match?(it) }

          self.class.math_renderer_warned = true
          # 著者に要るのは「何を、どう入れるか」だけ。PDF と EPUB で組まれ方が違うといった
          # 仕組みの説明は、次の一手を決める助けにならないので書かない
          Common.log_warn('数式を組むための mathjax-full が見つかりません',
                          detail: 'vs doctor --fix で入れてください')
        end

        class << self
          # 同じ実行で警告を 1 度に抑えるための印（warn_math_renderer_missing）
          attr_accessor :math_renderer_warned
        end

        # HTMLコメント <!-- ... --> を削除する
        # 複数行コメントにも対応。ただしフェンス付きコードブロック（``` ... ```）と
        # インラインコード（`...`）の中身はそのまま残す。
        def strip_html_comments!
          original_length = context.content.length

          # 1) フェンス付きコードブロックを退避
          fences = []
          content = context.content.gsub(/^([ \t]*)(`{3,}|~{3,})[^\n]*\n.*?\n\1\2[^\n]*$/m) do |block|
            fences << block
            "\u0000FENCE#{fences.size - 1}\u0000"
          end

          # 2) インラインコード `...` を退避
          inlines = []
          content = content.gsub(/`[^`\n]+`/) do |code|
            inlines << code
            "\u0000INLINE#{inlines.size - 1}\u0000"
          end

          # 3) 残りからHTMLコメントを除去
          content = content.gsub(/<!--.*?-->/m, '')

          # 4) インラインコード復元
          content = content.gsub(/\u0000INLINE(\d+)\u0000/) { inlines[Regexp.last_match(1).to_i] }

          # 5) フェンス付きコードブロック復元
          content = content.gsub(/\u0000FENCE(\d+)\u0000/) { fences[Regexp.last_match(1).to_i] }

          context.content = content
          removed_length = original_length - context.content.length
          return unless removed_length.positive?

          Common.log_success("HTMLコメントを削除しました（#{removed_length} 文字）")
        end

        # 加工済みコンテンツを書き戻す
        def write_output!
          FileUtils.mkdir_p(File.dirname(context.output_path))
          File.write(context.output_path, context.content, encoding: 'utf-8')
          Common.log_success('保存が完了しました')
        end
      end
    end
  end
end
