#!/usr/bin/env ruby
# frozen_string_literal: true

# scripts/make_sample_video.rb
# 23 章「画像と図版」の動画の節の見本（本書の見開きを 6 回めくる 10 秒の動画と、そのポスター画像）を作る。
#
# 使い方: ruby scripts/make_sample_video.rb [本書の閲覧用 PDF]
#   PDF を省くと、ルートの vivlio_starter_v*.pdf（入稿用・表紙を除く）の新しいものを使う。
#   書き出し先: videos/23-figures/book-pages.mp4・images/23-figures/book-pages.jpg
#   要るもの: ffmpeg・pdftoppm（poppler）・magick（ImageMagick）
#
# 雛形の本に入って gem に載るので、小さく作る（1280×720・crf 28・AAC 96k で約 500 KB）。
# 音（紙をめくる音）を入れるのは、EPUB のリーダーで音声つきの動画が再生できるかを確かめるため。

require 'fileutils'
require 'tmpdir'

ROOT = File.expand_path('..', __dir__)
VIDEO = File.join(ROOT, 'videos/23-figures/book-pages.mp4')
POSTER = File.join(ROOT, 'images/23-figures/book-pages.jpg')
# 見せる見開き（左のページ・右のページ）。章扉・表・図・絵の多いページを選んだ
SPREADS = [[16, 17], [64, 65], [120, 121], [150, 151], [180, 181], [210, 211]].freeze
WIDTH = 1280
HEIGHT = 720
HOLD = 1.6 # 1 つの見開きを見せる秒数
SLIDE = 0.5 # めくる（左へ送る）秒数

def sh(*cmd) = system(*cmd, exception: true)

pdf = ARGV.first || Dir.glob(File.join(ROOT, 'vivlio_starter_v*.pdf'))
                       .reject { File.basename(it).match?(/print|cover/) }.max_by { File.mtime(it) }
abort '本書の閲覧用 PDF が見つかりません（vs build で組むか、PDF を引数に渡してください）' unless pdf && File.file?(pdf)

Dir.mktmpdir do |tmp|
  # --- 見開きの絵（16:9 の地に 2 ページを並べる） ---
  frames = SPREADS.each_with_index.map do |(left, right), i|
    pages = [left, right].map do |page|
      base = File.join(tmp, "p#{page}")
      sh('pdftoppm', '-f', page.to_s, '-l', page.to_s, '-r', '120', '-singlefile', '-png', pdf, base)
      "#{base}.png"
    end
    frame = File.join(tmp, format('spread%02d.png', i))
    sh('magick', *pages, '+append', '-resize', "#{WIDTH - 80}x#{HEIGHT - 40}",
       '-bordercolor', '#d8d8d8', '-border', '1', '-background', '#f2efe9',
       '-gravity', 'center', '-extent', "#{WIDTH}x#{HEIGHT}", frame)
    frame
  end
  total = (frames.size * HOLD) + SLIDE

  # --- 映像: 見開きを左へ送る ---
  inputs = frames.flat_map { ['-loop', '1', '-t', (HOLD + SLIDE).to_s, '-i', it] }
  last = '[0:v]'
  slides = (1...frames.size).map do |i|
    label = "[v#{i}]"
    step = "#{last}[#{i}:v]xfade=transition=slideleft:duration=#{SLIDE}:offset=#{i * HOLD}#{label}"
    last = label
    step
  end

  # --- 音: めくるたびに紙の音（桃色の雑音を短く絞ったもの）。無音の下地で長さを映像にそろえる ---
  flips = (1...frames.size).map { ((it * HOLD) * 1000).round }
  rustles = flips.each_with_index.map do |ms, i|
    "anoisesrc=color=pink:amplitude=1.0:d=0.35:seed=#{i + 7},highpass=f=900,lowpass=f=6000," \
      "afade=t=in:d=0.04,afade=t=out:st=0.08:d=0.27,adelay=#{ms}|#{ms}[a#{i}]"
  end
  mix = "[base]#{flips.size.times.map { "[a#{it}]" }.join}" \
        "amix=inputs=#{flips.size + 1}:duration=first:normalize=0[a]"
  filter = [*slides, "#{last}format=yuv420p[v]", "anullsrc=r=48000:cl=stereo:d=#{total}[base]", *rustles, mix]

  FileUtils.mkdir_p([File.dirname(VIDEO), File.dirname(POSTER)])
  sh('ffmpeg', '-v', 'error', '-y', *inputs, '-filter_complex', filter.join(';'),
     '-map', '[v]', '-map', '[a]', '-t', total.to_s, '-r', '30',
     '-c:v', 'libx264', '-crf', '28', '-preset', 'slow', '-c:a', 'aac', '-b:a', '96k',
     '-movflags', '+faststart', VIDEO)
  # ポスター画像は最初のこま（vs が poster= の無い動画に作るものと同じ）
  sh('ffmpeg', '-v', 'error', '-y', '-i', VIDEO, '-frames:v', '1', '-q:v', '3', POSTER)
end

puts "#{VIDEO.delete_prefix("#{ROOT}/")}（#{File.size(VIDEO) / 1024} KB）"
puts "#{POSTER.delete_prefix("#{ROOT}/")}（#{File.size(POSTER) / 1024} KB）"
