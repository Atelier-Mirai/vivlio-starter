# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/furigana/plan.rb
# ================================================================
# 責務:
#   章の原稿から振る語の出現を集め（Scanner）、furigana.repeat に従って書き込む出現を決め、
#   語ごとにレビューの節と書き込む形をまとめる（Plan）。
#
# なぜ auto と apply が同じ Plan を使うのか:
#   apply はレビューのファイルの「場所」ではなく「語」を読み、書き込む出現を今の原稿に対して
#   決め直す（furigana-spec.md §3.1 の 2）。レビューの後に原稿が変わっても壊れず、auto が数えた
#   「N か所」と apply が書く数が、同じ決め方から出る。
#
# 仕様: furigana-spec.md §2.1・§2.2
# ================================================================

require_relative 'manuscript'
require_relative 'reading'

module VivlioStarter
  module CLI
    module Furigana
      # 振る語の 1 つの出現。chapter は原稿のファイル名、line は行番号、column は原稿の行の何文字目か、
      # zone はその語の範囲の区分（Manuscript）、context は前後の文（レビューに載せる）
      Occurrence = Data.define(:chapter, :line, :column, :surface, :candidate, :zone, :context)

      # 原稿から振る語の出現を集める。
      class Scanner
        # レビューに載せる前後の字数
        CONTEXT_WIDTH = 5

        def initialize(reading) = @reading = reading

        # @param chapter [String] 原稿のファイル名（12-mori.md）
        # @return [Array<Occurrence>] 見ない所（:never）の語は含めない
        def scan(chapter, text)
          Manuscript.lines(text).flat_map do |line|
            next [] unless @reading.worth_reading?(line.plain) && !line.zones.all?(:never)

            @reading.candidates(line.plain).filter_map do |candidate|
              finish = candidate.start + candidate.surface.length
              zone = line.zone_of(candidate.start, finish)
              # 書き込む語は原稿の中で途切れずに続いていること（記号を挟んだ語に書き込まない）
              zone = :never if zone == :write && !line.contiguous?(candidate.start, finish)
              next if zone == :never

              Occurrence.new(chapter:, line: line.number, column: line.origins[candidate.start],
                             surface: candidate.surface, candidate:, zone:,
                             context: context_of(line.plain, candidate.start, finish))
            end
          end
        end

        private

        def context_of(plain, start, finish)
          from = [start - CONTEXT_WIDTH, 0].max
          to = [finish + CONTEXT_WIDTH, plain.length].min
          text = plain[from...to].strip
          "#{from.positive? ? '…' : ''}#{text}#{to < plain.length ? '…' : ''}"
        end
      end

      # 語ごとのまとめ。section は :auto・:ask、segments は書き込む形（:ask では下書き）、
      # writes は書き込む出現（文書の順）
      WordPlan = Data.define(:surface, :section, :segments, :label, :writes) do
        def first = writes.first
      end

      # 書き込む出現と、語ごとのまとめ。
      class Plan
        REPEATS = %w[chapter all].freeze

        attr_reader :words, :skipped, :hidden_count

        # @param occurrences [Array<Occurrence>] 全部の章の出現（章の順・行の順）
        # @param repeat [String] chapter・all
        def initialize(occurrences, repeat:)
          raise ArgumentError, "unknown furigana repeat: #{repeat}" unless REPEATS.include?(repeat.to_s)

          targets = occurrences.reject { it.candidate.section == :skip }
          @skipped = occurrences.select { it.candidate.section == :skip }.map(&:surface).uniq
          @hidden_count = targets.count { it.zone == :hidden }
          writes = writes_by_surface(targets, repeat.to_s)
          # 語は、最初に書き込む出現の順（文書の順）に並べる
          @words = writes.map { |surface, picked| summarize(surface, targets, picked) }
                         .sort_by { targets.index(it.first) }
        end

        def auto_words = words.select { it.section == :auto }
        def ask_words = words.select { it.section == :ask }

        private

        # 語ごとの書き込む出現。chapter は章ごとに最初の本文の出現だけ、ただしその章に既にルビのある
        # 出現があれば振り済みとして書かない。all はルビの無い本文の出現の全部
        def writes_by_surface(targets, repeat)
          picked = targets.group_by(&:surface).transform_values do |list|
            next list.select { it.zone == :write } if repeat == 'all'

            list.group_by(&:chapter).values.filter_map do |in_chapter|
              in_chapter.find { it.zone == :write } unless in_chapter.any? { it.zone == :ruby }
            end
          end
          picked.reject { |_, list| list.empty? }
        end

        # 語の節と書き込む形。書き込む出現の判定がそろっていれば 1 節、2 節の判定が 1 つでもあれば 2 節
        # （同じ表記が文脈で読み違うなら、誤って振るより著者に聞く）。1 節どうしで形が違えば読みが複数
        def summarize(surface, targets, picked)
          decisions = targets.select { it.surface == surface && it.zone == :write }.map(&:candidate)
          asked = decisions.find { it.section == :ask }
          return WordPlan.new(surface:, section: :ask, segments: asked.segments, label: asked.label, writes: picked) if asked

          forms = decisions.map { Aligner.render(it.segments) }.uniq
          if forms.size > 1
            readings = decisions.map { Aligner.reading_of(it.segments) }.uniq
            return WordPlan.new(surface:, section: :ask, segments: Reading.unknown_draft(surface),
                                label: "読みが複数: #{readings.join('・')}", writes: picked)
          end

          WordPlan.new(surface:, section: :auto, segments: decisions.first.segments, label: decisions.first.label,
                       writes: picked)
        end
      end
    end
  end
end
