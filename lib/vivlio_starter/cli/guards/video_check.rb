# frozen_string_literal: true

require_relative '../pre_process/video_transformer'
require_relative '../build/fixed_pages/page_set'
require_relative 'manuscript_scope'

module VivlioStarter
  module CLI
    module Guards
      # 動画の書き方のうち、組むと壊れた紙面や EPUB になるものを 🔴 で止める（video-spec.md §6.1）。
      # 動画のファイルやポスター画像が無い・URL の動画・行の途中の動画・url= の形・ffprobe で読めない動画。
      # ffmpeg が無ければ、.mp4 でない動画とポスター画像を書いていない動画も止める（あれば、組むときに
      # 変換し、最初のこまを切り出す。§5.1・§11 の 1）。どれも黙って組むと、PDF に空の枠が残るか、
      # EPUB に再生できない動画が入る。
      #
      # 🟡（url= が無い・読めない align=・絵本だけの属性・ポスター画像と動画の縦横比）は前処理の段が出す
      # （MarkdownPreprocessor#validate_videos!）。固定レイアウトの本（絵本）は、ページいっぱいの動画
      # （@page video=）とページの中の動画を FixedPages::PageSet の読み取りから拾い、同じ文面で見る
      # （🟡 は build page spreads の段が出す。video-spec.md §2.3）。
      class VideoCheck < BaseCheck
        include ManuscriptScope

        Video = PreProcessCommands::VideoTransformer

        # @param tools [PreProcessCommands::VideoTools] ffmpeg・ffprobe（テストで差し替える）
        def initialize(tools: PreProcessCommands::VideoTools.current, **)
          @tools = tools
          super(**)
        end

        # @return [Array<Violation>]
        def validate
          return validate_fixed if Common.traits.fixed?

          markdown_files.flat_map do |path|
            chapter = File.basename(path, '.md')
            Video.scan(File.read(path, encoding: 'utf-8')).flat_map do |video|
              problems(video, chapter).map do |message, detail|
                error("#{path}:#{video.line} - #{message}", detail: Array(detail))
              end
            end
          end
        end

        private

        # 絵本のページの動画。組む原稿のものだけを見る（ページの番号のために読むのは全部の原稿）
        def validate_fixed
          paths = markdown_files.to_h { [File.basename(it), it] }
          Build::FixedPages::PageSet.load(url_used: false, video_tools: @tools).pages.flat_map do |page|
            path = paths[page.file] or next []

            [page.video, *page.videos.map(&:video)].compact.flat_map do |video|
              problems(video, File.basename(page.file, '.md')).map do |message, detail|
                error("#{path}:#{video.line} - #{message}", detail: Array(detail))
              end
            end
          end
        end

        # @return [Array<Array(String, String | Array<String>)>] [見出し, 直し方]
        def problems(video, chapter)
          name = File.basename(video.src)
          return [remote_problem(video, name)] if video.remote?
          return [format_problem(name)] unless video.mp4? || @tools.available?

          found = []
          unless video.standalone
            found << ["動画 #{name} が行の途中にあります", '→ 動画は 1 行に 1 つ、前後を空行にして段落として置いてください']
          end
          path = video.video_path(chapter)
          if !File.file?(path)
            found << ["動画 #{name} が見つかりません", "→ #{path} に置いてください（原稿にはファイル名だけを書きます）"]
          elsif @tools.available? && !@tools.probe(path)
            found << ["動画 #{name} を読めません（動画のファイルでないか、壊れています）",
                      '→ 動画を再生できるアプリで開けるか確かめ、.mp4 に書き出し直してください']
          end
          found.concat(poster_problems(video, chapter, name))
          if video.url && !video.url.match?(%r{\Ahttps?://}i)
            found << ["動画 #{name} の url=#{video.url} は読めません", '→ url=https://example.com/videos/clip のように書いてください']
          end
          found
        end

        def remote_problem(_video, name)
          ["Web 上の動画 #{name} は、本に入れられません",
           '→ Web 上の動画は、ポスター画像と @qr:URL・リンクで案内してください（例: ![…](poster.jpg) と [動画を見る](https://…)）']
        end

        # ffmpeg が無いときだけ。あれば組むときに H.264 の .mp4 に変換する（video-spec.md §11 の 1）。
        # ffmpeg の無い著者には、ffmpeg の命令でなく、手元のアプリで書き出す道を示す
        def format_problem(name)
          stem = File.basename(name, '.*')
          ["動画 #{name} は .mp4 でないので、本に入れられません",
           ['→ vs doctor --fix で ffmpeg を入れると、組むときに .mp4 に変換します',
            "→ または、動画の編集アプリで .mp4（H.264）に書き出し、![…](#{stem}.mp4) にしてください"]]
        end

        # ポスター画像（video-spec.md §5.1）。書いていなければ、ffmpeg で最初のこまを切り出す
        def poster_problems(video, chapter, name)
          if video.poster
            path = video.poster_path(chapter)
            return [] if File.file?(path)

            return [["動画 #{name} のポスター画像 #{video.poster} が見つかりません",
                     "→ #{path} に置くか、poster= を外して最初のこまから作らせてください（ffmpeg が要ります）"]]
          end
          return [] if @tools.available?

          [["動画 #{name} にポスター画像がありません",
            "→ poster=#{File.basename(name, '.*')}.jpg のようにポスター画像を書くか、vs doctor --fix で ffmpeg を入れてください"]]
        end
      end
    end
  end
end
