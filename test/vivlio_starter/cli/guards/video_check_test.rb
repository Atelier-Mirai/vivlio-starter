# frozen_string_literal: true

# ================================================================
# Test: guards/video_check_test.rb
# ================================================================
# テスト対象:
#   Guards::VideoCheck（動画の書き方の 🔴。video-spec.md §6.1）
#   - 動画・ポスター画像が無い・.mp4 でない・URL の動画・行の途中・url= の形・ポスター画像の無い動画
#   - 置き場どおりの動画は通す（ほかの章の動画は videos/<章>/ からのパス）
#   - 固定レイアウトの本（絵本）は、ページいっぱいの動画とページの中の動画を同じ文面で見る（S10-3）
#   - ffmpeg があれば .mp4 でない動画とポスター画像の無い動画を通し、ffprobe で読めない動画を止める（S10-4）
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'vivlio_starter/cli/loader'
require_relative '../../support/fake_video_tools'

module VivlioStarter
  module CLI
    class VideoCheckTest < Minitest::Test
      def test_should_stop_on_each_broken_way_of_writing_a_video
        violations = check(<<~MD)
          ![手順](clip.mp4){poster=clip.jpg url=https://example.com/clip}

          ![別の章](videos/11-intro/intro.mp4){poster=images/11-intro/intro.jpg}

          ![無い動画](lost.mp4){poster=clip.jpg}

          ![ポスターが無い](clip.mp4){poster=lost.jpg}

          ![ポスターを書いていない](clip.mp4)

          ![古い形](clip.mov)

          ![Web](https://example.com/a.mp4)

          文の途中の ![手順](clip.mp4){poster=clip.jpg}

          ![手順](clip.mp4){poster=clip.jpg url=clip}

          ![手順](clip.mp4){poster=clip.jpg url=example.com/clip}

          ```markdown
          ![コードの中](lost.mp4)
          ```
        MD

        assert(violations.all?(&:error?))
        assert_equal ['contents/12-tutorial.md:5 - 動画 lost.mp4 が見つかりません',
                      'contents/12-tutorial.md:7 - 動画 clip.mp4 のポスター画像 lost.jpg が見つかりません',
                      'contents/12-tutorial.md:9 - 動画 clip.mp4 にポスター画像がありません',
                      'contents/12-tutorial.md:11 - 動画 clip.mov は .mp4 でないので、本に入れられません',
                      'contents/12-tutorial.md:13 - Web 上の動画 a.mp4 は、本に入れられません',
                      'contents/12-tutorial.md:15 - 動画 clip.mp4 が行の途中にあります',
                      'contents/12-tutorial.md:17 - 動画 clip.mp4 の url=clip は読めません'],
                     violations.map(&:message)
        assert_equal ['→ videos/12-tutorial/lost.mp4 に置いてください（原稿にはファイル名だけを書きます）'],
                     violations.first.detail
        assert_equal ['→ vs doctor --fix で ffmpeg を入れると、組むときに .mp4 に変換します',
                      '→ または、動画の編集アプリで .mp4（H.264）に書き出し、![…](clip.mp4) にしてください'], violations[3].detail
      end

      def test_should_check_page_videos_and_videos_on_a_page_in_a_fixed_layout_book
        violations = check(<<~MD, layout: 'fixed')
          @page video=clip.mp4 poster=clip.jpg alt="手順"

          @page video=lost.mp4 poster=clip.jpg

          @page image=images/12-tutorial/clip.jpg alt="絵"

          ![古い形](clip.mov){poster=clip.jpg}

          ![ポスターを書いていない](clip.mp4){align=top-right}
        MD

        assert_equal ['contents/12-tutorial.md:3 - 動画 lost.mp4 が見つかりません',
                      'contents/12-tutorial.md:7 - 動画 clip.mov は .mp4 でないので、本に入れられません',
                      'contents/12-tutorial.md:9 - 動画 clip.mp4 にポスター画像がありません'],
                     violations.map(&:message)
      end

def test_should_let_ffmpeg_convert_and_extract_but_stop_a_video_ffprobe_cannot_read
  tools = FakeVideoTools.new(probes: { 'videos/12-tutorial/broken.mp4' => nil })
  violations = check(<<~MD, tools:)
    ![古い形](clip.mov)

    ![ポスターを書いていない](clip.mp4)

    ![壊れた動画](broken.mp4){poster=clip.jpg}

    ![無い動画](lost.mov)
  MD

  assert_equal ['contents/12-tutorial.md:5 - 動画 broken.mp4 を読めません（動画のファイルでないか、壊れています）',
                'contents/12-tutorial.md:7 - 動画 lost.mov が見つかりません'],
               violations.map(&:message)
  assert_equal ['→ 動画を再生できるアプリで開けるか確かめ、.mp4 に書き出し直してください'], violations.first.detail
end

      private

      def check(text, layout: 'reflowable', tools: FakeVideoTools.new(available: false))
        original = Common::CONFIG
        Dir.mktmpdir('vs-video-check') do |dir|
          Dir.chdir(dir) do
            FileUtils.mkdir_p(%w[contents videos/12-tutorial videos/11-intro images/12-tutorial images/11-intro])
            %w[videos/12-tutorial/clip.mp4 videos/12-tutorial/clip.mov videos/12-tutorial/broken.mp4
               videos/11-intro/intro.mp4 images/12-tutorial/clip.jpg images/11-intro/intro.jpg].each { File.write(it, '') }
            File.write('contents/12-tutorial.md', text)
            Common.install_configuration!(Common.wrap_config({ page: { layout: } }))
            return Guards::VideoCheck.new(tools:).validate
          end
        end
      ensure
        Common.install_configuration!(original)
      end
    end
  end
end
