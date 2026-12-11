# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/furigana/reading.rb
# ================================================================
# 責務:
#   1 つの文から振る語を拾い、語ごとに読みと割り付けを決めて、レビューのどの節に載せるかを決める。
#     :auto … 1 節（自動で読みを決めた語）
#     :ask  … 2 節（読みを書いてください）
#     :skip … 3 節（著者の辞書の skip）
#
# 読みの出どころの順（furigana-spec.md §4.1）:
#   1. 著者の辞書の skip → :skip
#   2. 著者の辞書の readings → :auto（辞書）
#   3. 補助辞書（交ぜ書き辞書）→ MeCab の読みが交ぜ書きの形に合えば :auto（補助辞書）、違えば :ask
#   4. MeCab → 未知語・固有名詞・上位の解析で読みが割れる・割り付けが決まらない語は :ask、ほかは :auto
#   片仮名の語（level が kindergarten のとき）は、4 の代わりに字から読みを作る（平仮名に直し、長音は前の母音）。
#   読みが字で決まるので MeCab の読みは使わない（未知語の「ガオー」にも振れる）。1・2 の辞書は先に当たる
#
# なぜ辞書の語を MeCab より先に当てるのか:
#   MeCab が分けてしまう語（「筐体」→ 筐〈かたみ〉＋体、「冪乗」→ 冪＋乗）を 1 語として扱うため。
#   長い語から順に当て、重なる MeCab の語は捨てる。
#
# 補助辞書の語を MeCab が読めないとき（「閾値」）を :ask にする理由:
#   交ぜ書きの形（しきい値）のかなは語の一部の読みで、残る漢字（値）の読みは辞書に無い。
#   語の全体の読みを組み立てられないので、自動で振らない（furigana-spec.md §8.1）。
# ================================================================

require_relative 'aligner'
require_relative 'analyzer'
require_relative 'dictionary'
require_relative 'target'
require_relative '../lint/mazegaki_dictionary'

