# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/furigana/dictionary.rb
# ================================================================
# 責務:
#   著者の振り仮名の辞書（config/furigana.yml）を読む。
#     readings: 語 → 読み、または書き込む形（`{取り敢|とりあ}えず`）
#     skip:     振らない語
#
# なぜ索引の読みの表（config/index_yomi_overrides.yml）と分けるのか:
#   索引の読みは並べ順のための値で、語の単位も目的も違う（索引は名詞句、振り仮名は活用した形を含む）。
#   辞書は本をまたいで写せるよう、投稿サイトの記法の本でも vs の記法で書く（furigana-spec.md §4.4・§4.5）。
#
# 仕様: furigana-spec.md §4.4
# ================================================================

require 'yaml'
require_relative 'aligner'
require_relative 'target'

module VivlioStarter
  module CLI
    module Furigana
      # 読めない・形の崩れた著者の辞書。読む側（コマンド）が 🔴 にする
      class DictionaryError < StandardError; end

      # 著者の辞書の置き場
      DICTIONARY_PATH = 'config/furigana.yml'

      # 著者の辞書。readings は 語 => 値（読みか書き込む形）、skip は振らない語の集合
      Dictionary = Data.define(:readings, :skip) do
        def self.empty = new(readings: {}, skip: Set.new)

        # 辞書を読む。ファイルが無ければ空の辞書。
        # @raise [DictionaryError] YAML として読めない、または readings・skip の形が違う
        def self.load(path = DICTIONARY_PATH)
          return empty unless File.exist?(path)

          data = YAML.safe_load_file(path) || {}
          raise DictionaryError, "#{path} の中身が「キー: 値」の形ではありません" unless data.is_a?(Hash)

          readings = data['readings'] || {}
          skip = data['skip'] || []
          raise DictionaryError, "#{path} の readings: は「語: 読み」の形で書いてください" unless readings.is_a?(Hash)
          raise DictionaryError, "#{path} の skip: は「- 語」の並びで書いてください" unless skip.is_a?(Array)

          new(readings: readings.to_h { |word, value| [word.to_s, value.to_s.strip] }, skip: skip.to_set(&:to_s))
        rescue Psych::Exception => e
          raise DictionaryError, "#{path} を読めませんでした（#{e.message}）"
        end

        def skip?(word) = skip.include?(word)

        # 辞書の語の区切り。値が書き込む形ならそれを、読みなら割り付けた形を返す。
        # 割り付けが 1 通りに決まらない、または書き込む形の親文字が語と合わなければ nil。
        # 片仮名の語（ヴァイオリン: ばいおりん）は漢字が無く割り付けられないので、語の全体に当てる
        # @return [Array<Segment>, nil]
        def segments(word)
          value = readings[word] or return nil

          if value.match?(/[{｜|《]/)
            parts = Aligner.parse(value)
            parts if parts && parts.map(&:base).join == word
          else
            Aligner.align(word, value) || (Aligner.whole(word, value) if Target.katakana_word?(word))
          end
        end
      end
    end
  end
end
