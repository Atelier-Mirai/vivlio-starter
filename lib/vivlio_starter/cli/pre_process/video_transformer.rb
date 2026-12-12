# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/pre_process/video_transformer.rb
# ================================================================
# 責務:
#   リフローの本の動画の行 `![代わりの文](clip.mp4){poster=… url=… width=… align=…}` を読み、
#   契約 HTML の `figure.vs-video`（video-spec.md §3）へ置き換える。
#
#   - 読み取り（scan）は、組む前の 🔴（Guards::VideoCheck）と前処理の 🟡（warnings）と
#     置き換え（transform）が同じものを使う。原稿の字面だけを見て、ファイルの有無は見ない
#   - キャプションと番号（「動画 3-1」）は付けない。全章の前処理の後に CrossReferenceProcessor が、
#     showcase の図と同じく `<figure class="vs-video"` の行へ差し込む
#   - 動画の行は、画像のパスを直す段（ImagePathNormalizer）より前に HTML にする。後だと `.mp4` を
#     画像として images/<章>/ から探し、「画像が見つかりません」と代わりの画像にされる
#
# パス（video-spec.md §2.2）:
#   動画は videos/<章>/、ポスター画像は images/<章>/ から探す。`videos/…`・`images/…` で始まる
#   書き方は本のルートからのパスとして読む（ほかの章の動画・画像）。契約 HTML には、画像と同じく
#   asset_prefix を前に付けて書く。
# ================================================================

require 'cgi'
require_relative '../common'
require_relative '../masking'
require_relative 'markdown_utils'

