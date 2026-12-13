# frozen_string_literal: true

# ================================================================
# Test: build/fixed_pages/page_set_test.rb
# ================================================================
# テスト対象:
#   Build::FixedPages::PageSet（本の全ページの番号・見開きの左右と、ファイルを見る検査。
#   picture-book-spec.md §2.2・§4.3）
#   - 原稿のファイルをまたいで番号を振る。見開きの先のページは、左綴じなら左・右綴じなら右
#   - 🔴 見開きの奇数始まり・絵のファイルが無い / 🟡 alt が無い・縦横比が合わない（fit=contain は見ない）
#   - 動画の 🟡（url=・alt=・ページとの縦横比。ポスター画像が無ければ ffprobe で測る・ポスター画像と動画の縦横比）
# 画像の寸法と ffmpeg は差し替え（magick と ffprobe を走らせない）。
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'vivlio_starter/cli/loader'
require_relative '../../../support/fake_video_tools'

module VivlioStarter
  module CLI
    module Build
      module FixedPages
        class PageSetTest < Minitest::Test
          B5 = [182.0, 257.0].freeze
          # B5 の縦（182:257）と、その見開き（364:257）に合う寸法
          SIZES = { 'images/p01.jpg' => [1820, 2570], 'images/spread.jpg' => [3640, 2570],
                    'images/wide.jpg' => [1600, 1200], 'images/10-mori/hop.jpg' => [1920, 1080] }.freeze

          def test_should_number_sheets_across_files_with_spread_sides
            set = page_set(['10-mori', "@page image=images/p01.jpg alt=\"a\"\n\n@spread image=images/spread.jpg alt=\"b\"\n"],
                           ['20-yoru', "@page\n\nことば\n\n@page colophon\n"])

            assert_empty set.findings
            assert_equal [[1, nil, true], [2, :left, true], [3, :right, false], [4, nil, true], [5, nil, true]],
                         set.sheets.map { [it.number, it.side, it.lead] }
            assert_equal [4, 5], set.sheets_of('20-yoru.md').map(&:number)
          end

          def test_should_put_the_lead_sheet_of_a_spread_on_the_right_in_a_right_bound_book
            set = page_set(['10-mori', "@page image=images/p01.jpg alt=\"a\"\n\n@spread image=images/spread.jpg alt=\"b\"\n"],
                           writing_mode: :vertical)

            assert_equal [nil, :right, :left], set.sheets.map(&:side)
          end

          def test_should_stop_a_spread_that_starts_on_an_odd_page_and_a_missing_picture
            set = page_set(['10-mori', "@spread image=images/spread.jpg alt=\"b\"\n\n@page image=images/nai.jpg alt=\"c\"\n"])

            assert_equal [['contents/10-mori.md:1', '見開き（@spread）が 1 ページ（奇数）から始まっています'],
                          ['contents/10-mori.md:3', '絵のファイルが見つかりません: images/nai.jpg']],
                         set.errors.map { [it.location, it.message] }
            assert_match(/@page blank を入れてください/, set.errors.first.detail)
          end

          def test_should_warn_about_a_missing_alt_and_a_mismatched_aspect_ratio
            set = page_set(['10-mori', "@page image=images/wide.jpg\n\n@page image=wide.jpg alt=\"d\" fit=contain\n\n" \
                                       "@page image=images/p01.jpg alt=\"e\"\n"])

            assert_empty set.errors, 'image= に images/ を書き忘れても、images/ の下を見る'
            assert_equal [['contents/10-mori.md:1', '絵に alt がありません: images/wide.jpg'],
                          ['contents/10-mori.md:1', '絵の縦横比がページと合いません（絵 1600×1200px・182×257mm）']],
                         set.warnings.map { [it.location, it.message] }, 'fit=contain の絵と、ページに合う絵は知らせない'
            assert_match(/1600×2259px/, set.warnings.last.detail)
          end

          def test_should_warn_about_videos_without_url_alt_or_a_fitting_poster
            set = page_set(['10-mori', "@page video=hop.mp4 poster=hop.jpg\n\n" \
                                       "@page video=hop.mp4 poster=hop.jpg url=https://example.com/hop alt=\"a\" fit=contain\n\n" \
                                       "![とり](bird.mp4){poster=bird.jpg url=https://example.com/bird}\n\n" \
                                       "![さかな](fish.mp4){poster=fish.jpg}\n"])

            assert_equal [['contents/10-mori.md:1', '動画 hop.mp4 には url= がないので、PDF と Kindle ではポスター画像だけになります'],
                          ['contents/10-mori.md:1', '動画に alt がありません: hop.mp4'],
                          ['contents/10-mori.md:1', '動画 hop.mp4 の縦横比がページと合いません（ポスター画像 1920×1080px・182×257mm）'],
                          ['contents/10-mori.md:7', '動画 fish.mp4 には url= がないので、PDF と Kindle ではポスター画像だけになります']],
                         set.warnings.map { [it.location, it.message] }, 'fit=contain のページいっぱいの動画は縦横比を見ない'

            quiet = page_set(['10-mori', "@page video=hop.mp4 poster=hop.jpg alt=\"a\" fit=contain\n"], url_used: false)
            assert_empty quiet.findings, 'クリーン EPUB だけなら url= が無くても知らせない'
          end

def test_should_measure_a_page_video_without_a_poster_and_compare_a_poster_with_its_video
  tools = FakeVideoTools.new(probes: { 'videos/10-mori/tall.mp4' => FakeVideoTools.probe('h264', 1820, 2570),
                                       'videos/10-mori/wide.mp4' => FakeVideoTools.probe('h264', 1920, 1080),
                                       'videos/10-mori/hop.mp4' => FakeVideoTools.probe('h264', 1440, 1080) })
  set = page_set(['10-mori', "@page video=tall.mp4 url=x.com/t alt=\"t\"\n\n" \
                             "@page video=wide.mp4 url=x.com/w alt=\"w\"\n\n" \
                             "@page video=hop.mp4 poster=hop.jpg url=x.com/h alt=\"h\" fit=contain\n"],
                 video_tools: tools)

  assert_equal [['contents/10-mori.md:3', '動画 wide.mp4 の縦横比がページと合いません（動画 1920×1080px・182×257mm）'],
                ['contents/10-mori.md:5', '動画 hop.mp4 とポスター画像 hop.jpg の縦横比が違います（動画 1440×1080px・' \
                                         'ポスター画像 1920×1080px）']],
               set.warnings.map { [it.location, it.message] }, 'ポスター画像が無ければ、ffprobe で測った動画で見る'
end

          private

          def page_set(*sources, writing_mode: :horizontal, url_used: true, video_tools: FakeVideoTools.new(available: false))
            Dir.mktmpdir('vs-page-set') do |dir|
              Dir.chdir(dir) do
                FileUtils.mkdir_p(%w[images images/10-mori videos/10-mori])
                SIZES.each_key { File.write(it, '') }
                %w[tall wide hop].each { File.write("videos/10-mori/#{it}.mp4", '') }
                return PageSet.new(sources, traits: BookTraits.new(writing_mode:, layout: :fixed), page_mm: B5,
                                            image_size: ->(path) { SIZES[path] }, url_used:, video_tools:)
              end
            end
          end
        end
      end
    end
  end
end
