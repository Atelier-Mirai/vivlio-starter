# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/build/epub/fixed_flow.rb
# ================================================================
# 責務:
#   固定レイアウト（絵本）のクリーンな EPUB を作る流れ（picture-book-spec.md §5.2・S9-4）。
#
#   1. html/ のページの HTML（build page spreads が書いたもの）を、ワークスペースの EPUB/ へ写す
#   2. リフローの EPUB と同じ段で、平らな CSS・変換（vs-epub の印）・本全体の段を当てる
#   3. 文字を組む書体を、使った字だけの部分集合にして同梱する（Epub::FixedFonts）
#   4. 絵を WebP にする（長辺 2048px。見開きの絵は 2 ページぶんなので 4096px。§4.2）。
#      CSS が url() で指す素材を写す。動画（video-spec.md §4.1）はファイルをそのまま入れ、ポスター画像は絵と同じく WebP にする
#   5. ページを XHTML にし、表紙（output.epub.embed）と一緒に梱包する（Epub::FixedPackage）
#
# 表紙はページの並びに入れない（§5.4）。表紙の画像を cover-image として持つだけで、読書アプリが
# 本棚と表紙に使う。ページの並びに表紙を入れると、見開きの左右が 1 ページずれる。
# ================================================================

require 'cgi'
require 'digest'
require 'securerandom'
require 'fileutils'
require 'nokogiri'
require_relative 'workspace'
require_relative 'stylesheets'
require_relative 'opf'
require_relative 'fixed_package'
require_relative 'fixed_fonts'
require_relative 'size_report'
require_relative '../fixed_pages/page_set'
require_relative '../page_spreads'
require_relative '../vivliostyle_config_writer'

