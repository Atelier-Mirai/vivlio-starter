# frozen_string_literal: true
# ================================================================
# File: lib/vivlio_starter/cli/titlepage_subtitle.rb
# ================================================================
# 責務:
#   本扉の副題の HTML を組む。長い副題は一行に収まるまで字を小さくし、本文の大きさでも
#   収まらなければ二行に分けて、一行目を左・二行目を右に寄せる（改善案 #216）。
#
# 字の大きさを決める分担:
#   - vs は副題の字幅を em で見積もり、`--subtitle-em` として扉の HTML に書く。
#   - titlepage.css が、副題の幅（版面の 99%。コンテナの単位 cqi で書く）÷ `--subtitle-em` を、今の大きさを上限・
#     本文の大きさを下限として字の大きさにする。扉の実際の幅は CSS が知っているので、
#     判型と余白から幅を計算するのは「二行に分けるか」を決めるときだけでよい。
#
# 依存:
#   - Common::CONFIG: book.yml の page（判型・余白・本文の字の大きさ）
#   - Units: 長さ・字の大きさの単位の換算
#   - BookTraits: 縦書きの本か（行の長さを用紙の高さで測る）
# ================================================================
require_relative 'book_traits'
require_relative 'units'
module VivlioStarter
  module CLI
    # 本扉の副題の HTML
    module TitlepageSubtitle
      module_function
      # 半角の字の幅（em）。書体で変わるので、明朝・ゴシックの欧文のおおよその平均を取る
      LATIN_EM = 0.55
      # 見積もりのゆとり。字幅の見積もりが書体より狭かったときに、はみ出して折れないように
      SLACK = 1.04
      # 前後の飾りの字（`subtitle_style`）。一行のときは titlepage.css の疑似要素が付け（著者が CSS で
      # 変えられる）、二行のときは vs が行の頭と末尾に字として書く。titlepage.css の値と同じにする
      DECORATIONS = { 'wave' => '～', 'bar' => '−', 'none' => '' }.freeze
      # 副題に使う幅の、版面の幅に対する割合。扉の左右の余白（titlepage.css の `padding-inline: 5%`）には
      # 収めず、版面のほぼ全幅を使う（改善案 #217）。titlepage.css の 110cqi（= 版面の 0.9 × 110 / 100）と同じ値
      SUBTITLE_WIDTH_RATIO = 0.99
      MM_PER_PT = 25.4 / 72
      # 二行に分けるときの切れ目。区切りの記号や空白の後ろで切り、行頭・行末の空白は落とす
      BREAK_AFTER = /──[\p{Zs}]*|[\p{Zs}]+|[、・]/
      LINE_BREAK = %r{<br\s*/?>}i
      # 副題の <p> を返す
      # @param subtitle [String] book.yml の副題（<br> などのタグを含みうる）
      # @param style [String] 前後の飾り（wave | bar | none）
      # @return [String]
      def html(subtitle, style)
        lines = split_lines(subtitle, style)
        mark = DECORATIONS.fetch(style, '')
        if lines.one?
          width = em_width(subtitle) + (em_width(mark) * 2)
          return %(<p class="subtitle subtitle--#{style}" style="--subtitle-em: #{em_value(width)}">#{subtitle}</p>)
        end
        # 二行のときは、前の飾りを一行目の頭、後ろの飾りを最後の行の末尾に字として書く。Vivliostyle は、
        # 行をブロックにした <p> の疑似要素を独立した行に組み、行の疑似要素の指定も思うように効かない
        # （親から受け継いだ変数を content で読まない）。長いほうの行で字の大きさを決める
        marked = lines.dup
        marked[0] = mark + marked[0]
        marked[-1] += mark
        widest = marked.map { em_width(it) }.max
        spans = marked.map { %(<span class="subtitle-line">#{it}</span>) }.join
        %(<p class="subtitle subtitle--two-lines" style="--subtitle-em: #{em_value(widest)}">#{spans}</p>)
      end
      # 副題を行に分ける。著者が <br> を書いていればそこで、書いていなければ、本文の大きさでも
      # 一行に収まらないときだけ、真ん中に近い区切りで二つに分ける
      def split_lines(subtitle, style)
        authored = subtitle.split(LINE_BREAK).map(&:strip).reject(&:empty?)
        return authored if authored.size > 1
        return [subtitle] if fits_one_line?(subtitle, style) || subtitle.match?(/<[^>]+>/)
        split_near_middle(subtitle)
      end
      # 本文の大きさで、副題の幅に一行で収まるか。判型・余白・字の大きさが読めなければ収まるとみなし、
      # 今までどおり CSS の大きさだけに任せる
      def fits_one_line?(subtitle, style)
        width_mm = subtitle_width_mm
        font_pt = Units.pt_value(Common::CONFIG.dig(:page, :base_font_size))
        return true unless width_mm && font_pt
        (em_width(subtitle) + (em_width(DECORATIONS.fetch(style, '')) * 2)) * SLACK * font_pt * MM_PER_PT <= width_mm
      end
      # 副題に使う幅（mm）。版面（用紙の幅から、のどと小口の余白を引いた幅）の 99%。
      # 縦書きの本では行が天から地へ進むので、用紙の高さから天と地の余白を引いた長さを使う
      # （CSS の cqi も扉の行の向きの長さを指す。v2-master-merge-spec.md §8.17）
      def subtitle_width_mm
        page = Common::CONFIG.page.to_h
        vertical = BookTraits.resolve.vertical?
        length = Units.length_to_mm(Common.resolve_page_size(page)[vertical ? 1 : 0])
        margin_keys = vertical ? %i[margin_top margin_bottom] : %i[margin_inner margin_outer]
        margins = page.values_at(*margin_keys).map { Units.length_to_mm(it) }
        return nil if length.nil? || margins.any?(&:nil?)
        (length - margins.sum) * SUBTITLE_WIDTH_RATIO
      end
      # 真ん中に近い区切りの後ろで二つに分ける。区切りが無ければ、真ん中の字の後ろで分ける
      def split_near_middle(text)
        half = em_width(text) / 2
        cuts = text.to_enum(:scan, BREAK_AFTER).map { Regexp.last_match }
                   .map { [it.begin(0), it.end(0)] }
                   .reject { |first, last| first.zero? || last == text.length }
        cuts = [middle_cut(text, half)] if cuts.empty?
        # 区切りの記号（「──」「、」）は一行目の末尾に残し、空白は落とす
        first, last = cuts.min_by { |_, cut_last| (em_width(text[0, cut_last]) - half).abs }
        [text[0, first] + text[first...last].strip, text[last..]].map(&:strip)
      end
      # 字幅の半分を越える最初の字の後ろ
      def middle_cut(text, half)
        width = 0.0
        index = text.each_char.find_index { (width += char_em(it)) >= half } || (text.length - 1)
        [index + 1, index + 1]
      end
      # 字幅（em）。タグは外して数える
      def em_width(text) = text.gsub(/<[^>]*>/, '').each_char.sum { char_em(it) }
      def char_em(char) = char.ascii_only? ? LATIN_EM : 1.0
      def em_value(width) = (width * SLACK).round(2)
    end
  end
end
