# frozen_string_literal: true

# ================================================================
# Module: BookCommentFixer
# ================================================================
# 責務:
#   config/book.yml・config/catalog.yml に残った、誤りを直す前の説明コメントを、今の雛形の文言に直す
#   （改善案 #187。catalog.yml は #202 で足した）。
#   vs upgrade の「著者データの整理」が使う。
#
# なぜ要るか:
#   vs upgrade が book.yml に手を入れるのは、廃止したキーと、雛形で増えたキーだけだった。catalog.yml には触れない。
#   雛形のコメントの誤りを直しても今ある本には届かず、`images/` に置けば使えると読める
#   コメントが残って、画像が見つからない本ができていた。catalog.yml にも、廃止した `vs build --volume all` の
#   説明が残り、そのとおりに打つと止まった（改善案 #202）。
#
# 直す行の決め方:
#   どちらのファイルにも著者が書き足したコメントがあるので、雛形のコメントで丸ごと置き換えない。
#   CORRECTIONS に載せた古い文言と、コメントの中身（`#` の後ろ・前後の空白を除く）が
#   一字一句同じ行だけを直す。言い回しだけの違いは載せない（意味の誤りだけを直す）。
#   行の `#` より前（キーと値・字下げ）と、`#` の後ろの空白はそのまま残す。
# ================================================================

require 'yaml'

