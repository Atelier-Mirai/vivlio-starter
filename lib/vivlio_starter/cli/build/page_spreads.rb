# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/build/page_spreads.rb
# ================================================================
# 責務:
#   段 'build page spreads'（picture-book-spec.md §6）。固定レイアウト（絵本）の本で、
#   リフローの 'preprocess sections'・'convert sections html'・後処理に替わり、原稿から
#   1 ページ 1 枚の契約 HTML（.cache/vs/build/html/page-001.html …）を作る。
#
# 通し方（§2.3）:
#   1. 原稿をページに読む（FixedPages::PageSet。指摘の 🟡 はここで出す。🔴 は Guards::FixedPageCheck が先に止める）
#   2. ファイルごとに、文字の箱を <div data-vs-box="b1"> で包んだ Markdown を作り、前処理の短い並び
#      （MarkdownPreprocessor::FIXED_LAYOUT_STEPS）→ VFM → 後処理の短い並びに通す
#      （置き場は .cache/vs/build/fixed/。html/ の外に置くのは、html/ の *.html を拾う後段が、
#      箱だけの中間の HTML をページと取り違えないため）
#   3. 箱の中身を引き当てて、紙のページごとの HTML を書く（FixedPages::Renderer）
#
# PDF を組む段（S9-3）がここから引くもの:
#   - 組む順のページの HTML（page_htmls）。原稿から決めるので、--no-clean で残った前のビルドのページを拾わない
#   - しおり（add_outline!。title= を書いたページ）と、見開きで開く指定（apply_page_layout!）
#   - 文字のあふれの検査（紙面と、書いた高さ・幅の箱。check_overflow!。段 check text overflow）
#
# 単章のビルド（vs build 21）は、そのファイルのページだけを書く。ページの番号と見開きの左右は
# 本全体で決まるので、読むのはいつも全部の原稿である（読むだけなら速い）。
# ================================================================

require 'fileutils'
require 'json'
require 'nokogiri'
require 'open3'
require_relative 'fixed_pages/page_set'
require_relative 'fixed_pages/renderer'
require_relative '../css/entry_writer'