module VivlioStarter
  module CLI
    module Furigana
      # 振る語の 1 つ。segments は書き込む形（:ask では下書き）、label は理由のラベル（無ければ nil）
      Candidate = Data.define(:surface, :start, :segments, :section, :label)

      # 文ごとの読みの決め方。
      class Reading
        # 読みを書いてほしい語の右側に置く印
        UNKNOWN = '？'

        ONE_KANJI = '1 字の語'

        KATAKANA = '片仮名'

        PROPER_LABELS ={ '人名' => '人名', '地域' => '地名' }.freeze

        # @param target [Target]
        # @param dictionary [Dictionary] 著者の辞書
        # @param analyzer [Analyzer] MeCab の窓口（テストでは差し替える）
        # @param mazegaki [Hash{String => Array<String>}] 補助辞書（漢字表記 → 交ぜ書きの形）
        def initialize(target:, dictionary: Dictionary.empty, analyzer: Analyzer.new,
                       mazegaki: Lint::MazegakiDictionary.readings)
          @target = target
          @dictionary = dictionary
          @analyzer = analyzer
          @mazegaki = mazegaki
          # 同じ語が両方にあれば skip を先にする（§4.1 の順。apply が [n] の語を skip へ足すため）
          @fixed_words = (dictionary.skip.map { [it, :skip] } +
                          dictionary.readings.keys.map { [it, :dictionary] } +
                          mazegaki.keys.map { [it, :mazegaki] })
                         .uniq(&:first)
                         .sort_by { |word, _| -word.length }
        end

        # 語に分けて調べる値打ちのある行か。振る語の無い行（漢字が無く、片仮名に振らないか片仮名も無い行）は
        # MeCab に掛けない
        def worth_reading?(text)
          text.match?(/\p{Han}/) || (@target.katakana? && text.match?(/[ァ-ヴヷ-ヺ]/))
        end

        # 文の中の振る語。文の頭からの順。
        # @return [Array<Candidate>]
        def candidates(sentence)
          analyses = @analyzer.analyze(sentence)
          best = analyses.first || []

          # --- 辞書の語を先に当て、重ならない MeCab の語を足す ---
          fixed = fixed_spans(sentence)
          tokens = best.reject { |token| fixed.any? { overlap?(it, token.start, token.finish) } }
          units = fixed.map { |span| [span[:word], span[:start], span[:source]] } +
                  tokens.map { [it.surface, it.start, it] }

          # --- 振る語だけを、出どころに応じて決める ---
          units.sort_by { it[1] }.filter_map do |surface, start, source|
            next unless @target.word?(surface, start.positive? ? sentence[start - 1] : nil)

            case source
            in :skip then Candidate.new(surface:, start:, segments: [], section: :skip, label: nil)
            in :dictionary then from_dictionary(surface, start)
            in :mazegaki then from_mazegaki(surface, start, best)
            in Token if @target.katakana_word?(surface) then from_katakana(surface, start)
            in Token then from_mecab(source, analyses)
            end
          end
        end

        private

        # 辞書の語（著者の readings・skip と補助辞書）が文に出る範囲。長い語から当て、重なりは先勝ち
        def fixed_spans(sentence)
          @fixed_words.each_with_object([]) do |(word, source), spans|
            offset = 0
            while (start = sentence.index(word, offset))
              finish = start + word.length
              spans << { word:, start:, finish:, source: } unless spans.any? { overlap?(it, start, finish) }
              offset = start + 1
            end
          end
        end

        def overlap?(span, start, finish) = start < span[:finish] && span[:start] < finish

        def from_dictionary(surface, start)
          segments = @dictionary.segments(surface)
          return auto(surface, start, segments, '辞書') if segments

          ask(surface, start, '割り付けが決まらない', Aligner.whole(surface, @dictionary.readings[surface]))
        end

        # 補助辞書の語。MeCab がこの範囲に付けた読みが、交ぜ書きの形のどれにも合えば自動で振る
        def from_mazegaki(surface, start, best)
          finish = start + surface.length
          covering = best.select { it.start >= start && it.finish <= finish }
          forms = @mazegaki[surface]
          tiled = covering.sum { it.surface.length } == surface.length
          unless tiled && covering.all?(&:reading)
            return ask(surface, start, "未知の語（補助辞書: #{forms.join('・')}）")
          end

          reading = Aligner.hiragana(covering.map(&:reading).join)
          unless forms.all? { Aligner.hiragana(reading).match?(form_pattern(it)) }
            return ask(surface, start, "読みの食い違い: 補助辞書 #{forms.join('・')}・MeCab #{reading}")
          end

          segments = Aligner.align(surface, reading)
          return ask(surface, start, '割り付けが決まらない', Aligner.whole(surface, reading)) unless segments

          auto(surface, start, segments, '補助辞書')
        end

        def from_mecab(token, analyses)
          surface = token.surface
          # 読みに漢字が残る語（「潺々」が「潺」と「々」に分かれ、「々」の読みが「々」）は、読みが無いのと同じ
          return ask(surface, token.start, '未知の語') unless token.reading && !token.reading.match?(/[\p{Han}々]/)
          if token.proper_noun?
            return ask(surface, token.start, PROPER_LABELS.fetch(token.proper_kind, '固有名詞'))
          end

          reading = Aligner.hiragana(token.reading)
          # 漢字 1 字だけの語は、音と訓のどちらで読むかが文脈で決まり、MeCab が外しやすい
          # （扉〈と・とびら〉・額〈ひたい・がく〉・干〈ほし・ひ〉。青空文庫の 3 作品で、底本と読みが
          # 違った語の多くがこれだった。furigana-spec.md §8.1）
          return ask(surface, token.start, ONE_KANJI, Aligner.whole(surface, reading)) if one_kanji?(surface)

          readings = alternative_readings(token, analyses)
          return ask(surface, token.start, "読みが複数: #{readings.join('・')}") if readings.size > 1

          segments = Aligner.align(surface, reading)
          return ask(surface, token.start, '割り付けが決まらない', Aligner.whole(surface, reading)) unless segments

          auto(surface, token.start, segments, nil)
        end

        def from_katakana(surface, start)
          auto(surface, start, [Segment.new(surface, Aligner.katakana_reading(surface))], KATAKANA)
        end

        # 漢字 1 字だけの語か（「人々」のように踊り字が続くものを含む。送り仮名のある語は含めない）
        def one_kanji?(surface) = surface.match?(/\A\p{Han}々?\z/)

        # 上位の解析のうち、同じ位置に同じ字の並びを置いたものの読み（重ならないように平仮名で）。
        # 固有名詞としての別解は比べない——普通の語に人名の読みが付く解析が上位に入り（「正義」の
        # まさよし）、読みが割れたことにしてしまう（索引の YomiInferrer が人名の解析を退けるのと同じ理由）。
        # この語そのものが固有名詞のときは、手前で 2 節に回している
        def alternative_readings(token, analyses)
          analyses.flat_map do |analysis|
            analysis.select do
              it.start == token.start && it.surface == token.surface && it.reading && !it.proper_noun?
            end
          end.map { Aligner.hiragana(it.reading) }.uniq
        end

        # 交ぜ書きの形の型。かなはその位置の読みそのもの、残る漢字は 1 字以上の任意の読み
        def form_pattern(form)
          body = form.scan(/#{Aligner::KANJI_RUN}|[^\p{Han}々〆ヶ]+/o).map do |chunk|
            Aligner.kanji?(chunk) ? '.+' : Regexp.escape(Aligner.hiragana(chunk))
          end.join
          Regexp.new("\\A#{body}\\z")
        end

        def auto(surface, start, segments, label) = Candidate.new(surface:, start:, segments:, section: :auto, label:)

        def ask(surface, start, label, draft = Reading.unknown_draft(surface))
          Candidate.new(surface:, start:, segments: draft, section: :ask, label:)
        end

        # 読みを書いてもらう下書き。漢字の並びごとに「？」を置き、送り仮名は外に出しておく
        # （`{解|？}い`。語の全体に置くと、著者が読みを書いたとき送り仮名まで親文字に入る）
        def self.unknown_draft(surface)
          surface.scan(/#{Aligner::KANJI_RUN}|[^\p{Han}々〆ヶ]+/o).map do
            Segment.new(it, Aligner.kanji?(it) ? UNKNOWN : nil)
          end
        end
      end
    end
  end
end
