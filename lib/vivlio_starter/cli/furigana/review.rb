# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/furigana/review.rb
# ================================================================
# 責務:
#   レビューのファイル _furigana_review.md を書く。末尾に、生成したときの本文の要約値を残し、
#   著者が直した後のファイルを見分けられるようにする。
#
# なぜ要約値を書くのか:
#   著者がレビューのファイルを直している最中に auto を走らせ直すと、直した内容が消える
#   （索引のレビューのファイルで 2026-10-02 に起きた）。本文の要約値が生成したときと違えば、
#   著者が手を入れたと分かる（furigana-spec.md §2.4）。
#
# 仕様: furigana-spec.md §2.3・§2.4
# ================================================================

require 'digest'
require_relative 'aligner'

module VivlioStarter
  module CLI
    module Furigana
      # レビューのファイルの書き出しと、編集の見分け。
      module Review
        module_function

        PATH = '_furigana_review.md'

        # 末尾の要約値の行
        # katakana は片仮名にも振ったときだけ（無い行は、片仮名に振らずに作ったもの）
        # chapters は章を指定して走らせたときだけ（apply が同じ章を読み直すため。原稿のファイル名から .md を除いた形）
        FOOTER = /^<!-- vs:furigana level=(?<level>\S+) repeat=(?<repeat>\S+)(?: katakana=(?<katakana>true))?(?: chapters=(?<chapters>\S+))? digest=(?<digest>\h+) -->\n?/

        # 節ごとの行の印（1 節は振る、2 節は今回は振らない）
        MARKS = { auto: '[f]', ask: '[ ]' }.freeze

        NONE = '（ありません）'

        # @param plan [Plan]
        # @return [String] ファイルの中身（要約値の行を含む）
        # @param chapters [Array<String>, nil] 章を指定したときの原稿の名前（12-mori）。全部の章なら nil
        # @param katakana [Boolean] 片仮名だけの語にも振ったか（furigana.katakana）
        def render(plan, level:, repeat:, katakana: false, web_novel: false, chapters: nil)
          body = +"# 振り仮名のレビュー\n\n"
          body << "- 基準: #{level}（#{level_description(level)}）\n"
          body << "- 範囲: #{repeat}（#{repeat == 'all' ? '出てくるたびに振ります' : '章ごとに、最初の 1 回だけ振ります'}）\n"
          body << "- 片仮名: 片仮名だけの語にも、平仮名で振ります（長音「ー」は前の音の母音で書きます。ケーキ → けえき）\n" if katakana
          body << "- 右側（→ の後）が、原稿に書き込まれる形です。違っていたら、右側を直してください。\n"
          body << "- 印: [f] 振る ／ [ ] 今回は振らない ／ [n] 今後も振らない（config/furigana.yml に登録します）\n"
          body << "- 直したら: vs furigana:apply\n\n"
          body << section('1. 自動で読みを決めた語', plan.auto_words, web_novel)
          body << section('2. 読みを書いてください', plan.ask_words, web_novel)
          body << "## 3. 振らない語（config/furigana.yml の skip）\n\n"
          body << "- #{plan.skipped.empty? ? NONE : plan.skipped.join('・')}\n\n"
          scope = chapters ? " chapters=#{chapters.join(',')}" : ''
          "#{body}<!-- vs:furigana level=#{level} repeat=#{repeat}#{' katakana=true' if katakana}#{scope} digest=#{digest(body)} -->\n"
        end

        # 著者が直したファイルか。要約値の行が無いもの（消したもの）も直したものと見る
        def edited?(content)
          footer = content.match(FOOTER) or return true

          digest(content.sub(FOOTER, '')) != footer[:digest]
        end

        def digest(body) = Digest::SHA256.hexdigest(body)[0, 12]

        # --- 読み取り（vs furigana:apply） ---

        # 1 語の行。右側は最初の空白（半角・全角）までとする（「N か所」以降は著者が消してもよい）
        ENTRY = /\A- \[(?<mark>[^\]]?)\] \*\*(?<surface>[^*]+)\*\* *→ *(?<form>[^\s　]+)/

        # 印 → 意味。[] は [ ] と同じに読む
        MARK_MEANINGS = { 'f' => :write, 'n' => :never, ' ' => :hold, '' => :hold }.freeze

        # 読み取った 1 語。line_number はレビューのファイルの行番号、section は 1・2
        Entry = Data.define(:line_number, :mark, :surface, :form, :section)

        # 読み取った全体。malformed は [行番号, 行] の並び、level・repeat・katakana・chapters は要約値の行から
        # （行が消されていれば nil）
        Parsed = Data.define(:entries, :malformed, :level, :repeat, :katakana, :chapters)

        # @return [Parsed]
        def parse(content)
          entries = []
          malformed = []
          section = nil
          content.each_line.with_index(1) do |line, number|
            line = line.chomp
            case line
            in /\A## (\d)\./ then section = Regexp.last_match(1).to_i
            in /\A- \[/ if [1, 2].include?(section)
              m = line.match(ENTRY)
              meaning = m && MARK_MEANINGS[m[:mark].downcase]
              next malformed << [number, line] unless meaning

              entries << Entry.new(line_number: number, mark: meaning, surface: m[:surface], form: m[:form], section:)
            else nil
            end
          end
          footer = content.match(FOOTER)
          Parsed.new(entries:, malformed:, level: footer&.[](:level), repeat: footer&.[](:repeat),
                     katakana: footer && footer[:katakana] == 'true',
                     chapters: footer&.[](:chapters)&.split(','))
        end

        # 1 語 1 行。`- [印] **語** → 書き込む形　N か所（最初の場所「前後の文」）` と理由のラベル
        def entry_line(word, web_novel)
          first = word.first
          label = word.label ? "`#{word.label}`" : ''
          "- #{MARKS.fetch(word.section)} **#{word.surface}** → #{Aligner.render(word.segments, web_novel:)}　" \
            "#{word.writes.size} か所（#{first.chapter}:#{first.line}「#{first.context}」）#{label}\n"
        end

        def section(title, words, web_novel)
          lines = words.empty? ? "- #{NONE}\n" : words.map { entry_line(it, web_novel) }.join
          "## #{title}\n\n#{lines}\n"
        end

        def level_description(level)
          case level
          in 'grade6' then '中学以上で習う漢字を含む語に振ります'
          in /\Agrade(\d)\z/ then "小学 #{level.delete_prefix('grade').to_i + 1} 年以上で習う漢字を含む語に振ります"
          in 'junior' then '中学以上で習う漢字を含む語に振ります'
          in 'non_joyo' then '常用漢字の外の字を含む語に振ります'
          end
        end
      end
    end
  end
end
