# frozen_string_literal: true

# ================================================================
# Test: guards/video_check_test.rb
# ================================================================
# テスト対象:
#   Guards::VideoCheck（動画の書き方の 🔴。video-spec.md §6.1）
#   - 動画・ポスター画像が無い・.mp4 でない・URL の動画・行の途中・url= の形・ポスター画像の無い動画
#   - 置き場どおりの動画は通す（ほかの章の動画は videos/<章>/ からのパス）
#   - 固定レイアウトの本（絵本）は、ページいっぱいの動画とページの中の動画を同じ文面で見る（S10-3）
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'vivlio_starter/cli/loader'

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
        assert_equal ['→ ffmpeg -i clip.mov -c:v libx264 -pix_fmt yuv420p -c:a aac -movflags +faststart clip.mp4 で書き出し、' \
                      '![…](clip.mp4) にしてください'], violations[3].detail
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

      private

      def check(text, layout: 'reflowable')
        original = Common::CONFIG
        Dir.mktmpdir('vs-video-check') do |dir|
          Dir.chdir(dir) do
            FileUtils.mkdir_p(%w[contents videos/12-tutorial videos/11-intro images/12-tutorial images/11-intro])
            %w[videos/12-tutorial/clip.mp4 videos/11-intro/intro.mp4 images/12-tutorial/clip.jpg
               images/11-intro/intro.jpg].each { File.write(it, '') }
            File.write('contents/12-tutorial.md', text)
            Common.install_configuration!(Common.wrap_config({ page: { layout: } }))
            return Guards::VideoCheck.new.validate
          end
        end
      ensure
        Common.install_configuration!(original)
      end
    end
  end
end
