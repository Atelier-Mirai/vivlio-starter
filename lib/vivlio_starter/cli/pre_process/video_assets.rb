# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/pre_process/video_assets.rb
# ================================================================
# 責務:
#   動画 1 本の、契約 HTML に書く動画とポスター画像の場所を決める（video-spec.md §5.1・§11 の 1）。
#
#   - 動画: .mp4 で H.264 なら、著者のファイル（videos/<章>/clip.mp4）をそのまま指す。.mp4 でない入れ物と
#     H.264 でない符号化は、ffmpeg で H.264 の .mp4 に変換したもの（videos/<章>/clip-<キー>.mp4）を指す
#   - ポスター画像: poster= を書いた動画はその画像（images/<章>/clip.jpg）。書いていない動画は、ffmpeg で
#     切り出した最初のこま（images/<章>/clip-<キー>.jpg）
#
#   作ったものは生成資産のキャッシュ（GeneratedAssetCache の video-poster・video-mp4）に置き、ワークスペースの
#   html/ の下へ写す。参照は数式の画像と同じく html/ からの相対で、asset_prefix を付けない。PDF の写しは
#   html/images/ を、EPUB の梱包は html/images/ と html/videos/ を拾う。
#
#   置き場は著者のファイルと同じ <章>/ の下にする（EPUB の中で、同じ章の動画と画像が一か所にまとまる）。
#   名前の後ろのキー（16 字）で、著者の clip.mp4・clip.jpg とぶつからない（video-spec.md §14.3 の 6）。
#
# キー（notation-implementation-guide.md §5.2）:
#   ['v1', 元の動画の SHA-256, ffmpeg の版] の SHA-256 の先頭 16 字。元の動画を差し替えたときと、ffmpeg を
#   上げたときだけ作り直す。
# ================================================================

require 'digest'
require_relative '../common'
require_relative 'generated_asset_cache'
require_relative 'video_tools'

module VivlioStarter
  module CLI
    module PreProcessCommands
      # 動画とポスター画像の、契約 HTML に書く場所を決める
      module VideoAssets
        module_function

        # 作れなかった（ffmpeg が無い・ffmpeg が失敗した）。Guards::VideoCheck が組む前に止めるので、
        # ここに来るのは、検査の後に動画が壊れたときか、ffmpeg が途中で失敗したときだけ
        class Error < StandardError; end

        POSTER_KIND = 'video-poster'
        MP4_KIND = 'video-mp4'
        KEY_SCHEMA = 'v1'
        # そのまま本に入れる符号化
        PLAYABLE_CODEC = 'h264'

        # src・poster は契約 HTML に書く値、poster_file はポスター画像のファイル（画素の大きさを測る）
        Resolved = Data.define(:src, :poster, :poster_file)

        # @param video [VideoTransformer::Video]
        # @param chapter [String] 章のファイル名の拡張子を除いた部分（12-tutorial）
        # @param tools [VideoTools] ffmpeg・ffprobe（テストで差し替える）
        # @return [Resolved]
        # @raise [Error] ffmpeg が要るのに無い・ffmpeg が失敗した
        def resolve(video, chapter, tools: VideoTools.current)
          prefix = Common.asset_prefix
          path = video.video_path(chapter)
          src = convert?(video, path, tools) ? converted(path, chapter, tools) : "#{prefix}#{path}"
          if video.poster
            poster_path = video.poster_path(chapter)
            return Resolved.new(src:, poster: "#{prefix}#{poster_path}", poster_file: poster_path)
          end

          poster = extracted_poster(path, chapter, tools)
          Resolved.new(src:, poster:, poster_file: File.join(Common::BUILD_HTML_DIR, poster))
        end

        # 変換が要るか。ffmpeg が無ければ .mp4 をそのまま使う（.mp4 でないものは Guards::VideoCheck が止めている）。
        # ffprobe で読めない .mp4 も変換しない（Guards::VideoCheck が「読めません」で止めている）
        def convert?(video, path, tools)
          return false unless tools.available?
          return true unless video.mp4?

          probe = tools.probe(path)
          !probe.nil? && probe.codec != PLAYABLE_CODEC
        end

        # 動画 1 本の内容のキー（ffmpeg の版を含む）
        def key(path, tools)
          Digest::SHA256.hexdigest([KEY_SCHEMA, file_digest(path), tools.version].join('|'))[0, 16]
        end

        # 大きい動画を組むたびに読み直さないよう、大きさと時刻が同じあいだは前の値を使う
        def file_digest(path)
          stat = File.stat(path)
          @digests ||= {}
          @digests[[File.expand_path(path), stat.size, stat.mtime]] ||= Digest::SHA256.file(path).hexdigest
        end

        # 変換するときは「変換しています…」、前のビルドで変換したものを使うときは「前に変換した」を、
        # 動画 1 本につき 1 行だけ出す（--log。video-spec.md §14.3 の 5）
        # @return [String] html/ からの参照（videos/<章>/clip-<キー>.mp4）
        def converted(path, chapter, tools)
          raise Error, "ffmpeg が無いので、#{path} を .mp4 に変換できません" unless tools.available?

          name = "#{File.basename(path, '.*')}-#{key(path, tools)}.mp4"
          dir = File.join(Common::VIDEOS_DIR, chapter)
          converting = false
          made = GeneratedAssetCache.fetch(MP4_KIND, [name], out_dir: File.join(Common::BUILD_HTML_DIR, dir)) do |cache|
            converting = true
            Common.log_info("[video] #{path} を H.264 の .mp4 に変換しています…")
            tools.convert(path, File.join(cache, name))
          end
          raise Error, "ffmpeg で #{path} を .mp4 に変換できませんでした" unless made

          Common.log_info("[video] #{path} は、前に変換した .mp4 を本に入れます") unless converting
          File.join(dir, name)
        end

        # @return [String] html/ からの参照（images/<章>/clip-<キー>.jpg）
        def extracted_poster(path, chapter, tools)
          raise Error, "ffmpeg が無いので、#{path} のポスター画像を作れません" unless tools.available?

          name = "#{File.basename(path, '.*')}-#{key(path, tools)}.jpg"
          dir = File.join(Common::IMAGES_DIR, chapter)
          made = GeneratedAssetCache.fetch(POSTER_KIND, [name], out_dir: File.join(Common::BUILD_HTML_DIR, dir)) do |cache|
            tools.extract_poster(path, File.join(cache, name))
          end
          raise Error, "ffmpeg で #{path} の最初のこまを切り出せませんでした" unless made

          Common.log_info("[video] #{path} のポスター画像は最初のこまです（ほかの絵にするなら poster= を書いてください）")
          File.join(dir, name)
        end
      end
    end
  end
end
