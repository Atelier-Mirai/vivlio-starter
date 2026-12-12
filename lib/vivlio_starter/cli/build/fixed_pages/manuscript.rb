# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/build/fixed_pages/manuscript.rb
# ================================================================
# 責務:
#   固定レイアウト（絵本）の原稿 1 ファイルを、ページの並びに読む（picture-book-spec.md §2）。
#
#   @page image=images/p01.jpg alt="…"   … 絵のページ（属性なしなら文字だけのページ）
#   @spread image=… alt="…"              … 見開きの 2 ページ
#   @page colophon / @page blank         … 奥付・白いページ
#   :::{.text .bottom x=10% y=70% width=80%} … 文字の箱（区切りの後の、箱に入れない段落は既定の箱へ）
#
# ページの文字で使えるのは段落と行内の記法だけ（§2.3）。見出し・箇条書き・表・コード・数式・脚注・
# 囲みは、ブロックごと落として 🟡 で示す。あふれても次のページへ送れない小さな箱だからである。
#
# ここは原稿の字面だけを読み、ファイルも画像も見ない（ページの番号・絵の有無は PageSet）。
# 指摘は Finding で返し、知らせ方（🔴 は Guards、🟡 は段）は呼び出し側が決める。
# ================================================================

require_relative '../../masking'

