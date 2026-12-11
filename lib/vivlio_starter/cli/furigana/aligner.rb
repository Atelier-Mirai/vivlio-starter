# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/furigana/aligner.rb
# ================================================================
# 責務:
#   語の表層と読みを突き合わせ、漢字の並びごとに読みを割り付ける（送り仮名を外に出す）。
#   割り付けた区切りを、原稿の記法（{親文字|よみ}・｜親文字《よみ》）に書き、また読む。
#
# 割り付けの決め方（furigana-spec.md §4.3）:
#   仮名の並びをそのままの字、漢字の並びを「1 字以上の任意の仮名」とした型を読みに当てる。
#   当て方が 1 通りのときだけ割り付ける。1 通りかは「最短の当て方と最長の当て方が同じか」で見る
#   （用語集のふりがな #175 の IndexCommands::Furigana.align と同じ考え方）。
#
# なぜ #175 の align を使わないのか:
#   あちらは見出し語の英字の部分と語の中の空白を扱い、こちらは本文の 1 語（形態素）だけを扱う。
#   共通にすると、片方の都合の変更が、もう片方の出力（用語集の紙面・原稿への書き込み）を動かす。
#   考え方が同じ十数行なので、それぞれに持つ（furigana-spec.md §8.1）。
# ================================================================

module VivlioStarter
  module CLI
    module Furigana
      # 語の一区切り。reading が nil なら振らない区切り（送り仮名など）
      Segment = Data.define(:base, :reading)

      # 割り付けと、記法との行き来。
      module Aligner
        module_function

        # 漢字として扱う字（「々」「〆」「ヶ」を含む。「霞ヶ関」の「ヶ」は読みを持つ）
        KANJI_RUN = /[\p{Han}々〆ヶ]+/

        # vs の記法 {親文字|よみ}
        VS_RUBY = /\{([^{}|]+)\|([^{}|]+)\}/
        # 投稿サイトの記法 ｜親文字《よみ》（全角・半角の縦棒）
        WEB_RUBY = /[｜|]([^｜|《》]+)《([^《》]+)》/

        # 表層と読みから、漢字の並びごとの区切りを作る。1 通りに決まらなければ nil。
        # @param surface [String] 語の表層（原稿の字のまま）
        # @param reading [String] 語の読み（平仮名でも片仮名でもよい）
        # @return [Array<Segment>, nil]
        def align(surface, reading)
          chunks = surface.scan(/#{KANJI_RUN}|[^\p{Han}々〆ヶ]+/o)
          return nil unless chunks.any? { kanji?(it) }

          target = hiragana(reading)
          shortest = target.match(pattern(chunks, lazy: true))&.captures
          longest = target.match(pattern(chunks, lazy: false))&.captures
          return nil unless shortest && shortest == longest

          queue = shortest.dup
          chunks.map { kanji?(it) ? Segment.new(it, queue.shift) : Segment.new(it, nil) }
        end

        # 語の全体に読みを当てた区切り（割り付けが決まらない語の下書き）
        def whole(surface, reading) = [Segment.new(surface, hiragana(reading))]

        # 区切りを原稿の記法で書く。
        # @param web_novel [Boolean] 投稿サイトの記法（｜親文字《よみ》）で書くか
        def render(segments, web_novel: false)
          segments.map do |segment|
            next segment.base unless segment.reading

            web_novel ? "｜#{segment.base}《#{segment.reading}》" : "{#{segment.base}|#{segment.reading}}"
          end.join
        end

        # 記法で書かれた形（`{取り敢|とりあ}えず`・`｜躊躇《ためら》う`）を区切りに読む。
        # 記法が 1 つも無い、または記法の外に何も読めない形なら nil
        # @return [Array<Segment>, nil]
        def parse(form)
          parts = []
          rest = form.to_s.strip
          until rest.empty?
            if (m = rest.match(/\A(?:#{VS_RUBY}|#{WEB_RUBY})/o))
              parts << Segment.new(m[1] || m[3], (m[2] || m[4]).strip)
              rest = m.post_match
            else
              text = rest[/\A[^{｜|]+/] or return nil
              parts << Segment.new(text, nil)
              rest = rest[text.size..]
            end
          end
          parts.any?(&:reading) ? parts : nil
        end

        # 区切りの読みをつないだもの（振らない区切りは字のまま）
        def reading_of(segments) = segments.map { it.reading || hiragana(it.base) }.join

        def hiragana(text) = text.to_s.tr('ァ-ヶ', 'ぁ-ゖ')

        # 平仮名の母音（長音「ー」を前の音の母音で書くため）。小さい字は、その字の母音
        VOWELS = {
          'あ' => 'あかさたなはまやらわがざだばぱぁゃゎゕ',
          'い' => 'いきしちにひみりゐぎじぢびぴぃ',
          'う' => 'うくすつぬふむゆるぐずづぶぷぅゅゔ',
          'え' => 'えけせてねへめれゑげぜでべぺぇゖ',
          'お' => 'おこそとのほもよろをごぞどぼぽぉょ'
        }.flat_map { |vowel, kana| kana.chars.map { [it, vowel] } }.to_h.freeze

        # 片仮名の語の読み。平仮名に直し、長音「ー」は前の音の母音にする（ケーキ → けえき・
        # コーヒー → こおひい。2026-12-11 ユーザー決定）。前が「ん」「っ」など母音の無い字なら「ー」のまま
        def katakana_reading(word)
          hiragana(word).each_char.with_object(+'') do |char, reading|
            reading << (char == 'ー' ? VOWELS.fetch(reading[-1].to_s, 'ー') : char)
          end
        end

        def kanji?(chunk) = chunk.match?(/\A#{KANJI_RUN}\z/o)

        # 漢字の並びを捕まえる型。仮名の並びは平仮名に直した字そのもの
        def pattern(chunks, lazy:)
          body = chunks.map { kanji?(it) ? (lazy ? '(.+?)' : '(.+)') : Regexp.escape(hiragana(it)) }.join
          Regexp.new("\\A#{body}\\z")
        end
      end
    end
  end
end
