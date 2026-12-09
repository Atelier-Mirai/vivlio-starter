# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/build/epub/fixed_image_flow.rb
# ================================================================
# 責務:
#   固定レイアウト（絵本）の Kindle 用の EPUB を作る流れ（picture-book-spec.md §2.4・§5.2・S9-5）。
#
#   閲覧用 PDF の本文のページを 1 枚ずつ画像にし、1 ページ 1 枚の XHTML に画像を 1 枚だけ置いて、
#   クリーン EPUB と同じ梱包（Epub::FixedPackage）で <名前>-kindle.epub にする。紙面が PDF と同じに
#   なることが作りで決まる（Kindle の端末ごとに、重ねた文字の位置と書体を確かめる手段が無いため）。
#   KPF にはしない。固定レイアウトの本は、KDP へ EPUB のまま出す（v2-feasibility-notes.md §4.1）。
#
#   材料の PDF は PDF 枝が組むので、枝が並列に走るときは、PDF 枝が本文を組んで写し終えるまで待つ
#   （snapshot! と wait_until_ready!。RotateTableImages と同じ門）。写しを読むのは、PDF 枝のその後の
#   段が本文の PDF を書き換えても、組み上がった紙面を読むためである。
# ================================================================

require 'cgi'
require 'fileutils'
require 'open3'
require 'nokogiri'
require_relative 'fixed_package'
require_relative 'fixed_flow'
require_relative '../fixed_pages/page_set'
require_relative '../page_spreads'
require_relative '../vivliostyle_config_writer'

