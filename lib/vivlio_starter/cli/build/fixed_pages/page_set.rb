# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/build/fixed_pages/page_set.rb
# ================================================================
# 責務:
#   固定レイアウト（絵本）の本の全ページ。catalog.yml の CHAPTERS: の順に原稿をつなぎ、
#   紙のページに番号を振り、ファイルと画像を見る検査をする（picture-book-spec.md §2・§4.3）。
#
#   🔴 見開き（@spread）が奇数ページから始まる … 左右の半分が入れ替わって組まれる
#   🔴 絵のファイルが無い                       … 絵の無いページが組み上がる
#   🟡 絵に alt が無い                          … 読み上げと Kindle の画像のページの代替テキストになる
#   🟡 絵の縦横比がページと 3% を超えて違う     … ページを覆うように切ると、絵の端が欠ける
#   🟡 動画（video-spec.md §2.3・§6.1）         … url= が無い（PDF・Kindle を作るときだけ）・ページいっぱいの
#                                                  動画の alt が無い・動画の縦横比がページと違う（ポスター画像が
#                                                  無ければ ffprobe で測る）・ポスター画像と動画の縦横比が違う
#   動画のファイルとポスター画像の有無（🔴）は Guards::VideoCheck が、リフローの本と同じ文面で見る。
#
# 原稿の読み取りの指摘（Manuscript）もここに集める。build と preflight と Guards が同じ一覧を読む。
# ================================================================

require_relative 'manuscript'
require_relative '../catalog_loader'

