# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/build/epub/fixed_fonts.rb
# ================================================================
# 責務:
#   固定レイアウトの EPUB に、ページの文字を組む書体を、使った字だけの部分集合にして同梱する
#   （picture-book-spec.md §5.2 の「書体（epub）」）。
#
# なぜ同梱するか:
#   固定レイアウトの文字の箱は、位置と幅が紙面で決まっている。読者の端末の書体で組むと、
#   字の幅が変わって箱から字があふれ、PDF と違う紙面になる。
#
# どの書体の面を入れるか（字ごとに、ブラウザと同じ順で選ぶ）:
#   1. ページの要素ごとに、当たる規則から font-family と font-weight を決める（詳細度と出現の順で
#      勝つ宣言を選び、無ければ親から継ぐ。strong・b・見出しは既定で太字）。var() は変数の表で解く
#   2. 字ごとに、font-family の並びの先頭から、その字を持つ面を探す。同じ書体名の面が重なるときは、
#      後に書いた面から unicode-range と字の有無を見る（CSS Fonts の決まり）。太さは近い面を選ぶ
#   3. 選ばれた面ごとに、その面で組む字だけの部分集合を作る（SvgFontEmbedder.subset。ttfunk）。
#      部分集合を作れない書体（TrueType でないもの）は丸ごと入れる。
#      縦書きの本は、どの面も丸ごと入れる。部分集合は、縦書きの字形への置き換え（GSUB の vert。
#      「、」「。」「「」「ー」）と縦の送り（vhea・vmtx）を持たず、読書アプリが句読点を横書きの形で、
#      字の間を空けて組む（picture-book-spec.md §11.7）
#   4. 平らな CSS の @font-face を、入れた面は fonts/ を指すように書き換え、ほかは消す
#
#   総称の書体名（serif など）に行き着いた字は、端末の書体で組まれる（--log=debug で一覧にする）。
#   font の一括指定は読まない（vs の CSS は font-family と font-weight で書く）。疑似要素の
#   content の字は数えない（ページの文字は箱の中の段落と行内の記法だけ。§2.3）。
# ================================================================

require 'crass'
require 'fileutils'
require 'nokogiri'
require 'pathname'
require_relative 'stylesheets'
require_relative '../font_metrics'
require_relative '../../css/flattener'
require_relative '../../css/literal_resolver'
require_relative '../../css/selector'
require_relative '../../css/target_filter'
require_relative '../../pre_process/svg_font_embedder'

