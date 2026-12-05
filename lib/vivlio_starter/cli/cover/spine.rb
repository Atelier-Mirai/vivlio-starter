# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/cover/spine.rb
# ================================================================
# 責務:
#   くるみ表紙の背幅を求め、製本の方式に合わせたページ数のそろえ方を決める
#   （cover-spread-spec.md §2・§4.7）。著者に示す文面もここで組む。
#
# 背幅の出どころは 3 つで、この順に使う:
#   1. output.print_pdf.spine.width … 印刷所の背幅の計算で出した値（いちばん正しい）
#   2. output.print_pdf.spine.paper … 本文の紙 1 枚の厚さからの計算
#   3. どちらも無い … 上質紙 90kg で仮に組み、70〜110kg の幅を目安として示す
#
# 式はねこのしっぽの背幅の計算と同じ（§1.2）。日光企画の係数（1 ページあたり）は
# 紙 1 枚の厚さの半分なので、paper には使えない（book.yml の説明で width へ案内する）。
#
# 「本文のページ数」は入稿用の本文の PDF のページ数（表紙を含まない）。印刷所の
# フォームは表紙込みのページ数を求めるので、示すときは COVER_PAGES を足す。
# ================================================================

require_relative '../common'
require_relative '../units'

module VivlioStarter
  module CLI
    module CoverCommands
      module Spine
        # 本文の紙 1 枚の厚さ（mm）。ねこのしっぽの用紙の表の上質紙（§1.2）
        PAPERS = { '70kg' => 0.095, '90kg' => 0.121, '110kg' => 0.150 }.freeze

        # 何も書かない本を仮に組む紙と、目安の幅の両端（§2.2）
        PROVISIONAL_PAPER = '90kg'
        RANGE_PAPERS = %w[70kg 110kg].freeze

        # 表 1〜表 4 の 4 ページ。印刷所の「表紙込みのページ数」は本文にこれを足す
        COVER_PAGES = 4

        # ねこのしっぽが製本できないとする背幅（§2.2）
        MAX_WIDTH_MM = 45.0

        # 紙 1 枚の厚さとして読む上限。95μ を単位なしの 95（＝95mm）と書く誤りを止める。
        # 本文・表紙とも、同人誌の紙は 0.3mm に届かない（§1.2 の表）
        MAX_PAPER_MM = 1.0

        # これに満たない背には字を入れない（§4.3・§6 の 6。3mm で 1 字の幅が 2mm＝約 6pt）
        MIN_LETTERING_MM = 3.0

        # 製本の方式ごとの、そろえるページの倍数（§4.7）
        MULTIPLES = { perfect: 2, saddle: 4 }.freeze

        # 無線綴じを受けない印刷所がある、表紙込みのページ数（ねこのしっぽ・§1.3）
        MIN_PERFECT_PAGES = 20

        # 白紙を足したことの文の頭（方式と倍数）
        PAGE_RULES = { perfect: '無線綴じは偶数', saddle: '中綴じは 4 の倍数' }.freeze

        # book.yml の output.print_pdf.spine を読んだ値（長さは mm。書いていなければ nil）
        Settings = Data.define(:width, :pages, :paper, :cover_paper)

        # 求めた背幅。source は :book_yml（width）・:paper（paper からの計算）・:provisional（仮の値）
        # range は仮の値のときだけ、目安の幅の [狭い側, 広い側]
        Result = Data.define(:width_mm, :source, :body_pages, :range, :settings) do
          def pages_with_cover = body_pages + COVER_PAGES

          # 背に字を入れるか（§4.3）
          def lettering? = width_mm >= MIN_LETTERING_MM

          # 書いた width を出したときのページ数と、今のページ数が違うか（§2.3）。
          # pages を書いていなければ測れないので、違わないとする
          def drifted? = source == :book_yml && !settings.pages.nil? && settings.pages != pages_with_cover
        end

        module_function

        # 背幅（mm）。0.1mm 単位で切り上げる（ねこのしっぽの計算と同じ）。
        # 浮動小数の誤差で 5.2 が 5.2000001 になって 5.3 へ上がらないよう、切り上げの前に丸める
        # @param body_pages [Integer] 本文のページ数（表紙を含まない）
        # @param paper [Float] 本文の紙 1 枚の厚さ（mm）
        # @param cover_paper [Float] 表紙の紙の厚さ（mm）
        # @return [Float]
        def width_mm(body_pages, paper:, cover_paper:)
          raw = (body_pages / 2.0 * paper) + (cover_paper * 2)
          (raw * 10).round(6).ceil / 10.0
        end

        # book.yml の値を読む。読めない値は nil にする（誤りを示すのは Guards::BookbindingCheck）
        # @param config [Data, nil]
        # @return [Settings]
        def settings(config = Common::CONFIG)
          spine = config&.dig(:output, :print_pdf, :spine)
          spine = spine.to_h if spine.respond_to?(:to_h)
          spine = {} unless spine.is_a?(Hash)

          Settings.new(width: length(spine[:width]), pages: page_count(spine[:pages]),
                       paper: length(spine[:paper]), cover_paper: length(spine[:cover_paper]))
        end

        # @param body_pages [Integer] 入稿用の本文の PDF のページ数（そろえた後）
        # @param settings [Settings]
        # @return [Result]
        def resolve(body_pages, settings)
          cover_paper = settings.cover_paper || default_cover_paper
          calc = ->(paper) { width_mm(body_pages, paper:, cover_paper:) }

          width, source, range =
            if settings.width then [settings.width, :book_yml, nil]
            elsif settings.paper then [calc.(settings.paper), :paper, nil]
            else [calc.(PAPERS[PROVISIONAL_PAPER]), :provisional, RANGE_PAPERS.map { calc.(PAPERS[it]) }]
            end

          Result.new(width_mm: width, source:, body_pages:, range:, settings:)
        end

        # ビルドの結果の「📚 くるみ表紙」の下に並べる行（§2.4）
        # @param result [Result]
        # @return [Array<String>]
        def summary_lines(result)
          first = case result.source
                  in :book_yml then "背幅 #{mm(result.width_mm)}（#{width_origin} の値）"
                  in :paper
                    "背幅 #{mm(result.width_mm)}（本文 #{result.body_pages} ページ・" \
                      "紙 #{mm(result.settings.paper)} で計算）"
                  in :provisional
                    "背幅の目安 #{result.range.map { format_mm(it) }.join('〜')}mm" \
                      "（本文 #{result.body_pages} ページ・上質紙 #{RANGE_PAPERS.map { it.delete_suffix('kg') }.join('〜')}kg）。" \
                      "表紙は仮に #{mm(result.width_mm)} で組みました"
                  end
          [first, "印刷所の背幅の計算には「表紙込み #{result.pages_with_cover} ページ」と入れてください"]
        end

        # 🟡 で示す [文, 詳細] の列（§2.3。ずれと仮の値）
        # @param result [Result]
        # @return [Array<Array(String, String)>]
        def warnings(result)
          now = result.pages_with_cover
          case result
          in { source: :provisional }
            [['くるみ表紙の背幅は、紙を決める前の仮の値です',
              "→ 印刷所と紙を決めたら、印刷所の背幅の計算の値を #{place} に書いてください\n" \
              "  spine: { width: <計算の値>, pages: #{now} }"]]
          in _ if result.drifted?
            [["くるみ表紙の背幅 #{mm(result.width_mm)} は、#{result.settings.pages} ページ（表紙込み）で計算した値です。" \
              "今は #{now} ページです",
              "→ 印刷所の背幅の計算に #{now} ページを入れ直し、#{place} を書き直してください\n" \
              "  spine: { width: <新しい値>, pages: #{now} }"]]
          else []
          end
        end

        # 💡 で示す、背に字を入れなかったことの文（§2.4）。入れたなら nil
        # @param result [Result]
        def lettering_notice(result)
          return if result.lettering?

          "背幅が #{MIN_LETTERING_MM.to_i}mm に満たないので、背に字を入れませんでした"
        end

        # 製本の方式の倍数にそろえるために足す白紙のページの数（§4.7）
        # @param total_pages [Integer] 入稿用の本文のページ数（表紙を含まない）
        # @param bookbinding [Symbol, nil] :perfect・:saddle・nil（そろえない）
        # @return [Integer]
        def blank_pages_needed(total_pages, bookbinding)
          multiple = MULTIPLES[bookbinding] or return 0
          (-total_pages) % multiple
        end

        # 💡 で示す、白紙のページを足したことの文
        # @param added [Integer] 足したページの数
        # @param total_pages [Integer] 足した後の本文のページ数
        # @param bookbinding [Symbol]
        def padding_notice(added, total_pages, bookbinding)
          "#{PAGE_RULES.fetch(bookbinding)}のページで製本するので、" \
            "白紙のページを #{added} 枚足しました（本文 #{total_pages} ページ）"
        end

        # 🟡 で示す [文, 詳細]。無線綴じで表紙込み 20 ページに満たないときだけ（§4.7）
        # @param total_pages [Integer] 本文のページ数（そろえた後）
        # @param bookbinding [Symbol, nil]
        # @return [Array(String, String), nil]
        def too_few_pages_warning(total_pages, bookbinding)
          with_cover = total_pages + COVER_PAGES
          return unless bookbinding == :perfect && with_cover < MIN_PERFECT_PAGES

          ["表紙込み #{with_cover} ページです。無線綴じは #{MIN_PERFECT_PAGES} ページ未満を受けない印刷所があります（ねこのしっぽ）",
           '→ 申し込む印刷所の、無線綴じの最少のページ数を確かめてください']
        end

        # --- 書く場所 ---

        # 背の値を書く場所。分冊の巻を組むときは、catalog.yml のその巻（ページ数が巻で違うので、背幅も巻ごと。§4.6）
        def place
          volume = Build::Volumes.current
          volume ? "config/catalog.yml の巻 #{volume.id} の spine" : 'config/book.yml の output.print_pdf.spine'
        end

        # 使った width を書いた場所（巻に width を書いたか、book.yml の値を全巻で使っているか）。
        # 巻に空欄で書いた width は上書きしない（apply_config! の決まり）ので、book.yml の値とする
        def width_origin
          volume = Build::Volumes.current
          written = volume && !volume.spine_overrides['width'].to_s.strip.empty?
          written ? "catalog.yml の巻 #{volume.id}" : 'book.yml'
        end

        # --- 読み取りの補助 ---

        # 正の長さ（mm）だけを返す。単位の読めない値・0 以下は nil
        def length(value)
          mm = Units.length_to_mm(value)
          mm if mm&.positive?
        end

        # 正の整数だけを返す（YAML の 104 と '104' の両方を受ける）
        def page_count(value)
          case value
          in Integer => n if n.positive? then n
          in String => s if s.strip.match?(/\A\d+\z/) && s.to_i.positive? then s.to_i
          else nil
          end
        end

        # 表紙の紙の既定（book.yml の値が消えていても、キーの表の既定で計算する）
        def default_cover_paper = Units.length_to_mm(ConfigKeys::KEYS[%i[output print_pdf spine cover_paper]].default)

        # 背幅は 0.1mm 単位で示す（8.0 → "8.0"。印刷所の計算の表示と同じ）。著者の書いた細かい値
        # （width の 5.25・paper の 0.095）は、書いた桁まで残す
        def format_mm(value)
          text = format('%.3f', value).sub(/0+\z/, '')
          text.end_with?('.') ? "#{text}0" : text
        end

        def mm(value) = "#{format_mm(value)}mm"
      end
    end
  end
end
