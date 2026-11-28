# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/build/transforms/kindle/literalize_mark_colors.rb
# ================================================================
# 責務:
#   蛍光ペン `==字=={background=…}` の `style="--_mark-color: 値"` を `background-color: 値` にする
#   （Kindle のみ。inline-color-mark-spec.md §5.2・v2-master-merge-spec.md の SM-7）
#
# なぜ要るか:
#   KFX は style 属性の変数も linear-gradient() も読まないので、背の全体を著者の色で塗る。
#   Css::LiteralResolver は CSS の var() を解くが、原稿の HTML の style 属性の変数は解かない。
#   値は前処理（InlineSpanTransformer）が CSS の色の名前と #rrggbb に限っているので、そのまま書ける。
# ================================================================

require_relative '../context'

module VivlioStarter
  module CLI
    module Build
      # 蛍光ペンの style 属性の色を、背の色へ書き換える
      module Transforms::Kindle::LiteralizeMarkColors
        module_function

        # 蛍光ペンの塗る色の変数（parts/inline.css の mark）
        VARIABLE = '--_mark-color:'

        # @param doc [Nokogiri::HTML5::Document] 1 ページの HTML（破壊的に書き換える）
        # @param ctx [Transforms::Context]
        def call(doc, ctx)
          marks = doc.css('mark[style]').select { it['style'].include?(VARIABLE) }
          return if marks.empty?

          marks.each { it['style'] = it['style'].gsub(VARIABLE, 'background-color:') }
          Common.log_info("[EPUB] #{ctx.page_name} の蛍光ペンの色を Kindle 用に書き込みました")
        end
      end
    end
  end
end
