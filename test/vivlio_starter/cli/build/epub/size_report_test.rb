# frozen_string_literal: true

# ================================================================
# Test: build/epub/size_report_test.rb
# ================================================================
# テスト対象:
#   Build::Epub::SizeReport（クリーン EPUB の大きさの 🟡。video-spec.md §6.2・picture-book-spec.md §4.2）
#   - 上限を超えたら、動画を大きい順に 5 本まで並べ、縮める ffmpeg の命令を示す
#   - 変換した動画（videos/<章>/clip-<キー>.mp4）は、著者が置いた元のファイルの名前で示す
#   - 動画の無い本は、絵の直し方（固定レイアウトの本）を示すか、何も出さない（リフローの本）
# 上限は小さくして試す（100 MB の EPUB を作らない）。zip は /usr/bin/zip で作る。
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'vivlio_starter/cli/loader'

module VivlioStarter
  module CLI
    module Build
      module Epub
        class SizeReportTest < Minitest::Test
          def test_should_list_the_largest_videos_by_their_author_names_and_show_how_to_shrink_them
            in_book do
              FileUtils.mkdir_p('videos/20-yoru')
              File.write('videos/20-yoru/stars.mov', '')
              epub = package('EPUB/videos/30-umi/wave.mp4' => 3000, 'EPUB/videos/20-yoru/stars-0123456789abcdef.mp4' => 2000,
                             **(1..5).to_h { ["EPUB/videos/10-mori/c#{it}.mp4", 100 + it] }, 'EPUB/images/a.jpg' => 9000)
              warnings = capture_warnings { SizeReport.report(epub, limit: 1) }

              assert_equal 1, warnings.size
              message, detail = warnings.first
              assert_match(/\AEPUB が 100 MB を超えました（0\.0 MB。Kobo の上限は 100 MB です）\z/, message)
              assert_equal 'videos/30-umi/wave.mp4（0.0 MB）・videos/20-yoru/stars.mov（0.0 MB）・videos/10-mori/c5.mp4（0.0 MB）・' \
                           'videos/10-mori/c4.mp4（0.0 MB）・videos/10-mori/c3.mp4（0.0 MB）・…', detail[0]
              assert_equal '→ 大きい動画を、ffmpeg -i wave.mp4 -c:v libx264 -crf 28 -preset slow -c:a aac -b:a 96k ' \
                           'wave-small.mp4 で縮めてください', detail[1]
            end
          end

          def test_should_show_the_image_hint_or_nothing_when_a_large_book_has_no_videos
            in_book do
              epub = package('EPUB/images/a.jpg' => 9000)

              assert_equal [['→ 絵を縮めてください']],
                           capture_warnings { SizeReport.report(epub, image_hint: '→ 絵を縮めてください', limit: 1) }.map(&:last)
              assert_empty capture_warnings { SizeReport.report(epub, limit: 1) }, '動画の無いリフローの本は変えない'
              assert_empty capture_warnings { SizeReport.report(package('EPUB/videos/a/b.mp4' => 10)) }, '上限より小さい'
            end
          end

          def test_should_keep_the_name_of_a_video_the_author_placed_even_if_it_looks_converted
            in_book do
              FileUtils.mkdir_p('videos/20-yoru')
              %w[videos/20-yoru/take-0123456789abcdef.mp4 videos/20-yoru/take.mov].each { File.write(it, '') }
              epub = package('EPUB/videos/20-yoru/take-0123456789abcdef.mp4' => 10)

              assert_equal [['videos/20-yoru/take-0123456789abcdef.mp4', 10]], SizeReport.video_entries(epub),
                           '変換した動画と同じ videos/<章>/ に入るので、著者のファイルがあればその名前で示す'
            end
          end

          private

          def in_book(&)
            Dir.mktmpdir('vs-size-report') { |dir| Dir.chdir(dir, &) }
          end

          # 中身の大きさを決めた zip を作る（圧縮しない）
          def package(entries)
            FileUtils.mkdir_p('pkg')
            Dir.chdir('pkg') do
              entries.each do |name, bytes|
                FileUtils.mkdir_p(File.dirname(name))
                File.write(name, 'x' * bytes)
              end
              system('zip', '-q', '-0', '-r', '../book.epub', '.', exception: true)
            end
            FileUtils.rm_rf('pkg')
            File.expand_path('book.epub')
          end

          def capture_warnings(&)
            warnings = []
            Common.stub(:log_warn, ->(message, detail: nil) { warnings << [message, detail] }, &)
            warnings
          end
        end
      end
    end
  end
end
