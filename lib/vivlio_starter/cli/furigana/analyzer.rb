# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/furigana/analyzer.rb
# ================================================================
# 責務:
#   文を MeCab で語に分け、上位 NBEST 通りの解析を、字の位置つきで返す。
#
# なぜ上位の解析を全部返すのか:
#   同じ字の並びに別の読みを付けた解析が上位にあれば、その語は読みが文脈で決まらない
#   （「上手」のじょうず・うわて・かみて）。最良の解析だけでは、読み違いを自信ありげに振ってしまう
#   （furigana-spec.md §4.1 の 4）。NBEST は索引の YomiInferrer と同じ 5 通り。
#
# 依存: natto gem・MeCab 本体（無ければ available? が false。案内はコマンドが 🔴 で出す）
# ================================================================

module VivlioStarter
  module CLI
    module Furigana
      # 解析の 1 語。start は文の中の字の位置。features は MeCab の素性（IPA 辞書の並び）
      Token = Data.define(:surface, :start, :features) do
        def finish = start + surface.length

        # 読み（片仮名）。未知語・記号は nil
        def reading
          value = features[7]
          value unless value.nil? || value == '*' || value.empty?
        end

        def proper_noun? = features[1] == '固有名詞'

        # 固有名詞の細分類（人名・地域・組織・一般）
        def proper_kind = features[2]
      end

      # MeCab の窓口。
      class Analyzer
        NBEST = 5

        def available?
          return @available unless @available.nil?

          @available = begin
            require 'natto'
            @mecab = Natto::MeCab.new(nbest: NBEST)
            true
          rescue LoadError, StandardError
            false
          end
        end

        # 文の上位の解析。先頭が最良の解析。
        # @return [Array<Array<Token>>]
        def analyze(sentence)
          return [] if sentence.strip.empty? || !available?

          analyses = [[]]
          cursor = 0
          @mecab.parse(sentence) do |node|
            if node.is_eos?
              analyses << []
              cursor = 0
              next
            end
            # MeCab は空白を落とすので、位置は表層を原文から探して進める（バイト数は字数と合わない）
            start = sentence.index(node.surface, cursor) || cursor
            cursor = start + node.surface.length
            analyses.last << Token.new(surface: node.surface, start:, features: node.feature.split(','))
          end
          analyses.reject(&:empty?)
        end
      end
    end
  end
end
