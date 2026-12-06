# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/furigana/dictionary_writer.rb
# ================================================================
# 責務:
#   著者の辞書（config/furigana.yml）へ、vs furigana:apply が語を書き足す。
#
# なぜ YAML を読み直して書き出さず、行を足すのか:
#   辞書は著者が手で直してよいファイルで、コメントが付く（furigana-spec.md §4.4）。読んで書き出すと
#   コメントと並び順が消える。行を足した結果を読み直し、思った中身にならなかったとき（流れの形
#   `readings: {a: b}` など）だけ、全体を書き出し直す。
#
# 仕様: furigana-spec.md §2.3・§4.4
# ================================================================

require 'fileutils'
require 'yaml'
require_relative 'dictionary'

module VivlioStarter
  module CLI
    module Furigana
      # 著者の辞書への書き足し。
      module DictionaryWriter
        module_function

        HEADER = "# 振り仮名の辞書（vs furigana が読み、vs furigana:apply が書き足します。手で直してかまいません）\n"

        # @param readings [Hash{String => String}] 足す（同じ語があれば置き換える）語と値
        # @param skip [Array<String>] 足す振らない語
        def register!(path = DICTIONARY_PATH, readings: {}, skip: [])
          current = Dictionary.load(path)
          expected_readings = current.readings.merge(readings)
          expected_skip = current.skip | skip
          text = File.exist?(path) ? File.read(path) : HEADER.dup

          updated = add_skip(add_readings(text, readings), skip.reject { current.skip?(it) })
          updated = dump(expected_readings, expected_skip) unless holds?(updated, expected_readings, expected_skip)
          FileUtils.mkdir_p(File.dirname(path))
          File.write(path, updated)
        end

        # readings: の語を置き換えるか、ブロックの終わりへ足す
        def add_readings(text, readings)
          readings.reduce(text) do |result, (word, value)|
            line = "  #{YAML.dump({ word => value }).delete_prefix("---\n")}"
            existing = /^[ \t]+(["']?)#{Regexp.escape(word)}\1[ \t]*:.*\n?/
            if result.scan(existing).size == 1
              result.sub(existing) { line }
            else
              insert_into_block(result, 'readings', line)
            end
          end
        end

        def add_skip(text, words)
          words.reduce(text) { |result, word| insert_into_block(result, 'skip', "  #{YAML.dump([word]).delete_prefix("---\n")}") }
        end

        # キーのブロックの最後の字下げした行の後へ足す。キーが無ければファイルの末尾にキーごと足す。
        # 空の流れの形（`readings: {}`・`skip: []`）は、ブロックの見出しに直してから足す
        def insert_into_block(text, key, entry)
          lines = text.lines
          lines[-1] = "#{lines[-1]}\n" if lines.any? && !lines[-1].end_with?("\n")
          start = lines.index { it.match?(/\A#{key}:[ \t]*(?:\{\}|\[\])?[ \t]*(?:#.*)?\n\z/) }
          return "#{lines.join}#{key}:\n#{entry}" unless start

          lines[start] = lines[start].sub(/:[ \t]*(?:\{\}|\[\])/, ':')
          finish = (start + 1...lines.size).find { lines[it].match?(/\A[^\s#]/) } || lines.size
          last = (start + 1...finish).select { lines[it].match?(/\A[ \t]+\S/) }.last || start
          lines.insert(last + 1, entry)
          lines.join
        end

        # 書き足した結果が、思った中身として読めるか
        def holds?(text, readings, skip)
          data = YAML.safe_load(text) || {}
          data.is_a?(Hash) &&
            (data['readings'] || {}).to_h { |word, value| [word.to_s, value.to_s.strip] } == readings &&
            (data['skip'] || []).to_set(&:to_s) == skip
        rescue Psych::Exception, NoMethodError, TypeError
          false
        end

        def dump(readings, skip)
          body = readings.empty? ? "readings: {}\n" : YAML.dump({ 'readings' => readings }).delete_prefix("---\n")
          body += skip.empty? ? "skip: []\n" : YAML.dump({ 'skip' => skip.to_a }).delete_prefix("---\n")
          "#{HEADER}#{body}"
        end
      end
    end
  end
end
