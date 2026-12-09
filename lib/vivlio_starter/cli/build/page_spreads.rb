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
# 単章のビルド（vs build 21）は、そのファイルのページだけを書く。ページの番号と見開きの左右は
# 本全体で決まるので、読むのはいつも全部の原稿である（読むだけなら速い）。
# ================================================================

require 'fileutils'
require 'nokogiri'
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
          html = FixedPages::Renderer.render(
            sheet, box_html:, page_mm:, colophon:,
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
