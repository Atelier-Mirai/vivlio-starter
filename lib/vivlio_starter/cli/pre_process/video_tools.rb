# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/pre_process/video_tools.rb
# ================================================================
# 責務:
#   動画の外部の道具（ffmpeg・ffprobe）を呼ぶ低い層（video-spec.md §5）。
#   - probe          … 符号化の名前と、表示の向きに直した幅・高さ（ffprobe）
#   - extract_poster … 最初のこまを JPEG に切り出す（ポスター画像。§5.1）
#   - convert        … H.264 の .mp4 に変換する（§11 の 1）
#
# なぜ必須にしないのか（§5.2）:
#   要るのは、ポスター画像を書いていない動画と .mp4 でない動画のある本だけである。Homebrew の
#   ffmpeg は依存が多く、動画を使わない著者の vs doctor --fix を重くしない。無ければ
#   Guards::VideoCheck が 🔴 で止め、vs doctor --fix を示す。
#
# テスト:
#   上位（VideoAssets・Guards::VideoCheck・FixedPages::PageSet）は、このクラスと同じ形の
#   偽物（available?・version・probe・extract_poster・convert）を受け取る。
# ================================================================

require 'json'
require 'open3'
require_relative '../common'

module VivlioStarter
  module CLI
    module PreProcessCommands
      # ffmpeg・ffprobe を呼ぶ既定の実装
      class VideoTools
        # ffprobe で読んだ動画。width・height は回転の情報を当てた後の、画面に出る向きの画素数
        Probe = Data.define(:codec, :width, :height)

        # H.264 の .mp4 へ変換する引数（video-spec.md §6.1 の文面の例と同じ）。幅と高さを偶数に
        # そろえる scale を足す（yuv420p の H.264 は奇数の画素数を受け付けず、変換が失敗する）
        CONVERT_ARGS = %w[-c:v libx264 -pix_fmt yuv420p -vf scale=trunc(iw/2)*2:trunc(ih/2)*2
                          -c:a aac -movflags +faststart].freeze

        # ビルドの中で共有する既定の道具（ffmpeg の有無と版を何度も調べない）
        def self.current = @current ||= new

        # ffmpeg と ffprobe の両方が起動できるか。ffprobe は Homebrew の ffmpeg に同梱される
        def available?
          return @available if defined?(@available)

          @available = runnable?('ffmpeg') && runnable?('ffprobe')
        end

        # ffmpeg の版（キャッシュのキーの一部。版が変われば作り直す）。取れなければ空文字
        def version
          return @version if defined?(@version)

          out, status = Open3.capture2('ffmpeg', '-version', err: File::NULL)
          @version = status.success? ? out.lines.first.to_s.strip : ''
        rescue StandardError
          @version = ''
        end

        # @param path [String] 動画のファイル
        # @return [Probe, nil] 読めなければ nil（壊れた動画・動画でないファイル）
        def probe(path)
          out, status = Open3.capture2('ffprobe', '-v', 'error', '-select_streams', 'v:0',
                                       '-show_entries', 'stream=codec_name,width,height:stream_tags=rotate:' \
                                                        'stream_side_data=rotation',
                                       '-of', 'json', path, err: File::NULL)
          return nil unless status.success?

          stream = JSON.parse(out).fetch('streams', []).first
          return nil unless stream && stream['width'].to_i.positive? && stream['height'].to_i.positive?

          width = stream['width'].to_i
          height = stream['height'].to_i
          # 縦に撮った携帯電話の動画は、横長の画素に「90 度回す」情報が付いている
          width, height = height, width if (rotation(stream) % 180).nonzero?
          Probe.new(codec: stream['codec_name'].to_s, width:, height:)
        rescue StandardError
          nil
        end

        # 最初のこまを JPEG に切り出す（video-spec.md §5.1）。大きさは動画の画素のまま
        # @return [Boolean] 書けたか
        def extract_poster(src, dest)
          run('ffmpeg', '-v', 'error', '-y', '-ss', '0', '-i', src, '-frames:v', '1', '-q:v', '2', dest) && File.size?(dest)
        end

        # H.264 の .mp4 に変換する（video-spec.md §11 の 1）
        # @return [Boolean] 書けたか
        def convert(src, dest)
          run('ffmpeg', '-v', 'error', '-y', '-i', src, *CONVERT_ARGS, dest) && File.size?(dest)
        end

        private

        def runnable?(cmd)
          _out, status = Open3.capture2e(cmd, '-version')
          status.success?
        rescue StandardError
          false
        end

        def run(*argv)
          _out, status = Open3.capture2e(*argv)
          status.success?
        rescue StandardError
          false
        end

        # 回転の角度。新しい ffmpeg は side_data の rotation（-90 など）、古いものは tags の rotate（"90"）
        def rotation(stream)
          side = Array(stream['side_data_list']).find { it.key?('rotation') }
          (side ? side['rotation'] : stream.dig('tags', 'rotate')).to_i
        end
      end
    end
  end
end
