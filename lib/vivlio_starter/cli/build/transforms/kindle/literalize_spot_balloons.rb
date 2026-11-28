# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/build/transforms/kindle/literalize_spot_balloons.rb
# ================================================================
# 責務:
#   原稿の style 属性で変えた小さな挿絵の吹き出しの色を、吹き出しの段落へ色で書き込む（Kindle のみ。
#   master の改善案 #157・v2-master-merge-spec.md の SM-4）
#
# なぜ要るか:
#   KFX は var() を解さず、style 属性の変数も読まない。CSS の var() は Css::LiteralResolver が
#   本の色に解くが、原稿の HTML の要素の上で定義した変数（22 章の例
#   `<div class="spot-right" style="--book-spot-balloon-border: #c9a24a">`）は CSS の束の外にある。
#   束は、この 2 つの変数を「要素ごとに値が違う変数」として扱わない（Css::Bundle::LITERALIZED_IN_HTML）。
#   そのため吹き出しの規則は本の色に解け、ここで書き込む style（要素の上の宣言）がそれに勝つ。
#
# 値の解き方:
#   囲みとその祖先の style 属性の変数を、外側から順に重ねる（近い要素の値が勝つ）。値の中の var() は、
#   その変数と、本の :root の変数（tokens.css・book-settings.css・custom.css の順に重ねたもの）で解く。
#   解けない値は書き込まず、🟡 で知らせる（Kindle では本の色のまま）。
# ================================================================

require 'set'
require_relative '../context'
require_relative '../dom'
require_relative '../../../css/bundle'
require_relative '../../../css/legacy_tokens'
require_relative '../../../css/literal_resolver'

module VivlioStarter
  module CLI
    module Build
      # 原稿の style 属性で変えた吹き出しの色を、吹き出しの段落へ色で書き込む
      module Transforms::Kindle::LiteralizeSpotBalloons
        module_function

        # 吹き出しの色の変数 → Kindle で描く宣言（parts/spot.css・targets/kindle.css の吹き出しと同じ）
        PROPERTIES = { '--book-spot-balloon-border' => 'border-color',
                       '--book-spot-balloon-bg' => 'background' }.freeze

        # 本の :root の変数を読む CSS（後のものが勝つ。層の順と同じ）
        ROOT_SOURCES = [File.join('stylesheets', 'tokens.css'),
                        File.join(Common::CACHE_DIR, 'book-settings.css'),
                        File.join('stylesheets', 'custom.css')].freeze

        # Kindle に書く色の形（#rgb・rgb()・hsl()・色の名前）。LiteralResolver は calc(1px) も 1px に
        # 解くので、解いた値がこの形のときだけ書く
        COLOR = /\A(?:#\h{3,8}|(?:rgb|hsl)a?\([^()]*\)|[a-z]+)\z/i

        # 変数の定義（`--name: 値`）。値は `;` まで
        DECLARATION = /(--[\w-]+)\s*:\s*([^;]+)/

        # @param doc [Nokogiri::HTML5::Document] 1 ページの HTML（破壊的に書き換える）
        # @param ctx [Transforms::Context]
        def call(doc, ctx)
          boxes = doc.css('div.spot-right, div.spot-left, div.spot-center')
          return if boxes.empty?

          root = ctx.remember(:spot_balloon_root_variables) { root_variables }
          written = boxes.count { literalize!(it, root, ctx) }
          Common.log_info("[EPUB] #{ctx.page_name} の吹き出しの色を Kindle 用に書き込みました") if written.positive?
        end

        # 吹き出し 1 つへ色を書き込む。吹き出しは囲みの一つ目の段落（parts/spot.css の
        # .spot-* > p:first-child と同じ）
        # @return [Boolean] 書き込んだか
        def literalize!(box, root, ctx)
          balloon = box.element_children.first
          return false unless balloon&.name == 'p'

          declared = [*box.ancestors.reverse, box].each_with_object({}) do |node, vars|
            next unless node.element? && node['style']

            vars.merge!(node['style'].scan(DECLARATION).to_h { |name, value| [name, value.strip] })
          end
          table = Css::LiteralResolver::Table.new(root: root.merge(declared), body: {}, scoped: Set.new)

          css = declared.slice(*PROPERTIES.keys).filter_map do |name, value|
            color, = Css::LiteralResolver.literal_value(value, table)
            next "#{PROPERTIES.fetch(name)}: #{color};" if color&.match?(COLOR)

            Common.log_warn("contents/#{File.basename(ctx.path, '.*')}.md の吹き出しの #{name}（#{value}）は " \
                            'Kindle 用の色に直せません',
                            detail: "Kindle では本の色で表示されます。同じ色にするときは、#{name}: #c9a24a のように色で書いてください")
            nil
          end
          return false if css.empty?

          Transforms::Dom.add_inline_style(balloon, css.join(' '))
          true
        end

        # 本の :root の変数（名前 → 値）
        def root_variables
          ROOT_SOURCES.select { File.file?(it) }.each_with_object({}) do |path, vars|
            vars.merge!(Css::LegacyTokens.root_definitions(File.read(path, encoding: 'utf-8')))
          end
        end
      end
    end
  end
end