module VivlioStarter
  module CLI
    module Build
      module FixedPages
        # 文字の箱。id はファイルの中の通し番号（VFM に通した HTML から中身を引き当てる鍵）。
        # x・y・width・height は原稿の割合の字面（'10%'）で、無ければ nil。SVG の <rect> と同じ組
        # （video-spec.md §9。縦書きの箱では height が行の長さ）
        Box = Data.define(:id, :classes, :x, :y, :width, :height, :markdown, :line)

        # ページ。kind は :picture・:text・:spread・:colophon・:blank。file は原稿のファイル名（10-mori.md）
        Page = Data.define(:kind, :image, :alt, :fit, :title, :boxes, :file, :line) do
          def spread? = kind == :spread
          def page_count = spread? ? 2 : 1
          def contain? = fit == 'contain'
        end

        # 原稿への指摘。severity は :error（🔴 で止める）か :warn（🟡）
        Finding = Data.define(:severity, :file, :line, :message, :detail) do
          def error? = severity == :error
          def warn? = severity == :warn
          # ほかの原稿の指摘（ContainerClassCheck など）と同じく、本のルートからの場所で示す
          def location = "contents/#{file}:#{line}"
        end

        # 原稿 1 ファイルの読み取り
        class Manuscript
          DIRECTIVE = /\A@(page|spread)(?=\s|\z)(.*)\z/
          # 属性の 1 つ: key="…"・key=値・名前だけ
          ATTRIBUTE = /\G\s*(?:([A-Za-z_][\w-]*)=(?:"([^"]*)"|(\S+))|(\S+))/
          PAGE_KEYS = %w[image alt fit title].freeze
          PAGE_WORDS = %w[colophon blank].freeze
          FIT_VALUES = %w[cover contain].freeze

          CONTAINER_OPEN = /\A(:{3,})\s*\{([^}]*)\}\s*\z/
          CONTAINER_CLOSE = /\A:{3,}\s*\z/
          BOX_KEYS = %w[x y width height].freeze
          PERCENT = /\A\d+(?:\.\d+)?%\z/
          VERTICAL_NAMES = %w[top center bottom].freeze
          HORIZONTAL_NAMES = %w[left right].freeze

          # ページで使えない記法（ブロックの最初の行で見分ける）。[名前, 形]
          UNSUPPORTED_BLOCKS = [
            ['見出し', /\A\#{1,6}\s/],
            ['箇条書き', /\A\s*(?:[-*+]|\d+[.)])\s/],
            ['表', /\A\s*\|/],
            ['引用', /\A\s*>/],
            ['画像', /\A\s*!\[/],
            ['数式', /\A\s*\$\$/],
            ['脚注', /\A\[\^[^\]]+\]:/],
            ['改ページ（@pagebreak）', /\A@pagebreak\b/],
            ['区切り線', /\A\s*(?:-{3,}|\*{3,}|_{3,})\s*\z/]
          ].freeze
          # 行の中の、ページで使えない記法。字ごと落とす
          UNSUPPORTED_INLINE = [
            ['コード', /`[^`\n]+`/],
            ['脚注', /\[\^[^\]]+\]/]
          ].freeze

          # @param text [String] 原稿の全文
          # @param file [String] 指摘に添えるファイル名
          # @return [Array(Array<Page>, Array<Finding>)]
          def self.parse(text, file:) = new(text, file:).parse

          def initialize(text, file:)
            # 複数行の HTML コメントは空白にする（行の番号は保つ）。中の @page を区切りと読まないため
            @text = Masking.blank_comment_blocks(text)
            @file = file
            @pages = []
            @findings = []
            @box_count = 0
          end

          def parse
            code = Masking.code_lines(@text)
            @text.lines(chomp: true).each.with_index(1) do |line, lineno|
              if code.include?(lineno)
                read_code_line(lineno, code)
              else
                read_line(line, lineno)
              end
            end
            finish_page
            [@pages, @findings]
          end

          private

          # --- 行の読み分け --------------------------------------------------

          def read_line(line, lineno)
            if (match = line.match(DIRECTIVE))
              start_page(match[1], match[2], lineno)
            elsif @skip_depth
              skip_container_line(line)
            elsif @page.nil?
              warn_before_first_page(lineno) unless line.strip.empty?
            elsif @box
              read_box_line(line, lineno)
            elsif (open = line.match(CONTAINER_OPEN))
              open_container(open, lineno)
            else
              add_text(loose_box(line, lineno), line, lineno)
            end
          end

          # フェンスのコードは、最初の行で 1 度だけ知らせて落とす
          def read_code_line(lineno, code)
            return if @page.nil? || code.include?(lineno - 1)

            unsupported('コード', lineno)
          end

          def read_box_line(line, lineno)
            if line.match?(CONTAINER_CLOSE)
              close_box
            elsif line.match?(CONTAINER_OPEN)
              unsupported('囲み', lineno)
              @skip_depth = 1
            else
              add_text(@box, line, lineno)
            end
          end

          # 落とす囲みの中。入れ子の囲みの開き・閉じを数え、外側の閉じで抜ける
          def skip_container_line(line)
            if line.match?(CONTAINER_OPEN)
              @skip_depth += 1
            elsif line.match?(CONTAINER_CLOSE)
              @skip_depth -= 1
              @skip_depth = nil if @skip_depth.zero?
            end
          end

          # --- ページ -------------------------------------------------------

          def start_page(directive, rest, lineno)
            finish_page
            attrs, words = read_attributes(directive, rest, lineno)
            kind = page_kind(directive, attrs, words, lineno)
            @page = { kind:, image: attrs['image'], alt: attrs['alt'], fit: attrs['fit'] || 'cover',
                      title: attrs['title'], boxes: [], line: lineno }
          end

          def finish_page
            close_box if @box
            @skip_depth = nil
            return unless @page

            boxes = @page[:boxes].reject { it[:lines].join.strip.empty? }
            if %i[colophon blank].include?(@page[:kind]) && boxes.any?
              warning(boxes.first[:line], "#{@page[:kind] == :colophon ? '奥付' : '白いページ'}の後の文字は組みません",
                      '→ 文字を載せるなら、@page の後に書いてください（奥付の中身は book.yml から作ります）')
              boxes = []
            end
            @pages << Page.new(**@page.except(:boxes), boxes: boxes.map { build_box(it) }, file: @file)
            @page = nil
            @loose = nil
          end

          # @return [Array(Hash, Array<String>)] 値のある属性と、名前だけの語
          def read_attributes(directive, rest, lineno)
            attrs = {}
            words = []
            rest.to_s.scan(ATTRIBUTE) do |key, quoted, bare, word|
              if word
                words << word
              elsif PAGE_KEYS.include?(key)
                attrs[key] = quoted || bare
              else
                error(lineno, "@#{directive} の属性 #{key}= は使えません",
                      "→ 使える属性は image=・alt=・fit=・title= です（例: @#{directive} image=images/p01.jpg alt=\"…\"）")
              end
            end
            check_fit(attrs['fit'], lineno)
            [attrs, words]
          end

          def check_fit(fit, lineno)
            return if fit.nil? || FIT_VALUES.include?(fit)

            error(lineno, "fit=#{fit} は読めません",
                  '→ 絵を切らずにページへ収めるなら fit=contain と書いてください（書かなければ、ページを覆うように切ります）')
          end

          def page_kind(directive, attrs, words, lineno)
            unknown = directive == 'spread' ? words : words - PAGE_WORDS
            unknown.each do |word|
              error(lineno, "@#{directive} の後の「#{word}」は読めません",
                    '→ 奥付は @page colophon、白いページは @page blank と書きます。絵は image=… のように = でつなぎます')
            end
            return spread_kind(attrs, lineno) if directive == 'spread'

            special = words & PAGE_WORDS
            if special.size > 1
              error(lineno, '@page に colophon と blank を一緒に書けません', '→ どちらか一方にしてください')
            elsif special.any? && attrs['image']
              error(lineno, "@page #{special.first} に絵は付けられません",
                    "→ image= を外すか、絵のページにするなら #{special.first} を外してください")
            end
            return special.first.to_sym if special.any?

            attrs['image'] ? :picture : :text
          end

          def spread_kind(attrs, lineno)
            unless attrs['image']
              error(lineno, '@spread に見開きの絵がありません',
                    '→ @spread image=images/p02-03.jpg alt="…" のように、2 ページぶんの絵を書いてください')
            end
            :spread
          end

          # --- 文字の箱 -----------------------------------------------------

          def open_container(match, lineno)
            tokens = match[2].split
            unless tokens.include?('.text')
              unsupported('囲み', lineno)
              @skip_depth = 1
              return
            end

            @box = new_box(tokens - ['.text'], lineno)
          end

          def close_box
            @page[:boxes] << @box if @page
            @box = nil
          end

          # 区切りの後の、箱に入れない段落を入れる既定の箱（ページに 1 つ）
          def loose_box(line, lineno)
            return @loose if @loose
            return nil if line.strip.empty?

            @loose = new_box([], lineno)
            @page[:boxes] << @loose
            @loose
          end

          def new_box(tokens, lineno)
            classes = []
            values = {}
            tokens.each do |token|
              if (name = token[/\A\.([\w-]+)\z/, 1])
                classes << name
              elsif (key, value = token.match(/\A([a-z]+)=(.*)\z/)&.captures) && BOX_KEYS.include?(key)
                values[key] = box_value(key, value, lineno)
              elsif token.start_with?('w=')
                # S9-2 の名前。画像・動画の width= にそろえて改めた（video-spec.md §9）
                error(lineno, "文字の箱の幅は w= でなく width= と書きます（#{token}）",
                      "→ #{token} を width=#{token.delete_prefix('w=')} に書き換えてください")
              else
                error(lineno, "文字の箱の「#{token}」は読めません",
                      '→ 位置は .top・.bottom・.center・.left・.right か、x=10% y=70% width=80% のように書いてください')
              end
            end
            check_names(classes, lineno)
            @box_count += 1
            { id: "b#{@box_count}", classes:, x: values['x'], y: values['y'], width: values['width'],
              height: values['height'], lines: [], line: lineno, block_open: false, skipping: false }
          end

          def box_value(key, value, lineno)
            return value if value.match?(PERCENT) && value.to_f <= 100

            suggestion = value.match?(/\A\d+(?:\.\d+)?\z/) ? "#{key}=#{value}%" : "#{key}=10%"
            error(lineno, "#{key}=#{value} は読めません",
                  "→ #{suggestion} のように、ページの幅・高さに対する割合（0〜100%）で書いてください")
            nil
          end

          def check_names(classes, lineno)
            [VERTICAL_NAMES, HORIZONTAL_NAMES].each do |names|
              used = classes & names
              next if used.size <= 1

              error(lineno, "文字の箱の位置 #{used.map { ".#{it}" }.join(' と ')} は一緒に使えません",
                    "→ どれか一つにしてください（見開きでは .left・.right で箱を置くページを選びます。ノドをまたぐ箱は書けません）")
            end
          end

          def build_box(hash)
            Box.new(id: hash[:id], classes: hash[:classes], **hash.slice(:x, :y, :width, :height),
                    markdown: hash[:lines].join("\n").gsub(/\n{3,}/, "\n\n").strip, line: hash[:line])
          end

          # --- 箱の中の文字 -------------------------------------------------

          # ブロック（空行で区切った塊）の最初の行で、使えない記法かを見る。使えなければ塊ごと落とす
          def add_text(box, line, lineno)
            return if box.nil?

            if line.strip.empty?
              box[:block_open] = false
              box[:skipping] = false
              box[:lines] << ''
              return
            end
            return if box[:skipping]

            unless box[:block_open]
              box[:block_open] = true
              name = UNSUPPORTED_BLOCKS.find { |_, pattern| line.match?(pattern) }&.first
              if name
                unsupported(name, lineno)
                box[:skipping] = true
                return
              end
            end
            box[:lines] << strip_inline(line, lineno)
          end

          def strip_inline(line, lineno)
            UNSUPPORTED_INLINE.reduce(line) do |text, (name, pattern)|
              next text unless text.match?(pattern)

              unsupported(name, lineno)
              text.gsub(pattern, '')
            end
          end

          # --- 指摘 ---------------------------------------------------------

          def warn_before_first_page(lineno)
            return if @warned_before_first

            @warned_before_first = true
            warning(lineno, '最初の @page より前の文字は組みません',
                    '→ ファイルの先頭に @page（絵のページなら @page image=… alt="…"）を書いてください')
          end

          def unsupported(name, lineno)
            warning(lineno, "絵本のページでは#{name}を使えません（組まずに落とします）",
                    '→ ページの文字は、段落と行内の記法（ルビ・強調・傍点・縦中横・改行）で書いてください')
          end

          def error(lineno, message, detail) = @findings << Finding.new(severity: :error, file: @file, line: lineno, message:, detail:)
          def warning(lineno, message, detail) = @findings << Finding.new(severity: :warn, file: @file, line: lineno, message:, detail:)
        end
      end
    end
  end
end
