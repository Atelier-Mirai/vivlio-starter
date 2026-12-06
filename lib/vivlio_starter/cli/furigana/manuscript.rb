# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/furigana/manuscript.rb
# ================================================================
# 責務:
#   原稿を行ごとに読み、字ごとに「書き込めるか」を決める。あわせて、既にあるルビの記法を
#   親文字だけにした行（MeCab に渡す形）と、その字が原稿の何文字目かの対応を作る。
#
# 字の区分（furigana-spec.md §1.2・§2.2）:
#   :write  … 本文。書き込み、初出として数える
#   :hidden … 見出し・表・図のキャプション・[…] の中。書き込まず、初出としても数えない
#             （対象の語の数だけを auto の 💡 に出す）
#   :ruby   … 既にルビのある親文字。その章で振り済みと数える
#   :never  … コード・数式・URL・HTML・属性・相互参照・frontmatter・囲みの行など。見ない
#
# なぜ字ごとに区分を持つのか:
#   MeCab には行の全体を渡したい（前後の文で読みが決まる）が、書き込める場所は行の一部である。
#   語の範囲の字の区分を見れば、その語をどう扱うかが 1 か所で決まる。
#
# 記法の綴りは、ビルドと lint が使う定義をそのまま使う（数式・属性・相互参照・投稿サイトの記法）。
# ここで別に書くと、ビルドが記法として扱う範囲とずれる。
# ================================================================

require 'set'
require_relative '../masking'
require_relative '../lint/notation_guard'
require_relative '../pre_process/web_novel_mark_transformer'

