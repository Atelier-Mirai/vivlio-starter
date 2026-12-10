# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/css/entry_writer.rb
# ================================================================
# 責務:
#   ページの種類ごとの入口の CSS（`.cache/vs/entry-<種類>.css`）を生成する
#   （css-layer-restructure-spec.md §2.3）。
#
# なぜ入口を生成するか:
#   層は `@import url(...) layer(...)` でしか付けられない（`<link>` では層を指定できない）。
#   そこで HTML が読む CSS を入口の 1 枚にし、入口の中で全部を層に入れて読む。
#   置き場を book-settings.css と同じ `.cache/vs/` にするのは、`stylesheets/` への
#   相対パスがそろうためである。
#
# 層:
#   `reset → base → tokens → parts → pages → theme → utilities → settings → target`。
#   後の層が前の層に勝ち、層の外（書体の定義と custom.css）はどの層にも勝つ（§2.1）。
#   ファイルの配置は §3.1（段階 S2-2 で分け、S2-4 で本文のページの部品をそろえた）。
# ================================================================

require 'fileutils'
require_relative '../common'
require_relative '../theme'

module VivlioStarter
  module CLI
    module Css
      # 入口の CSS の生成
      module EntryWriter
        # 層の順（css-layer-restructure-spec.md §2.1）
        LAYERS = %w[reset base tokens parts pages theme utilities settings target].freeze

        # `.cache/vs/` から本のルート・`stylesheets/` への相対
        CACHE_TO_ROOT = '../../'
        CACHE_TO_STYLESHEETS = "#{CACHE_TO_ROOT}stylesheets/"

        # book.yml から生成する CSS（`.cache/vs/` に置かれる）
        BOOK_SETTINGS = 'book-settings.css'
        BOOK_FONTS = 'book-fonts.css'
        # テーマの tokens: を書き出した CSS（theme-contract-spec.md §3.1）。tokens 層の最後に読む。
        # tokens: が空なら書かず、入口でも読まない（テーマの無い入口と同じ字面になる）
        THEME_TOKENS = 'theme-tokens.css'
        # テーマの kindle_tokens: を body.vs-kindle { … } で書き出した CSS（同 §3.1）。Kindle の target 層の
        # 2 番目に読む。空なら書かず、読まない
        THEME_KINDLE_TOKENS = 'theme-kindle-tokens.css'

        # どのページも読む土台（判型・余白の箱の骨格と、公開する変数の既定値）
        FOUNDATION = { 'base' => %w[base/reset.css base/elements.css base/page.css],
                       'tokens' => %w[tokens.css tokens-legacy.css] }.freeze

        # 本文のページ（章・付録・前書き・後書き）がみな読む部品（css-layer-restructure-spec.md §3.3）。
        # 順は 1.x の章の @import の順を保つ（prism・code・table・layout-utils・components →
        # chapter-common）
        BODY_PARTS = %w[parts/prism.css parts/code.css parts/table.css
                        parts/layout.css parts/sideimage.css parts/side-by-side.css parts/spot.css
                        parts/book-card.css parts/footnote.css parts/math.css parts/epub-reflow.css
                        parts/talk.css parts/reference.css
                        parts/heading.css parts/prose.css parts/inline.css parts/list.css
                        parts/figure.css parts/box.css].freeze
        # 前書き・後書きは、部品の最後に前書きの見た目を読む。部品の記法の規則と詳細度で
        # 競わせるため、pages 層でなく parts 層に置く（parts/preface.css の冒頭の説明）
        PREFACE_PARTS = [*BODY_PARTS, 'parts/preface.css'].freeze

        # 著者が原稿で明示する指定。改ページ記法は、記法を書けるページの種類にだけ配る
        # （utilities/pagebreak.css の冒頭の説明）
        BODY_UTILITIES = %w[utilities/align.css utilities/gap.css
                            utilities/spacing.css utilities/pagebreak.css utilities/replace-list.css].freeze

        # 種類ごとの、層 → stylesheets/ のファイル。FOUNDATION と book-settings.css は全種類に足す。
        # 本文のページの違いは、pages/ のページの設定（章の扉絵・付録の色・前書きのノンブル）と
        # 前書き・後書きの parts/preface.css だけ
        IMPORTS = {
          'chapter' => { 'parts' => BODY_PARTS, 'pages' => %w[pages/chapter.css],
                         'utilities' => BODY_UTILITIES },
          'appendix' => { 'parts' => BODY_PARTS, 'pages' => %w[pages/appendix.css],
                          'utilities' => BODY_UTILITIES },
          'preface' => { 'parts' => PREFACE_PARTS, 'pages' => %w[pages/preface.css],
                         'utilities' => BODY_UTILITIES },
          'postface' => { 'parts' => PREFACE_PARTS, 'pages' => %w[pages/preface.css pages/postface.css],
                          'utilities' => BODY_UTILITIES },
          # 目次は見出しの字の飾り（縦中横・傍点）を読む（novel-vertical-spec.md §5.3）
          'toc' => { 'parts' => %w[parts/inline.css], 'pages' => %w[pages/toc.css pages/whole-toc.css] },
          'index' => { 'pages' => %w[pages/index.css] },
          'glossary' => { 'pages' => %w[pages/glossary.css] },
          'colophon' => { 'pages' => %w[pages/colophon.css] },
          'titlepage' => { 'pages' => %w[pages/titlepage.css] },
          'legalpage' => { 'pages' => %w[pages/legalpage.css] },
          'part-title' => { 'pages' => %w[pages/part-title.css] },
          # 固定レイアウト（絵本）のページ。文字の箱は段落と行内の記法だけなので、行内の部品だけを読む
          'fixed-page' => { 'parts' => %w[parts/inline.css] }
        }.freeze

        # 固定レイアウト（絵本）のページの入口の種類（picture-book-spec.md §7）。土台の base/page.css
        # （余白・柱・ノンブル）を読まず、base/fixed.css でページの大きさと絵・文字の箱の位置を決める
        FIXED_KIND = 'fixed-page'
        FIXED_FOUNDATION = FOUNDATION.merge('base' => %w[base/reset.css base/elements.css base/fixed.css]).freeze

        # 出力先ごとの target 層（css-layer-restructure-spec.md §4.2 の 4・§5）。PDF は読まない。
        # Kindle の body にも vs-epub が付くので、Kindle は EPUB の規則も読む。
        # 入口のファイル（PDF が読む）には書かず、平らな CSS を作るときだけ足す（Bundle）。
        #
        # 種類ごとに分けるのは、移す前の規則が、そのページの種類が読むファイルにあったためである。
        # 奥付の `body.vs-kindle { … }` を 1 枚にまとめると、本文のページにも当たる。中の規則は元のファイルの
        # 読み込みの順と、ファイルの中の順を保つ。前書き・後書きの Kindle の規則は、前書きの見た目と一緒に
        # standard テーマへ移した（themes/standard/kindle.css。novel-vertical-spec.md §3.4）
        BODY_TARGETS = { epub: %w[targets/epub.css], kindle: %w[targets/epub.css targets/kindle.css] }.freeze
        TARGET_IMPORTS = {
          'chapter' => BODY_TARGETS, 'appendix' => BODY_TARGETS,
          'preface' => BODY_TARGETS, 'postface' => BODY_TARGETS,
          'index' => { kindle: %w[targets/kindle-index.css] },
          'glossary' => { kindle: %w[targets/kindle-glossary.css] },
          'colophon' => { kindle: %w[targets/kindle-colophon.css] }
        }.freeze

        # どの種類の束も、target 層の最初に読む出力先の CSS。Kindle は、部品の層まで値に解くので
        # （Css::LiteralResolver）、PDF 向けの本文の字の大きさと行送りのトークンを端末の既定へ置き換える
        TARGET_FOUNDATION = { kindle: %w[targets/kindle-tokens.css] }.freeze

        # 縦書きの本で縦に組むページの種類（novel-vertical-spec.md §2.2）。base 層の最後に組方向を読む。
        # 奥付と権利ページは横に組む。索引と用語集は縦書きの本では作らない（Guards::TraitCombinationCheck）。
        # book-settings.css（全種類が同じ 1 枚）に書かないのは、settings 層が pages 層に勝ち、
        # 横に組むページで打ち消せないため（§2.1）
        VERTICAL_KINDS = %w[chapter appendix preface postface toc titlepage part-title].freeze
        VERTICAL = 'base/vertical.css'
        # 横組みの箱として置く部品。部品の大きさと余白に勝つため、部品を読む種類の parts 層の最後に読む
        VERTICAL_PARTS = 'parts/vertical.css'
        # 縦書きの絵本のページ。ページ（絵と body）は横のまま、文字の箱だけを縦に組み、箱の既定の位置を
        # 縦の組みに合わせて置き直す（picture-book-spec.md §4.3・§11.7）。base 層の base/fixed.css の後に読む
        FIXED_VERTICAL = 'base/fixed-vertical.css'

        # 原稿の種類（Entry#kind・file_type）と入口の名前が違うもの
        KIND_ALIASES = { 'part_title' => 'part-title', 'whole_toc' => 'toc',
                         'indexpage' => 'index', 'glossarypage' => 'glossary' }.freeze

        module_function

        # 入口の CSS のパス（作業ディレクトリからの相対）
        # @param kind [String, Symbol] ページの種類（IMPORTS のキー、または KIND_ALIASES のキー）
        def path_for(kind) = File.join(Common::CACHE_DIR, "entry-#{entry_name(kind)}.css")

        # 種類の名前を入口の名前にする。知らない種類は本文の章の入口を使う
        def entry_name(kind)
          name = kind.to_s
          name = KIND_ALIASES.fetch(name, name)
          IMPORTS.key?(name) ? name : 'chapter'
        end

        # 入口の名前から、種類の CSS（frontmatter の `stylesheet: toc.css`）を引く。無ければ nil
        def kind_for_stylesheet(basename)
          name = File.basename(basename.to_s, '.css')
          IMPORTS.key?(name) ? name : nil
        end

        # 本のページの種類の入口を書き出す。フル・単章・preflight のどのモードでも、
        # book-settings.css を生成する段から呼ばれる。固定レイアウトの本はページの入口だけ、
        # リフローの本はそれ以外の全種類（リフローの本の .cache/vs/ は 1.x からの字面のまま）
        # @return [Array<String>] 書き出したパス
        def write_all!(traits = Common.traits)
          FileUtils.mkdir_p(Common::CACHE_DIR)
          write_theme_tokens!(Theme.selected)
          kinds = traits.fixed? ? [FIXED_KIND] : IMPORTS.keys - [FIXED_KIND]
          kinds.map do |kind|
            path = path_for(kind)
            File.write(path, render(kind), encoding: 'utf-8')
            path
          end
        end

        # テーマの tokens: を :root の変数に、kindle_tokens: を body.vs-kindle の変数にして書き出す。
        # 空なら前のビルドの残りを消す
        def write_theme_tokens!(theme)
          write_token_file(THEME_TOKENS, ':root', theme, :tokens)
          write_token_file(THEME_KINDLE_TOKENS, 'body.vs-kindle', theme, :kindle_tokens)
        end

        def write_token_file(file, selector, theme, key)
          path = File.join(Common::CACHE_DIR, file)
          tokens = theme&.public_send(key) || {}
          return FileUtils.rm_f(path) if tokens.empty?

          declarations = tokens.map { |name, value| "  --book-#{name}: #{value};" }
          File.write(path, <<~CSS, encoding: 'utf-8')
            /* 自動生成: テーマ #{theme.name} の #{key}:（手編集しない。生成器: VivlioStarter::CLI::Css::EntryWriter） */
            #{selector} {
            #{declarations.join("\n")}
            }
          CSS
        end

        # 入口の CSS の全文（副作用なし）
        # @param target [Symbol, nil] :epub・:kindle なら target 層に出力先の CSS を足す
        # @param theme [Theme::Resolved, nil] 選ばれたテーマ（読めなければ nil で、テーマの分を足さない）
        # @param traits [BookTraits] 本の軸の値（縦書きなら、縦に組む種類に組方向を足す）
        def render(kind, target: nil, theme: Theme.selected, traits: Common.traits)
          name = entry_name(kind)
          foundation = name == FIXED_KIND ? FIXED_FOUNDATION : FOUNDATION
          layered = foundation.merge(IMPORTS.fetch(name)) { |_, a, b| a + b }
          layered = layered.transform_values { |files| files.map { "#{CACHE_TO_STYLESHEETS}#{it}" } }
          layered = layered.merge(theme_hrefs(theme, name)) { |_, a, b| a + b } if theme
          layered = vertical_layers(layered) if vertical_page?(name, traits)
          layered = fixed_vertical_layers(layered) if name == FIXED_KIND && traits.vertical?
          lines = LAYERS.flat_map { |layer| (layered[layer] || []).map { import(it, layer) } }
          lines << import(BOOK_SETTINGS, 'settings')
          target_hrefs(name, target, theme).each { lines << import(it, 'target') }

          <<~CSS
            @charset "utf-8";
            /* 自動生成: #{name} のページの入口（手編集しない。生成器: VivlioStarter::CLI::Css::EntryWriter）
               層の順は css-layer-restructure-spec.md §2.1。書体の定義と custom.css は層の外。 */
            @layer #{LAYERS.join(', ')};
            @import url("#{CACHE_TO_STYLESHEETS}fonts.css");
            @import url("#{BOOK_FONTS}");
            #{lines.join("\n")}
            @import url("#{CACHE_TO_STYLESHEETS}custom.css");
          CSS
        end

        # @param name [String] 入口の名前
        def vertical_page?(name, traits) = traits.vertical? && VERTICAL_KINDS.include?(name)

        # 組方向を base 層の最後に、横組みの箱を（本文の部品を読む種類だけ）parts 層の最後に足す。
        # 横組みの箱はテーマの parts_styles: の後に読む（テーマの飾りの余白に、箱の幅と前後の空きが勝つ）
        def vertical_layers(layered)
          parts = layered.fetch('parts', [])
          boxes = parts.include?("#{CACHE_TO_STYLESHEETS}parts/box.css") ? ["#{CACHE_TO_STYLESHEETS}#{VERTICAL_PARTS}"] : []
          layered.merge('base' => [*layered['base'], "#{CACHE_TO_STYLESHEETS}#{VERTICAL}"], 'parts' => [*parts, *boxes])
        end

        def fixed_vertical_layers(layered)
          layered.merge('base' => [*layered['base'], "#{CACHE_TO_STYLESHEETS}#{FIXED_VERTICAL}"])
        end

        # テーマの tokens: は tokens 層の最後、parts_styles: はその種類の parts 層の最後（vs の部品の後）、
        # styles: は theme 層（どれも土台 → 自分の順。theme-contract-spec.md §3.1）
        def theme_hrefs(theme, name)
          { 'tokens' => theme.tokens.empty? ? [] : [THEME_TOKENS],
            'parts' => theme.parts_style_files(name).map { "#{CACHE_TO_ROOT}#{it}" },
            'theme' => theme.styles.map { "#{CACHE_TO_ROOT}#{it}" } }
        end

        # target 層の順（css-layer-restructure-spec.md §5）: 1. kindle-tokens.css → 2. テーマの kindle_tokens: →
        # 3. vs の targets/ → 4・5. 土台とテーマの出力先の CSS。2 は 1 の端末任せの値の後に読み、
        # テーマの kindle.css の body.vs-kindle（5）には負ける
        def target_hrefs(name, target, theme)
          kindle_tokens = target == :kindle && theme && !theme.kindle_tokens.empty? ? [THEME_KINDLE_TOKENS] : []
          [*TARGET_FOUNDATION.fetch(target, []).map { "#{CACHE_TO_STYLESHEETS}#{it}" },
           *kindle_tokens,
           *TARGET_IMPORTS.fetch(name, {}).fetch(target, []).map { "#{CACHE_TO_STYLESHEETS}#{it}" },
           *(theme&.target_files(name, target) || []).map { "#{CACHE_TO_ROOT}#{it}" }]
        end

        def import(href, layer) = %(@import url("#{href}") layer(#{layer});)
      end
    end
  end
end
