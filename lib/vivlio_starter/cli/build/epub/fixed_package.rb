# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/build/epub/fixed_package.rb
# ================================================================
# 責務:
#   固定レイアウトの EPUB の梱包（picture-book-spec.md §5.2）。並べ終えたパッケージの中身に、
#   content.opf・nav.xhtml・META-INF/container.xml・mimetype を書き、zip にする。
#
# なぜ vs が自分で梱包するか:
#   Vivliostyle CLI の EPUB 出力はリフロー型を前提にし、rendition:layout・各ページの
#   page-spread-left/right・viewport を書けない。固定レイアウトの EPUB は中身が単純
#   （1 ページ 1 枚の XHTML・CSS・絵・書体）なので、梱包だけを持てば済む。
#
# 素材は、パッケージの中の位置と種類（MIME）の一覧で受ける。中身の作り方（クリーン EPUB の
# XHTML と CSS か、Kindle の画像のページか）と、動画（S10）の素材をここで区別しないためである。
#
# 置き場（workspace の下）:
#   mimetype                 無圧縮で zip の先頭に置く（EPUB の決まり）
#   META-INF/container.xml
#   EPUB/content.opf・EPUB/nav.xhtml・EPUB/<素材>
# ================================================================

require 'cgi'
require 'fileutils'
require_relative 'workspace'

