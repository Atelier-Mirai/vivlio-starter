#!/usr/bin/env ruby
# frozen_string_literal: true

# scripts/make_cover_templates.rb
# 表紙を自作する著者へ配る雛形の画像を covers/templates/ に作る。
# 判型ごとに表と裏の 2 枚ずつ。判型は本文と表紙が使う表（Common::PAGE_SIZES）から引くので、
# 判型を足すと下敷きも増える（cover-size-independence-spec.md §5）。
# 描き方は lib の CoverCommands::TemplateImage にある。くるみ表紙の型紙（ビルドのたびに作る）と
# 同じ道具で描くためで、ここは判型を並べて書き出すだけ（cover-spread-spec.md §3）。
#
# 使い方: ruby scripts/make_cover_templates.rb

require 'fileutils'
require_relative '../lib/vivlio_starter/cli/cover'

# 複製元はプロジェクトルート（scripts/ の一つ上）。どこから起動しても同じ結果になる。
ROOT = File.expand_path('..', __dir__)
OUTPUT_DIR = File.join(ROOT, 'covers', 'templates')

TemplateImage = VivlioStarter::CLI::CoverCommands::TemplateImage

# 判型ごとの仕上がりの寸法（CoverCommands::TrimSize）。JIS-B5 は B5 と同じ名前になるので 1 枚にまとめる
PAGES = VivlioStarter::CLI::Common::PAGE_SIZES.keys
                                            .map { VivlioStarter::CLI::CoverCommands.trim_size(size: it) }
                                            .uniq(&:name)
                                            .freeze

FileUtils.mkdir_p(OUTPUT_DIR)
PAGES.each do |page|
  TemplateImage::SIDES.each_key do |side_name|
    output = File.join(OUTPUT_DIR, "#{side_name}cover_#{page.name}.png")
    abort "下敷きを書けませんでした（rsvg-convert と ImageMagick が要ります）: #{output}" unless
      TemplateImage.write_png(TemplateImage.side_svg(page, side_name), output)
    puts "WRITE covers/templates/#{File.basename(output)}（#{File.size(output) / 1024} KB）"
  end
end