module VivlioStarter
  module CLI
    module Build
      # 固定レイアウトの EPUB の書体
      module Epub::FixedFonts
        # 書体を置く場所（パッケージの中）
        FONTS_DIR = 'fonts'

        # @font-face の 1 面。ranges は unicode-range（無ければ nil＝全部の字）、
        # block は CSS の中の @font-face の全文、source は書体の実体（作業ディレクトリからの相対）
        Face = Data.define(:family, :weight, :ranges, :block, :source)

        # 同梱した書体。whole は丸ごと入れた理由（:format は部分集合を作れない書体、:vertical は縦書きの本）。
        # 部分集合なら nil
        Embedded = Data.define(:name, :chars, :bytes, :whole)

        # 丸ごと入れた理由の、記録の文
        WHOLE_REASONS = { format: '部分集合を作れないため丸ごと', vertical: '縦書きの字形を保つため丸ごと' }.freeze

        # font-family・font-weight の宣言 1 つ（選択子は Nokogiri の読める形）
        Rule = Data.define(:selectors, :property, :value, :rank)

        # 既定で太字の要素（ブラウザの既定の CSS）
        UA_BOLD = %w[strong b th h1 h2 h3 h4 h5 h6].freeze

        # 総称の書体名。ここに行き着いた字は端末の書体で組まれる
        GENERIC_FAMILIES = %w[serif sans-serif monospace cursive fantasy system-ui ui-serif ui-sans-serif
                              ui-monospace ui-rounded emoji math fangsong].freeze

        FONT_FORMATS = { '.ttf' => 'truetype', '.otf' => 'opentype', '.woff' => 'woff', '.woff2' => 'woff2' }.freeze

        module_function

        # @param root [String] パッケージの中身の置き場（styles/ と fonts/ がこの下）
        # @param pages [Array<String>] ページの HTML（CSS の link を付け替えた後）
        # @param source [#call] パッケージの中の位置 → 書体の実体のパス
        # @param vertical [Boolean] 縦書きの本か（面を丸ごと入れる）
        # @return [Array<Embedded>]
        def embed!(root, pages, source:, vertical: Common.traits.vertical?)
          # --- Phase: CSS と面を読む ---
          css = Epub::Stylesheets.linked_styles(pages).values.flatten.uniq
                                 .to_h { [File.join(root, it), File.read(File.join(root, it), encoding: 'utf-8')] }
          faces = css.flat_map { |path, text| faces_in(text, path, root, source) }
          rules = font_rules(css.values, pages)

          # --- Phase: 字ごとに面を選ぶ ---
          usage = Hash.new { |hash, key| hash[key] = Set.new }
          unresolved = Set.new
          pages.each do |page|
            doc = Nokogiri::HTML5(File.read(page, encoding: 'utf-8'), max_errors: 0)
            declared = declared_values(doc, rules)
            each_text(doc.root, [], 400, declared) do |text, family, weight|
              text.each_char do |char|
                next if char.match?(/\s/)

                face = face_for(char, family, weight, faces)
                face ? usage[face.source] << char : unresolved << char
              end
            end
          end

          # --- Phase: 部分集合を書き、@font-face を付け替える ---
          written = write_fonts!(root, usage, vertical:)
          css.each { |path, text| File.write(path, rewrite(text, path, root, faces, written), encoding: 'utf-8') }
          report(written.values, unresolved)
          written.values
        end

        # CSS の @font-face を面にする。実体の無い面は数えない（その面では組めない）
        def faces_in(text, css_path, root, source)
          text.scan(Css::TargetFilter::FONT_FACE_PATTERN).filter_map do |block|
            url = block[Css::Flattener::URL_PATTERN, 1] || block[Css::Flattener::URL_PATTERN, 2] ||
                  block[Css::Flattener::URL_PATTERN, 3]
            next unless url && !url.match?(Css::Flattener::ABSOLUTE_URL)

            path = source.call(package_path(url, css_path, root))
            next unless path && File.file?(path)

            Face.new(family: unquote(block[/font-family\s*:\s*([^;}]+)/, 1]), weight: weight_value(block[/font-weight\s*:\s*([^;}]+)/, 1], 400),
                     ranges: unicode_ranges(block[/unicode-range\s*:\s*([^;}]+)/, 1]), block:, source: path)
          end
        end

        # CSS の url をパッケージの中の位置（root からの相対）にする
        def package_path(url, css_path, root)
          File.expand_path(url, File.dirname(File.expand_path(css_path))).delete_prefix("#{File.expand_path(root)}/")
        end

        # font-family・font-weight の宣言を、変数を解いて並べる。rank は [!important, 詳細度, 出現の順]
        def font_rules(css_texts, pages)
          pieces = css_texts.map { Css::Flattener::Piece.new(layer: [], text: it, source: '') }
          body_classes = pages.map { File.read(it, encoding: 'utf-8')[/<body\b[^>]*\bclass="([^"]*)"/, 1].to_s.split }
          scope = Css::LiteralResolver.scope_for(body_classes, target_classes: [], language: Common.book_language)
          table = Css::LiteralResolver.variable_table(pieces, scope)
          order = 0
          rules = []
          pieces.each do |piece|
            Css::LiteralResolver.each_style_rule(Crass.parse(piece.text), screen: true) do |selectors, properties, screen|
              next unless screen

              properties.each do |prop|
                next unless %w[font-family font-weight].include?(prop[:name])

                order += 1
                value, = Css::LiteralResolver.literal_value(prop[:value].strip, table)
                next unless value

                selectors.each do |selector|
                  rank = [prop[:important] ? 1 : 0, *Css::Selector.specificity(selector), order]
                  rules << Rule.new(selectors: Css::Selector.nokogiri_selectors(selector), property: prop[:name], value:, rank:)
                end
              end
            end
          end
          rules
        end

        # 要素ごとに勝つ宣言の値（要素の pointer_id → プロパティ → 値）
        def declared_values(doc, rules)
          winners = Hash.new { |hash, key| hash[key] = {} }
          rules.each do |rule|
            nodes = rule.selectors.flat_map do |selector|
              doc.css(selector).to_a
            rescue Nokogiri::CSS::SyntaxError, Nokogiri::XML::XPath::SyntaxError
              []
            end
            nodes.each do |node|
              current = winners[node.pointer_id][rule.property]
              winners[node.pointer_id][rule.property] = [rule.rank, rule.value] if current.nil? || (current[0] <=> rule.rank) <= 0
            end
          end
          winners.transform_values { it.transform_values(&:last) }
        end

        # 要素を親から順にたどり、字の塊ごとに、その字を組む書体名の並びと太さを渡す
        def each_text(node, family, weight, declared, &block)
          own = declared.fetch(node.pointer_id, {})
          family = family_list(own['font-family'], family)
          weight = weight_value(own['font-weight'], UA_BOLD.include?(node.name) ? 700 : weight, parent: weight)
          node.children.each do |child|
            next if %w[script style title].include?(child.name)

            if child.text? then block.call(child.text, family, weight)
            elsif child.element? then each_text(child, family, weight, declared, &block)
            end
          end
        end

        def family_list(value, inherited)
          case value&.strip&.downcase
          when nil, 'inherit', 'unset' then inherited
          when 'initial' then []
          else Css::Selector.split_top(value, ',').map { unquote(it) }
          end
        end

        # font-weight の値を数にする。書いていなければ fallback（既定の太さか、親の太さ）
        def weight_value(value, fallback, parent: fallback)
          case value&.strip&.downcase
          when nil then fallback
          when 'normal', 'initial' then 400
          when 'bold' then 700
          when 'bolder' then parent < 600 ? 700 : 900
          when 'lighter' then parent > 500 ? 400 : 100
          when 'inherit', 'unset' then parent
          when /\A\d+\z/ then value.to_i
          else fallback
          end
        end

        # 字を組む面。並びの先頭の書体から探し、総称の書体名に行き着いたら nil（端末の書体）
        def face_for(char, families, weight, faces)
          code = char.ord
          families.each do |name|
            return nil if GENERIC_FAMILIES.include?(name.downcase)

            candidates = faces.select { it.family.casecmp?(name) }
            next if candidates.empty?

            chosen = nearest_weight(candidates.map(&:weight).uniq, weight)
            face = candidates.select { it.weight == chosen }.reverse.find { covers?(it, char, code) }
            return face if face
          end
          nil
        end

        # 太さの近い面（CSS Fonts の決まりを、400 と 700 の 2 面を前提に簡単にしたもの）。
        # 500 を超える太さは重い側を先に、ほかは軽い側を先に探す
        def nearest_weight(weights, desired)
          return desired if weights.include?(desired)

          heavier = weights.select { it > desired }.sort
          lighter = weights.select { it < desired }.sort.reverse
          (desired > 500 ? heavier + lighter : lighter + heavier).first
        end

        def covers?(face, char, code)
          return false if face.ranges && face.ranges.none? { it.cover?(code) }

          Build::FontMetrics.load(face.source).glyph?(char)
        rescue StandardError
          # TrueType として読めない書体（WOFF2 など）は、字の有無を確かめられないので、あるものとする
          true
        end

        # 面の実体ごとに、部分集合（作れないときと縦書きの本は丸ごと）を fonts/ に書く
        # @return [Hash{String => Embedded}] 実体のパス → 書いた書体
        def write_fonts!(root, usage, vertical: false)
          dir = File.join(root, FONTS_DIR)
          FileUtils.mkdir_p(dir) unless usage.empty?
          taken = Set.new
          usage.to_h do |path, chars|
            data = vertical ? nil : PreProcessCommands::SvgFontEmbedder.subset(chars.to_a, path)
            ext = data ? '.ttf' : File.extname(path)
            name = unique_name(File.basename(path, '.*'), ext, taken)
            if data
              File.binwrite(File.join(dir, name), data)
            else
              FileUtils.cp(path, File.join(dir, name))
            end
            [path, Embedded.new(name:, chars: chars.size, bytes: File.size(File.join(dir, name)),
                                 whole: (vertical ? :vertical : :format unless data))]
          end
        end

        def unique_name(stem, ext, taken)
          name = "#{stem}#{ext}"
          name = "#{stem}-#{taken.size + 1}#{ext}" while taken.include?(name)
          taken << name
          name
        end

        # 入れた面の src を fonts/ の書体へ付け替え、入れなかった面を消す
        def rewrite(text, css_path, root, faces, written)
          text.gsub(Css::TargetFilter::FONT_FACE_PATTERN) do |block|
            face = faces.find { it.block == block }
            embedded = face && written[face.source]
            next '' unless embedded

            href = Pathname(File.join(root, FONTS_DIR, embedded.name)).relative_path_from(Pathname(File.dirname(css_path))).to_s
            format = FONT_FORMATS.fetch(File.extname(embedded.name).downcase, 'truetype')
            block.sub(/src\s*:[^;}]*/, %(src: url("#{href}") format("#{format}")))
          end
        end

        def report(embedded, unresolved)
          embedded.each do |font|
            how = font.whole ? WHOLE_REASONS.fetch(font.whole) : "#{font.chars} 字"
            Common.log_info("[EPUB] 書体を同梱しました: #{font.name}（#{how}・#{(font.bytes / 1024.0).ceil} KB）")
          end
          return if unresolved.empty?

          Common.log_debug("[EPUB] 同梱した書体に無く、端末の書体で組まれる字: #{unresolved.to_a.join}")
        end

        # unicode-range（U+3042・U+3000-30FF・U+4??）をコードポイントの範囲の列にする
        def unicode_ranges(value)
          return nil unless value

          value.split(',').filter_map do |part|
            match = part.strip.upcase.match(/\AU\+([0-9A-F?]+)(?:-([0-9A-F]+))?\z/) or next
            low, high = match.captures
            high ? low.hex..high.hex : low.tr('?', '0').hex..low.tr('?', 'F').hex
          end
        end

        def unquote(value) = value.to_s.strip.delete_prefix('"').delete_suffix('"').delete_prefix("'").delete_suffix("'")
      end
    end
  end
end