module VivlioStarter
  module CLI
    module Build
      # 固定レイアウトのページの HTML を作る段
      module PageSpreads
        # 箱だけの中間の Markdown と HTML の置き場（html/ と同じ深さなので、資産への相対の前置きが同じ）
        WORK_DIR = File.join(Common::BUILD_DIR, 'fixed')
        # ページの HTML の名前（本全体の通し番号）
        PAGE_FILE = 'page-%03d.html'
        # ページの HTML が読む CSS の入口の種類（Css::EntryWriter）
        CSS_KIND = 'fixed-page'
        # base/fixed.css・base/fixed-vertical.css の、名前の位置の値（ページに対する割合）。
        # 書いた高さ・幅の箱がページのどこに置かれるかを、ここで同じように求める
        HORIZONTAL_LEFT = { 'left' => 0.06, 'right' => 0.52 }.freeze
        HORIZONTAL_WIDTH = { 'left' => 0.42, 'right' => 0.42 }.freeze
        BOX_MARGIN = 0.06
        VERTICAL_SIDE = 0.08
        DEFAULT_LEFT = 0.08
        DEFAULT_WIDTH = 0.84
        # 字の形（descender・ルビ・約物の張り出し）と箱の内側の余白の誤差として許す長さ（pt）
        BOX_TOLERANCE = 1.0

        module_function

        # @param entries [Array<TokenResolver::Entry>] 組む原稿（空なら全部）
        # @return [Array<String>] 書いたページの HTML のパス
        def build!(entries = [], page_set: FixedPages::PageSet.load)
          Common.log_action('[Step 3] 絵本のページの HTML を作ります…')
          report!(page_set.warnings)
          files = target_files(entries, page_set)
          FileUtils.mkdir_p([WORK_DIR, Common::BUILD_HTML_DIR])
          box_html = files.to_h { [it, convert_boxes(it, page_set)] }
          colophon = page_set.pages.any? { it.kind == :colophon } ? CreateCommands.colophon_content : nil

          written = page_set.sheets.select { files.include?(it.page.file) }.map do |sheet|
            write_page(sheet, box_html.fetch(sheet.page.file), page_set.page_mm, colophon)
          end
          Common.log_success("[Step 3] 絵本のページを #{written.size} 枚作りました")
          written
        end

        # preflight の 'check page spreads'。ページを作らず、build と同じ 🟡 を出す
        def check!(_entries = [], page_set: FixedPages::PageSet.load) = report!(page_set.warnings)

        # 組む順のページの HTML。PDF の 1 ページが、この並びの 1 枚に当たる
        # @param base_dir [String] HTML の置き場（html/ か pdf/）
        # @param entries [Array<TokenResolver::Entry>, Array<String>, nil] 組む原稿（空なら全部）
        # @return [Array<String>]
        def page_htmls(base_dir, entries = [], page_set: FixedPages::PageSet.load)
          files = target_files(entries, page_set)
          page_set.sheets.select { files.include?(it.page.file) }
                  .map { File.join(base_dir, format(PAGE_FILE, it.number)) }
                  .select { File.exist?(it) }
        end

        # title= を書いたページから、しおりの項目を作る。page は PDF の中の順で、表紙を前に綴じた PDF では
        # そのページ数（offset）だけ後ろへずれる
        # @return [Array<Hash>] { level:, text:, page: }（Pdf.provider.add_outline! の形）
        def outline_items(htmls, offset: 0)
          htmls.each_with_index.filter_map do |path, index|
            title = Nokogiri::HTML5(File.read(path, encoding: 'utf-8')).at('body')&.[]('data-vs-title').to_s.strip
            { level: 1, text: title, page: index + 1 + offset } unless title.empty?
          end
        end

        # PDF にしおりを付ける（picture-book-spec.md §6）。title= が 1 つも無ければ付けない
        # @return [Boolean] 付けたか
        def add_outline!(pdf, entries = [], offset: 0)
          items = outline_items(page_htmls(Common::BUILD_PDF_DIR, entries), offset:)
          if items.empty?
            Common.log_info('[outline] title= を書いたページがないので、しおりを付けません')
            return false
          end

          require 'vivlio_starter/cli/pdf/provider'
          VivlioStarter::Pdf.provider.add_outline!(pdf, items, max_level: 1)
        end

        # 閲覧用 PDF を見開きで開くよう、文書カタログに /PageLayout を書く（picture-book-spec.md §4.3）。
        # 本文の 1 ページ目（奇数ページ）が 1 枚で見える側に来るよう、前に綴じた表紙のページ数の偶奇で選ぶ
        # （表紙が 1 枚なら、表紙と本文の 1 ページ目が並ぶ）。右綴じの /Direction /R2L は Vivliostyle が
        # /ViewerPreferences に書いていて、結合の後も残る。qpdf の JSON でカタログを丸ごと書き直す
        # @return [Boolean] 書けたか
        def apply_page_layout!(pdf, front_pages: 0)
          layout = front_pages.even? ? '/TwoPageRight' : '/TwoPageLeft'
          json, status = Open3.capture2('qpdf', '--json=2', '--json-key=qpdf', '--json-object=trailer', pdf)
          return false unless status.success?

          root = JSON.parse(json).dig('qpdf', 1, 'trailer', 'value', '/Root').to_s
          json, status = Open3.capture2('qpdf', '--json=2', '--json-key=qpdf', "--json-object=#{root.to_i}", pdf)
          return false unless status.success?

          header, objects = JSON.parse(json).fetch('qpdf')
          key = "obj:#{root}"
          catalog = objects.dig(key, 'value') or return false
          patch = "#{pdf}.layout.json"
          File.write(patch, JSON.generate('qpdf' => [header, { key => { 'value' => catalog.merge('/PageLayout' => layout) } }]))
          written = "#{pdf}.layout.pdf"
          ok = system('qpdf', '--warning-exit-0', pdf, "--update-from-json=#{patch}", written, out: File::NULL)
          FileUtils.mv(written, pdf) if ok
          Common.log_debug("[page layout] #{File.basename(pdf)} に #{layout} を書きました") if ok
          ok
        ensure
          FileUtils.rm_f([patch, written].compact)
        end

        # 文字が紙面からあふれたページと、書いた高さ・幅の箱からはみ出したページを 🟡 で示す
        # （picture-book-spec.md §2.3・§10 の論点 8・video-spec.md §9）。
        # 紙面の外に出た行は切られ、PDF の字に出てこない。そこで、ページの HTML の箱の字と、
        # PDF のそのページの字を、字ごとの数で突き合わせる（順は見ない。ルビも両方に入る）。
        # 端で切れかけた行は PDF に残るので、字の位置が仕上がり線の外にあることで見る。
        # 箱の外に出た字は紙面に残るので、位置で見る（box_overflow_finding）。
        # HTML は pdf/ の写しを読む（techbook 後処理の絵文字の画像化・外字の図形化の後で、PDF と同じ字になる）
        # @param pdf [String] 本文だけの PDF（表紙を綴じる前）
        # @return [Array<FixedPages::Finding>] 出した 🟡
        def check_overflow!(entries = [], pdf: File.join(Common::BUILD_PDF_DIR, '_sections.pdf'),
                            page_set: FixedPages::PageSet.load, vertical: Common.traits.vertical?)
          htmls = page_htmls(Common::BUILD_PDF_DIR, entries, page_set:)
          pages = pdf_pages(pdf)
          if pages.size != htmls.size
            Common.log_debug("[check text overflow] PDF のページ数（#{pages.size}）とページの HTML の数（#{htmls.size}）が違うので見ません")
            return []
          end

          findings = htmls.zip(pages).filter_map do |path, page|
            doc = Nokogiri::HTML5(File.read(path, encoding: 'utf-8'))
            number = doc.at('body')&.[]('data-vs-page').to_i
            sheet = page_set.sheets.find { it.number == number } or next
            overflow_finding(doc, page, sheet) || box_overflow_finding(doc, page, sheet, vertical:)
          end
          report!(findings)
          findings
        end

        # PDF の各ページの字と、仕上がり線の外にある語の数と、字の塊（pdftotext -bbox-layout の block）。
        # pdftotext の座標は CropBox の左上が原点
        # @return [Array<Hash>] { text:, outside:, blocks: [[左, 上, 右, 下], …], trim: [左, 上, 右, 下] or nil }
        def pdf_pages(pdf)
          return [] unless File.exist?(pdf)

          boxes = page_boxes(pdf)
          xml, status = Open3.capture2('pdftotext', '-bbox-layout', pdf, '-')
          return [] unless status.success?

          doc = Nokogiri::XML(xml)
          doc.remove_namespaces!
          doc.css('page').each_with_index.map do |page, index|
            trim = boxes[index]
            words = page.css('word')
            outside = trim ? words.count { |word| outside_trim?(word, trim) } : 0
            { text: words.map(&:text).join, outside:, blocks: page.css('block').map { bbox(it) }, trim: }
          end
        end

        # 仕上がり線（TrimBox）を、pdftotext の座標（CropBox の左上が原点・下向き）に直したもの
        # @return [Array<Array(Float, Float, Float, Float)>] ページごとの [左, 上, 右, 下]
        def page_boxes(pdf)
          info, status = Open3.capture2('pdfinfo', '-box', '-f', '1', '-l', '99999', pdf)
          return [] unless status.success?

          box = ->(name) { info.scan(/^Page\s+\d+\s+#{name}:\s+([-\d.]+)\s+([-\d.]+)\s+([-\d.]+)\s+([-\d.]+)/).map { it.map(&:to_f) } }
          box.call('CropBox').zip(box.call('TrimBox')).map do |crop, trim|
            [trim[0] - crop[0], crop[3] - trim[3], trim[2] - crop[0], crop[3] - trim[1]]
          end
        end

        # 0.5pt までは字の形（ルビ・句読点の張り出し）の誤差として許す
        def outside_trim?(word, (left, top, right, bottom))
          x_min, y_min, x_max, y_max = bbox(word)
          x_min < left - 0.5 || y_min < top - 0.5 || x_max > right + 0.5 || y_max > bottom + 0.5
        end

        def bbox(node) = %w[xMin yMin xMax yMax].map { node[it].to_f }

        def overflow_finding(doc, page, sheet)
          missing = missing_chars(doc.css('.vs-text, .vs-colophon').map(&:text).join, page[:text])
          return if missing.zero? && page[:outside].zero?

          cut = missing.positive? ? "#{missing} 字が切れています" : '端で切れかけた行があります'
          FixedPages::Finding.new(
            severity: :warn, file: sheet.page.file, line: sheet.page.line,
            message: "#{sheet.number} ページ目の文字が、紙面からあふれています（#{cut}）",
            detail: '→ 文を短くするか、箱の位置（:::{.text .top} や y=10%）・幅（width=90%）を変えて、紙面に収めてください'
          )
        end

        # 書いた高さ（横書き）・幅（縦書き）に文字が収まらず、箱の外へはみ出したページ（video-spec.md §9）。
        # はみ出した行は箱の中の行に続いて並ぶので、pdftotext が同じ塊（block）にまとめる。
        # 箱の中で始まる塊が、行の進む向き（横書きは下・縦書きは左）へ箱の端を越えていれば、はみ出しとみる。
        # 高さ・幅を書いていない箱は中身に合わせて伸びるので見ない
        def box_overflow_finding(doc, page, sheet, vertical:)
          return unless page[:trim]

          constrained = doc.css('.vs-text').filter_map { constrained_box(it, vertical:) }
          spilled = constrained.find do |box|
            rect = to_points(box[:rect], page[:trim])
            page[:blocks].any? { spills?(it, rect, vertical:) }
          end
          return unless spilled

          written = "#{spilled[:key]}=#{spilled[:value]}"
          source = FixedPages::Renderer.boxes_on(sheet).find { it.public_send(spilled[:key]) == spilled[:value] }
          FixedPages::Finding.new(
            severity: :warn, file: sheet.page.file, line: source&.line || sheet.page.line,
            message: "#{sheet.number} ページ目の文字が、#{written} の箱からはみ出しています",
            detail: "→ 文を短くするか、#{written} を大きくして（外せば中身に合わせて伸びます）、箱に収めてください"
          )
        end

        # 行の進む向きの長さを書いた箱と、そのページの中の四角（割合。縦書きは縦に区切らない）
        # @return [Hash, nil] { key: :height, value: '20%', rect: [左, 上, 右, 下] }
        def constrained_box(div, vertical:)
          vars = div['style'].to_s.scan(/--vs-([a-z]+):\s*([\d.]+)%/).to_h { |name, value| [name, value] }
          classes = div['class'].to_s.split
          key = vertical ? 'width' : 'height'
          return unless vars[key]

          size = vars[key].to_f / 100
          x = vars['x']&.then { it.to_f / 100 }
          rect = vertical ? vertical_rect(classes, x, size) : horizontal_rect(classes, x, vars, size)
          { key: key.to_sym, value: "#{vars[key]}%", rect: }
        end

        def horizontal_rect(classes, x, vars, height)
          side = (classes & HORIZONTAL_LEFT.keys).first
          left = x || HORIZONTAL_LEFT.fetch(side, DEFAULT_LEFT)
          width = vars['width'] ? vars['width'].to_f / 100 : HORIZONTAL_WIDTH.fetch(side, DEFAULT_WIDTH)
          top = if vars['y'] then vars['y'].to_f / 100
                elsif classes.include?('top') then BOX_MARGIN
                elsif classes.include?('center') then 0.5 - (height / 2)
                else 1 - BOX_MARGIN - height
                end
          [left, top, left + width, top + height]
        end

        def vertical_rect(classes, x, width)
          left = if x then x
                 elsif classes.include?('left') then VERTICAL_SIDE
                 elsif classes.include?('center') then 0.5 - (width / 2)
                 else 1 - VERTICAL_SIDE - width
                 end
          [left, -Float::INFINITY, left + width, Float::INFINITY]
        end

        # 割合の四角を、pdftotext の座標（pt）に直す
        def to_points((left, top, right, bottom), (trim_left, trim_top, trim_right, trim_bottom))
          width = trim_right - trim_left
          height = trim_bottom - trim_top
          scale = ->(ratio, origin, length) { ratio.finite? ? origin + (ratio * length) : ratio }
          [scale.(left, trim_left, width), scale.(top, trim_top, height),
           scale.(right, trim_left, width), scale.(bottom, trim_top, height)]
        end

        # 塊が箱の中で始まり、行の進む向きへ箱の端を越えているか
        def spills?((x_min, y_min, x_max, y_max), (left, top, right, bottom), vertical:)
          if vertical
            x_max.between?(left, right + BOX_TOLERANCE) && y_min < bottom && y_max > top && x_min < left - BOX_TOLERANCE
          else
            y_min.between?(top - BOX_TOLERANCE, bottom) && x_min < right && x_max > left && y_max > bottom + BOX_TOLERANCE
          end
        end

        # HTML にあって PDF に無い字の数。比べるのは文字と数字だけ（約物・空白は、組版で形や数が変わる）
        def missing_chars(html_text, pdf_text)
          tally = ->(text) { text.unicode_normalize(:nfkc).scan(/[\p{L}\p{N}]/).tally }
          shown = tally.call(pdf_text)
          tally.call(html_text).sum { |char, count| [count - shown.fetch(char, 0), 0].max }
        end

        # 🟡 を原稿の場所つきで出し、preflight のまとめにも載せる
        def report!(findings)
          findings.each do |finding|
            Common.log_warn("#{finding.location} - #{finding.message}", detail: finding.detail)
            PreProcessCommands::IssueRegistry.record(chapter: finding.file, line: finding.line, severity: :warn,
                                                     category: :notation, message: finding.message)
          end
        end

        def target_files(entries, page_set)
          all = page_set.pages.map(&:file).uniq
          named = Array(entries).map { "#{it.respond_to?(:basename) ? it.basename : File.basename(it.to_s, '.md')}.md" }
          named.empty? ? all : all & named
        end

        # ファイルの文字の箱を前処理 → VFM → 後処理に通し、箱の id → 中身の HTML を返す
        # @return [Hash{String => String}]
        def convert_boxes(file, page_set)
          boxes = page_set.pages.select { it.file == file }.flat_map(&:boxes)
          return {} if boxes.empty?

          source = File.join(Common::CONTENTS_DIR, file)
          entry = TokenResolver::Resolver.new.resolve_file(source)
          markdown = boxes.map { %(<div data-vs-box="#{it.id}">\n\n#{it.markdown}\n\n</div>\n) }.join("\n")

          preprocessor = PreProcessCommands::MarkdownPreprocessor.new(source, entry)
          preprocessor.context.content = markdown
          preprocessor.context.output_path = File.join(WORK_DIR, file)
          preprocessor.run

          html = preprocessor.context.output_path.sub(/\.md\z/, '.html')
          unless ConvertCommands.convert_markdown!(preprocessor.context.output_path)
            ConvertCommands.report_conversion_failures([preprocessor.context.output_path])
            return {}
          end
          PostProcessCommands.execute_fixed_layout_post_process(html, entry)
          Nokogiri::HTML5(File.read(html, encoding: 'utf-8')).css('div[data-vs-box]').to_h do |div|
            [div['data-vs-box'], div.inner_html]
          end
        end

        def write_page(sheet, box_html, page_mm, colophon)
          prefix = Common.asset_prefix
          image = sheet.page.image && (FixedPages::PageSet.resolve_image(sheet.page.image) || sheet.page.image)
          # 動画の置き場は、リフローの本と同じく原稿のファイルの名前で決まる（videos/<章>/・images/<章>/）
          chapter = File.basename(sheet.page.file, '.md')
          video_tag = lambda do |video, **opts|
            PreProcessCommands::VideoTransformer.video_html(video, chapter:, image_size: Common.method(:image_size), **opts)
          end
          html = FixedPages::Renderer.render(
            sheet, box_html:, page_mm:, colophon:, video_tag:,
                   css_href: "#{prefix}#{Css::EntryWriter.path_for(CSS_KIND)}",
                   lang: Common.book_language, book_title: CreateCommands.extract_title_and_subtitle.first,
                   image_src: image && "#{prefix}#{image}"
          )
          path = File.join(Common::BUILD_HTML_DIR, format(PAGE_FILE, sheet.number))
          File.write(path, html, encoding: 'utf-8')
          path
        end
      end
    end
  end
end
