# frozen_string_literal: true

# =============================================================================
# test/vivlio_starter/support/fake_video_tools.rb
#
# 偽の ffmpeg・ffprobe（PreProcessCommands::VideoTools と同じ形。video-spec.md §5）。
# ffmpeg のある機械と無い機械で、テストの結果が変わらないようにする。
#
#   FakeVideoTools.new(available: false)               … ffmpeg の無い機械
#   FakeVideoTools.new(probes: { 'videos/…/a.mp4' => FakeVideoTools.probe('hevc', 1920, 1080) })
#
# probe は、probes に無いパスは既定（H.264・1920×1080）を返す。nil を入れると「読めない動画」になる。
# 切り出しと変換は、書き先に小さな中身を書いて、呼ばれた元のパスを extracted・converted に積む。
# =============================================================================

require 'fileutils'
require 'vivlio_starter/cli/pre_process/video_tools'

class FakeVideoTools
  Probe = VivlioStarter::CLI::PreProcessCommands::VideoTools::Probe

  def self.probe(codec, width, height) = Probe.new(codec:, width:, height:)

  attr_reader :extracted, :converted

  def initialize(available: true, probes: {}, version: 'ffmpeg version test', succeed: true)
    @available = available
    @probes = probes
    @version = version
    @succeed = succeed
    @extracted = []
    @converted = []
  end

  def available? = @available
  def version = @version

  def probe(path) = @probes.fetch(path) { self.class.probe('h264', 1920, 1080) }

  def extract_poster(src, dest)
    @extracted << src
    @succeed && write(dest, 'jpeg')
  end

  def convert(src, dest)
    @converted << src
    @succeed && write(dest, 'mp4')
  end

  private

  def write(dest, body)
    FileUtils.mkdir_p(File.dirname(dest))
    File.write(dest, body)
    true
  end
end