module VivlioStarter
  module CLI
    module Furigana
      # 原稿の 1 行。plain は既にあるルビを親文字だけにした行、zones は plain の字ごとの区分、
      # origins は plain の字が raw の何文字目か
      Line = Data.define(:number, :raw, :plain, :zones, :origins) do
        # plain の範囲の区分。強いほうが勝つ（:never > :ruby > :hidden > :write）
        def zone_of(start, finish)
          found = zones[start...finish]
          Manuscript::ZONE_ORDER.find { found.include?(it) } || :never
        end

        # plain の範囲が raw で途切れずに続くか（書き込む位置を raw で決められるか）
        def contiguous?(start, finish) = origins[finish - 1] - origins[start] == finish - start - 1
      end

      # 原稿の字の区分。
      module Manuscript
        module_function

        ZONE_ORDER = %i[never ruby hidden write].freeze

        Web = PreProcessCommands::WebNovelMarkTransformer
        Guard = Lint::NotationGuard

        # 行の全体を見ない行
        CONTAINER_LINE = /\A\s*:{3,}/
        DIRECTIVE_LINE = /\A\s*@/
        HTML_LINE = /\A\s*</
        # 書き込まないが数える行
        HEADING_LINE = /\A\s*\#{1,6}\s/
        TABLE_LINE = /\A\s*\|/

        # 行の中の見ない所
        NEVER_INLINE = Regexp.union(
          Masking::INLINE_CODE_SPAN,
          Masking::URL,
          /<!--.*?-->/,
          /<[^<>\n]+>/,
          Guard::CLASS_ATTRIBUTE,
          Guard::VALUE_ATTRIBUTE,
          /\{[#.][^{}\n]*\}/,
          Guard::LABEL_REFERENCE,
          Guard::QR_DIRECTIVE,
          /\[\^[^\]\n]+\]/,
          /(?<=\])\(#{Masking::LINK_DESTINATION}\)/o,
          Web::ESCAPED_OPEN
        )
        # 既にあるルビ。名前つきの捕まえで親文字の位置を取る
        VS_RUBY = /\{(?<base>[^{}|\n]+)\|[^{}|\n]+\}/
        BAR_RUBY = /[|｜](?<base>[^\s|｜《》{}]+)《[^《》\n]+》/
        BARE_RUBY = /(?<base>[\p{Han}々〆ヶ]+)《[\p{Hiragana}\p{Katakana}ー]+》/
        # 書き込まないが数える所（画像の代替テキスト＝キャプション・角括弧の中・傍点）
        HIDDEN_INLINE = Regexp.union(/!?\[[^\[\]\n]*\]/, Web::SESAME)

        # 原稿の行。区分が全部 :never の行も含める（行番号を原稿と合わせる）
        # @return [Array<Line>]
        def lines(text)
          never_lines = never_line_numbers(text)
          math = math_ranges(text)
          offset = 0
          text.each_line.with_index(1).map do |raw_line, number|
            raw = raw_line.chomp
            zones = initial_zones(raw, number, never_lines)
            mark_math!(zones, math, offset)
            offset += raw_line.length
            build_line(number, raw, zones)
          end
        end

        # --- 行の全体 ---

        def never_line_numbers(text)
          numbers = Masking.code_lines(text) | Masking.comment_block_lines(text) | Guard.machine_data_lines(text)
          numbers | frontmatter_lines(text)
        end

        def frontmatter_lines(text)
          lines = text.lines
          return Set.new unless lines.first&.match?(/\A---\s*\z/)

          closing = lines.drop(1).index { it.match?(/\A---\s*\z/) }
          closing ? (1..closing + 2).to_set : Set.new
        end

        def initial_zones(raw, number, never_lines)
          zone = if never_lines.include?(number) || raw.match?(CONTAINER_LINE) || raw.match?(DIRECTIVE_LINE) ||
                    raw.match?(HTML_LINE)
                   :never
                 elsif raw.match?(HEADING_LINE) || raw.match?(TABLE_LINE) then :hidden
                 else :write
                 end
          Array.new(raw.length, zone)
        end

        # 数式（複数行のものを含む）の範囲を、原稿の全体の字の位置で返す。コードの中の $ と
        # 対にならないよう、コードを同じ長さの空白に伏せた写しで探す
        def math_ranges(text)
          code = Masking.code_lines(text)
          scrubbed = text.each_line.with_index(1).map do |line, number|
            code.include?(number) ? line.gsub(/[^\n]/, ' ') : line.gsub(Masking::INLINE_CODE_SPAN) { ' ' * it.length }
          end.join
          Guard::MATH_PATTERNS.flat_map do |pattern|
            ranges = []
            scrubbed.scan(pattern) { ranges << Regexp.last_match.offset(0).then { |from, to| from...to } }
            ranges
          end
        end

        def mark_math!(zones, math, offset)
          line_range = offset...(offset + zones.length)
          math.each do |range|
            from = [range.begin, line_range.begin].max
            to = [range.end, line_range.end].min
            (from...to).each { zones[it - offset] = :never } if from < to
          end
        end

        # --- 行の中 ---

        # 区分を行の中の記法で細かくし、ルビの記法を親文字だけにした plain を作る
        def build_line(number, raw, zones)
          return Line.new(number:, raw:, plain: '', zones: [], origins: []) if raw.empty?

          mark!(raw, zones, NEVER_INLINE) { :never } unless zones.all?(:never)
          drop = Array.new(raw.length, false)
          mark_ruby!(raw, zones, drop) unless zones.all?(:never)
          mark!(raw, zones, HIDDEN_INLINE, only: :write) { :hidden }

          origins = (0...raw.length).reject { drop[it] }
          Line.new(number:, raw:, plain: origins.map { raw[it] }.join, zones: origins.map { zones[it] }, origins:)
        end

        # 型に当たった字の区分を変える。only を渡すと、その区分の字だけを変える
        def mark!(raw, zones, pattern, only: nil)
          raw.scan(pattern) do
            from, to = Regexp.last_match.offset(0)
            (from...to).each { |i| zones[i] = yield if only.nil? || zones[i] == only }
          end
        end

        # 既にあるルビの親文字を :ruby にし、記号と読みを plain から落とす。見ない所に重なるものは触らない
        def mark_ruby!(raw, zones, drop)
          [VS_RUBY, BAR_RUBY, BARE_RUBY].each do |pattern|
            raw.scan(pattern) do
              match = Regexp.last_match
              from, to = match.offset(0)
              next if (from...to).any? { zones[it] == :never || drop[it] }

              base_from, base_to = match.offset(:base)
              (from...to).each do |i|
                base_from <= i && i < base_to ? zones[i] = :ruby : drop[i] = true
              end
            end
          end
        end
      end
    end
  end
end
