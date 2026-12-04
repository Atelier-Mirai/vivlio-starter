# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/broken_subset_cache.rb
# ================================================================
# 責務:
#   作り置きの図（.cache/vs/ の下の SVG）のうち、maxp の小さい字の組を抱いたものを見つけて消す
#   （改善案 #227。vs upgrade が呼ぶ）。
#
# なぜ要るのか:
#   図の SVG（数式・showcase・mermaid・派生 SVG）は、使う字だけを切り出した書体を抱く。1.0.0 までの
#   切り出し（ttfunk 1.8.0 の Subset）は、maxp の点・輪郭の最大値を実際より小さく書いた。その SVG を
#   PDF に組むと、Adobe Acrobat はその字を描かず、技術書典の審査で否承認になる（12/4 に 8 冊）。
#   今の版は、字の組の作り方の版（SUBSET_REVISION）を鍵や印に入れて古い SVG を描き直すが、
#   見分けるのは作り方の版であって、書体の中身ではない。ここでは SVG の書体を 1 つずつ読み、
#   中身で判定して消す。仕組みに見落としがあっても、壊れた作り置きは残らない。
#
#   消したものは、次の vs build で作り直される（式・図の原稿は変わらないので、鍵は同じ）。
#   キャッシュ全体（vs clean）は消さない——画像の作り直しで 20 分を超えることがある。
# ================================================================

require 'fileutils'
require_relative 'common'
require_relative 'build/font_maxp_check'

module VivlioStarter
  module CLI
    module BrokenSubsetCache
      # SVG に @font-face で埋めた書体（SvgFontEmbedder は data:font/ttf;base64,… で書く）
      EMBEDDED_FONT = %r{data:font/[\w.+-]+;base64,([A-Za-z0-9+/=]+)}

      # ビルドの作業フォルダ（.cache/vs/build/）は、ビルドのたびに作り直す写しなので見ない
      WORKSPACE = 'build'

      module_function

      # @param root [String] 作り置きの置き場（既定は .cache/vs）
      # @return [Array<String>] maxp の小さい字の組を抱いた SVG
      def scan(root = Common.cache_dir)
        return [] unless File.directory?(root)

        workspace = File.join(root, WORKSPACE, '')
        Dir.glob(File.join(root, '**', '*.svg')).sort.reject { it.start_with?(workspace) }.select { broken?(it) }
      end

      # SVG が抱く書体のどれかが、maxp の値を字より小さく書いているか
      def broken?(path)
        svg = File.read(path, encoding: 'utf-8')
        return false unless svg.include?(';base64,')

        svg.scan(EMBEDDED_FONT).any? { |(data)| Build::FontMaxpCheck.shortfall(data.unpack1('m')) }
      rescue SystemCallError, ArgumentError
        false
      end

      # SVG と、同じ名前の付属のファイル（mermaid・showcase の PNG・JPEG）を消す。
      # 付属だけ残ると、作り置きがそろっていると読まれて SVG だけが作り直されないことがある
      #
      # @return [Integer] 消した SVG の数
      def remove!(paths)
        paths.each { FileUtils.rm_f(Dir.glob("#{it.delete_suffix('.svg')}.*")) }
        paths.size
      end
    end
  end
end