module VivlioStarter
  module CLI
    module Build
      # 固定レイアウトの EPUB の梱包
      module Epub::FixedPackage
        # パッケージの中身の置き場（workspace からの相対。リフローの EPUB と同じ名前）
        PACKAGE_DIR = 'EPUB'
        NAV_FILE = 'nav.xhtml'
        OPF_FILE = 'content.opf'

        # 素材 1 つ。href は PACKAGE_DIR からの相対
        Item = Data.define(:href, :media_type, :properties)

        # 書誌。meta は Kindle の指針のメタデータなど、OPF 2 の形（name・content）で足す meta
        Metadata = Data.define(:identifier, :title, :creator, :language, :progression, :meta)

        # 背表紙の並びの 1 ページ。side は :left / :right（page-spread-*）
        SpineEntry = Data.define(:href, :side)

        # 目次の項目
        TocEntry = Data.define(:href, :label)

        # 拡張子 → 種類（EPUB 3.3 の中心の種類と、S10 の動画）
        MEDIA_TYPES = {
          'xhtml' => 'application/xhtml+xml', 'css' => 'text/css',
          'jpg' => 'image/jpeg', 'jpeg' => 'image/jpeg', 'png' => 'image/png', 'gif' => 'image/gif',
          'webp' => 'image/webp', 'svg' => 'image/svg+xml',
          'ttf' => 'font/ttf', 'otf' => 'font/otf', 'woff' => 'font/woff', 'woff2' => 'font/woff2',
          'mp4' => 'video/mp4', 'm4v' => 'video/mp4', 'webm' => 'video/webm'
        }.freeze

        CONTAINER_XML = <<~XML
          <?xml version="1.0" encoding="UTF-8"?>
          <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
            <rootfiles>
              <rootfile full-path="#{PACKAGE_DIR}/#{OPF_FILE}" media-type="application/oebps-package+xml"/>
            </rootfiles>
          </container>
        XML

        module_function

        # パッケージの中のファイルの種類。知らない拡張子は nil
        def media_type(href) = MEDIA_TYPES[File.extname(href).delete_prefix('.').downcase]

        # @param workspace [String] mimetype と META-INF と PACKAGE_DIR を置く場所
        # @param output [String] 書き出す EPUB
        # @param metadata [Metadata]
        # @param items [Array<Item>] nav を除く素材（ページの XHTML を含む）
        # @param spine [Array<SpineEntry>] 読む順のページ
        # @param toc [Array<TocEntry>] 目次（空なら最初のページを本の題で載せる。nav は必須のため）
        # @return [String] output
        def write!(workspace:, output:, metadata:, items:, spine:, toc:)
          # --- Phase: 包みの書類 ---
          root = File.join(workspace, PACKAGE_DIR)
          toc = [TocEntry.new(href: spine.first.href, label: metadata.title)] if toc.empty?
          File.write(File.join(root, NAV_FILE), nav_xhtml(metadata, toc, spine.first.href), encoding: 'utf-8')
          File.write(File.join(root, OPF_FILE), opf_xml(metadata, items, spine), encoding: 'utf-8')
          FileUtils.mkdir_p(File.join(workspace, 'META-INF'))
          File.write(File.join(workspace, 'META-INF', 'container.xml'), CONTAINER_XML)
          File.write(File.join(workspace, 'mimetype'), 'application/epub+zip')

          # --- Phase: zip（mimetype を無圧縮で先頭に・ほかは並べた素材だけ） ---
          archive = File.expand_path(output)
          FileUtils.rm_f(archive)
          members = ['META-INF/container.xml', *[OPF_FILE, NAV_FILE, *items.map(&:href)].map { "#{PACKAGE_DIR}/#{it}" }]
          zipped = system('zip', '-q', '-X', '-0', archive, 'mimetype', chdir: workspace) &&
                   system('zip', '-q', '-X', '-9', archive, *members, chdir: workspace)
          raise "EPUB を zip にできませんでした: #{output}" unless zipped

          output
        end

        def opf_xml(metadata, items, spine)
          manifest = [Item.new(href: NAV_FILE, media_type: media_type(NAV_FILE), properties: 'nav'), *items].map do |item|
            props = item.properties ? %( properties="#{item.properties}") : ''
            %(    <item id="#{item_id(item.href)}" href="#{h(item.href)}" media-type="#{item.media_type}"#{props}/>)
          end
          itemrefs = spine.map { %(    <itemref idref="#{item_id(it.href)}" properties="page-spread-#{it.side}"/>) }
          meta = metadata.meta.map { |name, content| %(    <meta name="#{h(name)}" content="#{h(content)}"/>) }
          cover = items.find { it.properties.to_s.split.include?('cover-image') }
          meta.unshift(%(    <meta name="cover" content="#{item_id(cover.href)}"/>)) if cover

          <<~XML
            <?xml version="1.0" encoding="UTF-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid" xml:lang="#{h(metadata.language)}"
                     prefix="rendition: http://www.idpf.org/vocab/rendition/#">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="bookid">#{h(metadata.identifier)}</dc:identifier>
                <dc:title>#{h(metadata.title)}</dc:title>
                <dc:creator>#{h(metadata.creator)}</dc:creator>
                <dc:language>#{h(metadata.language)}</dc:language>
                <meta property="dcterms:modified">#{Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ')}</meta>
                <meta property="rendition:layout">pre-paginated</meta>
                <meta property="rendition:spread">landscape</meta>
                <meta property="rendition:orientation">auto</meta>
            #{meta.join("\n")}
              </metadata>
              <manifest>
            #{manifest.join("\n")}
              </manifest>
              <spine page-progression-direction="#{metadata.progression}">
            #{itemrefs.join("\n")}
              </spine>
            </package>
          XML
        end

        # 目次と道しるべ（landmarks）。道しるべは本文の始まりだけを載せる。表紙は XHTML のページを
        # 持たない（表紙はページの並びに入れない。§5.4）ので、道しるべから指せない
        def nav_xhtml(metadata, toc, first_page)
          entries = toc.map { %(        <li><a href="#{h(it.href)}">#{h(it.label)}</a></li>) }
          <<~XHTML
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="#{h(metadata.language)}" lang="#{h(metadata.language)}">
            <head>
              <meta charset="UTF-8"/>
              <title>#{h(metadata.title)}</title>
            </head>
            <body>
              <nav epub:type="toc" id="toc">
                <h1>目次</h1>
                <ol>
            #{entries.join("\n")}
                </ol>
              </nav>
              <nav epub:type="landmarks" id="landmarks" hidden="hidden">
                <ol>
                  <li><a epub:type="bodymatter" href="#{h(first_page)}">本文</a></li>
                </ol>
              </nav>
            </body>
            </html>
          XHTML
        end

        # manifest の id。パッケージの中の位置から作る（XML の名前は英字で始める）
        def item_id(href) = "item-#{href.gsub(/[^A-Za-z0-9]+/, '-')}"

        def h(value) = CGI.escapeHTML(value.to_s)
      end
    end
  end
end
