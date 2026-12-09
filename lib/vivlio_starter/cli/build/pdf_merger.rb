# frozen_string_literal: true

require 'fileutils'
require_relative '../cover'
require_relative '../pre_process/book_settings_css'

module VivlioStarter
  module CLI
    module Build
      module PdfMerger
        # 結合順に並ぶ 1 区間。qpdf の `--pages` へ「ファイル＋ページ範囲」を渡す単位で、
        # 従来の「ファイルの列」は range が全ページの特別な場合にすぎない。
        #
        # role を持たせているのは、奥付前の白紙判定とアウトライン基点の算出を
        # **パスの綴りに依存させない**ため。前付・奥付が本文 PDF に相乗りすると
        # 3 区間すべてが同じ `_sections.pdf` を指し、ファイル名では区別できなくなる。
        #
        # @!attribute role [Symbol] :cover_front / :front_matter / :body / :blank / :colophon / :cover_back
        # @!attribute range [String] qpdf のページ範囲（'1-z' でファイル全体）
        Segment = Data.define(:role, :path, :range, :pages)

        module_function

        # ================================================================
        # 1. 結合対象リストの作成
        # ================================================================

        # 結合順の区間列。前付・奥付が本文 PDF に相乗りしていれば同じファイルの
        # 別範囲として、していなければ個別ファイルとして並べる。どちらも同じ
        # Segment の列になるので、以降の工程は区別しなくてよい。
        def cover_enhanced_segments
          segments = body_and_matter_segments
          cfg = Common::CONFIG

          # ターゲット判定
          targets = extract_targets(cfg.output.targets)
          pdf_selected = targets.empty? || targets.any? { it.include?('pdf') }

          return segments unless pdf_selected
          return segments unless Common.pdf_combined?

          begin
            # カバー資産は共通前段の `prepare cover assets` が作り済み。ここでは並べるだけ。
            # かつては本メソッドが生成も担っていたが、EPUB 枝・入稿用も同じ関数を呼んで
            # おり、枝を並列に走らせると同じパスへ同時に書く
            #（build-target-parallelization-spec.md §3.2）。
            # 判型の名前は表紙を書く側（CoverCommands.trim_size）と同じ出どころから取る。プリセットの名前から
            # 推すと、横長・正方形の判型（b5l_standard → b5）や幅と高さを書いた本で、書いた表紙を見つけられない
            # （cover-size-independence-spec.md §2）
            theme = Common.cover_theme
            size = CoverCommands.trim_size&.name or return segments

            # パス生成（生成物は cover_cache_dir に出ている）
            front = File.join(Common.cover_cache_dir, "frontcover_#{theme}_#{size}_rgb.pdf")
            back  = File.join(Common.cover_cache_dir, "backcover_#{theme}_#{size}_rgb.pdf")

            segments.unshift(whole_file_segment(:cover_front, front)) if File.exist?(front)
            segments.push(whole_file_segment(:cover_back, back))      if File.exist?(back)
          rescue StandardError => e
            Common.log_warn("[Step 10] カバー結合設定の処理中にエラー: #{e.message}")
          end

          segments
        end

        # 本文・前付・奥付の 3 区間。中間 PDF はワークスペース pdf/ 内に置かれる。
        #
        # 相乗り経路では 1 本の `_sections.pdf` から 3 範囲を切り出す。分割して
        # 別ファイルにすると各ファイルがフォントを丸ごと抱え込み、実測で最終 PDF が
        # 約 1.9MB 太る（front-back-matter-single-render-spec.md §3.1）。
        def body_and_matter_segments
          sections = File.join(Common::BUILD_PDF_DIR, '_sections.pdf')
          ranges = Build::PdfBuilder.embedded_special_page_ranges(sections)

          return embedded_segments(sections, ranges) if ranges

          separate_segments(front_matter: '_titlepage_legalpage.pdf', body: '_sections.pdf',
                            colophon: '_colophon.pdf')
        end

        # 1 本の PDF に相乗りした前付・奥付を 3 区間へ割る（閲覧用・入稿用で共用）
        def embedded_segments(path, ranges)
          [
            ranged_segment(:front_matter, path, ranges[:front]),
            ranged_segment(:body,         path, ranges[:body]),
            ranged_segment(:colophon,     path, ranges[:colophon])
          ]
        end

        # 前付・奥付を個別レンダしたときの 3 区間（フォールバック経路・閲覧用と入稿用で
        # ファイル名が違うため basename を受け取る）
        def separate_segments(front_matter:, body:, colophon:)
          { front_matter:, body:, colophon: }.map do |role, name|
            whole_file_segment(role, File.join(Common::BUILD_PDF_DIR, name))
          end
        end

        # ファイル全体を 1 区間として扱う
        def whole_file_segment(role, path)
          Segment.new(role:, path:, range: '1-z', pages: Build::Utilities.page_count(path).to_i)
        end

        # ページ範囲を 1 区間として扱う
        def ranged_segment(role, path, range)
          Segment.new(role:, path:, range: "#{range.first}-#{range.last}", pages: range.size)
        end

        # ================================================================
        # 2. 補助メソッド (Data / Pattern Matching 活用)
        # ================================================================

        def extract_targets(raw)
          case raw
          in String => s then s.split(',').map(&:strip).reject(&:empty?)
          in Array  => a then a.map(&:to_s).map(&:strip).reject(&:empty?)
          else []
          end
        end

        # ================================================================
        # 3. PDF 結合実行 (Step 10)
        # ================================================================
        def merge_all_pdfs!(_entries_or_keep = nil)
          Common.log_action('[Step 10] 表紙、本文、奥付を結合します…')

          segments = cover_enhanced_segments.select { File.exist?(it.path) }

          if segments.empty?
            Common.log_error('[Step 10] 結合対象PDFがありません')
            return false
          end

          return false unless qpdf_available?

          # 奥付を偶数ページ（左ページ）に配置するため、必要なら空白ページを挿入
          segments = insert_blank_page_before_colophon(segments)

          if merge_pdfs_with_qpdf!(segments, output: merged_output_pdf, base_pdf: base_pdf_for(segments))
            Common.log_success('[Step 10] output.pdf を生成しました')
            true
          else
            Common.log_error('[Step 10] PDF結合に失敗しました')
            false
          end
        end

        # メタデータ・しおりの引き継ぎ元。本文を優先する（ベース PDF の情報が
        # 出力へ受け継がれるため、表紙 1 枚の情報で上書きされないようにする）。
        def base_pdf_for(segments)
          segments.find { it.role == :body }&.path || segments.first.path
        end

        # 結合済み PDF のパス（ワークスペース pdf/ 内。最終リネームでルートへ出る）
        def merged_output_pdf = File.join(Common::BUILD_PDF_DIR, 'output.pdf')

        # 区間列を qpdf で 1 本の PDF に結合する（閲覧用・入稿用ビルドの共通基盤）。
        #
        # base_pdf を「結合のベース」として qpdf に渡すと、その PDF の
        # メタデータが出力へ引き継がれる。指定がなければ先頭区間のファイルを使う。
        #
        # 同じファイルが複数区間に現れてよい（相乗り経路では 3 区間が同一ファイル）。
        # qpdf は入力ごとに 1 度だけ読み込むため、フォントなどの共有資源は重複しない。
        #
        # @param segments [Array<Segment>] 結合順の区間（存在確認済みであること）
        # @param output [String] 出力 PDF パス（既存ファイルは上書き）
        # @param base_pdf [String, nil] メタデータ引き継ぎ元の PDF
        # @return [Boolean] 結合に成功し出力ファイルが存在すれば true
        def merge_pdfs_with_qpdf!(segments, output:, base_pdf: nil)
          return false if segments.empty?

          base_pdf ||= segments.first.path
          FileUtils.rm_f(output)

          pages = segments.map { %("#{it.path}" #{it.range}) }.join(' ')
          success = system(%(qpdf "#{base_pdf}" --pages #{pages} -- "#{output}" > /dev/null))
          success && File.exist?(output)
        end

        # 奥付が偶数ページ（左ページ）始まりになるよう空白ページを挿入する。
        # 閲覧用・入稿用のどちらの区間列にも使う。
        #
        # page.chapter_pagebreak: any（面を問わない）では挿入しない。奥付を左ページに
        # 置くのは改丁とは別の慣習だが、「どちら側でもよい」と宣言した本で白紙だけが
        # 残るのは一貫しない（chapter-pagebreak-spec.md §2.3）。
        #
        # 白紙は、ほかのページと同じ大きさでなければならない。閲覧用は仕上がりの大きさの白紙（既定）、
        # 塗り足しごと組んだ入稿用は、トンボと仕上がり線を持つ同じ大きさの白紙を blank_page で渡す（改善案 #232）。
        #
        # @param segments [Array<Segment>]
        # @param blank_page [#call] 白紙の PDF を作ってパスを返す手続き（白紙が要るときだけ呼ぶ）
        # @return [Array<Segment>]
        def insert_blank_page_before_colophon(segments, blank_page: method(:viewing_blank_page))
          if chapter_pagebreak_any?
            Common.log_debug('[Step 10] page.chapter_pagebreak: any のため奥付前の空白ページを挿入しません')
            return segments
          end

          colophon_idx = segments.index { it.role == :colophon }
          return segments unless colophon_idx

          # カバーはページ番号体系に含まれないため parity 計算から除外
          preceding = segments[0...colophon_idx].reject { it.role == :cover_front }
          preceding.each { Common.log_debug("[Step 10] ページ数: #{it.path} #{it.range} = #{it.pages}p") }
          total = preceding.sum(&:pages)
          Common.log_debug("[Step 10] 奥付前の合計ページ数（カバー除外）: #{total}")

          if total.zero?
            Common.log_debug('[Step 10] 奥付より前のPDFページ数を取得できませんでした')
            return segments
          end

          # total が偶数 → 次ページは奇数（右） → 空白ページを挿入して偶数に
          # total が奇数 → 次ページは偶数（左） → そのままでOK
          if total.even?
            blank = blank_page.call
            Common.log_debug("[Step 10] 奥付を偶数ページに配置するため空白ページを挿入します（前方 #{total} ページ）")
            segments.dup.insert(colophon_idx, Segment.new(role: :blank, path: blank, range: '1-z', pages: 1))
          else
            Common.log_debug("[Step 10] 奥付は偶数ページに配置されます（前方 #{total} ページ、空白挿入なし）")
            segments
          end
        end

        # 製本の方式の倍数（無線綴じは偶数・中綴じは 4 の倍数）へ、白紙のページを足してそろえる
        # （cover-spread-spec.md §4.7）。入稿用の本文だけに使い、閲覧用の PDF には足さない。
        #
        # 足す場所は奥付の前（無ければ最後）。奥付を最後のページに保つためで、奥付は
        # insert_blank_page_before_colophon が偶数ページに置いた後なので、足すのは 0 か 2 枚になり、
        # 奥付の左右は変わらない。白紙は原稿（Markdown）で書けないので、著者に直させずに vs が足す。
        #
        # 白紙は insert_blank_page_before_colophon と同じ手続きで作る（ほかのページと同じ大きさ。改善案 #232）。
        #
        # @param segments [Array<Segment>] 入稿用の本文の区間（存在確認済み）
        # @param bookbinding [Symbol, nil] :perfect・:saddle・nil（そろえない）
        # @param blank_page [#call] 白紙の PDF を作ってパスを返す手続き（白紙が要るときだけ呼ぶ）
        # @return [Array<Segment>]
        def pad_for_bookbinding(segments, bookbinding, blank_page: method(:viewing_blank_page))
          return segments unless bookbinding

          # 数えられない区間があると合計が狂い、そろえたつもりで奇数の本を入稿してしまう
          if segments.any? { it.pages.to_i <= 0 }
            Common.log_warn('[print pdf] 入稿用の本文のページ数を数えられなかったので、製本の方式に合わせたページのそろえを行いませんでした',
                            detail: '→ vs build をもう一度実行してください')
            return segments
          end

          total = segments.sum(&:pages)
          added = CoverCommands::Spine.blank_pages_needed(total, bookbinding)
          padded = added.zero? ? segments : insert_blanks(segments, added, blank_page.call)
          report_bookbinding_pages(added, total + added, bookbinding)
          padded
        end

        # 白紙を奥付の前（無ければ最後）へ added 枚。同じ 1 ページの PDF を区間として繰り返す
        def insert_blanks(segments, added, blank)
          at = segments.index { it.role == :colophon } || segments.size
          blanks = Array.new(added) { Segment.new(role: :blank, path: blank, range: '1-z', pages: 1) }
          segments.dup.insert(at, *blanks)
        end

        def report_bookbinding_pages(added, total, bookbinding)
          Common.log_always("💡 #{CoverCommands::Spine.padding_notice(added, total, bookbinding)}") if added.positive?

          message, detail = CoverCommands::Spine.too_few_pages_warning(total, bookbinding)
          Common.log_warn(message, detail:) if message
        end

        # 閲覧用 PDF で本文の前に綴じた表紙のページ数（しおりと見開きの指定が、本文のページの位置に使う）
        def front_cover_pages = cover_enhanced_segments.select { File.exist?(it.path) }.take_while { it.role == :cover_front }.sum(&:pages)

        # 閲覧用の奥付前の白紙（仕上がりの大きさ）
        def viewing_blank_page = Build::Utilities.ensure_blank_page_pdf(File.join(Common::BUILD_PDF_DIR, '_blank_before_colophon.pdf'))

        # 値の正規化と不正値の警告は BookSettingsCss が唯一の実装。ここは判定だけ借りる。
        def chapter_pagebreak_any?
          return false unless Common.configured?

          PreProcessCommands::BookSettingsCss
            .chapter_pagebreak_value(Common::CONFIG.page) == 'any'
        rescue StandardError
          false
        end

        def qpdf_available?
          return true if Common.external_command_available?('qpdf')

          Common.log_warn('[Step 10] qpdf が見つかりません。')
          false
        end

        # ================================================================
        # 5. アウトライン付与 (Step 11)
        # ================================================================
def add_outline_to_output_pdf!(entries_or_keep = nil)
  return false unless File.exist?(merged_output_pdf)
  # 固定レイアウトの本は見出しを持たず、title= を書いたページがしおりになる（picture-book-spec.md §6）
  return Build::PageSpreads.add_outline!(merged_output_pdf, entries_or_keep, offset: front_cover_pages) if Common.traits.fixed?

          # 抽出対象HTMLの絞り込み（dedup 済み HTML はワークスペース pdf/ 内・P4 §5.1）
          chapter_htmls = Build::Utilities.outline_target_htmls(entries_or_keep)

          if chapter_htmls.empty?
            Common.log_info('[Step 11] 本文HTMLなし。スキップします')
            return false
          end

          Common.log_action('[Step 11] PDF ブックマークを付与します…')
          # ページは結合した PDF の飛び先から引くので、表紙のページ数を足す補正は要らない
          OutlineExtractor.add_outline_from_headings!(merged_output_pdf, chapter_htmls)
          true
        end
      end
    end
  end
end
