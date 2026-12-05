# frozen_string_literal: true

require_relative '../cover/spine'
require_relative '../cover/spread'

module VivlioStarter
  module CLI
    module Guards
      # 製本の方式（output.print_pdf.binding）と背幅（output.print_pdf.spine）の値を検査する
      # （cover-spread-spec.md §2.1・§2.2）。vs build と vs preflight の入口で走らせる。
      #
      # 設定の読み込み（Common.bookbinding・CoverCommands::Spine.settings）は、読めない値を
      # 書いていないものとして読む。そのまま組むと、著者の書いた背幅や方式と違う表紙が
      # できるので、ここで止めて書き方を示す。
      class BookbindingCheck < BaseCheck
        Spine = CoverCommands::Spine
        Spread = CoverCommands::Spread

        BINDING_VALUES = '書ける値: perfect（無線綴じ）・saddle（中綴じ）。書かなければ、表紙と裏表紙を別々に作ります'

        # book.yml の spine の文面の頭（巻の spine は volume_spine_violations で組む）
        BOOK_YML_SPINE = 'config/book.yml の output.print_pdf.spine'

        # @param config [Data, nil] 検査する設定（既定: Common::CONFIG）
        def initialize(config: Common::CONFIG)
          @config = config
          super()
        end

        # @return [Array<Violation>]
        def validate
          print_pdf = @config&.dig(:output, :print_pdf) || {}

          [unknown_binding(print_pdf[:binding]), *spine_violations(print_pdf[:spine], BOOK_YML_SPINE),
           *volume_spine_violations].compact
        end

        private

        def unknown_binding(value)
          raw = value.to_s.strip
          return if raw.empty? || Common::BOOKBINDINGS.any? { it.to_s == raw.downcase }

          error("config/book.yml の output.print_pdf.binding に、知らない値が書かれています: #{raw}",
                detail: BINDING_VALUES)
        end

        # 分冊の巻に書いた spine（cover-spread-spec.md §4.6）。巻を組むときに book.yml の値へ重ねるので、同じ検査を通す
        def volume_spine_violations
          Build::Volumes.list.flat_map do |volume|
            spine = volume.settings[Build::Volumes::SPINE_KEY]
            spine.nil? ? [] : spine_violations(spine, "config/catalog.yml の巻 #{volume.id} の spine")
          end
        end

        # spine は節。値を直に書いた形（spine: 5.3mm）は、width のつもりと読んで直し方を示す
        # @param where [String] 書いた場所（文面の頭）
        def spine_violations(spine, where)
          return [] if spine.nil?
          unless spine.respond_to?(:to_h) && !spine.is_a?(String)
            return [error("#{where} は、width などのキーを並べる節です: #{spine}",
                          detail: "→ spine: { width: #{spine}, pages: <計算に入れたページ数> }")]
          end

          values = spine.to_h.transform_keys(&:to_sym)
          [width_violation(values[:width], where), pages_violation(values[:pages], where),
           paper_violation(:paper, values[:paper], where, example: '0.095mm'),
           paper_violation(:cover_paper, values[:cover_paper], where, example: '0.23mm'),
           *%i[title author].map { notation_violation(it, values[it], where) }]
        end

        def width_violation(value, where)
          return if blank?(value)

          mm = Units.length_to_mm(value)
          if mm.nil? || !mm.positive?
            error("#{where}.width が読めません: #{value}",
                  detail: '→ 印刷所の背幅の計算で出した値を mm で書いてください（例: width: 5.3mm）')
          elsif mm > Spine::MAX_WIDTH_MM
            error("#{where}.width の #{value} は、" \
                  "無線綴じで製本できる背幅（#{Spine::MAX_WIDTH_MM.to_i}mm まで）を超えています",
                  detail: '→ 印刷所の背幅の計算で出した値を mm で書いてください（例: width: 5.3mm）')
          end
        end

        def pages_violation(value, where)
          return if blank?(value) || Spine.page_count(value)

          error("#{where}.pages が読めません: #{value}",
                detail: '→ 印刷所の背幅の計算に入れたページ数（表紙込み）を、数だけで書いてください（例: pages: 104）')
        end

        # 紙の厚さは mm で書く。μ（ミクロン）で書いた値と、単位を落とした 95（＝95mm）を止める
        def paper_violation(key, value, where, example:)
          return if blank?(value)

          mm = Units.length_to_mm(value)
          return if mm&.positive? && mm <= Spine::MAX_PAPER_MM

          error("#{where}.#{key} が、紙の厚さとして読めません: #{value}",
                detail: "→ 紙 1 枚の厚さを mm で書いてください（例: #{key}: #{example}。印刷所の表の 95μ は 0.095mm）")
        end

        # 背の書名・著者名の記法は、縦中横・立てる・倒すの 3 つだけ。知らないクラスのまま組むと、
        # 括弧と記号がそのまま背に刷られる
        def notation_violation(key, value, where)
          return if blank?(value)

          unknown = value.to_s.scan(Spread::SPINE_NOTATION).map(&:last).uniq - Spread::SPINE_CLASSES
          return if unknown.empty?

          error("#{where}.#{key} に、知らない組み方が書かれています: #{unknown.map { ".#{it}" }.join('・')}",
                detail: "→ 書ける組み方: [10]{.tcy}（縦中横）・[Rust]{.upright}（1 字ずつ立てる）・[ChatGPT]{.sideways}（横に倒す）")
        end

        def blank?(value) = value.nil? || value.to_s.strip.empty?
      end
    end
  end
end
