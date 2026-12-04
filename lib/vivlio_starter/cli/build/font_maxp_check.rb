# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/build/font_maxp_check.rb
# ================================================================
# 責務:
#   仕上がった PDF に埋め込まれた TrueType の書体（FontFile2）を読み、maxp 表の最大値が
#   glyf の実際の字より小さい書体を 🔴 で知らせる（改善案 #138 の問い・#227）。
#
# なぜ要るのか:
#   Adobe Acrobat は、maxp の点・輪郭の最大値を超える字を描かず、「埋め込みフォント「…」を
#   抽出できません」と出す。macOS のプレビュー・Chrome・pdffonts・qpdf --check は maxp を見ないので、
#   PDF を目で見ても、ほかの検査を通しても気づけない。技術書典の審査は Acrobat で読むので、
#   頒布用の PDF が否承認になる（11/19 の #138・#139、12/4 の #227 で 8 冊）。
#   壊れ方の経路は 3 つ見つかっている: 同梱の書体の maxp が CFF 用の版 0.5 のまま（#138）、
#   ttfunk の字の組が最大値を小さく書く（#139）、その字の組を抱いた古いキャッシュ（#227）。
#   著者が自分で足した書体（OTF から変換した TTF など）にも同じ壊れ方がありうるので、
#   経路を問わず、出来上がった PDF の書体そのものを調べる。
#
# 調べ方（fontTools の maxp.recalc と同じ数え方）:
#   1. qpdf の JSON（ストリームの中身なし）で、FontFile2 を持つ FontDescriptor を拾う。
#   2. その FontFile2 の中身だけを、もう一度 qpdf の JSON で取り出す（60 MB の本で 0.1 秒）。
#   3. glyf を loca で字ごとに読み、単純な字の点・輪郭の数、複合字の点・輪郭の合計・部品の数・
#      深さの最大値を数え、maxp の値と比べる。glyf を持つのに maxp が版 1.0 でない書体も不良とする。
#   4. 不良の書体を使うページを、ページと Form XObject の書体の辞書から引く。
#
# 全章ビルドだけで調べる（Type 3 の検査と同じ :whole_book の段）。頒布用の PDF は全章ビルドで作るので、
# 単章のプレビューで毎回 PDF を読み直すことはしない。
# ================================================================

require 'json'
require 'open3'
require_relative 'type3_font_check'

