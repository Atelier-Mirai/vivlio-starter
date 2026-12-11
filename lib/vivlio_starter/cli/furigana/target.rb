# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/furigana/target.rb
# ================================================================
# 責務:
#   振り仮名の基準の水準（furigana.level）から、振る字と振る語を決める。
#   kindergarten（学校に上がる前の読者）は、すべての漢字に加え、片仮名だけの語（ライオン・ケーキ）も振る語にする
#   （片仮名は小学 1 年生で習う字なので、grade1 からは振らない）。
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
        # 値は、対象の読者の段階（gradeN は小学 N 年生以上で習う漢字に振る。grade1 はすべての漢字）。
        # 「N 年生までの漢字には振らない」の意味から、2026-12-11 に肯定の形へ変えた（furigana-spec.md §9.4）
        LEVELS = ['kindergarten', *(1..6).map { "grade#{it}" }, 'junior_high', 'high_school'].freeze

        # 常用漢字の外（JIS 第一・第二水準の外を含む）
        NON_JOYO = %i[ippan senmon gaiji].freeze

        # 漢字の字。踊り字の「々」は直前の字と同じ扱いにするので、ここでは外す
        HAN = /(?![々〻〇])\p{Han}/

        # 片仮名だけの語（長音「ー」を含む。「ー」だけの並びと、漢字として扱う「ヵ」「ヶ」は除く）
        KATAKANA_WORD = /\A(?=.*[ァ-ヴヷ-ヺ])[ァ-ヴヷ-ヺー]+\z/

        attr_reader :level

        def self.valid?(level) = LEVELS.include?(level.to_s)

        def self.katakana_word?(surface) = surface.match?(KATAKANA_WORD)

        # @param level [String] LEVELS のどれか
        def initialize(level)
          raise ArgumentError, "unknown furigana level: #{level}" unless self.class.valid?(level)

          @level = level.to_s
        end

        # 片仮名だけの語にも振るか（絵本の動物の名前など）
        def katakana? = @level == 'kindergarten'

        # 片仮名の語として振る語か
        def katakana_word?(surface) = katakana? && self.class.katakana_word?(surface)

        # 振る字か。漢字でない字は振らない
        def char?(char)
          return false unless char.match?(HAN)

          levels = Metrics::KanjiLevels
          case @level
          in 'kindergarten' then true
          in /\Agrade\d\z/
            grade = levels.grade_of(char)
            grade.nil? || grade >= @level.delete_prefix('grade').to_i
          in 'junior_high' then levels.level_of(char) != :kyoiku
          in 'high_school' then NON_JOYO.include?(levels.level_of(char))
          end
        end

        # 振る語か: 片仮名の語として振るか、振る字を 1 つ以上含むか。「々」は直前の字として見る（「人々」は「人」の水準）。
        # @param preceding [String, nil] 語の直前の字（語が「々」で始まるとき使う）
        def word?(surface, preceding = nil)
          return true if katakana_word?(surface)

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
