# frozen_string_literal: true

# ================================================================
# Module: HTML後処理オーケストレーター
# ================================================================
# 【役割】
# - 生成されたHTMLファイルの後処理パイプラインを統括
# - 各処理モジュールを Samovar CLI から呼び出し
#
# 【処理の流れ】
# 1. 引数からHTMLファイルを解決
# 2. 各HTMLファイルに対して以下の処理を実行:
#    - <body> タグにファイルタイプクラスを付与
#    - ~~~vs-terminal フェンスを <div class="terminal"><pre> へ復元
#    - 組み込み置換ルール（ReplacementRules）を適用
#    - h2を<article.section-topic>でラップ（テーマに依らず常に）
#    - ページの最上位の section.level1 に role 属性を付与（RoleInjector）
#    - 章末脚注→ページ脚注変換
#    - Prism.js行番号付与
#    - 見出しマーカー/番号スパンの付与
#    - 二重改ページの正規化（PageBreakNormalizer）
#
# 【依存モジュール】
# - BodyClassInjector: <body>タグへのクラス付与
# - TerminalBlockConverter: ~~~vs-terminal フェンス → 端末枠（<div.terminal><pre>）
# - ReplacementRules: 組み込み置換ルール適用（HtmlReplacer エンジン経由）
# - SectionWrapper: h2を<article.section-topic>でラップ
# - RoleInjector: section.level1 にページの種類の role を付与（契約 HTML・HtmlContract::PAGE_ROLES）
# - FootnoteConverter: 章末脚注→ページ脚注変換
# - HeadingProcessor: 見出しマーカー/番号スパンの付与（後で作成）
# - PageBreakNormalizer: 改ページマーカー直後の h2 による二重改ページの正規化
# ================================================================

require 'json'
require 'yaml'
require 'nokogiri'
require_relative 'common'
require_relative 'masking'
require_relative 'post_process/html_parser'
require_relative 'post_process/body_class_injector'
require_relative 'post_process/html_replacer'
require_relative 'post_process/replacement_rules'
require_relative 'post_process/page_break_normalizer'
require_relative 'post_process/section_wrapper'
require_relative 'post_process/role_injector'
require_relative 'post_process/footnote_converter'
require_relative 'post_process/heading_processor'
require_relative 'post_process/terminal_block_converter'
require_relative 'post_process/definition_list_converter'
require_relative 'post_process/vertical_text'
require_relative 'prism_lines'
require_relative 'build/plan'