module VivlioStarter
  module CLI
    module Build
      module FontMaxpCheck
        # 不良の書体。actual・declared は maxp の欄の名前から数へのハッシュ（足りない欄だけ）、
        # pages は書体を使うページ（PDF の通し番号）
        Finding = Data.define(:font_name, :actual, :declared, :pages)

        # maxp（版 1.0）の最大値の欄のうち、glyf から数えられるもの。値はバイトの位置
        MAXP_FIELDS = {
          max_points: 6, max_contours: 8, max_composite_points: 10, max_composite_contours: 12,
          max_component_elements: 28, max_component_depth: 30
        }.freeze

        # 知らせに出す欄の名前（fontTools の名前と同じ）
        FIELD_LABELS = {
          max_points: 'maxPoints', max_contours: 'maxContours', max_composite_points: 'maxCompositePoints',
          max_composite_contours: 'maxCompositeContours', max_component_elements: 'maxComponentElements',
          max_component_depth: 'maxComponentDepth'
        }.freeze

        TRUETYPE_MAXP_VERSION = 0x00010000

        # 複合字の部品の形（flags の印）
        ARG_1_AND_2_ARE_WORDS = 0x0001
        WE_HAVE_A_SCALE       = 0x0008
        MORE_COMPONENTS       = 0x0020
        WE_HAVE_AN_X_AND_Y_SCALE = 0x0040
        WE_HAVE_A_TWO_BY_TWO  = 0x0080

        # 複合字の入れ子をたどる上限。壊れた書体の循環で止まらないように
        MAX_NESTING = 16

        # 知らせに並べるページの上限（1 書体あたり）
        MAX_LISTED_PAGES = 10

        # 図の字の組（数式・showcase・mermaid の SVG に埋めた書体。`AAAAAA+f9c564_NotoSansJP-Regular`）の直し方
        FIGURE_FONT_ADVICE = 'vs clean で作り置きの図を消してから、組み直す'

        # 本の書体・著者が足した書体の直し方
        BOOK_FONT_ADVICE = 'その書体の maxp を作り直す（fontTools の maxp.recalc）か、別の書体に替える'

        module_function

        # 仕上がった PDF を調べ、maxp の小さい書体があれば 🔴 で知らせる。PDF が無ければ何もしない。
        #
        # @param pdf_path [String]
        # @return [Array<Finding>]
        def check!(pdf_path)
          return [] unless File.exist?(pdf_path)

          findings = scan(pdf_path)
          report(findings, File.basename(pdf_path)) unless findings.empty?
          findings
        end

        # @param pdf_path [String]
        # @return [Array<Finding>] 書体名の順
        def scan(pdf_path)
          # --- Phase: 書体の記述子と、その中身（FontFile2）を取り出す ---
          document = read_json(pdf_path, '--json-key=qpdf', '--json-key=pages', '--json-stream-data=none')
          return [] unless document

          _header, objects = document['qpdf']
          descriptors = objects.filter_map do |key, object|
            dict = Type3FontCheck.dictionary(object)
            [key.delete_prefix('obj:'), dict] if dict&.key?('/FontFile2')
          end
          return [] if descriptors.empty?

          files = font_files(pdf_path, descriptors.map { |_, dict| dict['/FontFile2'] }.uniq)

          # --- Phase: maxp を glyf と比べる ---
          broken = descriptors.filter_map do |id, dict|
            data = files[dict['/FontFile2']]
            next unless data

            shortfall = shortfall(data)
            [id, dict['/FontName'].to_s.delete_prefix('/'), shortfall] if shortfall
          end
          return [] if broken.empty?

          # --- Phase: 不良の書体を使うページを引く ---
          broken.map do |descriptor_id, font_name, (actual, declared)|
            fonts = fonts_using(objects, descriptor_id)
            Finding.new(font_name:, actual:, declared:, pages: pages_using(document, objects, fonts))
          end.sort_by(&:font_name)
        end

        # 書体 1 つの maxp が足りないか。足りなければ [実際の値, maxp の値]（足りない欄だけ）、足りていれば nil。
        # glyf を持たない書体（CFF の輪郭）は maxp の最大値を持たないので調べない
        #
        # @param data [String] TrueType の書体のバイト列
        # @return [Array(Hash, Hash), nil]
        def shortfall(data)
          tables = table_directory(data)
          return nil unless tables['glyf'] && tables['loca'] && tables['maxp'] && tables['head']

          maxp = data.byteslice(tables['maxp'][:offset], tables['maxp'][:length])
          actual = measure(data, tables, maxp.unpack1('@4n'))
          # 版 0.5（CFF 用）の maxp は最大値の欄を持たない。glyf の書体では、どの欄も 0 と読める（#138）
          declared = MAXP_FIELDS.to_h do |field, offset|
            [field, maxp.unpack1('N') == TRUETYPE_MAXP_VERSION && maxp.bytesize >= offset + 2 ? maxp.unpack1("@#{offset}n") : 0]
          end

          short = MAXP_FIELDS.keys.select { actual[it] > declared[it] }
          [actual.slice(*short), declared.slice(*short)] unless short.empty?
        rescue ArgumentError, TypeError, NoMethodError
          nil # 読めない書体は Acrobat の問題とは別。ここでは判定しない
        end

        # glyf を字ごとに読み、maxp の最大値の欄の実際の値を数える
        def measure(data, tables, glyph_count)
          long_loca = data.byteslice(tables['head'][:offset] + 50, 2).unpack1('s>') == 1
          loca = data.byteslice(tables['loca'][:offset], tables['loca'][:length])
          offsets = long_loca ? loca.unpack("N#{glyph_count + 1}") : loca.unpack("n#{glyph_count + 1}").map { it * 2 }
          glyf = data.byteslice(tables['glyf'][:offset], tables['glyf'][:length])
          glyph = ->(index) { offsets[index] && offsets[index + 1] && offsets[index + 1] > offsets[index] ? glyf.byteslice(offsets[index], offsets[index + 1] - offsets[index]) : nil }

          result = MAXP_FIELDS.keys.to_h { [it, 0] }
          memo = {}
          glyph_count.times do |index|
            bytes = glyph.(index)
            next unless bytes

            contours = bytes.unpack1('s>')
            if contours.positive?
              points, = simple_counts(bytes, contours)
              result[:max_points] = [result[:max_points], points].max
              result[:max_contours] = [result[:max_contours], contours].max
            elsif contours.negative?
              points, total_contours, depth = composite_counts(index, glyph, memo, 1)
              result[:max_composite_points] = [result[:max_composite_points], points].max
              result[:max_composite_contours] = [result[:max_composite_contours], total_contours].max
              result[:max_component_depth] = [result[:max_component_depth], depth].max
              result[:max_component_elements] = [result[:max_component_elements], components(bytes).size].max
            end
          end
          result
        end

        # 単純な字の [点の数, 輪郭の数]。点の数は最後の輪郭の終わりの番号 + 1
        def simple_counts(bytes, contours) = [bytes.unpack1("@#{10 + ((contours - 1) * 2)}n") + 1, contours]

        # 複合字の [点の合計, 輪郭の合計, 深さ]。fontTools の getCompositeMaxpValues と同じく、
        # 空の部品は数えず、部品が複合字なら一段深く数える
        def composite_counts(index, glyph, memo, depth)
          return memo[[index, depth]] if memo.key?([index, depth])
          return [0, 0, depth] if depth > MAX_NESTING

          points = contours = 0
          deepest = depth
          components(glyph.(index)).each do |component|
            bytes = glyph.(component)
            next unless bytes

            count = bytes.unpack1('s>')
            if count.positive?
              points += simple_counts(bytes, count)[0]
              contours += count
            elsif count.negative?
              sub_points, sub_contours, sub_depth = composite_counts(component, glyph, memo, depth + 1)
              points += sub_points
              contours += sub_contours
              deepest = [deepest, sub_depth].max
            end
          end
          memo[[index, depth]] = [points, contours, deepest]
        end

        # 複合字の部品の字の番号
        def components(bytes)
          position = 10
          indexes = []
          loop do
            flags, index = bytes.unpack("@#{position}nn")
            indexes << index
            position += 4 + (flags & ARG_1_AND_2_ARE_WORDS != 0 ? 4 : 2)
            position += if flags & WE_HAVE_A_SCALE != 0 then 2
                        elsif flags & WE_HAVE_AN_X_AND_Y_SCALE != 0 then 4
                        elsif flags & WE_HAVE_A_TWO_BY_TWO != 0 then 8
                        else 0
                        end
            break if flags & MORE_COMPONENTS == 0
          end
          indexes
        end

        # 表の名前から { offset:, length: } へ
        def table_directory(data)
          count = data.unpack1('@4n')
          (0...count).to_h do |i|
            tag, _checksum, offset, length = data.unpack("@#{12 + (i * 16)}a4NNN")
            [tag, { offset:, length: }]
          end
        end

        # FontFile2 の参照（`2458 0 R`）から、中身（復号した書体のバイト列）へ
        def font_files(pdf_path, refs)
          args = refs.map { "--json-object=#{it.split.first}" }
          document = read_json(pdf_path, '--json-key=qpdf', *args, '--json-stream-data=inline')
          return {} unless document

          _header, objects = document['qpdf']
          refs.to_h { [it, objects["obj:#{it}"]&.dig('stream', 'data')&.unpack1('m')] }
        end

        # 記述子を使う書体の辞書（ページの /Font が指すもの）。TrueType の書体は記述子を直に持ち、
        # Type0 の書体は子の CIDFontType2 が持つ
        def fonts_using(objects, descriptor_id)
          direct = objects.filter_map { |key, object| key.delete_prefix('obj:') if Type3FontCheck.dictionary(object)&.dig('/FontDescriptor') == descriptor_id }
          parents = objects.filter_map do |key, object|
            descendants = Type3FontCheck.dictionary(object)&.dig('/DescendantFonts')
            # 子の並びは、配列のまま置かれるか、配列のオブジェクトを指す（`12 0 R`）
            descendants = objects["obj:#{descendants}"]&.dig('value') if descendants.is_a?(String)
            key.delete_prefix('obj:') if descendants.is_a?(Array) && descendants.intersect?(direct)
          end
          (direct + parents).to_set
        end

        # @return [Array<Integer>] 書体を使うページ（1 から数える）
        def pages_using(document, objects, fonts)
          resolve = ->(value) { value.is_a?(String) && value.end_with?(' R') ? Type3FontCheck.dictionary(objects["obj:#{value}"]) : value }
          document['pages'].each_with_index.filter_map do |page, index|
            index + 1 if Type3FontCheck.uses_font?(Type3FontCheck.page_resources(resolve.(page['object']), resolve), resolve, fonts, {})
          end
        end

        def read_json(pdf_path, *args)
          out, status = Open3.capture2('qpdf', pdf_path, '--json=2', *args, err: File::NULL)
          return JSON.parse(out) if Type3FontCheck.qpdf_read?(status) # 警告付きで読めた PDF も調べる

          Common.log_warn("[pdf] 埋め込んだ書体の maxp を調べられませんでした（qpdf が失敗）: #{File.basename(pdf_path)}")
          nil
        rescue StandardError => e
          Common.log_warn("[pdf] 埋め込んだ書体の maxp を調べられませんでした: #{e.message}")
          nil
        end

        def report(findings, pdf_name)
          Common.log_error("#{findings.size} 個の書体で、maxp の値が字より小さくなっています。" \
                           "Adobe Acrobat ではその字が抜けます（技術書典の審査で否承認になります）: #{pdf_name}",
                           detail: findings.map { finding_line(it) }.join("\n"))
        end

        # 「XXXXXX+f9c564_NotoSerifJP-Regular（maxContours 10 > 5）: 18・82 ページ目 → vs clean で…」
        def finding_line(finding)
          values = finding.actual.map { |field, value| "#{FIELD_LABELS[field]} #{value} > #{finding.declared[field]}" }
          pages = finding.pages.first(MAX_LISTED_PAGES).join('・')
          pages += " ほか #{finding.pages.size - MAX_LISTED_PAGES} ページ" if finding.pages.size > MAX_LISTED_PAGES
          place = pages.empty? ? '' : ": #{pages} ページ目"
          advice = finding.font_name.match?(Type3FontCheck::FIGURE_SUBSET_NAME) ? FIGURE_FONT_ADVICE : BOOK_FONT_ADVICE
          "#{finding.font_name}（#{values.join('・')}）#{place} → #{advice}"
        end
      end
    end
  end
end