module VivlioStarter
  module CLI
    module BookCommentFixer
      extend self

      BOOK_YML    = File.join('config', 'book.yml')
      CATALOG_YML = File.join('config', 'catalog.yml')

      # 雛形で誤りを直したコメント。old は直す前の文言、new は今の雛形の文言、key は計画の表に出す場所、
      # file はコメントのあるファイル
      Correction = Data.define(:key, :old, :new, :file) do
        def initialize(file: BOOK_YML, **) = super
      end

      # #126 で --volume を廃止する前の、雛形の catalog.yml の【分冊にする】の説明（改善案 #202）。
      # 古い形の 3 行（字下げした `#   `）は、今の雛形に同じ文が無いので、誤りの所だけを直す
      VOLUME_CORRECTIONS = [
        ['【分冊にする】の id',
         'id には、出力ファイル名や vs build --volume で巻を指定するための名前を書きます。',
         'id には、vs build upper のように各巻を選ぶときと、出力ファイル名に使う識別子を書きます。'],
        ['【巻を組む】',
         '巻を指定してビルドするには、vs build --volume lower のように id を指定します。',
         'vs build upper のように id を指定すると、その巻だけを組みます。'],
        ['【巻を組む】',
         'vs build --volume all を実行すると、各巻を順番にビルドします。',
         'vs build all を実行すると、全巻を巻の順に一巻ずつ組みます。'],
        ['【巻を組む】',
         '表紙を作る vs cover でも、--volume で巻を指定できます。',
         '表紙を作る vs cover でも、vs cover upper のように巻を指定できます。'],
        ['分冊の説明の id',
         'name は巻の呼び名、id は出力ファイル名と vs build --volume に使う名前（英小文字・数字・_）。',
         'name は巻の呼び名、id は出力ファイル名と vs build upper のように巻を選ぶときに使う名前。'],
        ['分冊の説明の組み方',
         'vs build --volume lower で下巻を、vs build --volume all で全巻を続けて組む。',
         'vs build lower で下巻を、vs build all で全巻を続けて組む。'],
        ['分冊の説明の組み方',
         '巻を選ばない vs build は、全巻を一冊にまとめた合本になる。vs cover も同じく --volume で巻の表紙を作る。',
         '巻を選ばない vs build は、全巻を一冊にまとめた合本になる。vs cover も vs cover lower のように巻の表紙を作る。']
      ].map { |key, old, new| Correction.new(key:, old:, new:, file: CATALOG_YML) }

      # 誤りを直したら、ここへ 1 行足す
      CORRECTIONS = [
        Correction.new(key: '冒頭の一覧の verify',
                       old: '• verify       : 原稿の検証（画像パス、裸URL、外部URL）',
                       new: '• verify       : 原稿の検証（画像パス、外部URL）'),
        Correction.new(key: 'theme.frontispiece.image',
                       old: 'images/内の独自画像も指定可',
                       new: 'stylesheets/images/ の独自画像も指定可'),
        Correction.new(key: 'theme.frontispiece.edge_inset',
                       old: '扉絵を紙の端から内側へ引っ込める量',
                       new: '扉絵の上下と紙の端の間の余白'),
        *VOLUME_CORRECTIONS
      ].freeze

      # 行のコメント（`#` と、その後ろの空白と中身）。値の中の `#`（`"#3a9d5d"`）で切らないよう、
      # `#` の前は空白か行頭に限る
      COMMENT = /(?<=\A|\s)#(?<space>[ \t]*)(?<body>.*?)[ \t]*$/

      # 直す行
      # @param text [String] file の中身
      # @param file [String] BOOK_YML か CATALOG_YML（そのファイルに載せた行だけを見る）
      # @return [Array<Correction>] 直す行のコメント（同じ文言が 2 行あれば 2 つ）
      def corrections(text, file: BOOK_YML) = text.each_line.filter_map { correction_for(it, file) }

      # 古いコメントを直した中身
      # @param text [String]
      # @param file [String]
      # @return [String]
      def apply(text, file: BOOK_YML)
        text.each_line.map do |line|
          correction = correction_for(line, file)
          next line unless correction

          line.sub(COMMENT) { "##{Regexp.last_match[:space]}#{correction.new}" }
        end.join
      end

      # 巻ごとに章扉・節絵を変える説明の見出し（雛形の catalog.yml・改善案 #203）
      VOLUME_THEME_HEADING = '# 【巻ごとに章扉・節絵を変える】'

      # 分冊の本の catalog.yml の末尾に足す、巻ごとの theme: の説明（改善案 #203）。
      #
      # 雛形の説明は版ごとに形が違い（【巻を組む】の見出しが無い版もある）、著者が消したり
      # 並べ替えたりもするので、本の中で差し込む場所を決められない。末尾なら形によらず足せる。
      # 足すのは、VOLUMES: があって、どの巻にも theme: を書いていない本だけ。分冊でない本では
      # 末尾の説明が【分冊にする】から離れて何の話か分からず、theme: を書いた本には要らない。
      # 文は雛形の catalog.yml の見出しから次の見出しの前までを取り出す（説明を 2 か所に持たない）
      # @param text [String] 本の catalog.yml
      # @param scaffold_text [String, nil] 雛形の catalog.yml
      # @return [String, nil] 足す説明。足さない本は nil
      def volume_theme_note(text, scaffold_text)
        return nil if scaffold_text.nil? || text.each_line.any? { it.chomp == VOLUME_THEME_HEADING }

        volumes = parsed_volumes(text)
        return nil unless volumes&.any? && volumes.none? { it.is_a?(Hash) && it.key?('theme') }

        lines = scaffold_text.lines
        start = lines.index { it.chomp == VOLUME_THEME_HEADING } or return nil
        length = lines[(start + 1)..].index { it.start_with?('# 【') } || (lines.size - start - 1)
        block = lines[start, length + 1]
        block.pop while block.last&.strip == '#'
        block.join
      end

      # 末尾に説明を足した catalog.yml の中身。最後の行との間に空行を 1 つ置く
      # @param text [String]
      # @param note [String] volume_theme_note の結果
      # @return [String]
      def append_note(text, note) = "#{text.sub(/\s*\z/, '')}\n\n#{note}"

      private

      def parsed_volumes(text)
        loaded = YAML.safe_load(text, aliases: true)
        volumes = loaded['VOLUMES'] if loaded.is_a?(Hash)
        volumes.is_a?(Array) ? volumes : nil
      rescue Psych::Exception
        nil
      end

      def correction_for(line, file)
        body = line[COMMENT, :body] or return nil
        CORRECTIONS.find { it.file == file && it.old == body }
      end
    end
  end
end