module VivlioStarter
  module CLI
    # ================================================================
    # Module: PostProcessCommands
    # ----------------------------------------------------------------
    # HTML後処理のThorコマンド群とヘルパーメソッドを提供
    # ================================================================
    module PostProcessCommands
      module_function

      # 変換済みの HTML に後処理をかける（ビルドの各段から呼ぶ）
      #
      # 段の並びは first_pass_steps（全ページに先にかける）と page_steps（1 ページずつ順にかける）の
      # 2 枚の表に書く（v2-architecture-spec.md §3.4。前処理の MarkdownPreprocessor::STEPS と同じ形）。
      # @param entries [Array<TokenResolver::Entry>] Entry オブジェクトの配列
      def execute_post_process(entries)
        entry_map = resolve_entry_map(entries)
        plan = BuildPlan.current
        total_replacements = 0
        count_replacements = ->(count) { total_replacements += count }

        entry_map.each { |html_file, entry| run_post_process_steps(first_pass_steps, html_file, entry, plan) }

        steps = page_steps(count_replacements)
        entry_map.each do |html_file, entry|
          Common.log_action("処理中: #{html_file}")
          run_post_process_steps(steps, html_file, entry, plan)
        end

        Common.log_success("ポスト置換処理完了 (合計: #{total_replacements}個の置換)")
      end
      module_function :execute_post_process

      # 後処理の段の表の 1 行 = [名前, 処理, 失敗したときの扱い, 条件]。
      #   処理 … ->(html_file, entry) { ... }
      #   失敗したときの扱い … nil（例外をそのまま上げてビルドを止める）か
      #     [:error か :warn, 記録の文]（🔴 か 🟡 で記録して次の段へ進む）
      #   条件 … BuildPlan を受ける lambda。nil の段は常に走る
      # **並びの順は意味を持つ。** 順序の理由は、表の行のコメントと各処理のコメントに書く。

      # 全ページに、page_steps より先にかける段
      def first_pass_steps
        [
          [:inject_body_class,       ->(html, entry) { BodyClassInjector.inject_body_class(html, entry) }, nil, nil],
          # HtmlReplacer より前に <pre> 化しておく。以降 <pre> は退避対象となり、
          # 端末の逐語出力に含まれる `---` 等が置換ルール（<hr class="pagebreak">）に食われない。
          [:convert_terminal_blocks, ->(html, _) { TerminalBlockConverter.convert_terminal_blocks!(html) }, nil, nil]
        ]
      end
      module_function :first_pass_steps

      # 1 ページずつ、上から順にかける段
      # @param count_replacements [Proc] 置換ルールの件数を合計へ足す（完了の記録に出す）
      def page_steps(count_replacements)
        [
          [:apply_replacement_rules, ->(html, _) { apply_replacement_rules!(html, count_replacements) }, nil, nil],
          [:wrap_sections,           ->(html, _) { wrap_sections!(html) }, [:error, 'section-topicラップ中にエラー'], nil],
          [:inject_roles,            ->(html, entry) { RoleInjector.inject!(html, entry) }, [:error, 'role 属性の付与中にエラー'], nil],
          [:wrap_sideimage_blocks,   ->(html, _) { wrap_sideimage_blocks!(html) }, [:error, 'sideimage ラップ中にエラー'], nil],
          [:process_image_groups,    ->(html, _) { process_image_groups!(html) }, [:error, 'image-group 処理中にエラー'], nil],
          [:set_pictures_columns,    ->(html, _) { set_pictures_columns!(html) }, [:error, 'pictures 処理中にエラー'], nil],
          [:wrap_img_text_blocks,    ->(html, _) { wrap_img_text_blocks!(html) }, [:error, 'img-text ラップ中にエラー'], nil],
          # `:::{.text-table}`・`:::{.table-text}` の div ができた（組み込み置換ルールの）後に行う
          [:wrap_text_table_blocks,  ->(html, _) { wrap_text_table_blocks!(html) }, [:error, 'text-table ラップ中にエラー'], nil],
          # 全面の挿絵は幅を使わないので、文中の画像の幅を style にする段より前に figure へそろえる
          [:mark_full_page_figures,  ->(html, _) { mark_full_page_figures!(html) }, [:error, '全面の挿絵の処理中にエラー'], nil],
          # sideimage / image-group が img の width を読んで消したあとに行う
          [:apply_inline_image_widths,->(html, _) { apply_inline_image_widths!(html) }, [:error, '文中の画像の幅の反映中にエラー'], nil],
          [:split_kbd_combinations,  ->(html, _) { split_kbd_combinations!(html) }, [:error, 'キーの組み合わせの分割中にエラー'], nil],
          [:mark_url_links,          ->(html, _) { mark_url_links!(html) }, [:error, 'URL のリンクの印付け中にエラー'], nil],
          [:convert_endnotes,        ->(html, _) { convert_endnotes_to_page_footnotes!(html) }, nil, nil],
          [:process_sideimage_footnotes, ->(html, _) { process_sideimage_footnotes!(html) }, [:error, 'sideimage 脚注処理中にエラー'], nil],
          [:renumber_footnotes,      ->(html, _) { renumber_footnotes_by_document_order!(html) }, [:error, '脚注再番号付け中にエラー'], nil],
          # Prism.js 行番号付与（直接呼び出し）
          [:prism_lines,             ->(html, _) { PrismLinesCommands.execute_prism_lines(html) }, nil, nil],
          # 定義リストは VFM が組んだ HTML を受け取ってから <dl> にする。
          # Markdown 段階で HTML 化すると、中のルビ・索引が以降の処理から隠れる
          [:convert_definition_lists, ->(html, _) { DefinitionListConverter.convert!(html) }, [:error, '定義リストの組み立て中にエラー'], nil],
          [:unescape_pipes_in_table_code, ->(html, _) { unescape_pipes_in_table_code!(html) }, nil, nil],
          # ラベル付きのコードを先に包む。mark_code_captions! が `.side-by-side` の 1 列に
          # 包むと、キャプションとコードの間の <!--xref:ID--> が包みの外に残り、ID が付かない
          # （25 章の @ruby-sample の飛び先が無かった）。先に包めばキャプションに code-caption が
          # 付き、mark_code_captions! はその段落を飛ばす
          [:wrap_cross_ref_code_blocks, ->(html, _) { wrap_cross_ref_code_blocks!(html) }, nil, nil],
          [:mark_code_captions,      ->(html, _) { mark_code_captions!(html) }, nil, nil],
          [:mark_strong_headings,    ->(html, _) { mark_strong_headings!(html) }, nil, nil],
          [:mark_inline_image_blocks, ->(html, _) { mark_inline_image_blocks!(html) }, nil, nil],
          # 表の中のコードの折り返しの印（改善案 #161）。<wbr> を足す段より前
          [:fit_table_codes,         ->(html, _) { fit_table_codes!(html) }, nil, nil],
          [:add_line_break_opportunities, ->(html, _) { add_line_break_opportunities!(html) }, nil, nil],
          [:inject_heading_markers,  ->(html, _) { inject_heading_markers!(html) }, [:warn, '見出しメタ付与に失敗'], nil],
          [:inject_heading_number_spans, ->(html, entry) { inject_heading_number_spans!(html, entry) },
           [:warn, '見出し番号スパン構築に失敗'], nil],
          # 縦書きの本の縦中横の自動と括弧の段落の印（novel-vertical-spec.md §5.3・§6.1）。見出しの番号の
          # span（inject_heading_number_spans）の後に行い、見出しの中の数字も包む
          [:mark_vertical_text,      ->(html, _) { VerticalText.mark!(html) }, [:error, '縦書きの印の付与中にエラー'],
           ->(plan) { plan.traits.vertical? }],
          # 最終クリーンアップ: Nokogiri 系のステップが <p><div>...</div></p> の
          # ねじれを正すときに残してしまう空の <p></p> などを除去する。
          [:final_cleanup,           ->(html, _) { final_cleanup!(html, count_replacements) }, nil, nil],
          # 二重改ページの正規化は最後に行う。改ページマーカー（ReplacementRules）と
          # article.section-topic ラップ（SectionWrapper）が揃った DOM でなければ
          # 「マーカーの直後が h2 か」を正しく判定できない（page-break-control-spec §2.1-5）。
          [:normalize_page_breaks,   ->(html, _) { PageBreakNormalizer.normalize!(html) }, [:error, '改ページ正規化中にエラー'], nil]
        ]
      end
      module_function :page_steps

      # 固定レイアウト（絵本）のページの文字にかける段（picture-book-spec.md §2.3）。行内の記法に関わる段だけを
      # page_steps から名前で選ぶ（前処理の FIXED_LAYOUT_STEPS と同じ考え方）。見出し・脚注・図・コードの段は、
      # ページで使えない記法のものなので載せない
      FIXED_LAYOUT_STEPS = %i[apply_replacement_rules mark_url_links add_line_break_opportunities mark_vertical_text
                              final_cleanup].freeze

      # 固定レイアウトのページの文字（build page spreads が VFM に通した HTML）に後処理をかける
      def execute_fixed_layout_post_process(html_file, entry, plan: BuildPlan.current)
        steps = page_steps(->(_count) {}).select { FIXED_LAYOUT_STEPS.include?(it.first) }
        run_post_process_steps(steps, html_file, entry, plan)
      end
      module_function :execute_fixed_layout_post_process

      # 表の段を 1 ページへ上から順にかける
      # @param steps [Array<Array>] first_pass_steps か page_steps
      # @param plan [BuildPlan] 条件の材料
      def run_post_process_steps(steps, html_file, entry, plan)
        steps.each do |_name, handler, on_error, condition|
          next unless condition.nil? || condition.call(plan)

          run_post_process_step(handler, html_file, entry, on_error)
        end
      end
      module_function :run_post_process_steps

      # 1 段を走らせる。失敗したときの扱いがある段は、記録して次の段へ進む
      def run_post_process_step(handler, html_file, entry, on_error)
        return handler.call(html_file, entry) unless on_error

        begin
          handler.call(html_file, entry)
        rescue StandardError => e
          level, label = on_error
          message = "#{html_file}: #{label}: #{e.message}"
          level == :warn ? Common.log_warn(message) : Common.log_error(message)
        end
      end
      module_function :run_post_process_step

      # 組み込みの置換ルールをかけ、件数を合計へ足す
      def apply_replacement_rules!(html_file, count_replacements)
        result = ReplacementRules.apply_builtin!(html_file)
        if result[:changed]
          count_replacements.call(result[:replacements])
          Common.log_success("#{html_file}: #{result[:replacements]}個の置換を反映")
        else
          Common.log_info("#{html_file}: 変更なし")
        end
      end
      module_function :apply_replacement_rules!

      # h2 を article.section-topic で包み、包んだ後に残る空の段落を置換ルールで片付ける
      def wrap_sections!(html_file)
        content_before = File.read(html_file, encoding: 'utf-8')
        content_after  = SectionWrapper.wrap_h2_with_article!(content_before)
        return if content_after == content_before

        File.write(html_file, content_after, encoding: 'utf-8')
        Common.log_success("#{html_file}: h2を<article.section-topic>でラップ")
        result = ReplacementRules.apply_builtin!(html_file)
        Common.log_success("#{html_file}: ラップ後の不要な空段落をクリーンアップ (#{result[:replacements]}件)") if result[:changed]
      end
      module_function :wrap_sections!

      def convert_endnotes_to_page_footnotes!(html_file)
        content = File.read(html_file, encoding: 'utf-8')
        converted = FootnoteConverter.convert_endnotes_to_page_footnotes!(content)
        return if converted == content

        File.write(html_file, converted, encoding: 'utf-8')
        Common.log_success("#{html_file}: 章末脚注をページ脚注に変換")
      end
      module_function :convert_endnotes_to_page_footnotes!

      def inject_heading_markers!(html_file)
        HeadingProcessor.inject_heading_markers!([html_file], max_level: 3)
        Common.log_info("#{html_file}: 見出しメタを付与 (class=data)")
      end
      module_function :inject_heading_markers!

      def inject_heading_number_spans!(html_file, entry)
        HeadingProcessor.inject_heading_number_spans!(html_file, entry)
        Common.log_info("#{html_file}: 見出し番号スパンを構築")
      end
      module_function :inject_heading_number_spans!

      # 最後にもう一度置換ルールをかけ、件数を合計へ足す
      def final_cleanup!(html_file, count_replacements)
        result = ReplacementRules.apply_builtin!(html_file)
        return unless result[:changed]

        count_replacements.call(result[:replacements])
        Common.log_info("#{html_file}: 最終クリーンアップで #{result[:replacements]} 件を整理")
      end
      module_function :final_cleanup!

      # Entry 配列を解決し、HTML パス => Entry の Hash を返す
      # 中間 HTML はワークスペースの html/ に置かれる（P4 §3.4-1）
      # @param entries [Array<TokenResolver::Entry>]
      # @return [Hash{String => TokenResolver::Entry}] HTML パス => Entry のマップ
      def resolve_entry_map(entries)
        raw = Array(entries).compact
        resolver = TokenResolver::Resolver.new

        if raw.empty?
          # 全 HTML ファイルを TokenResolver で解決
          Dir.glob(File.join(Common::BUILD_HTML_DIR, '*.html')).each_with_object({}) do |html_file, map|
            entry = resolver.resolve_file(html_file)
            map[html_file] = entry
          end
        elsif raw.first.respond_to?(:kind)
          # Entry 配列: HTML パスと紐付け
          raw.each_with_object({}) do |entry, map|
            html_file = File.join(Common::BUILD_HTML_DIR, "#{entry.basename}.html")
            map[html_file] = entry
          end
        else
          # basename/パスの場合は TokenResolver で解決
          raw.each_with_object({}) do |bn, map|
            entry = resolver.resolve_file(bn)
            html_file = File.join(Common::BUILD_HTML_DIR, "#{entry.basename}.html")
            map[html_file] = entry
          end
        end
      end
      module_function :resolve_entry_map

      # ================================================================
      # クロスリファレンス用コードブロックのラップ
      # ----------------------------------------------------------------
      # pre_process で挿入した "<!--xref:ID-->" コメントを基準に、
      # 直前の <p>（キャプション）と直後の <pre>（Prism済みコード）を
      # <div id="ID" class="cross-ref-list"> で包みます。
      # 行番号付与 (prism_lines) 後に実行します。
      # ================================================================
      # ================================================================
      # 表のセルのインラインコードの `\|`
      # ----------------------------------------------------------------
      # 表のセルに文字としての `|` を書くときは `\|` とエスケープします。GFM では
      # インラインコードの中でも `|` に戻りますが、VFM はコードの中の `\|` を
      # バックスラッシュごと残します（コードの外は戻す）。表のセルの中のコードに
      # 現れる `\|` はエスケープとしてしか書けないので、ここで `|` に戻します。
      #
      # 前処理で表を Kramdown に描かせる道もありますが、Kramdown は先頭が空白の
      # インラインコード（`` ` * 項目` ``）をコードにしないので、ほかのセルの
      # 見え方が変わります（改善案.md #110）。
      # ================================================================
      def unescape_pipes_in_table_code!(html_file)
        content = File.read(html_file, encoding: 'utf-8')
        return unless content.include?('\\|')

        doc = HtmlParser.parse_html_document(content)
        changed = false

        doc.css('td code, th code').each do |code|
          next if code.ancestors('pre').any?

          code.xpath('.//text()').each do |text|
            next unless text.content.include?('\\|')

            text.content = text.content.gsub('\\|', '|')
            changed = true
          end
        end

        return unless changed

        HtmlParser.save_html_document(html_file, doc)
        Common.log_success("#{html_file}: 表のコードの \\| を | に戻しました")
      end
      module_function :unescape_pipes_in_table_code!

      # ================================================================
      # コードブロックのキャプション判定
      # ----------------------------------------------------------------
      # 「段落全体が <strong> ひとつ」かつ「直後がコードブロック」の <p> に
      # code-caption クラスを付けます。`**設定例**` と書いた行の直後へコードを
      # 置く、原稿でのキャプションの書き方に対応します。
      #
      # かつては CSS の `p:has(+ pre)` が隣接だけで同じ判定をしていましたが、
      # コードを導入するだけの普通の文章まで巻き込んでいました（本書で 403 件が
      # 字下げ・両端揃え・本文書体を失っていた。意図した対象は 16 件）。CSS では
      # 「段落全体が強調か」を表現できない——`:only-child` は要素の子しか見ず、
      # 地の文を含む段落も通してしまう——ため、判定をここへ移しています。
      #
      # 相互参照 ID 付きのキャプションは wrap_cross_ref_code_blocks! が同じ
      # クラスを付けるので、ここで付いていれば重複させずに素通しします。
      #
      # `.side-by-side` の直下では、キャプションとコードを 1 つの <div> に包みます。
      # 左右に並べる囲みは直下の要素を 1 つずつ列にするので、包まないとキャプションと
      # コードが別の列になる（ID 付きは wrap_cross_ref_code_blocks! の <div> で 1 列）。
      # ================================================================
      def mark_code_captions!(html_file)
        content = File.read(html_file, encoding: 'utf-8')
        doc = HtmlParser.parse_html_document(content)
        changed = false

        doc.css('p').each do |paragraph|
          next unless strong_only_paragraph?(paragraph)

          code = paragraph.next_element
          next unless code_block?(code)

          classes = paragraph['class'].to_s.split(/\s+/).reject(&:empty?)
          next if classes.include?('code-caption')

          paragraph['class'] = (classes + ['code-caption']).join(' ')
          wrap_side_by_side_column(paragraph, code)
          changed = true
        end

        return unless changed

        HtmlParser.save_html_document(html_file, doc)
        Common.log_success("#{html_file}: code captions marked")
      end
      module_function :mark_code_captions!

      # `.side-by-side` の直下にあるキャプションとコードを、1 列になるよう <div> で包む
      def wrap_side_by_side_column(caption, code)
        return unless caption.parent&.[]('class').to_s.split.include?('side-by-side')

        column = caption.add_previous_sibling(Nokogiri::XML::Node.new('div', caption.document))
        column.add_child(caption)
        column.add_child(code)
      end
      module_function :wrap_side_by_side_column

      # ================================================================
      # 小見出しとして書かれた段落
      # ----------------------------------------------------------------
      # 段落全体が <strong> ひとつで、直後がコードブロックでないものに
      # strong-heading クラスを付けます。原稿で `**ビルド時の警告**` のように
      # 書かれた行は、文中の強調ではなく小さな見出しとして働いています（本書で
      # 98 件）。本文と同じ大きさで色が違うだけでは前の段落と地続きに見えるので、
      # CSS 側で上に半行あけて塊の始まりを示します。
      #
      # 直後がコードのものは mark_code_captions! が code-caption として扱うため
      # ここでは対象外です（あちらは .code-caption 自身が余白を持つ）。
      # ================================================================
      def mark_strong_headings!(html_file)
        content = File.read(html_file, encoding: 'utf-8')
        doc = HtmlParser.parse_html_document(content)
        changed = false

        doc.css('p').each do |paragraph|
          next unless strong_only_paragraph?(paragraph)
          next if code_block?(paragraph.next_element)

          classes = paragraph['class'].to_s.split(/\s+/).reject(&:empty?)
          next if classes.include?('strong-heading')

          paragraph['class'] = (classes + ['strong-heading']).join(' ')
          changed = true
        end

        return unless changed

        HtmlParser.save_html_document(html_file, doc)
        Common.log_success("#{html_file}: strong headings marked")
      end
      module_function :mark_strong_headings!

      # ================================================================
      # 画像を含む段落の折り返し
      # ----------------------------------------------------------------
      # base/elements.css は段落などに text-wrap: pretty を指定し、最終行が 1〜2 字だけに
      # ならないようにしています。ところが行の中に <img>（インライン数式の画像など）
      # があると、Vivliostyle で組んだときに最終行まで両端揃えになり、「ま　す　。」の
      # ように行いっぱいへ字間が広がります。
      #
      # そのような要素に vs-inline-image クラスを付け、CSS で text-wrap を既定へ
      # 戻します。印を付けるのは、画像から見て一番近い、pretty を指定した要素です。
      # 間に figure や div があれば画像は別の塊なので付けません。
      # ================================================================
      TEXT_WRAP_PRETTY_TAGS = %w[p li dt dd th td figcaption blockquote].freeze
      INLINE_IMAGE_CLASS = 'vs-inline-image'

      def mark_inline_image_blocks!(html_file)
        content = File.read(html_file, encoding: 'utf-8')
        return unless content.include?('<img')

        doc = HtmlParser.parse_html_document(content)
        changed = false

        doc.css('img').each do |img|
          container = img.ancestors.find { TEXT_WRAP_PRETTY_TAGS.include?(it.name) || %w[figure div].include?(it.name) }
          next unless container && TEXT_WRAP_PRETTY_TAGS.include?(container.name)

          classes = container['class'].to_s.split(/\s+/).reject(&:empty?)
          next if classes.include?(INLINE_IMAGE_CLASS)

          container['class'] = (classes + [INLINE_IMAGE_CLASS]).join(' ')
          changed = true
        end

        return unless changed

        HtmlParser.save_html_document(html_file, doc)
        Common.log_info("#{html_file}: 画像を含む段落の折り返しを既定に戻しました")
      end
      module_function :mark_inline_image_blocks!

      # ================================================================
      # 表の中のコードの折り返し
      # ----------------------------------------------------------------
      # table.css は、表の中のコードを英字の語の途中で折らない。その上で、ここで幅を見積もり、
      # コードに二つの印を付ける（CSS ではコードの長さで扱いを分けられないため）。
      #
      # - vs-one-line: 一列目のコードを一行に保つ（PDF のみ）。「書き方｜すること」の表で
      #   `add_option("enemy", :dragon, "ドラ` ／ `ゴン")` と折れないように。ただし一律に
      #   一行にすると、エラーの文言や長いタグを書いた表で、ほかの列が潰れる。そこで、
      #   一行にしてもほかの列の幅が残るコードにだけ付ける。
      # - vs-break-anywhere: どの字のあいだでも折る。語の途中で折らないと、表の列の幅は
      #   折れない語より細くならない。`pneumonoultramicroscopicsilicovolcanoconiosis.rb` の
      #   ような長い語があると、列の最小の幅の合計が版面を越え、表がはみ出す。そのときだけ、
      #   長い語を含むコードを、収まるまで一つずつ、どこでも折れるようにする。
      # ================================================================
      ONE_LINE_CODE_CLASS = 'vs-one-line'
      BREAK_ANYWHERE_CLASS = 'vs-break-anywhere'
      # 版面の幅を導けないときの 1 行の字数（A4 の既定の版面 162mm ÷ 本文の字 3.7mm）
      DEFAULT_LINE_EM = 43.7

      # 列ごとの罫線とセルの左右の余白を、本文の字の幅で見積もった値
      CELL_PADDING_EM = 0.7
      # 半角 1 字の幅（全角 1 字 = 1）。コードは同梱の等幅の書体（半角が全角の 3/5）、地の文は欧文の平均
      CODE_HALF_WIDTH_EM = 0.6
      TEXT_HALF_WIDTH_EM = 0.55
      # 一列目を一行にしても、ほかの列に残したい幅。列が二つ以上あれば分け合う（その列の中身が
      # これより短ければ、中身の長さまで）。二列の表で 8 字にすると「役割」の説明が 4〜5 字ずつ
      # 折れ、表が縦に延びた。三列の表で 16 字ずつにすると、`text-justify: inter-character` の
      # ような短いコードまで `-` の後ろで折れた
      OTHER_COLUMNS_RESERVE_EM = 16.0

      # @param line [Float, nil] 本文の 1 行の字数（全角 1 字 = 1）。省くと判型と字の大きさから求める
      def fit_table_codes!(html_file, line: nil)
        content = File.read(html_file, encoding: 'utf-8')
        return unless content.include?('<table') && content.include?('<code')

        line ||= line_em
        doc = HtmlParser.parse_html_document(content)
        tables = doc.xpath('//table')
        one_line = tables.sum { mark_table_first_column!(it, line) }
        anywhere = tables.sum { release_overflowing_codes!(it, line) }
        return if (one_line + anywhere).zero?

        HtmlParser.save_html_document(html_file, doc)
        Common.log_info("#{html_file}: 表の一列目のコード #{one_line} 個を一行に保ちます") if one_line.positive?
        Common.log_info("#{html_file}: 表からはみ出さないよう、コード #{anywhere} 個をどこでも折れるようにします") if anywhere.positive?
      end
      module_function :fit_table_codes!

      # 一つの表の一列目で、一行にしてもほかの列の幅が残るコードに vs-one-line を付け、付けた数を返す。
      # 列ごとに残すのは、中身の長さと「OTHER_COLUMNS_RESERVE_EM を列の数で分けた幅」の小さいほう。
      # ただし折り返せない語（`frontcover_master.png` など）より細くはできないので、その幅は残す
      def mark_table_first_column!(table, line)
        rows = table.xpath('.//tr[td]')
        mins = Hash.new(0)
        maxes = Hash.new(0)
        rows.each do |row|
          row.xpath('./td').drop(1).each_with_index do |cell, index|
            mins[index] = [mins[index], cell_min_em(cell)].max
            maxes[index] = [maxes[index], cell_max_em(cell)].max
          end
        end
        share = OTHER_COLUMNS_RESERVE_EM / [mins.size, 1].max
        reserves = mins.keys.sum { [mins[it], [maxes[it], share].min].max }
        room = line - (CELL_PADDING_EM * (mins.size + 1)) - reserves
        codes = rows.flat_map { it.xpath('./td[1]//code[not(ancestor::pre)]').to_a }
                    .select { code_width_em(it.text) <= room }
        codes.each { it.add_class(ONE_LINE_CODE_CLASS) }
        codes.size
      end
      module_function :mark_table_first_column!

      # 列の最小の幅の合計が版面を越える表で、折れない語のいちばん長いコードから順に
      # vs-break-anywhere を付け（一行に保つ印は外す）、付けた数を返す。
      # 地の文は td の overflow-wrap: anywhere でどこでも折れるので、1 字として数える
      def release_overflowing_codes!(table, line)
        rows = table.xpath('.//tr[td]')
        codes = rows.flat_map { it.xpath('./td//code[not(ancestor::pre)]').to_a }
        released = 0
        loop do
          columns = rows.map { it.xpath('./td').map { cell_min_em(it, text_anywhere: true) } }
          widths = columns.map(&:size).max.to_i.times.map { |index| columns.filter_map { it[index] }.max }
          break if widths.sum + (CELL_PADDING_EM * widths.size) <= line

          code = codes.reject { it.classes.include?(BREAK_ANYWHERE_CLASS) }.max_by { code_min_em(it) }
          break if code.nil? || code_min_em(code) <= 1.0

          code.remove_class(ONE_LINE_CODE_CLASS)
          code.add_class(BREAK_ANYWHERE_CLASS)
          released += 1
        end
        released
      end
      module_function :release_overflowing_codes!

      # 等幅の書体での見た目の幅（全角 1 字 = 1）
      def code_width_em(text, half: CODE_HALF_WIDTH_EM) = text.each_char.sum { it.bytesize == 1 ? half : 1.0 }
      module_function :code_width_em

      # コードの最小の幅。一行に保つコードは全体、どこでも折れるコードは 1 字
      def code_min_em(code)
        return 1.0 if code.classes.include?(BREAK_ANYWHERE_CLASS)
        return code_width_em(code.text) if code.classes.include?(ONE_LINE_CODE_CLASS)

        longest_unbreakable_em(code.text)
      end
      module_function :code_min_em

      # セルの最小の幅（折り返せない語のいちばん長いもの）。コードと地の文で半角の幅が違うので、
      # 文字列ごとに測る。text_anywhere: true は、地の文がどこでも折れるものとして 1 字で数える
      def cell_min_em(cell, text_anywhere: false)
        cell.xpath('.//text()').map do |text|
          code = text.ancestors('code').first
          if code then code_min_em(code)
          elsif text_anywhere then text.content.strip.empty? ? 0 : 1.0
          else longest_unbreakable_em(text.content, half: TEXT_HALF_WIDTH_EM)
          end
        end.max || 0
      end
      module_function :cell_min_em

      # セルを折り返さないときの幅
      def cell_max_em(cell)
        cell.xpath('.//text()').sum do |text|
          half = text.ancestors('code').empty? ? TEXT_HALF_WIDTH_EM : CODE_HALF_WIDTH_EM
          code_width_em(text.content.gsub(/\s+/, ' '), half:)
        end
      end
      module_function :cell_max_em

      # 折り返せない語のいちばん長い幅。英字は空白と `/`・`-` の後ろで折れ、日本語は字ごとに折れる
      def longest_unbreakable_em(text, half: CODE_HALF_WIDTH_EM)
        pieces = text.split(/\s+/).flat_map { it.split(%r{(?<=[/-])}) }
        pieces.map { |piece| [*piece.scan(/[!-~]+/).map { code_width_em(it, half:) }, piece.ascii_only? ? 0 : 1.0].max || 0 }
              .max || 0
      end
      module_function :longest_unbreakable_em

      # 本文の 1 行の字数（版面の幅 ÷ 本文の字の大きさ）
      def line_em
        @line_em ||= begin
          settings = PreProcessCommands::BookSettingsCss
          page_cfg = settings.build_page_cfg(Common::CONFIG)
          text_mm = settings.text_area_width_mm(page_cfg)
          font_mm = Units.length_to_mm(page_cfg[:base_font_size])
          font_mm&.positive? ? text_mm / font_mm : DEFAULT_LINE_EM
        rescue StandardError
          DEFAULT_LINE_EM
        end
      end
      module_function :line_em

      # ================================================================
      # インラインコードと URL の改行位置
      # ----------------------------------------------------------------
      # 改行の規則（UAX #14）では、`/` の後や `.` の前で行を分けられません。
      # `stylesheets/custom.css` や URL が行末に入りきらないと丸ごと次の行へ送られ、
      # 残った行が両端揃えで字間を大きく広げて組まれます（URL はハイフンの位置で
      # しか分かれず、`vivlio-` で行が切れます）。
      #
      # そこで <wbr>（改行してよい位置。文字ではないのでコピーした文字列は変わらない）を
      # 入れます。
      #   - インラインコードと地の文の URL: `/` の後。ただし `https://` の直後と、
      #     `//` の途中では分けない
      #   - `.` で始まるインラインコード（`.memo`）: コードの先頭
      # コードブロック（pre）と数式の中は触りません。
      # ================================================================
      LINE_BREAK_SKIP_ANCESTORS = %w[pre script style svg math title].freeze
      URL_IN_TEXT = %r{https?://[^\s<>"'（）「」、。]+}

      def add_line_break_opportunities!(html_file)
        content = File.read(html_file, encoding: 'utf-8')
        return unless content.include?('<code') || content.include?('://')

        doc = HtmlParser.parse_html_document(content)
        changed = false

        doc.xpath('//body//text()').each do |text|
          ancestors = text.ancestors.map(&:name)
          next if ancestors.intersect?(LINE_BREAK_SKIP_ANCESTORS)

          positions = if ancestors.include?('code')
                        code_break_positions(text)
                      else
                        url_break_positions(text.content)
                      end
          next if positions.empty?

          insert_wbr!(text, positions)
          changed = true
        end

        return unless changed

        HtmlParser.save_html_document(html_file, doc)
        Common.log_info("#{html_file}: インラインコードと URL に改行してよい位置を入れました")
      end
      module_function :add_line_break_opportunities!

      # インラインコードの文字列で <wbr> を入れる位置（その文字の前に入れる添字）。
      # `.` で始まるコードは先頭にも入れる（`.` の前で改行できない規則を外す）
      def code_break_positions(text)
        string = text.content
        positions = slash_break_positions(string, 0...string.length)
        code = text.ancestors('code').first
        positions.unshift(0) if string.start_with?('.') && code.children.first == text
        positions
      end
      module_function :code_break_positions

      # 地の文に現れる URL の中だけ、`/` の後に入れる
      def url_break_positions(string)
        string.to_enum(:scan, URL_IN_TEXT).flat_map do
          match = Regexp.last_match
          slash_break_positions(string, match.begin(0)...match.end(0))
        end
      end
      module_function :url_break_positions

      # range の中の `/` の後の位置。次の字が無い・次も `/`・`://` の直後のものは除く
      def slash_break_positions(string, range)
        range.filter_map do |index|
          next unless string[index] == '/'

          following = string[index + 1]
          next if following.nil? || following == '/' || index + 1 >= range.end
          next if index >= 2 && string[index - 1] == '/' && string[index - 2] == ':'

          index + 1
        end
      end
      module_function :slash_break_positions

      # テキストノードを positions の位置で分け、その前に <wbr> を挟む。
      # 最後の切れ目より後ろは元のテキストノードに残す
      def insert_wbr!(text, positions)
        string = text.content
        previous = 0
        positions.uniq.sort.each do |cut|
          text.add_previous_sibling(Nokogiri::XML::Text.new(string[previous...cut], text.document)) if cut > previous
          text.add_previous_sibling(Nokogiri::XML::Node.new('wbr', text.document))
          previous = cut
        end
        text.content = string[previous..]
      end
      module_function :insert_wbr!

      # 段落の中身が <strong> ひとつだけか。空白のみのテキストノードは無視する。
      # 「これは<strong>重要</strong>な設定です」のような地の文つきの段落は false。
      def strong_only_paragraph?(paragraph)
        children = paragraph.children.reject { it.text? && it.text.strip.empty? }
        children.size == 1 && children.first.name == 'strong'
      end
      module_function :strong_only_paragraph?

      # <pre> 単体、または language- クラスを持つ <figure>（コード）か。
      # 画像の <figure> を巻き込まないためクラスまで見る。
      def code_block?(node)
        return false unless node

        node.name == 'pre' ||
          (node.name == 'figure' && node['class'].to_s.include?('language-'))
      end
      module_function :code_block?

      def wrap_cross_ref_code_blocks!(html_file)
        content = File.read(html_file, encoding: 'utf-8')
        doc = HtmlParser.parse_html_document(content)
        changed = false

        # <!--xref:ID--> コメントを基準にラップ
        doc.xpath('//comment()').each do |comment|
          text = comment.text.to_s.strip
          next unless text.start_with?('xref:')

          id = text.sub(/\Axref:/, '')
          next if id.empty?

          caption = comment.previous_element
          block = comment.next_element

          next unless caption&.name == 'p'
          next unless block

          # 直後が <pre> 単体、または <figure> 内に <pre> を含むパターンの両方に対応
          if block.name == 'pre'
            code_container = block
          elsif block.name == 'figure' && block.at_css('pre')
            code_container = block
          else
            next
          end

          # キャプションに code-caption クラスを付与（既存クラスは保持）
          existing_classes = caption['class'].to_s.split(/\s+/).reject(&:empty?)
          unless existing_classes.include?('code-caption')
            caption['class'] = (existing_classes + ['code-caption']).uniq.join(' ')
          end

          wrapper = Nokogiri::XML::Node.new('div', doc)
          wrapper['id'] = id
          wrapper['class'] = 'cross-ref-list'

          # wrapper を caption の直前に挿入し、caption とコードブロック要素を移動
          caption.add_previous_sibling(wrapper)
          wrapper.add_child(caption)
          wrapper.add_child(code_container)

          # マーカーコメントは削除
          comment.remove

          changed = true
        end

        return unless changed

        HtmlParser.save_html_document(html_file, doc)
        Common.log_success("#{html_file}: cross-ref list code blocks wrapped")
      end
      module_function :wrap_cross_ref_code_blocks!

      # ================================================================
      # sideimage コンテナ内テキストのラップ
      # ----------------------------------------------------------------
      # Vivliostyle/VFM が出力する
      #   <div class="sideimage-right">
      #     <figure>…</figure>本文テキスト…
      #   </div>
      # のような構造では、figure 以外がテキストノードとなり
      # CSS Grid の .sideimage-right > :not(figure) セレクタでは拾えない。
      # そこで、figure 以外の子ノードを <div class="sideimage-body"> で
      # まとめて包み、常に
      #   <div class="sideimage-right">
      #     <figure>…</figure>
      #     <div class="sideimage-body">本文…</div>
      #   </div>
      # という 2 要素構造に正規化する。
      # ================================================================
      def wrap_sideimage_blocks!(html_file)
        content = File.read(html_file, encoding: 'utf-8')
        doc = HtmlParser.parse_html_document(content)
        changed = false

        doc.css('div.sideimage-right, div.sideimage-left, div.sideimage').each do |container|
          # ファイル名付きのコードブロックも <figure> なので、コードを含まない figure を画像とする
          figure = container.css('> figure').find { !it.at_css('pre') }
          next unless figure

          # 画像幅指定（width=50% など）から列比率を推定し、CSS変数として埋め込む
          if (fraction = extract_sideimage_width_fraction(figure))
            text_fr = (1.0 - fraction).round(3)
            img_fr  = fraction.round(3)

            existing_style = container['style'].to_s
            # 既存の sideimage 用変数定義を一度取り除く
            cleaned_style = existing_style
                            .gsub(/--sideimage-text-fr:[^;]+;?/, '')
                            .gsub(/--sideimage-img-fr:[^;]+;?/, '')
                            .strip

            var_style = "--sideimage-text-fr: #{text_fr}fr; --sideimage-img-fr: #{img_fr}fr"

            container['style'] = if cleaned_style.empty?
                                   var_style
                                 else
                                   "#{cleaned_style.chomp(';')}; #{var_style}"
                                 end

            normalize_sideimage_figure_width!(figure)

            changed = true
          end

          children = container.children

          body_nodes = children.reject do |node|
            node == figure || (node.text? && node.text.strip.empty?)
          end

          # すでに sideimage-body がひとつだけある場合は何もしない
          if body_nodes.size == 1 && body_nodes.first.element? &&
             body_nodes.first['class'].to_s.split.include?('sideimage-body')
            next
          end

          next if body_nodes.empty?

          body_wrapper = Nokogiri::XML::Node.new('div', doc)
          body_wrapper['class'] = 'sideimage-body'

          first_body = body_nodes.first
          first_body.add_previous_sibling(body_wrapper)

          body_nodes.each do |node|
            body_wrapper.add_child(node)
          end

          changed = true
        end

        # sideimage-body 内に残っているバッククォート付きコードを <code> 要素に変換。
        # 変換するのは地の文だけで、コードブロックとインラインコードの中は書いたとおりに残す
        # （Markdown の書き方を示すコードの `…` や [テキスト](URL) が組み替えられていた）。
        doc.css('div.sideimage-body').each do |body|
          body.traverse do |node|
            next unless node.text?
            next if node.ancestors('pre, code').any?

            text = node.text
            next unless text.include?('`')

            segments = text.split(/(`[^`]*`)/)
            next if segments.length == 1

            # 元のテキストノードの直前に、新しいノードを順番に挿入していく
            segments.each do |seg|
              if seg.start_with?('`') && seg.end_with?('`') && seg.length >= 2
                inner = seg[1..-2]
                code = Nokogiri::XML::Node.new('code', doc)
                code.content = inner
                node.add_previous_sibling(code)
              else
                node.add_previous_sibling(Nokogiri::XML::Text.new(seg, doc))
              end
            end

            # 役目を終えた元のテキストノードは削除する
            node.remove
            changed = true
          end

          # sideimage-body 内のマークダウンリンクを <a> タグに変換
          # [テキスト](URL) → <a href="URL">テキスト</a>
          # 脚注参照 [^urlN] は一旦そのまま残す（後で process_sideimage_footnotes! で処理）
          body.traverse do |node|
            next unless node.text?
            next if node.ancestors('pre, code').any?

            text = node.text
            next unless text.match?(/\[.+?\]\(.+?\)/)

            # マークダウンリンクと脚注参照を分割（脚注参照は後で処理するので残す）。
            # URL の中で対になった括弧（`…_(2008).jpg`）は URL に含める
            pattern = /(\[[^\]]+\]\(#{Masking::LINK_DESTINATION}\))/
            segments = text.split(pattern)
            next if segments.length == 1

            segments.each do |seg|
              if (m = seg.match(/^\[([^\]]+)\]\((#{Masking::LINK_DESTINATION})\)$/))
                # マークダウンリンク: [text](url) → <a>text</a>
                link_text = m[1]
                link_url = m[2]
                anchor = Nokogiri::XML::Node.new('a', doc)
                anchor['href'] = link_url
                anchor.content = link_text
                node.add_previous_sibling(anchor)
              else
                # 通常テキスト（脚注参照 [^urlN] も含む）
                node.add_previous_sibling(Nokogiri::XML::Text.new(seg, doc))
              end
            end

            node.remove
            changed = true
          end
        end

        return unless changed

        HtmlParser.save_html_document(html_file, doc)
        Common.log_success("#{html_file}: sideimage コンテナを正規化しました")
      end
      module_function :wrap_sideimage_blocks!

      # ================================================================
      # image-group コンテナの列比率設定
      # ----------------------------------------------------------------
      # VFM が出力する
      #   <div class="image-group">
      #     <figure><img width="30%">...</figure>
      #     <figure><img>...</figure>
      #   </div>
      # のような構造で、先頭画像の width 指定を検出し、
      # CSS 変数 --image-group-col1, --image-group-col2 として
      # コンテナの style 属性に埋め込む。
      # ================================================================
      def process_image_groups!(html_file)
        content = File.read(html_file, encoding: 'utf-8')
        doc = HtmlParser.parse_html_document(content)
        changed = false

        doc.css('div.image-group').each do |container|
          # 先頭の figure または img を取得
          first_figure = container.at_css('> figure')
          first_img = first_figure&.at_css('img') || container.at_css('> img')

          next unless first_img || first_figure

          # 先頭画像の width 指定を取得
          fraction = extract_image_group_width_fraction(first_figure, first_img)
          next unless fraction

          col1_fr = fraction.round(3)
          col2_fr = (1.0 - fraction).round(3)

          existing_style = container['style'].to_s
          # 既存の image-group 用変数定義を一度取り除く
          cleaned_style = existing_style
                          .gsub(/--image-group-col1:[^;]+;?/, '')
                          .gsub(/--image-group-col2:[^;]+;?/, '')
                          .strip

          var_style = "--image-group-col1: #{col1_fr}fr; --image-group-col2: #{col2_fr}fr"

          container['style'] = if cleaned_style.empty?
                                 var_style
                               else
                                 "#{cleaned_style.chomp(';')}; #{var_style}"
                               end

          # 画像側の width 指定を削除（グリッド列幅で制御）
          normalize_image_group_width!(first_figure, first_img)

          changed = true
        end

        return unless changed

        HtmlParser.save_html_document(html_file, doc)
        Common.log_success("#{html_file}: image-group コンテナの列比率を設定しました")
      end
      module_function :process_image_groups!

      # ================================================================
      # pictures コンテナの列数設定
      # ----------------------------------------------------------------
      # 写真グリッドの各画像は「全部を 1 行に並べたときの幅」で組む（parts/layout.css）。
      # その幅は画像の数で決まるので、数を CSS 変数 --pictures-columns としてコンテナの
      # style 属性に入れる。画像の幅を伸ばして行を埋める組み方は、次の行に 1 枚だけ回った
      # 画像が版面より高くなって紙面から消えたため使わない。
      # ================================================================
      def set_pictures_columns!(html_file)
        content = File.read(html_file, encoding: 'utf-8')
        doc = HtmlParser.parse_html_document(content)
        changed = false

        doc.css('div.pictures').each do |container|
          count = container.element_children.count { %w[figure img].include?(it.name) }
          next if count.zero?

          cleaned_style = container['style'].to_s.gsub(/--pictures-columns:[^;]+;?/, '').strip
          var_style = "--pictures-columns: #{count}"
          container['style'] = cleaned_style.empty? ? var_style : "#{cleaned_style.chomp(';')}; #{var_style}"
          changed = true
        end

        return unless changed

        HtmlParser.save_html_document(html_file, doc)
        Common.log_success("#{html_file}: pictures コンテナの列数を設定しました")
      end
      module_function :set_pictures_columns!

      # ================================================================
      # img-text / text-img 系コンテナの正規化
      # ----------------------------------------------------------------
      # VFM が出力する
      #   <div class="text2-img">
      #     テキスト…<span class="math inline">…</span>…
      #     <figure><img …></figure>
      #   </div>
      # のような構造では、テキストノードや <span> が独立したグリッドセルに
      # なり、レイアウトが崩れる。figure 以外の子ノードを
      # <div class="img-text-body"> でまとめて包み、常に
      #   <div class="text2-img">
      #     <div class="img-text-body">テキスト…</div>
      #     <figure>…</figure>
      #   </div>
      # という 2 要素構造に正規化する。
      #
      # 画像の列へ置くのは、コードを含まない figure。ファイル名を付けたコードブロック
      # （```yaml:config/book.yml）も VFM は <figure class="language-yaml"> で出力するので、
      # 最初の figure を画像とみなすと、本文の中のコードが画像の列へ押し出され、
      # 画像が本文の列の幅で大きく組まれる。
      # ================================================================
      def wrap_img_text_blocks!(html_file)
        content = File.read(html_file, encoding: 'utf-8')
        doc = HtmlParser.parse_html_document(content)
        changed = false

        selectors = %w[img-text img-text2 img-text3 text-img text2-img text3-img]
        css_selector = selectors.map { "div.#{it}" }.join(', ')

        doc.css(css_selector).each do |container|
          figure = container.css('> figure').find { !it.at_css('pre') }
          next unless figure

          children = container.children
          body_nodes = children.reject do |node|
            node == figure || (node.text? && node.text.strip.empty?)
          end

          # 既に img-text-body でラップ済みならスキップ
          if body_nodes.size == 1 && body_nodes.first.element? &&
             body_nodes.first['class'].to_s.include?('img-text-body')
            next
          end

          next if body_nodes.empty?

          body_wrapper = Nokogiri::XML::Node.new('div', doc)
          body_wrapper['class'] = 'img-text-body'

          first_body = body_nodes.first
          first_body.add_previous_sibling(body_wrapper)
          body_nodes.each { body_wrapper.add_child(it) }

          changed = true
        end

        return unless changed

        HtmlParser.save_html_document(html_file, doc)
        Common.log_success("#{html_file}: img-text コンテナを正規化しました")
      end
      module_function :wrap_img_text_blocks!

      # ================================================================
      # text-table / table-text コンテナの正規化（text-table-spec.md §2.1・§13）
      # ----------------------------------------------------------------
      # `:::{.text-table}` は本文を左、表を右に、`:::{.table-text}` は表を左、本文を右に並べる。
      # VFM は中身をそのまま並べるので、
      #   <div class="text-table"><p>本文</p><p>本文</p><p><strong>キャプション</strong></p><table>…</table></div>
      # のままでは、flex の列が子の数だけできる（本文が 2 段落なら 3 列）。表の側（キャプションと
      # 表、またはラベル付きの div.cross-ref-table）と、それ以外（本文）をそれぞれ包み、
      #   <div class="text-table">
      #     <div class="text-table-body">本文…</div>
      #     <div class="text-table-table">キャプション・表</div>
      #   </div>
      # の 2 列にする（table-text は table-text-table を先、table-text-body を後）。原稿の順ではなく
      # 記法の順に並べ直すので、EPUB・Kindle で縦に積んだときも、text-table は本文から、
      # table-text は表から読める（display: block では CSS の order が効かない）。
      # 表が無ければ包まない（本文だけが全幅で組まれる）。表が二つ以上あれば最初の表だけを表の側へ置き、
      # 残りは本文の側に入る。どちらも preflight と build が 🟡 で知らせる（TextTableCheck）。
      # ================================================================

      # 表と本文を並べる囲みのクラスと、左の列に置く側
      TABLE_BESIDE_TEXT = { 'text-table' => :body, 'table-text' => :table }.freeze

      def wrap_text_table_blocks!(html_file)
        content = File.read(html_file, encoding: 'utf-8')
        doc = HtmlParser.parse_html_document(content)
        wrapped = TABLE_BESIDE_TEXT.sum do |klass, left|
          doc.css("div.#{klass}").count { wrap_text_table(it, klass, left) }
        end
        return if wrapped.zero?

        HtmlParser.save_html_document(html_file, doc)
        Common.log_success("#{html_file}: text-table / table-text コンテナを正規化しました")
      end
      module_function :wrap_text_table_blocks!

      # 1 つの囲みを、本文の列（"#{klass}-body"）と表の列（"#{klass}-table"）に包む。
      # left が :table なら表の列を先（左）に置く。包んだら true
      def wrap_text_table(container, klass, left)
        return false if container.at_css("> div.#{klass}-table")

        table_side = text_table_side(container)
        return false if table_side.empty?

        body_nodes = container.children.reject { table_side.include?(it) || (it.text? && it.text.strip.empty?) }
        body = Nokogiri::XML::Node.new('div', container.document).tap { it['class'] = "#{klass}-body" }
        table = Nokogiri::XML::Node.new('div', container.document).tap { it['class'] = "#{klass}-table" }
        container.children.each(&:unlink)
        body_nodes.each { body.add_child(it) }
        table_side.each { table.add_child(it) }
        (left == :table ? [table, body] : [body, table]).each { container.add_child(it) }
        true
      end
      module_function :wrap_text_table

      # 表の列へ置くノード。最初の表（ラベル付きなら div.cross-ref-table ごと）と、
      # 表の直前にある太字だけの段落（キャプション）
      def text_table_side(container)
        first = container.element_children.find do |node|
          node.name == 'table' || node['class'].to_s.split.include?('cross-ref-table')
        end
        return [] unless first
        return [first] unless first.name == 'table'

        caption = first.previous_element
        caption&.name == 'p' && strong_only_paragraph?(caption) ? [caption, first] : [first]
      end
      module_function :text_table_side

      # ================================================================
      # 文中の画像の幅を効かせる（改善案.md #53）
      # ================================================================
      # 段落・箇条書き・表の中に置いた画像の `{width=10%}` は、VFM が <img width="10%"> と
      # 出す。HTML の width 属性が取るのは整数（px）だけなので、Vivliostyle は 10% も 2em も
      # 幅として扱わず、画像は元の大きさ（最大で本文幅）のまま組まれて行を押し広げる。
      # そこで style の width へ移す。整数だけの値は、HTML の意味どおり px とみなす。
      #
      # 単独で置いた画像は前処理が <figure style="width: …"> に組むので、figure の中は見ない。
      def apply_inline_image_widths!(html_file)
        doc = HtmlParser.parse_html_document(File.read(html_file, encoding: 'utf-8'))
        images = doc.css('img[width]').reject { it.ancestors('figure').any? }
        return if images.empty?

        images.each do |img|
          width = img.remove_attribute('width').value.strip
          width = "#{width}px" if width.match?(/\A\d+\z/)
          img['style'] = ["width: #{width}", img['style']].compact.reject(&:empty?).join('; ')
        end

        HtmlParser.save_html_document(html_file, doc)
      end
      module_function :apply_inline_image_widths!

      # ================================================================
      # 全面の挿絵（`![題](x.png){.full-page}`・novel-vertical-spec.md §5.2）
      # ================================================================
      # VFM は `{.full-page}` を img の class にし、説明文があれば figure と figcaption で包み、
      # 無ければ段落の中に置く。どちらも、契約 HTML の `figure.vs-full-page` に 1 枚の img だけを
      # 入れた形にそろえる。キャプションは出さない（説明文は img の alt に残る）。1 ページを使う図なので、
      # 著者の書いた幅（`width=50%`）は使わない。段落の中でほかの字と並んだ img は、行の中の画像の
      # ままにする（1 ページを使えない）。
      FULL_PAGE_SOURCE_CLASS = 'full-page'
      FULL_PAGE_CLASS = 'vs-full-page'

      def mark_full_page_figures!(html_file)
        content = File.read(html_file, encoding: 'utf-8')
        return unless content.include?(FULL_PAGE_SOURCE_CLASS)

        doc = HtmlParser.parse_html_document(content)
        images = doc.css("img.#{FULL_PAGE_SOURCE_CLASS}, figure.#{FULL_PAGE_SOURCE_CLASS} > img")
        changed = images.count { full_page_figure!(it) }
        HtmlParser.save_html_document(html_file, doc) if changed.positive?
      end
      module_function :mark_full_page_figures!

      # img を包む figure（無ければ段落を置き換えて作る）を figure.vs-full-page にする。
      # @return [Boolean] 置き換えたか
      def full_page_figure!(img)
        holder = img.parent
        return false unless %w[figure p].include?(holder.name)
        return false if holder.name == 'p' && holder.children.any? { it != img && !(it.text? && it.text.strip.empty?) }

        figure = holder.name == 'figure' ? holder : holder.replace(img.document.create_element('figure'))
        figure.children.each { it.unlink unless it == img }
        figure.add_child(img) unless img.parent == figure
        figure.remove_attribute('style')
        figure['class'] = ((figure['class'].to_s.split - [FULL_PAGE_SOURCE_CLASS]) | [FULL_PAGE_CLASS]).join(' ')
        img['class'] = (img['class'].to_s.split - [FULL_PAGE_SOURCE_CLASS]).join(' ')
        img.remove_attribute('class') if img['class'].empty?
        %w[width height style].each { img.remove_attribute(it) }
        true
      end
      module_function :full_page_figure!

      # ================================================================
      # 組み合わせのキーを 1 つずつのキーキャップに分ける（改善案.md #9）
      # ================================================================
      # `<kbd>Ctrl + S</kbd>` を `<kbd>Ctrl</kbd> + <kbd>S</kbd>` と同じに組む。キーごとに
      # `<kbd>` を閉じて開き直すのは入力が煩雑なので、ひとまとめに書けるようにする。
      # 〘 〙 は置換規則で先に `<kbd>` になっているので、`〘Ctrl + S〙` も同じく分かれる。
      #
      # `+` の前後の空白は著者の書いたとおりに残す。区切りとみなす `+` は、前後を空白で
      # 挟んだものか、前後が空白以外の文字に接したものだけ。`<kbd>+</kbd>`（`+` のキー
      # そのもの）や `Ctrl + +`・`Ctrl++`（`+` のキーとの組み合わせ）は、最後の `+` をキーとして残す。
      KBD_SEPARATOR = /(\s+\+\s+|(?<=[^\s+])\+(?=\S))/

      def split_kbd_combinations!(html_file)
        doc = HtmlParser.parse_html_document(File.read(html_file, encoding: 'utf-8'))
        combinations = doc.css('kbd').select { it.element_children.empty? && it.text.match?(KBD_SEPARATOR) }
        return if combinations.empty?

        combinations.each do |kbd|
          parts = kbd.text.split(KBD_SEPARATOR)
          html = parts.each_slice(2).map do |key, separator|
            kbd.dup.tap { it.content = key }.to_html + separator.to_s
          end
          kbd.replace(Nokogiri::HTML::DocumentFragment.new(doc, html.join))
        end

        HtmlParser.save_html_document(html_file, doc)
      end
      module_function :split_kbd_combinations!

      # ================================================================
      # 文字が URL そのもののリンクに印を付ける（改善案.md #192）
      # ================================================================
      # 図の横の本文などの狭い列では、URL がまるごと次の行へ送られ、前の行の字間が開く。
      # parts/layout.css が狭い列の中の a.vs-url にだけ URL の途中での改行を許す。
      # 印は、紙面に URL がそのまま出るリンク（自動リンク `<https://…>` や `[https://…](https://…)`）
      # だけに付ける。`[Vivliostyle](https://…)` のような語のリンクにまで途中の改行を許すと、
      # 行の終わりで語が「Vivlio」「style」と割れる。
      URL_TEXT = %r{\Ahttps?://\S+\z}

      def mark_url_links!(html_file)
        doc = HtmlParser.parse_html_document(File.read(html_file, encoding: 'utf-8'))
        url_links = doc.css('a[href]').select { it.text.strip.match?(URL_TEXT) }
        return if url_links.empty?

        url_links.each { it.add_class('vs-url') }
        HtmlParser.save_html_document(html_file, doc)
      end
      module_function :mark_url_links!

      # image-group 内の先頭画像から width 指定（%）を取り出し、
      # 0.0〜1.0 の範囲の比率として返す
      def extract_image_group_width_fraction(figure, img)
        width_attr = ''
        width_attr = figure['width'].to_s if figure
        width_attr = img['width'].to_s if width_attr.empty? && img

        if (m = width_attr.match(/([0-9]+(?:\.[0-9]+)?)\s*%/))
          return sanitize_image_group_fraction(m[1].to_f / 100.0)
        end

        style_sources = []
        style_sources << figure['style'].to_s if figure
        style_sources << img['style'].to_s if img

        style_sources.compact.each do |style|
          if (m = style.match(/width\s*:\s*([0-9]+(?:\.[0-9]+)?)\s*%/))
            return sanitize_image_group_fraction(m[1].to_f / 100.0)
          end
        end

        nil
      end
      module_function :extract_image_group_width_fraction

      # パーセンテージから得た比率を安全な範囲に丸める
      def sanitize_image_group_fraction(raw)
        return nil unless raw.positive?

        # 極端な比率を避けるため、5%〜95% にクランプ
        raw.clamp(0.05, 0.95)
      end
      module_function :sanitize_image_group_fraction

      # 列幅でレイアウトを制御するため、figure/img 側の width 指定は取り除く
      def normalize_image_group_width!(figure, img)
        [figure, img].compact.each do |node|
          node.remove_attribute('width')

          style = node['style'].to_s
          next if style.empty?

          cleaned = style.gsub(/width\s*:\s*[^;]+;?/, '').strip
          if cleaned.empty?
            node.remove_attribute('style')
          else
            node['style'] = cleaned
          end
        end
      end
      module_function :normalize_image_group_width!

      # ================================================================
      # sideimage 内の脚注参照を処理
      # ----------------------------------------------------------------
      # Step 4 で page-footnote-print が生成された後に呼び出され、
      # sideimage-body 内の [^urlN] を <sup><a href="#fnN">N</a></sup> に変換する。
      # 印刷読者のために、リンクのURLを脚注として表示する。
      # ================================================================
      def process_sideimage_footnotes!(html_file)
        content = File.read(html_file, encoding: 'utf-8')
        doc = HtmlParser.parse_html_document(content)

        changed = false

        # URLと脚注 aside のマッピングを構築
        url_to_footnote = {}
        doc.css('aside.page-footnote-print').each do |aside|
          next unless aside['data-footnote-number']

          link = aside.at_css('a')
          url_to_footnote[link['href']] = aside if link && link['href']
        end

        return if url_to_footnote.empty?

        # sideimage-body 内の <a> タグの直後にある [^urlN] を処理
        doc.css('div.sideimage-body').each do |body|
          body.css('a').each do |link_elem|
            next_node = link_elem.next_sibling
            next unless next_node&.text?

            text = next_node.text
            # [^urlN] または [^N] パターンを検出
            next unless text.match?(/^\s*\[\^(?:url)?\d+\]/)

            # リンクのURLから対応する脚注 aside を取得
            target_url = link_elem['href']
            footnote_aside = url_to_footnote[target_url]

            if footnote_aside
              fn_num = footnote_aside['data-footnote-number']
              # 脚注参照をスーパースクリプトリンクに置換
              modified = text.sub(/^\s*\[\^(?:url)?\d+\]/, '')

              # スーパースクリプトリンクを生成
              sup = Nokogiri::XML::Node.new('sup', doc)
              anchor = Nokogiri::XML::Node.new('a', doc)
              anchor['href'] = "#fn#{fn_num}"
              anchor['class'] = 'footnote-ref'
              anchor['role'] = 'doc-noteref'
              anchor.content = fn_num
              sup.add_child(anchor)

              # <a>タグの直後にスーパースクリプトを挿入
              link_elem.add_next_sibling(sup)

              # 参照リンクの解決先となる隠しインライン脚注を直後に挿入する
              # （解決先が aside 自体だと Vivliostyle が脚注を重複描画するため）
              inline_span = FootnoteConverter.build_inline_footnote_node(
                doc, "fn#{fn_num}", footnote_aside.inner_html
              )
              sup.add_next_sibling(inline_span)

              # 脚注フロートは挿入した span が担う。控えの aside にも印を付けないと
              # CSS（aside.page-footnote[data-footnote-anchored] の非表示）が効かず、
              # 同じ脚注がページ下部へ二重に降りる。FootnoteConverter が自前で
              # span を挿すときに anchored: true を渡しているのと同じ意味付け。
              footnote_aside['data-footnote-anchored'] = '1'

              # 残りのテキストを更新
              if modified.strip.empty?
                next_node.remove
              else
                next_node.content = modified
              end

            else
              # 対応する脚注が見つからない場合は参照を削除
              cleaned = text.gsub(/\s*\[\^(?:url)?\d+\]/, '')
              if cleaned.empty?
                next_node.remove
              else
                next_node.content = cleaned
              end
            end
            changed = true
          end
        end

        return unless changed

        HtmlParser.save_html_document(html_file, doc)
        Common.log_success("#{html_file}: sideimage 脚注参照を変換しました")
      end
      module_function :process_sideimage_footnotes!

      # ================================================================
      # 脚注をドキュメント出現順に再番号付け
      # ----------------------------------------------------------------
      # sideimage 内の脚注と本文の脚注が混在する場合、処理順序により
      # 番号が出現順にならないことがある。この関数で修正する。
      # ================================================================
      def renumber_footnotes_by_document_order!(html_file)
        content = File.read(html_file, encoding: 'utf-8')
        doc = HtmlParser.parse_html_document(content)

        footnote_refs = collect_footnote_refs(doc)
        return if footnote_refs.empty?

        renumber_map = build_renumber_map(footnote_refs)

        if needs_renumbering?(renumber_map)
          update_footnote_refs(footnote_refs, renumber_map)
          update_footnote_definitions(doc, renumber_map)
          sort_footnotes_in_sections(doc)
        end

        # footnote-anchor span は再番号付けの有無に関わらず常に削除する
        remove_footnote_anchors(doc)

        # body 直下の aside.page-footnote-print を参照の近くに移動する
        move_body_asides_near_references!(doc)

        HtmlParser.save_html_document(html_file, doc)
        Common.log_success("#{html_file}: 脚注を出現順に再番号付けしました")
      end
      module_function :renumber_footnotes_by_document_order!

      def collect_footnote_refs(doc)
        refs = []
        doc.traverse do |node|
          next unless node.element?
          next unless node.name == 'a' && node['class']&.include?('footnote-ref') && node['href']&.start_with?('#fn')

          parent = node.parent
          next if parent&.name == 'span' && parent['class']&.include?('footnote-anchor')

          refs << node
        end
        refs
      end
      module_function :collect_footnote_refs

      # 番号は脚注ごとに、初めて参照された順で振る。同じ脚注ラベルを複数回
      # 参照すると同じ href が並ぶので、参照ごとに数えると番号が進んでしまい、
      # 存在しない #fnN を指す参照ができる。
      # @return [Hash<String, Integer>] 旧脚注ID => 新しい番号
      def build_renumber_map(footnote_refs)
        footnote_refs.map { it['href'].delete_prefix('#') }.uniq.each.with_index(1).to_h
      end
      module_function :build_renumber_map

      def needs_renumbering?(renumber_map)
        renumber_map.any? { |old_id, new_num| old_id.sub('fn', '').to_i != new_num }
      end
      module_function :needs_renumbering?

      # 同じ脚注への 2 回目以降の参照は、id を VFM と同じ fnrefN-K の形にして
      # 重複を避ける（番号と href は 1 回目と同じ）。
      def update_footnote_refs(footnote_refs, renumber_map)
        repeats = Hash.new(0)
        footnote_refs.each do |ref|
          new_number = renumber_map.fetch(ref['href'].delete_prefix('#'))
          repeat = repeats[new_number]
          repeats[new_number] += 1

          ref['href'] = "#fn#{new_number}"
          ref['id'] = repeat.zero? ? "fnref#{new_number}" : "fnref#{new_number}-#{repeat}" if ref['id']
          update_footnote_ref_text(ref, new_number)
        end
      end
      module_function :update_footnote_refs

      def update_footnote_ref_text(ref, new_number)
        if ref.parent&.name == 'sup'
          ref.content = new_number.to_s
        elsif ref.at_css('sup')
          ref.at_css('sup').content = new_number.to_s
        else
          ref.content = new_number.to_s
        end
      end
      module_function :update_footnote_ref_text

      def update_footnote_definitions(doc, renumber_map)
        # IDの衝突を避けるため、2段階で更新する
        # Phase 1: 全定義を一時ID（tmp_fnN）に変更
        # ※ update_footnote_refs が先に fnref ID を更新済みのため fnref は対象外
        renumber_map.each_key do |old_fn_id|
          tmp_id = "tmp_#{old_fn_id}"
          doc.at_css("aside##{old_fn_id}")&.tap { |n| n['id'] = tmp_id }
          doc.at_css("span##{old_fn_id}")&.tap { |n| n['id'] = tmp_id }
        end
        # Phase 2: 一時IDから最終IDへ変更
        renumber_map.each do |old_fn_id, new_number|
          tmp_id = "tmp_#{old_fn_id}"
          update_aside_footnote(doc, tmp_id, new_number)
          update_inline_footnote(doc, tmp_id, new_number)
        end
      end
      module_function :update_footnote_definitions

      def update_aside_footnote(doc, old_fn_id, new_number)
        aside = doc.at_css("aside##{old_fn_id}")
        return unless aside

        aside['id'] = "fn#{new_number}"
        aside['data-footnote-number'] = new_number.to_s
      end
      module_function :update_aside_footnote

      # 脚注番号は data-footnote-number から ::before で描かれる（parts/footnote.css）。
      # PDF で脚注本体を担うのは参照直後の span なので、id だけ振り直して番号を
      # 据え置くと、本体には再番号付け前の番号が出たままになる。
      # aside 側（update_aside_footnote）と同じく両方を更新する。
      def update_inline_footnote(doc, old_fn_id, new_number)
        inline = doc.at_css("span##{old_fn_id}")
        return unless inline

        inline['id'] = "fn#{new_number}"
        inline['data-footnote-number'] = new_number.to_s
      end
      module_function :update_inline_footnote

      def update_fnref_link(doc, old_fn_id, new_number)
        old_fnref_id = old_fn_id.sub('fn', 'fnref')
        fnref = doc.at_css("a##{old_fnref_id}")
        fnref['id'] = "fnref#{new_number}" if fnref
      end
      module_function :update_fnref_link

      # 前処理（MarkdownPreprocessor#expose_container_footnotes!）が囲みの脚注を拾わせるために
      # 置いた非表示の <span class="footnote-anchor"> を、役目を終えたので外す。
      def remove_footnote_anchors(doc)
        doc.css('span.footnote-anchor').each do |anchor|
          parent = anchor.parent
          anchor.remove
          parent.remove if parent&.name == 'p' && parent.content.strip.empty?
        end
      end
      module_function :remove_footnote_anchors

      def sort_footnotes_in_sections(doc)
        doc.css('section').each do |section|
          sort_section_footnotes(doc, section)
        end
      end
      module_function :sort_footnotes_in_sections

      def sort_section_footnotes(doc, section)
        asides = section.css('> aside.page-footnote-print').to_a
        return if asides.size < 2

        sorted_asides = asides.sort_by { |a| a['data-footnote-number'].to_i }
        return if asides.map { |a| a['data-footnote-number'] } == sorted_asides.map { |a| a['data-footnote-number'] }

        reorder_asides(doc, asides, sorted_asides)
      end
      module_function :sort_section_footnotes

      def reorder_asides(doc, asides, sorted_asides)
        marker = Nokogiri::XML::Comment.new(doc, 'footnote-sort-marker')
        asides.first.add_previous_sibling(marker)
        asides.each(&:remove)
        sorted_asides.reverse_each { |aside| marker.add_next_sibling(aside) }
        marker.remove
      end
      module_function :reorder_asides

      # body 直下の aside.page-footnote-print を対応する参照の近くに移動する
      # append_unused_footnotes_to_body! が body 末尾に追加した aside を
      # 参照と同じページに float:footnote で表示されるよう配置し直す
      def move_body_asides_near_references!(doc)
        body = doc.at_css('body')
        return unless body

        body_asides = body.css('> aside.page-footnote-print').to_a
        return if body_asides.empty?

        body_asides.each do |aside|
          fn_id = aside['id']
          next unless fn_id

          # この aside を参照している <a class="footnote-ref"> を探す
          ref = doc.at_css("a.footnote-ref[href='##{fn_id}']")

          # sideimage 内の参照は、コンテナの直後に配置する
          # （sideimage 内に aside を置くと CSS Grid レイアウトが壊れるため）
          sideimage = ref && FootnoteConverter.find_sideimage_container(ref)
          if sideimage
            aside.remove
            sideimage.add_next_sibling(aside)
            next
          end

          # 参照が見つからない場合は最後の section 末尾に移動
          target_section = ref&.ancestors('section')&.first
          target_section ||= body.css('section').to_a.last
          next unless target_section

          aside.remove
          target_section.add_child("\n")
          target_section.add_child(aside)
        end
      end
      module_function :move_body_asides_near_references!

      # sideimage コンテナ内の figure/img から width 指定（%）を取り出し、
      # 0.0〜1.0 の範囲の比率として返す
      def extract_sideimage_width_fraction(figure)
        # figure 要素・子 img 要素の両方を対象とする
        img = figure.at_css('img')

        width_attr = figure['width'].to_s
        width_attr = img['width'].to_s if width_attr.empty? && img

        if (m = width_attr.match(/([0-9]+(?:\.[0-9]+)?)\s*%/))
          return sanitize_sideimage_fraction(m[1].to_f / 100.0)
        end

        style_sources = []
        style_sources << figure['style'].to_s
        style_sources << img['style'].to_s if img

        style_sources.compact.each do |style|
          if (m = style.match(/width\s*:\s*([0-9]+(?:\.[0-9]+)?)\s*%/))
            return sanitize_sideimage_fraction(m[1].to_f / 100.0)
          end
        end

        nil
      end

      # パーセンテージから得た比率を安全な範囲に丸める
      def sanitize_sideimage_fraction(raw)
        return nil unless raw.positive?

        # 極端な比率を避けるため、5%〜95% にクランプ
        raw.clamp(0.05, 0.95)
      end

      # 列幅でレイアウトを制御するため、figure/img 側の width 指定は取り除く
      def normalize_sideimage_figure_width!(figure)
        img = figure.at_css('img')

        [figure, img].compact.each do |node|
          node.remove_attribute('width')

          style = node['style'].to_s
          next if style.empty?

          cleaned = style.gsub(/width\s*:\s*[^;]+;?/, '').strip
          if cleaned.empty?
            node.remove_attribute('style')
          else
            node['style'] = cleaned
          end
        end
      end
    end
  end
end