module VivlioStarter
  module CLI
    module Build
      module FixedPages
        # 紙の 1 ページ。side は見開きの左右（:left・:right）で、見開きでないページは nil。
        # lead は、原稿の 1 ページ（見開きなら 2 枚）の先の 1 枚か（題を目次に載せるのは先の 1 枚だけ）
        Sheet = Data.define(:number, :page, :side, :lead)

        # 本の全ページ
        class PageSet
          # 絵とページの縦横比の差が、これを超えたら知らせる（覆うように切ると、端が 1.5% ずつ欠ける）
          ASPECT_TOLERANCE = 0.03

          attr_reader :pages, :sheets, :findings, :page_mm

          # 本のページを読む。catalog.yml が無ければ contents/ の名前の順
          # @param image_size [#call] 画像の寸法を返す（テストで差し替える）
          # @param url_used [Boolean] url= が紙面に出る出力先（閲覧用 PDF・入稿用 PDF・Kindle）を作るか。
          #   クリーン EPUB だけなら動画が再生できるので、url= が無くても知らせない
          def self.load(contents_dir: Common::CONTENTS_DIR, traits: Common.traits, page_mm: current_page_mm,
                        image_size: Common.method(:image_size), url_used: url_used?,
                        video_tools: PreProcessCommands::VideoTools.current)
            order = CatalogLoader.book_order
            order = Dir[File.join(contents_dir, '*.md')].map { File.basename(it, '.md') }.reject { it.start_with?('_') }.sort if order.empty?
            sources = order.filter_map do |basename|
              path = File.join(contents_dir, "#{basename}.md")
              [basename, File.read(path, encoding: 'utf-8')] if File.file?(path)
            end
            new(sources, traits:, page_mm:, image_size:, url_used:, video_tools:)
          end

          # リフローの本の前処理（MarkdownPreprocessor#validate_videos!）と同じ判定
          def self.url_used?
            targets = BuildPlan.current.targets
            targets.pdf || targets.print_pdf || targets.kindle
          end

          # 絵のパス（本のルートからの相対）。書いたとおりに無ければ images/ の下を見る。無ければ nil
          def self.resolve_image(image)
            [image, File.join(Common::IMAGES_DIR, image)].find { File.file?(it) }
          end

          # 判型の幅と高さ（mm）。book.yml の page から
          def self.current_page_mm
            page_cfg = PreProcessCommands::FrontmatterGenerator.safe_config_hash(Common::CONFIG.page) || {}
            Common.resolve_page_size(page_cfg).map { Units.length_to_mm(it) }
          end

          # @param sources [Array(String, String)] [basename, 原稿の全文] を本の順に
          # @param video_tools [PreProcessCommands::VideoTools] ffprobe（動画の縦横比。テストで差し替える）
          def initialize(sources, traits:, page_mm:, image_size:, url_used: true,
                         video_tools: PreProcessCommands::VideoTools.current)
            @video_tools = video_tools
            @traits = traits
            @page_mm = page_mm
            @image_size = image_size
            @url_used = url_used
            @pages = []
            @findings = []
            sources.each do |basename, text|
              pages, findings = Manuscript.parse(text, file: "#{basename}.md")
              @pages.concat(pages)
              @findings.concat(findings)
            end
            @sheets = number_sheets
            @pages.each do |page|
              check_image(page)
              check_videos(page)
            end
          end

          # 原稿のファイル（10-mori.md）の紙のページ
          def sheets_of(file) = @sheets.select { it.page.file == file }

          def errors = @findings.select(&:error?)
          def warnings = @findings.select(&:warn?)

          private

          # 1 ページ目は奇数（1 枚だけで見える側）。見開きは偶数ページから始め、先のページは
          # 左綴じなら左、右綴じなら右に来る
          def number_sheets
            number = 1
            @pages.flat_map do |page|
              sheets = if page.spread?
                         check_spread_parity(page, number)
                         first, second = @traits.binding == :rtl ? %i[right left] : %i[left right]
                         [Sheet.new(number:, page:, side: first, lead: true),
                          Sheet.new(number: number + 1, page:, side: second, lead: false)]
                       else
                         [Sheet.new(number:, page:, side: nil, lead: true)]
                       end
              number += page.page_count
              sheets
            end
          end

          def check_spread_parity(page, number)
            return if number.even?

            error(page, "見開き（@spread）が #{number} ページ（奇数）から始まっています",
                  '→ 前に 1 ページ足すか、@spread の前に @page blank を入れてください' \
                  '（見開きは偶数ページから始まります。1 ページ目は 1 枚だけで見える側です）')
          end

          def check_image(page)
            return unless page.image

            path = self.class.resolve_image(page.image)
            unless path
              return error(page, "絵のファイルが見つかりません: #{page.image}",
                           '→ ファイルの名前を確かめるか、絵を images/ に置いて image=images/… と書いてください')
            end
            check_alt(page)
            check_aspect(page, path)
          end

          def check_alt(page)
            return unless page.alt.to_s.strip.empty?

            directive = page.spread? ? '@spread' : '@page'
            warning(page, "絵に alt がありません: #{page.image}",
                    "→ #{directive} image=#{page.image} alt=\"森の入り口に立つ、まるくん\" のように、絵の説明を書いてください" \
                    '（読み上げと、Kindle の画像のページの代替テキストに使われます）')
          end

          def check_aspect(page, path)
            return if page.contain? || @page_mm.any?(&:nil?)

            size = @image_size.call(path)
            return unless size

            width, height = size
            page_ratio = @page_mm[0] * page.page_count / @page_mm[1]
            return if ((width.to_f / height) / page_ratio - 1).abs <= ASPECT_TOLERANCE

            fitted = (width / page_ratio).round
            paper = "#{format_mm(@page_mm[0] * page.page_count)}×#{format_mm(@page_mm[1])}mm"
            warning(page, "絵の縦横比が#{page.spread? ? '見開き' : 'ページ'}と合いません（絵 #{width}×#{height}px・#{paper}）",
                    "→ 絵を #{width}×#{fitted}px（幅はそのままで高さを合わせた大きさ）に作り直すか、" \
                    '切らずに収めるなら fit=contain を付けてください（今はページを覆うように、絵の端が切れます）')
          end

          # 動画の 🟡（video-spec.md §2.3・§6.1）。ファイルの有無の 🔴 は Guards::VideoCheck
          def check_videos(page)
            if (video = page.video)
              name = File.basename(video.src)
              check_video_url(video, page.line, page)
              if video.alt.strip.empty?
                warning(page, "動画に alt がありません: #{name}",
                        "→ @page video=#{video.src} alt=\"池を跳び越えるうさぎ\" のように、動画の説明を書いてください" \
                        '（読み上げと、Kindle の画像のページの代替テキストに使われます）')
              end
              check_page_aspect(page, name, video_size(video, page))
            end
            page.videos.each { check_video_url(it.video, it.line, page) }
            [(page.video && [page.video, page.line]), *page.videos.map { [it.video, it.line] }].compact.each do |video, line|
              aspect = PreProcessCommands::VideoTransformer.poster_aspect_warning(
                video, chapter_of(page), tools: @video_tools, image_size: @image_size
              )
              @findings << Finding.new(severity: :warn, file: page.file, line:, **aspect) if aspect
            end
          end

          def chapter_of(page) = File.basename(page.file, '.md')

          # 動画の画面の大きさ。ポスター画像を書いていればその画素数（ポスター画像は動画のこまと同じ縦横比。
          # 違えば VideoTransformer.poster_aspect_warning が示す）、書いていなければ ffprobe で動画を測る
          # @return [Array(Integer, Integer), nil]
          def video_size(video, page)
            if video.poster
              poster = video.poster_path(chapter_of(page))
              return File.file?(poster) ? @image_size.call(poster) : nil
            end
            path = video.video_path(chapter_of(page))
            probe = @video_tools.available? && File.file?(path) && @video_tools.probe(path)
            probe ? [probe.width, probe.height] : nil
          end

          def check_video_url(video, line, page)
            return if video.url || !@url_used

            name = File.basename(video.src)
            @findings << Finding.new(severity: :warn, file: page.file, line:,
                                     message: "動画 #{name} には url= がないので、PDF と Kindle ではポスター画像だけになります",
                                     detail: "→ url=https://example.com/videos/#{File.basename(name, '.*')} のように、Web 上の同じ動画の場所を書いてください")
          end

          # ページいっぱいの動画は、絵と同じくページを覆うように切る。動画の縦横比は、ポスター画像を書いていれば
          # その画素数（ポスター画像と動画の違いは VideoTransformer.poster_aspect_warning が示す）、書いていなければ
          # ffprobe で測った動画の画素数で見る
          # @param size [Array(Integer, Integer), nil] video_size の値
          def check_page_aspect(page, name, size)
            return if page.contain? || @page_mm.any?(&:nil?) || size.nil?
          
            width, height = size
            page_ratio = @page_mm[0] / @page_mm[1]
            return if ((width.to_f / height) / page_ratio - 1).abs <= ASPECT_TOLERANCE
          
            source = page.video.poster ? "ポスター画像" : "動画"
            warning(page, "動画 #{name} の縦横比がページと合いません（#{source} #{width}×#{height}px・" \
                          "#{format_mm(@page_mm[0])}×#{format_mm(@page_mm[1])}mm）",
                    "→ 切らずにページへ収めるなら fit=contain を付けてください（今はページを覆うように、動画の端が切れます）")
          end
          
          def format_mm(value) = value.round(1).then { it == it.to_i ? it.to_i.to_s : it.to_s }

          def error(page, message, detail) = @findings << Finding.new(severity: :error, file: page.file, line: page.line, message:, detail:)
          def warning(page, message, detail) = @findings << Finding.new(severity: :warn, file: page.file, line: page.line, message:, detail:)
        end
      end
    end
  end
end
