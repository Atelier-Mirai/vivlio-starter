# frozen_string_literal: true

require 'open3'
require_relative '../../common'

module VivlioStarter
  module CLI
    module Build
      module Epub
        # クリーン EPUB の大きさの 🟡（video-spec.md §6.2・picture-book-spec.md §4.2）。
        #
        # ストアには上限がある（Kobo は 100 MB）。動画を入れた本はすぐ超えるので、大きい順に 5 本までの動画と
        # 大きさを並べ、縮める ffmpeg の命令の例を示す。動画の一覧は --log でも出す（既定の出力には、超えた
        # ときだけ載る）。Kindle と PDF には動画が入らないので、クリーン EPUB だけを見る。
        #
        # 動画の無いリフローの本は、超えても何も出さない（動画を足す前の出力を変えない。video-spec.md §4.2）。
        # 固定レイアウトの本（絵本）は、絵が中身なので、動画が無くても絵の直し方を示す（image_hint）。
        module SizeReport
          module_function

          LIMIT_BYTES = 100 * 1024 * 1024
          # 🟡 に並べる動画の数
          LISTED_VIDEOS = 5
          # パッケージの中の動画（EPUB/videos/… と videos/…）
          VIDEO_ENTRY = %r{(?:\A|/)(#{Common::VIDEOS_DIR}/.+\.mp4)\z}io
          # ffmpeg で変換した動画（PreProcessCommands::VideoAssets の videos/<章>/clip-<キー>.mp4）
          CONVERTED_ENTRY = %r{\A#{Common::VIDEOS_DIR}/(?<chapter>[^/]+)/(?<stem>.+)-\h{16}\.mp4\z}o

          # @param path [String] クリーン EPUB
          # @param image_hint [String, nil] 動画が無いときの直し方（固定レイアウトの本の絵）。nil なら動画が無いと何も出さない
          # @param limit [Integer] 上限のバイト数（テストで小さくする）
          def report(path, image_hint: nil, limit: LIMIT_BYTES)
            videos = video_entries(path)
            videos.each { |name, bytes| Common.log_info("[EPUB] 動画 #{name}（#{megabytes(bytes)} MB）") }
            size = File.size(path)
            return if size < limit
            return if videos.empty? && image_hint.nil?

            detail = videos.empty? ? [image_hint] : [video_list(videos), compress_hint(videos.first.first)]
            Common.log_warn("EPUB が 100 MB を超えました（#{megabytes(size)} MB。Kobo の上限は 100 MB です）", detail:)
          end

          # @return [Array<Array(String, Integer)>] [原稿で書いた動画の場所, バイト数] を大きい順に
          def video_entries(path)
            out, status = Open3.capture2('zipinfo', path, err: File::NULL)
            return [] unless status.success?

            out.lines.filter_map do |line|
              fields = line.chomp.split(/\s+/, 9)
              next unless fields.size == 9 && fields[3].match?(/\A\d+\z/) && (entry = fields[8][VIDEO_ENTRY, 1])

              [author_name(entry), fields[3].to_i]
            end.sort_by { -it[1] }
          rescue StandardError
            []
          end

          # 変換した動画は、著者が置いた元のファイル（videos/<章>/clip.mov）の名前で示す。同じ名前の .mp4 も
          # あれば、変換の元になりやすい .mp4 でないほうを選ぶ。変換した動画は著者の動画と同じ videos/<章>/ に
          # 入るので、著者が置いたファイルがあればその名前のまま示す
          def author_name(entry)
            return entry if File.exist?(entry)

            match = entry.match(CONVERTED_ENTRY) or return entry

            sources = Dir.glob(File.join(Common::VIDEOS_DIR, match[:chapter], "#{match[:stem]}.*"))
            sources.min_by { [it.end_with?('.mp4') ? 1 : 0, it] } || entry
          end

          def video_list(videos)
            listed = videos.first(LISTED_VIDEOS).map { |name, bytes| "#{name}（#{megabytes(bytes)} MB）" }
            listed << '…' if videos.size > LISTED_VIDEOS
            listed.join('・')
          end

          def compress_hint(name)
            file = File.basename(name)
            stem = File.basename(name, '.*')
            "→ 大きい動画を、ffmpeg -i #{file} -c:v libx264 -crf 28 -preset slow -c:a aac -b:a 96k #{stem}-small.mp4 " \
              'で縮めてください'
          end

          def megabytes(bytes) = format('%.1f', bytes / 1024.0 / 1024.0)
        end
      end
    end
  end
end