module VivlioStarter
  module CLI
    module Build
      # 固定レイアウトのクリーンな EPUB
      module Epub::FixedFlow
        # 絵の長辺の上限（px）。見開きの絵は 2 ページぶん（§4.2）
        PAGE_IMAGE_MAX_EDGE = Epub::Workspace::EPUB_IMAGE_MAX_EDGE
        SPREAD_IMAGE_MAX_EDGE = PAGE_IMAGE_MAX_EDGE * 2
        WEBP_QUALITY = 85
        # EPUB が大きすぎるときの、絵の直し方（動画が無いとき。Epub::SizeReport）
        IMAGE_SIZE_HINT = '→ images/ の絵の画素数を減らすか、PNG の絵を JPEG にしてください（EPUB の絵は長辺 2048px に縮めて入れます）'
        # WebP にした絵の置き場（パッケージの中）
        PAGE_IMAGES_DIR = 'images/pages'

        module_function

        # @param target [OutputTarget] 固定レイアウトの epub の宣言
        # @return [String, nil] 書いた EPUB（ページが無ければ nil）
        def build!(target, page_set: FixedPages::PageSet.load, output: Common.generate_epub_filename)
          Common.log_action('[generate epub] 固定レイアウトの EPUB を作ります…')

          # --- Phase: ページの HTML を写す ---
          workspace = target.workspace
          root = File.join(workspace, Epub::FixedPackage::PACKAGE_DIR)
          FileUtils.rm_rf(workspace)
          Epub::Workspace.stage_consumer_htmls!(root)
          sheets = page_set.sheets.filter_map do |sheet|
            path = File.join(root, format(PageSpreads::PAGE_FILE, sheet.number))
            [sheet, path] if File.exist?(path)
          end
          if sheets.empty?
            Common.log_warn('[generate epub] 絵本のページの HTML がありません。EPUB を作りません')
            return nil
          end
          pages = sheets.map(&:last)

          # --- Phase: CSS・変換・本全体の段（リフローの EPUB と同じ） ---
          EpubFlow.transform_pages!(target, pages, root, embed_fonts: true)

          # --- Phase: 書体と素材 ---
          Epub::FixedFonts.embed!(root, pages, source: method(:source_path))
          stage_page_images!(root, pages)
          stage_page_videos!(root, pages)
          stage_css_assets!(root, pages)
          cover = stage_cover!(root, embed: Common.epub_embed?)

          # --- Phase: XHTML と梱包 ---
          xhtmls = pages.map { write_xhtml!(it) }
          FileUtils.rm_f(Dir[File.join(root, '*.html')])
          Epub::FixedPackage.write!(
            workspace:, output:, metadata: metadata,
            items: manifest_items(root, cover),
            spine: sheets.zip(xhtmls).map { |(sheet, _), xhtml| Epub::FixedPackage::SpineEntry.new(href: File.basename(xhtml), side: spread_side(sheet)) },
            toc: sheets.zip(xhtmls).filter_map do |(sheet, _), xhtml|
              Epub::FixedPackage::TocEntry.new(href: File.basename(xhtml), label: sheet.page.title) if sheet.lead && sheet.page.title
            end
          )
          report_size(output, sheets.size)
          output
        end

        # パッケージの中の位置 → 作業ディレクトリの実体。ページの HTML とその CSS は、本のルートと同じ
        # 階層で素材を指す。生成キャッシュの中のもの（theme-images/）だけがパッケージの直下に来る
        def source_path(package_path)
          return File.join(Common.cache_dir, package_path) if package_path.start_with?('theme-images/')

          # 組むときに作った動画とポスター画像（ffmpeg の変換と切り出し）は html/ の下にある（PreProcessCommands::VideoAssets）
          generated = File.join(Common::BUILD_HTML_DIR, package_path)
          return generated if !File.exist?(package_path) && File.exist?(generated)

          package_path
        end

        # 左綴じでは奇数ページが右、右綴じでは左（1 ページ目は 1 枚だけで見える側。§4.3）
        def spread_side(sheet)
          return sheet.side if sheet.side

          (Common.traits.binding == :rtl) ^ sheet.number.odd? ? :right : :left
        end

        # @param meta [Hash{String => String}] OPF 2 の形の meta（Kindle の指針のメタデータ）
        def metadata(meta: {})
          Epub::FixedPackage::Metadata.new(
            identifier: Epub::Opf.stable_project_uuid || "urn:uuid:#{SecureRandom.uuid}",
            title: VivliostyleConfigWriter.resolve_title, creator: VivliostyleConfigWriter.resolve_author,
            language: VivliostyleConfigWriter.resolve_language, progression: Common.traits.binding.to_s, meta:
          )
        end

        # ページの絵を WebP にして、src を付け替える。PNG・JPEG でない絵（SVG など）はそのまま写す。
        # 見開きの 2 ページは同じ絵を指すので、1 回だけ作る
        def stage_page_images!(root, pages)
          staged = {}
          pages.each do |page|
            html = File.read(page, encoding: 'utf-8')
            spread = html.match?(/<body\b[^>]*\bclass="[^"]*\bvs-page-spread-(?:left|right)\b/)
            updated = html.gsub(/(<img\b[^>]*\ssrc=")([^"]+)(")/) do
              head, src, tail = Regexp.last_match.captures
              rel = CGI.unescapeHTML(src)
              staged[[rel, spread]] ||= stage_image(root, rel, spread ? SPREAD_IMAGE_MAX_EDGE : PAGE_IMAGE_MAX_EDGE)
              "#{head}#{CGI.escapeHTML(staged[[rel, spread]])}#{tail}"
            end
            File.write(page, updated, encoding: 'utf-8') unless updated == html
          end
        end

        # ページの動画（ページいっぱいの動画と、ページの中の動画）の src と poster を写す。動画のファイルは
        # 縮めずにそのまま入れる（大きさの 🟡 は report_size）。ポスター画像は絵と同じく WebP にする
        def stage_page_videos!(root, pages)
          pages.each do |page|
            html = File.read(page, encoding: 'utf-8')
            next unless html.include?('<video')

            updated = html.gsub(/<video\b[^>]*>/) do |tag|
              tag.gsub(/\s(src|poster)="([^"]+)"/) do
                name, src = Regexp.last_match.captures
                rel = CGI.unescapeHTML(src)
                staged = name == 'src' ? stage_video(root, rel) : stage_image(root, rel, PAGE_IMAGE_MAX_EDGE)
                %( #{name}="#{CGI.escapeHTML(staged)}")
              end
            end
            File.write(page, updated, encoding: 'utf-8') unless updated == html
          end
        end

        # @return [String] パッケージの中の位置（本のルートからと同じ videos/<章>/…）
        def stage_video(root, rel)
          source = source_path(rel)
          copy_into(root, rel, source) if File.file?(source) && !File.exist?(File.join(root, rel))
          rel
        end

        # @return [String] パッケージの中の位置
        def stage_image(root, rel, edge)
          source = source_path(rel)
          return rel unless File.file?(source)

          if rel.match?(/\.(png|jpe?g)\z/i)
            # 名前は絵の中身と大きさで決める。組む場所（写しのディレクトリ）や時刻で変わると、
            # 同じ原稿を二度組んだ EPUB が食い違う。同じ名前の絵が別の章のディレクトリにあっても、中身で分かれる
            key = Digest::SHA256.hexdigest([Digest::SHA256.file(source).hexdigest, edge].join('|'))[0, 16]
            webp = File.join(PAGE_IMAGES_DIR, "#{File.basename(rel, '.*')}-#{key}.webp")
            dest = File.join(root, webp)
            FileUtils.mkdir_p(File.dirname(dest))
            converted = system('magick', source, '-auto-orient', '-resize', "#{edge}x#{edge}>", '-strip',
                               '-quality', WEBP_QUALITY.to_s, '-define', 'webp:method=4', dest,
                               out: File::NULL, err: File::NULL) && File.size?(dest)
            return webp if converted

            Common.log_warn("[EPUB] 絵を WebP にできませんでした。元の絵のまま入れます: #{rel}")
          end
          copy_into(root, rel, source)
          rel
        end

        # 平らな CSS が url() で指す素材（テーマの絵など）を写す。書体は FixedFonts が置き済み
        def stage_css_assets!(root, pages)
          Epub::Stylesheets.linked_styles(pages).values.flatten.uniq.each do |href|
            css_path = File.join(root, href)
            File.read(css_path, encoding: 'utf-8').scan(Css::Flattener::URL_PATTERN).each do |groups|
              url = groups.compact.first
              next if url.nil? || url.match?(Css::Flattener::ABSOLUTE_URL)

              rel = Epub::FixedFonts.package_path(url.sub(/[?#].*\z/, ''), css_path, root)
              next if File.exist?(File.join(root, rel))

              source = source_path(rel)
              copy_into(root, rel, source) if File.file?(source)
            end
          end
        end

        def copy_into(root, rel, source)
          dest = File.join(root, rel)
          FileUtils.mkdir_p(File.dirname(dest))
          FileUtils.cp(source, dest)
        end

        # 表紙の画像（output.epub.embed・output.kindle.embed が true のとき）。本文の絵の上限は当てない（ストアの表紙の寸法）
        # @return [String, nil] パッケージの中の位置
        def stage_cover!(root, embed:)
          return nil unless embed

          cover = Epub::Workspace.resolve_cover_image_path
          return nil unless cover && File.exist?(cover)

          rel = File.join('covers', File.basename(cover))
          copy_into(root, rel, cover)
          rel
        end

        # ページの HTML を、EPUB の XHTML にする（head は文字コード・題・viewport・CSS だけ）
        # @return [String] 書いた XHTML のパス
        def write_xhtml!(page)
          doc = Nokogiri::HTML5(File.read(page, encoding: 'utf-8'), max_errors: 0)
          lang = doc.root['lang'].to_s
          head = doc.at('head')
          links = head.css('link[rel="stylesheet"]').map { %(<link rel="stylesheet" type="text/css" href="#{CGI.escapeHTML(it['href'])}"/>) }
          body = doc.at('body')
          attrs = body.attribute_nodes.map { %( #{it.name}="#{CGI.escapeHTML(it.value)}") }.join
          inner = body.children.map { it.to_xhtml(encoding: 'UTF-8') }.join

          xhtml = page.sub(/\.html\z/, '.xhtml')
          File.write(xhtml, <<~XHTML, encoding: 'utf-8')
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="#{CGI.escapeHTML(lang)}" lang="#{CGI.escapeHTML(lang)}">
            <head>
            <meta charset="UTF-8"/>
            <title>#{CGI.escapeHTML(head.at('title')&.text.to_s)}</title>
            <meta name="viewport" content="#{CGI.escapeHTML(head.at('meta[name="viewport"]')&.[]('content').to_s)}"/>
            #{links.join("\n")}
            </head>
            <body#{attrs}>
            #{inner.strip}
            </body>
            </html>
          XHTML
          xhtml
        end

        # パッケージの中身の一覧（content.opf と nav は FixedPackage が足す）
        def manifest_items(root, cover)
          Dir.glob(File.join(root, '**', '*')).select { File.file?(it) }.sort.filter_map do |path|
            href = path.delete_prefix("#{root}/")
            next if [Epub::FixedPackage::OPF_FILE, Epub::FixedPackage::NAV_FILE].include?(href)

            type = Epub::FixedPackage.media_type(href)
            unless type
              Common.log_debug("[EPUB] 種類の分からないファイルを入れません: #{href}")
              next
            end
            Epub::FixedPackage::Item.new(href:, media_type: type, properties: ('cover-image' if href == cover))
          end
        end

        # 大きさを示し、Kobo の上限を超えたら 🟡（§4.2・video-spec.md §6.2。動画があれば大きい順に示す）
        def report_size(output, page_count)
          megabytes = format('%.1f', File.size(output) / 1024.0 / 1024.0)
          Common.log_success("[generate epub] 固定レイアウトの EPUB を作りました: #{output}（#{page_count} ページ・#{megabytes} MB）")
          Epub::SizeReport.report(output, image_hint: IMAGE_SIZE_HINT)
        end
      end
    end
  end
end