module VivlioStarter
  module CLI
    module Build
      # 固定レイアウトの Kindle 用の EPUB（ページの画像）
      module Epub::FixedImageFlow
        # ページの画像の長辺（px）と JPEG の品質（§4.2。定数とする）
        IMAGE_MAX_EDGE = 1920
        JPEG_QUALITY = 85
        # ページの画像の置き場（パッケージの中）
        PAGE_IMAGES_DIR = 'images/pages'
        PAGE_IMAGE_FILE = 'page-%03d.jpg'
        STYLESHEET = 'styles/image-page.css'
        # 1 ページの画像の大きさの目安（§4.2）。超えたページがあれば --log で示す
        PAGE_IMAGE_BUDGET_BYTES = 400 * 1024

        module_function

        # PDF 枝が組んだ本文の PDF と、その写し（Kindle 枝が読む）
        def sections_pdf = File.join(Common::BUILD_PDF_DIR, '_sections.pdf')
        def snapshot_pdf = File.join(Common::BUILD_DIR, 'kindle-pages.pdf')

        # =============================================================
        # 枝をまたぐ門
        # =============================================================
        # arm! されていなければ待たない。PDF を組まないビルドで永久に待たないよう、
        # 「待つ相手がいるか」は呼び出し側（パイプライン）が宣言する。

        # @param enabled [Boolean] PDF 枝が本文の写しを用意するか
        def arm!(enabled)
          @gate = enabled ? Queue.new : nil
        end

        # 待っている枝を解放する。PDF 枝が例外で落ちても必ず呼ぶ（止まったままにしない）
        def release! = @gate&.close

        def wait_until_ready!
          return if @gate.nil? || @gate.closed?

          Common.log_info('[generate epub] Kindle のページの画像にする本文 PDF を待っています…')
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          @gate.pop
          waited = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
          Common.log_info(format('[generate epub] 本文 PDF を %.2f 秒待ちました', waited))
        end

        # PDF 枝の段: 組み上がった本文の PDF を写し、Kindle 枝を解放する
        def snapshot!(source = sections_pdf)
          if File.exist?(source)
            FileUtils.mkdir_p(File.dirname(snapshot_pdf))
            FileUtils.cp(source, snapshot_pdf)
          else
            Common.log_debug("[kindle] 本文 PDF がありません: #{source}")
          end
        ensure
          release!
        end

        # =============================================================
        # 梱包（EPUB 枝）
        # =============================================================

        # @param target [OutputTarget] 固定レイアウトの kindle の宣言
        # @return [String, nil] 書いた EPUB（作れなければ nil）
        def build!(target, page_set: FixedPages::PageSet.load, output: Common.generate_kindle_epub_filename,
                   pdf: snapshot_pdf)
          Common.log_action('[generate epub] 固定レイアウトの Kindle 用の EPUB を作ります…')
          wait_until_ready!
          sheets = page_set.sheets
          return warn_missing('絵本のページがありません') if sheets.empty?
          return warn_missing("ページの画像にする本文 PDF がありません: #{pdf}") unless File.exist?(pdf)

          pdf_pages = page_count(pdf)
          unless pdf_pages == sheets.size
            Common.log_error("Kindle 用の EPUB を作れませんでした（本文 PDF が #{pdf_pages} ページで、原稿は #{sheets.size} ページです）",
                             detail: '→ もう一度 vs build を実行してください。続くときは、vs build --log=debug の出力を添えて不具合として報告してください')
            return nil
          end

          # --- Phase: ページの画像 ---
          workspace = target.workspace
          root = File.join(workspace, Epub::FixedPackage::PACKAGE_DIR)
          FileUtils.rm_rf(workspace)
          images = rasterize!(pdf, root, sheets)
          return warn_missing('本文 PDF をページの画像にできませんでした') unless images

          # --- Phase: XHTML ---
          width, height = viewport_size(sheets.first)
          write_stylesheet!(root, width, height)
          xhtmls = sheets.zip(images).map { |sheet, image| write_xhtml!(root, sheet, image, width, height) }
          cover = Epub::FixedFlow.stage_cover!(root, embed: Common.kindle_embed?)

          # --- Phase: 梱包 ---
          Epub::FixedPackage.write!(
            workspace:, output:, metadata: Epub::FixedFlow.metadata(meta: kindle_meta(width, height)),
            items: Epub::FixedFlow.manifest_items(root, cover),
            spine: sheets.zip(xhtmls).map { |sheet, xhtml| Epub::FixedPackage::SpineEntry.new(href: xhtml, side: Epub::FixedFlow.spread_side(sheet)) },
            toc: sheets.zip(xhtmls).filter_map do |sheet, xhtml|
              Epub::FixedPackage::TocEntry.new(href: xhtml, label: sheet.page.title) if sheet.lead && sheet.page.title
            end
          )
          report_size(output, root, images)
          output
        end

        # Amazon の固定レイアウトの指針のメタデータ（S9-0 の版と同じ組。§5.2）
        def kindle_meta(width, height)
          { 'fixed-layout' => 'true', 'original-resolution' => "#{width}x#{height}", 'orientation-lock' => 'none',
            'primary-writing-mode' => Common.traits.vertical? ? 'vertical-rl' : 'horizontal-lr', 'book-type' => 'children' }
        end

        def page_count(pdf)
          out, status = Open3.capture2('pdfinfo', pdf)
          status.success? ? out[/^Pages:\s+(\d+)/, 1].to_i : 0
        end

        # 本文 PDF の各ページを、長辺 IMAGE_MAX_EDGE の JPEG にする
        # @return [Array<String>, nil] パッケージの中の位置（ページの順）
        def rasterize!(pdf, root, sheets)
          dir = File.join(root, PAGE_IMAGES_DIR)
          FileUtils.mkdir_p(dir)
          prefix = File.join(dir, 'raw')
          _, err, status = Open3.capture3('pdftoppm', '-jpeg', '-jpegopt', "quality=#{JPEG_QUALITY}",
                                          '-scale-to', IMAGE_MAX_EDGE.to_s, pdf, prefix)
          unless status.success?
            Common.log_debug("[kindle] pdftoppm: #{err.strip}")
            return nil
          end

          # pdftoppm は raw-1.jpg のように、桁をページ数の桁にそろえて名付ける。原稿のページの番号で付け直す
          raw = Dir[File.join(dir, 'raw-*.jpg')].sort_by { it[/-(\d+)\.jpg\z/, 1].to_i }
          return nil unless raw.size == sheets.size

          raw.zip(sheets).map do |path, sheet|
            rel = File.join(PAGE_IMAGES_DIR, format(PAGE_IMAGE_FILE, sheet.number))
            FileUtils.mv(path, File.join(root, rel))
            rel
          end
        end

        # ページの HTML の viewport（判型を 96dpi の px にした値。クリーン EPUB と同じ）
        def viewport_size(sheet)
          html = File.read(page_html(sheet), encoding: 'utf-8')
          content = html[/<meta name="viewport" content="([^"]+)"/, 1].to_s
          [content[/width=(\d+)/, 1], content[/height=(\d+)/, 1]].map(&:to_i)
        end

        def page_html(sheet) = File.join(Common::BUILD_HTML_DIR, format(PageSpreads::PAGE_FILE, sheet.number))

        # 画像をページいっぱいに置く CSS。Kindle の CSS は var() と calc() を読まないので、px で書く
        def write_stylesheet!(root, width, height)
          path = File.join(root, STYLESHEET)
          FileUtils.mkdir_p(File.dirname(path))
          File.write(path, <<~CSS)
            html, body { margin: 0; padding: 0; }
            body { width: #{width}px; height: #{height}px; overflow: hidden; }
            .vs-page-shot { position: relative; width: #{width}px; height: #{height}px; overflow: hidden; }
            .vs-page-shot img { position: absolute; left: 0; top: 0; width: #{width}px; height: #{height}px; }
          CSS
        end

        # @return [String] パッケージの中の位置
        def write_xhtml!(root, sheet, image, width, height)
          name = format(PageSpreads::PAGE_FILE, sheet.number).sub(/\.html\z/, '.xhtml')
          lang = CGI.escapeHTML(VivliostyleConfigWriter.resolve_language.to_s)
          File.write(File.join(root, name), <<~XHTML, encoding: 'utf-8')
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="#{lang}" lang="#{lang}">
            <head>
            <meta charset="UTF-8"/>
            <title>#{CGI.escapeHTML((sheet.lead && sheet.page.title) || VivliostyleConfigWriter.resolve_title.to_s)}</title>
            <meta name="viewport" content="width=#{width}, height=#{height}"/>
            <link rel="stylesheet" type="text/css" href="#{STYLESHEET}"/>
            </head>
            <body>
            <div class="vs-page-shot"><img src="#{CGI.escapeHTML(image)}" alt="#{CGI.escapeHTML(alt_text(sheet))}"/></div>
            </body>
            </html>
          XHTML
          name
        end

        # 画像の代わりの文: そのページの絵の alt と、ページの文字（ルビの読みを除く）をつないだもの（§2.4）
        def alt_text(sheet)
          doc = Nokogiri::HTML5(File.read(page_html(sheet), encoding: 'utf-8'))
          doc.css('rt, rp').each(&:remove)
          texts = doc.css('.vs-text, .vs-colophon').map { it.text.gsub(/\s+/, ' ').strip }
          [doc.at_css('img.vs-page-image')&.[]('alt'), *texts].map(&:to_s).map(&:strip).reject(&:empty?).join('　')
        end

        def warn_missing(message)
          Common.log_warn("[generate epub] #{message}。Kindle 用の EPUB を作りません")
          nil
        end

        # 大きさを示す。1 ページの画像が目安を超えたら --log で示す（§4.2 の測り）
        def report_size(output, root, images)
          megabytes = format('%.1f', File.size(output) / 1024.0 / 1024.0)
          Common.log_success("[generate epub] 固定レイアウトの Kindle 用の EPUB を作りました: #{output}（#{images.size} ページ・#{megabytes} MB）")
          sizes = images.map { File.size(File.join(root, it)) }
          Common.log_info(format('[generate epub] ページの画像: 平均 %<avg>d KB・最大 %<max>d KB（目安 %<budget>d KB）',
                                 avg: sizes.sum / sizes.size / 1024, max: sizes.max / 1024, budget: PAGE_IMAGE_BUDGET_BYTES / 1024))
        end
      end
    end
  end
end