module VivlioStarter
  module CLI
    module PreProcessCommands
      # 動画の行を読み、figure.vs-video に置き換える
      module VideoTransformer
        module_function

        # 動画として受け付ける入れ物と、🔴 で .mp4 への書き出しを示す入れ物（video-spec.md §6.1）
        VIDEO_EXTENSION = 'mp4'
        OTHER_VIDEO_EXTENSIONS = %w[mov webm m4v avi mkv].freeze
        VIDEO_EXTENSIONS = [VIDEO_EXTENSION, *OTHER_VIDEO_EXTENSIONS].freeze

        # 画像の記法で、ファイルが動画の拡張子のもの。行のどこにあっても拾う（行の途中も 🔴 で示すため）
        VIDEO_NOTATION = /!\[(?<alt>[^\]]*)\]\((?<src>[^)\s]+\.(?<ext>#{VIDEO_EXTENSIONS.join('|')}))\)(?:\{(?<attrs>[^{}\n]*)\})?/i

        # 属性の 1 つ: key="…"・key=値・.class
        ATTRIBUTE = /\G\s*(?:([A-Za-z_][\w-]*)=(?:"([^"]*)"|'([^']*)'|(\S+))|\.([\w-]+)|(\S+))/
        # リフローの本で受け付ける align=（画像と同じ）。固定レイアウトの位置の値は 🟡 で無視する
        REFLOW_ALIGNS = %w[left center right].freeze
        FIXED_ONLY_KEYS = %w[x y height].freeze
        # 画像の幅（CrossReferenceProcessor::IMAGE_WIDTH と同じ書き方。単位のない数は px）
        WIDTH_VALUE = /\A\d+(?:\.\d+)?(?:%|mm|cm|Q|in|pt|px|em|rem)?\z/

        # 代わりの表示のリンクの文面（video-spec.md §3。2026-12-12 ユーザー了承）
        FALLBACK_LINK_TEXT = '動画を見る'

        # 原稿の中の動画 1 つ。line は原稿の行番号、standalone は行にそれだけが書かれているか
        Video = Data.define(:alt, :src, :ext, :poster, :url, :width, :align, :classes, :fixed_keys, :line,
                            :standalone) do
          def mp4? = ext.casecmp?(VIDEO_EXTENSION)
          def remote? = src.match?(%r{\Ahttps?://}i)
          def video_path(chapter) = VideoTransformer.root_path(src, Common::VIDEOS_DIR, chapter)
          def poster_path(chapter) = poster && VideoTransformer.root_path(poster, Common::IMAGES_DIR, chapter)
        end

        # 原稿の動画を拾う（コードの中は見ない）
        # @param text [String] 原稿の全文
        # @return [Array<Video>]
        def scan(text)
          code = Masking.code_lines(text)
          text.lines(chomp: true).each.with_index(1).flat_map do |line, lineno|
            next [] if code.include?(lineno)

            plain = Masking.strip_inline_code(line)
            plain.to_enum(:scan, VIDEO_NOTATION).map do
              match = Regexp.last_match
              build_video(match, line: lineno, standalone: plain.strip == match[0])
            end
          end
        end

        # 本のルートからのパス。`videos/…`（`images/…`）で始まればそのまま、ほかは章のフォルダの下
        def root_path(name, dir, chapter)
          name.start_with?("#{dir}/") ? name : File.join(dir, chapter, name)
        end

        # 前処理の 🟡（video-spec.md §6.1）。組む前の 🔴 は Guards::VideoCheck が出す
        # @return [Array<Hash>] { line:, message:, detail: }
        def warnings(text)
          scan(text).select(&:standalone).flat_map do |video|
            name = File.basename(video.src)
            found = []
            if video.alt.strip.empty?
              found << { line: video.line, message: "動画 #{name} の代わりの文がありません",
                         detail: "→ ![動画の中身を一文で](#{video.src}) のように書いてください（再生できない読者と読み上げに使います）" }
            end
            unless video.url
              found << { line: video.line, message: "動画 #{name} に url= がありません",
                         detail: '→ url=https://… を書くと、PDF と Kindle ではリンク、入稿用 PDF では QR コードで動画へ案内できます' }
            end
            ignored = video.fixed_keys.map { "#{it}=" } + (video.align && !REFLOW_ALIGNS.include?(video.align) ? ["align=#{video.align}"] : [])
            unless ignored.empty?
              found << { line: video.line, message: "動画 #{name} の #{ignored.join('・')} は、絵本のページでだけ使えます（無視します）",
                         detail: '→ 配置は align=left・center・right で書いてください' }
            end
            found
          end
        end

        # 行にそれだけが書かれた .mp4 の動画を figure.vs-video にする。ほかの形（行の途中・ほかの入れ物・URL）は
        # Guards::VideoCheck が組む前に止めるので、ここでは触らない
        # @param content [String] 前処理の途中の Markdown
        # @param chapter [String] 章のファイル名の拡張子を除いた部分（12-tutorial）
        # @param image_size [#call] 画像の画素の大きさを返す（テストで差し替える）
        def transform(content, chapter:, image_size: Common.method(:image_size))
          protected_text, spans = MarkdownUtils.extract_code_spans(content)
          replaced = protected_text.lines.map do |line|
            match = line.chomp.strip.match(/\A#{VIDEO_NOTATION}\z/o)
            next line unless match

            video = build_video(match, line: 0, standalone: true)
            next line unless video.mp4? && !video.remote? && video.poster

            figure_html(video, chapter:, image_size:)
          end
          MarkdownUtils.restore_code_spans(replaced.join, spans)
        end

        # --- 内部 -----------------------------------------------------------

        def build_video(match, line:, standalone:)
          attrs = read_attributes(match[:attrs])
          Video.new(alt: match[:alt], src: match[:src], ext: match[:ext], poster: attrs[:values]['poster'],
                    url: attrs[:values]['url'], width: attrs[:values]['width'], align: attrs[:values]['align'],
                    classes: attrs[:classes], fixed_keys: attrs[:values].keys & FIXED_ONLY_KEYS, line:, standalone:)
        end

        # @return [Hash] { values: { 'poster' => …, … }, classes: [...] }
        def read_attributes(source)
          values = {}
          classes = []
          source.to_s.scan(ATTRIBUTE) do |key, double, single, bare, klass, _word|
            if klass
              classes << klass
            elsif key
              values[key] = double || single || bare
            end
          end
          { values:, classes: }
        end

        def figure_html(video, chapter:, image_size:)
          prefix = Common.asset_prefix
          poster = "#{prefix}#{video.poster_path(chapter)}"
          alt = CGI.escapeHTML(video.alt)
          size = image_size.call(video.poster_path(chapter))
          video_attrs = [%(src="#{prefix}#{video.video_path(chapter)}"), %(poster="#{poster}"),
                         (%(width="#{size[0]}" height="#{size[1]}") if size), 'controls',
                         (%(data-vs-url="#{CGI.escapeHTML(video.url)}") if video.url), %(aria-label="#{alt}")].compact
          link = video.url ? %( <a href="#{CGI.escapeHTML(video.url)}">#{FALLBACK_LINK_TEXT}</a>) : ''
          <<~HTML
            <figure#{figure_class(video)}#{figure_style(video)}>
            <video #{video_attrs.join(' ')}>
            <p class="vs-video-fallback"><img src="#{poster}" alt="#{alt}">#{link}</p>
            </video>
            </figure>
          HTML
        end

        # 配置と著者のクラス（画像の図と同じ align-*。CrossReferenceProcessor#class_attr）
        def figure_class(video)
          classes = ['vs-video']
          classes << "align-#{video.align}" if REFLOW_ALIGNS.include?(video.align)
          %( class="#{[*classes, *video.classes].join(' ')}")
        end

        def figure_style(video)
          return '' unless video.width&.match?(WIDTH_VALUE)

          width = video.width.match?(/\A[\d.]+\z/) ? "#{video.width}px" : video.width
          %( style="width: #{width}")
        end
      end
    end
  end
end
