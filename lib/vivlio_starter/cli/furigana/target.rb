# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/furigana/target.rb
# ================================================================
# 責務:
#   振り仮名の基準の水準（furigana.level）から、振る字と振る語を決める。
#
# なぜ KanjiLevels をそのまま使うのか:
#   vs metrics の「ルビ候補」と同じ表で判定すれば、二つのコマンドの字の判定が食い違わない
#   （furigana-level-spec.md §3.1）。数え方だけが違う（metrics は字、furigana は語）。
#
# 仕様: furigana-spec.md §1.3・§1.4
# ================================================================

require_relative '../metrics/kanji_levels'

module VivlioStarter
  module CLI
    module Furigana
      # 振る字と振る語の判定。
      class Target
        LEVELS = [*(1..6).map { "grade#{it}" }, 'junior', 'non_joyo'].freeze

        # 常用漢字の外（JIS 第一・第二水準の外を含む）
        NON_JOYO = %i[ippan senmon gaiji].freeze

        # 漢字の字。踊り字の「々」は直前の字と同じ扱いにするので、ここでは外す
        HAN = /(?![々〻〇])\p{Han}/

        attr_reader :level

        def self.valid?(level) = LEVELS.include?(level.to_s)

        # @param level [String] LEVELS のどれか
        def initialize(level)
          raise ArgumentError, "unknown furigana level: #{level}" unless self.class.valid?(level)

          @level = level.to_s
        end

        # 振る字か。漢字でない字は振らない
        def char?(char)
          return false unless char.match?(HAN)

          levels = Metrics::KanjiLevels
          case @level
          in /\Agrade\d\z/
            grade = levels.grade_of(char)
            grade.nil? || grade > @level.delete_prefix('grade').to_i
          in 'junior' then levels.level_of(char) != :kyoiku
          in 'non_joyo' then NON_JOYO.include?(levels.level_of(char))
          end
        end

        # 振る字を 1 つ以上含む語か。「々」は直前の字として見る（「人々」は「人」の水準）。
        # @param preceding [String, nil] 語の直前の字（語が「々」で始まるとき使う）
        def word?(surface, preceding = nil)
          previous = preceding
          surface.each_char.any? do |char|
            char = previous.to_s if char == '々'
            previous = char
            char?(char)
          end
        end
      end
    end
  end
end
