# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/pre_process/video_transformer.rb
# ================================================================
# 責務:
#   リフローの本の動画の行 `![代替テキスト](clip.mp4){poster=… url=… width=… align=…}` を読み、
#   契約 HTML の `figure.vs-video`（video-spec.md §3）へ置き換える。
#
#   - 読み取り（scan）は、組む前の 🔴（Guards::VideoCheck）と前処理の 🟡（warnings）と
#     置き換え（transform）が同じものを使う。原稿の字面だけを見て、ファイルの有無は見ない
#   - キャプションと番号（「動画 3-1」）は付けない。全章の前処理の後に CrossReferenceProcessor が、
#     showcase の図と同じく `<figure class="vs-video"` の行へ差し込む
#   - ポスター画像の切り出しと、.mp4 でない動画・H.264 でない動画の変換は VideoAssets が ffmpeg で行う（S10-4）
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
require_relative 'video_assets'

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
        # align= の語（video-spec.md §2.3）。縦と横を 1 語ずつ、どちらから書いてもよく、省いた向きは真ん中。
        # リフローの本は横の語だけを使い（画像と同じ left・center・right）、縦の語は流れる紙面では意味がないので捨てる
        VERTICAL_ALIGNS = %w[top center bottom].freeze
        HORIZONTAL_ALIGNS = %w[left center right].freeze
        FIXED_ONLY_KEYS = %w[x y height].freeze
        # 絵本のページの行（@page video=… poster=…）。属性は ATTRIBUTE で読む
        PAGE_VIDEO_LINE = /^[ \t]*@page\b([^\n]*\bvideo=[^\n]*)$/
        # url= の値がドメイン名で始まるか（`example.com/clip`）。そうなら https:// を補う
        BARE_DOMAIN = %r{\A(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}(?=[/?#:]|\z)}i
        # 画像の幅（CrossReferenceProcessor::IMAGE_WIDTH と同じ書き方。単位のない数は px）
        WIDTH_VALUE = /\A\d+(?:\.\d+)?(?:%|mm|cm|Q|in|pt|px|em|rem)?\z/

        # ポスター画像と動画の縦横比の差が、これを超えたら知らせる（video-spec.md §6.1）
        POSTER_ASPECT_TOLERANCE = 0.02

        # 代わりの表示のリンクの文面（video-spec.md §3。2026-12-12 ユーザー了承）
        FALLBACK_LINK_TEXT = '動画を見る'

        # 原稿の中の動画 1 つ。line は原稿の行番号、standalone は行にそれだけが書かれているか
        Video = Data.define(:alt, :src, :ext, :poster, :url, :width, :align, :classes, :fixed_keys, :line,
                            :standalone) do
          def mp4? = ext.casecmp?(VIDEO_EXTENSION)
          def remote? = src.match?(%r{\Ahttps?://}i)
          def video_path(chapter) = VideoTransformer.root_path(src, Common::VIDEOS_DIR, chapter)
          def poster_path(chapter) = poster && VideoTransformer.root_path(poster, Common::IMAGES_DIR, chapter)
          # リフローの本の配置（align-left など）。読めない align= は nil
          def reflow_align = VideoTransformer.parse_align(align)&.last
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

        # align= の値を [縦, 横] に読む（video-spec.md §2.3）。`top-right`・`right-top`・`top`（横は真ん中）・
        # `center`。同じ向きの語を 2 つ書いたもの（`top-bottom`）と知らない語は nil
        # @param value [String, nil]
        # @return [Array(String, String), nil]
        def parse_align(value)
          return nil unless value

          words = value.downcase.split('-')
          return nil unless words.size.between?(1, 2)

          vertical = words.select { VERTICAL_ALIGNS.include?(it) && it != 'center' }
          horizontal = words.select { HORIZONTAL_ALIGNS.include?(it) && it != 'center' }
          centers = words.count('center')
          return nil unless vertical.size <= 1 && horizontal.size <= 1 && vertical.size + horizontal.size + centers == words.size

          [vertical.first || 'center', horizontal.first || 'center']
        end

        # 前処理の 🟡（video-spec.md §6.1）。組む前の 🔴 は Guards::VideoCheck が出す。
        # 代替テキストは画像と同じく求めない（2026-12-13 決定）
        # @param text [String] 原稿の全文
        # @param url_used [Boolean] url= が紙面に出る出力先（閲覧用 PDF・入稿用 PDF・Kindle）を作るか。
        #   クリーン EPUB だけなら動画が再生できるので、url= が無くても知らせない
        # @param chapter [String, nil] 章のファイル名の拡張子を除いた部分。渡すと、ポスター画像と動画の
        #   縦横比も見る（ファイルを読むので、ffprobe があるときだけ）
        # @param tools [VideoTools] ffmpeg・ffprobe（テストで差し替える）
        # @return [Array<Hash>] { line:, message:, detail: }
        def warnings(text, url_used: true, chapter: nil, tools: VideoTools.current, image_size: Common.method(:image_size))
          scan(text).select(&:standalone).flat_map do |video|
            name = File.basename(video.src)
            found = []
            if url_used && !video.url
              found << { line: video.line, message: "動画 #{name} には url= がないので、PDF と Kindle ではポスター画像だけになります",
                         detail: "→ url=https://example.com/videos/#{File.basename(name, '.*')} のように、Web 上の同じ動画の場所を書いてください" }
            end
            if video.align && !video.reflow_align
              found << { line: video.line, message: "動画 #{name} の align=#{video.align} は読めません（無視します）",
                         detail: '→ 配置は align=left・center・right で書いてください' }
            end
            unless video.fixed_keys.empty?
              keys = video.fixed_keys.map { "#{it}=" }.join('・')
              found << { line: video.line, message: "動画 #{name} の #{keys} は、絵本のページでだけ使えます（無視します）",
                         detail: '→ 配置は align=left・center・right で書いてください' }
            end
            aspect = chapter && poster_aspect_warning(video, chapter, tools:, image_size:)
            found << { line: video.line, **aspect } if aspect
            found
          end
        end

        # ポスター画像と動画の縦横比が 2% を超えて違えば 🟡（video-spec.md §6.1）。違うと、再生を始めたときに
        # 枠の大きさが変わる。ffprobe が無いとき・ファイルが無いとき（🔴 は Guards::VideoCheck）は見ない。
        # 絵本の動画（FixedPages::PageSet）も同じものを使う
        # @return [Hash, nil] { message:, detail: }
        def poster_aspect_warning(video, chapter, tools:, image_size:)
          return nil unless video.poster && !video.remote? && tools.available?

          video_path = video.video_path(chapter)
          poster_path = video.poster_path(chapter)
          return nil unless File.file?(video_path) && File.file?(poster_path)

          probe = tools.probe(video_path)
          poster = image_size.call(poster_path)
          return nil unless probe && poster

          ratio = (poster[0].to_f / poster[1]) / (probe.width.to_f / probe.height)
          return nil if (ratio - 1).abs <= POSTER_ASPECT_TOLERANCE

          { message: "動画 #{File.basename(video.src)} とポスター画像 #{File.basename(video.poster)} の縦横比が違います" \
                     "（動画 #{probe.width}×#{probe.height}px・ポスター画像 #{poster[0]}×#{poster[1]}px）",
            detail: "→ ポスター画像を動画と同じ縦横比（#{ratio_label(probe.width, probe.height)}）にしてください。" \
                    '違うと、再生を始めたときに枠の大きさが変わります' }
        end

        # 16:9 のような比。約分しても大きい数になる大きさ（1366×768 は 683:384）は、画素数のまま示す
        def ratio_label(width, height)
          divisor = width.gcd(height)
          w = width / divisor
          h = height / divisor
          [w, h].max <= 32 ? "#{w}:#{h}" : "#{width}×#{height}"
        end

        # 行にそれだけが書かれた動画を figure.vs-video にする。ほかの形（行の途中・URL）と、ffmpeg が無いのに
        # 要る動画（.mp4 でない・ポスター画像を書いていない）は Guards::VideoCheck が組む前に止めるので、
        # ここでは触らない
        # @param content [String] 前処理の途中の Markdown
        # @param chapter [String] 章のファイル名の拡張子を除いた部分（12-tutorial）
        # @param image_size [#call] 画像の画素の大きさを返す（テストで差し替える）
        # @param tools [VideoTools] ffmpeg・ffprobe（テストで差し替える）
        def transform(content, chapter:, image_size: Common.method(:image_size), tools: VideoTools.current)
          protected_text, spans = MarkdownUtils.extract_code_spans(content)
          replaced = protected_text.lines.map do |line|
            match = line.chomp.strip.match(/\A#{VIDEO_NOTATION}\z/o)
            next line unless match

            video = build_video(match, line: 0, standalone: true)
            next line unless buildable?(video, tools)

            figure_html(video, chapter:, image_size:, tools:)
          end
          MarkdownUtils.restore_code_spans(replaced.join, spans)
        end

        # 原稿が ffmpeg をどれだけ要るか（video-spec.md §5.2。vs doctor が本を組まずに見る）。
        #   :required … ポスター画像を書いていない動画か、.mp4 でない動画がある（無ければ組めない）
        #   :optional … 動画はあるが、どれも poster= のある .mp4（無ければ符号化と縦横比を検査しない）
        #   :none     … 動画が無い（ffmpeg について何も言わない）
        # 絵本のページいっぱいの動画（@page video=…）も数える
        # @param texts [Array<String>] 原稿の全文の並び
        # @return [Symbol]
        def ffmpeg_demand(texts)
          videos = texts.flat_map do |text|
            pages = text.scan(PAGE_VIDEO_LINE).flatten.filter_map do |attrs|
              values = read_attributes(attrs)[:values]
              values['video'] && [values['video'], values['poster']]
            end
            scan(text).reject(&:remote?).map { [it.src, it.poster] } + pages
          end
          return :none if videos.empty?

          needs = videos.any? { |src, poster| !poster || !File.extname(src).casecmp?(".#{VIDEO_EXTENSION}") }
          needs ? :required : :optional
        end

        # 組める動画か。.mp4 でない入れ物と、ポスター画像の切り出しには ffmpeg が要る
        def buildable?(video, tools)
          return false if video.remote?

          (video.mp4? && video.poster) || tools.available?
        end

        # --- 内部 -----------------------------------------------------------

        def build_video(match, line:, standalone:)
          attrs = read_attributes(match[:attrs])
          Video.new(alt: match[:alt], src: match[:src], ext: match[:ext], poster: attrs[:values]['poster'],
                    url: complete_url(attrs[:values]['url']), width: attrs[:values]['width'], align: attrs[:values]['align'],
                    classes: attrs[:classes], fixed_keys: attrs[:values].keys & FIXED_ONLY_KEYS, line:, standalone:)
        end

        # `url=example.com/clip` は https:// を補って読む（2026-12-13 決定）。ドメイン名と読めない値は
        # そのまま返し、Guards::VideoCheck が 🔴 で止める
        def complete_url(url)
          url&.match?(BARE_DOMAIN) ? "https://#{url}" : url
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

        def figure_html(video, chapter:, image_size:, tools:)
          <<~HTML
            <figure#{figure_class(video)}#{figure_style(video)}>
            #{video_html(video, chapter:, image_size:, tools:)}
            </figure>
          HTML
        end

        # 契約 HTML の <video> と、その中の代わりの表示（video-spec.md §3）。リフローの図と、絵本のページ
        # （FixedPages::Renderer。ページいっぱいの動画は video_class: 'vs-page-video'）が同じものを書く
        # @param video_class [String, nil] <video> のクラス
        # @param fallback_class [String, nil] 代わりの表示の <img> のクラス（ページいっぱいの動画は vs-page-image）
        # @param tools [VideoTools] ffmpeg・ffprobe（変換とポスター画像の切り出し。VideoAssets）
        # @return [String]
        # @raise [VideoAssets::Error] ffmpeg が要るのに無い・ffmpeg が失敗した
        def video_html(video, chapter:, image_size:, video_class: nil, fallback_class: nil, tools: VideoTools.current)
          assets = VideoAssets.resolve(video, chapter, tools:)
          poster = assets.poster
          alt = CGI.escapeHTML(video.alt)
          size = image_size.call(assets.poster_file)
          video_attrs = [(%(class="#{video_class}") if video_class), %(src="#{assets.src}"),
                         %(poster="#{poster}"), (%(width="#{size[0]}" height="#{size[1]}") if size), 'controls',
                         (%(data-vs-url="#{CGI.escapeHTML(video.url)}") if video.url),
                         (%(aria-label="#{alt}") unless alt.strip.empty?)].compact
          img_class = fallback_class ? %( class="#{fallback_class}") : ''
          link = video.url ? %( <a href="#{CGI.escapeHTML(video.url)}">#{FALLBACK_LINK_TEXT}</a>) : ''
          <<~HTML.chomp
            <video #{video_attrs.join(' ')}>
            <p class="vs-video-fallback"><img#{img_class} src="#{poster}" alt="#{alt}">#{link}</p>
            </video>
          HTML
        end

        # 配置と著者のクラス（画像の図と同じ align-*。CrossReferenceProcessor#class_attr）
        def figure_class(video)
          classes = ['vs-video']
          classes << "align-#{video.reflow_align}" if video.reflow_align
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
