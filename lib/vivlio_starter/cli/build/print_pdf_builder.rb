# frozen_string_literal: true

require 'fileutils'
require_relative '../cover'
require_relative 'vivliostyle_config_writer'
require_relative 'crop_marks_overlay'
require_relative 'print_geometry'
require_relative 'destination_names'
require_relative 'plan'

module VivlioStarter
  module CLI
    module Build
      # ================================================================
      # Build::PrintPdfBuilder — 入稿用（print_pdf）PDF 生成
      # ================================================================
      # output.targets に print_pdf が含まれる場合の一連の生成フローを担う。
      #
      # 生成経路は 2 つある:
      #
      # 【導出フロー（既定）】「pdf ＋トンボ＝ print_pdf」
      #   閲覧用の中間 PDF（`_titlepage_legalpage.pdf` / `_sections.pdf` / `_colophon.pdf`・
      #   dedup 済み）を結合し、qpdf でページジオメトリを塗り足し＋トンボ代付きへ拡張して、
      #   トンボ・ノンブルを重畳し、最後に仕上がり線（TrimBox/BleedBox）を確定する。
      #   入稿用本文が閲覧用と同一レンダリング由来になるため、
      #   ページずれ・内容差・入稿用レンダの flaky が構造的に消え、
      #   本文の再レンダリング 3 回分（実測 172 秒）が丸ごと不要になる。
      #
      # 【従来フロー（フォールバック）】
      #   `output.print_pdf.full_bleed: true`（本文にフチなし＝塗り足しまで届く要素がある本）
      #   では閲覧用 PDF から塗り足しを復元できないため、`--crop-marks --bleed` 付きで
      #   個別にレンダリングする。導出が不能な PDF（回転ページ等）を検出した場合の
      #   自動退避先でもある。
      #
      # いずれの経路でも、結合後は 隠しノンブル → アウトライン → リネーム と進む。
      #
      # ビルド対象の Entry 配列に依存するため、ビルドごとにインスタンス化する。
      # ================================================================
      class PrintPdfBuilder
        # vivliostyle --crop-marks が確保するトンボ代（塗り足しの外側・mm）
        CROP_MARK_OFFSET_MM = CoverCommands::CROP_MARK_OFFSET_MM

        # @param entries [Array<TokenResolver::Entry>] ビルド対象の Entry 配列
        # @param derive [Boolean] 閲覧用 PDF から導出するか。既定は book.yml の
        #   `output.print_pdf.full_bleed` の否定（フチなし要素がなければ導出できる）
        def initialize(entries, derive: !Common.print_pdf_full_bleed?)
          @entries = Array(entries)
          @derive = derive
        end

        # 入稿用 PDF 生成のメインフロー。
        def build!
          Common.log_action('[print pdf] 入稿用 PDF を生成します…')

          # カバー画像（本文と別ファイルで入稿）は共通前段の `prepare cover assets` が
          # 作り済み。閲覧用 PDF の結合と同じ資産を読むため、生成はそちらに一本化した
          #（build-target-parallelization-spec.md §3.2）。

          # --- Phase: 本文の用意（導出 or 個別レンダリング） ---
          derived = build_by_derivation!
          build_by_rendering! unless derived

          # --- Phase: 仕上げ ---
          stamp_nombre!
          # 導出フローの仕上がり線（TrimBox/BleedBox）はノンブル重畳の後に確定する。
          # 先に書くと qpdf --overlay がトンボ・ノンブルを TrimBox に合わせて
          # 縮小配置してしまうため（仕様 §3.8）、overlay 完了後まで遅延させる。
          finalize_print_boxes! if derived
          add_outline!
          # 印刷所の検査に掛かる長い名前・ビルドした場所のパスを入稿物に残さない（改善案 #81）
          Build::DestinationNames.shorten!(output_print_pdf)
          rename!
        end

        private

        attr_reader :entries, :derive

        # ワークスペース pdf/ 配下のパスを組み立てる
        def pdf_path(basename) = File.join(Common::BUILD_PDF_DIR, basename)

        # 結合済み入稿用 PDF のパス（ワークスペース pdf/ 内）
        def output_print_pdf = pdf_path('output_print.pdf')

        # 塗り足し幅（mm）。book.yml の output.print_pdf.bleed 由来
        def bleed_mm = Build::NombreStamper.bleed_mm_from_config

        # トンボを付けるか（book.yml の output.print_pdf.crop_marks。既定 true）
        def crop_marks? = Common::CONFIG.output.print_pdf.crop_marks != false

        # ================================================================
        # 導出フロー
        # ================================================================

        # 閲覧用の中間 PDF から入稿用 PDF を導出する。
        # 導出できない場合（設定・中間物欠落・変換不能な PDF）は false を返し、
        # 呼び出し側が従来フローへ退避する。
        #
        # @return [Boolean] 導出に成功したか
        def build_by_derivation!
          return false unless derive
          return false unless viewing_pdfs_ready?

          Common.log_action('[print pdf] 閲覧用 PDF からトンボ・塗り足し付き PDF を導出します…')
          return false unless merge_into_output_print!(Build::PdfMerger.body_and_matter_segments)

          # crop_marks: false の本はトリムサイズのまま入稿する（従来レンダも --bleed を付けない）
          return true unless crop_marks?

          unless Build::PrintGeometry.expand!(output_print_pdf, bleed_mm:, crop_offset_mm: CROP_MARK_OFFSET_MM)
            Common.log_warn('[print pdf] ジオメトリ変換に失敗したため、従来のレンダリング経路へ切り替えます')
            return false
          end

          Build::CropMarksOverlay.apply!(output_print_pdf, bleed_mm:, crop_offset_mm: CROP_MARK_OFFSET_MM)
        end

        # 手順 3b: 仕上がり線（TrimBox / BleedBox）の確定。
        # トンボ（build_by_derivation!）とノンブル（stamp_nombre!）の overlay が
        # すべて済んでから書く。crop_marks: false の本はジオメトリ拡張自体を
        # 行っていないため対象外。
        def finalize_print_boxes!
          return unless crop_marks? && File.exist?(output_print_pdf)

          return if Build::PrintGeometry.finalize_boxes!(output_print_pdf, bleed_mm:,
                                                         crop_offset_mm: CROP_MARK_OFFSET_MM)

          Common.log_warn('[print pdf] TrimBox / BleedBox の書き込みに失敗しました')
        end

        # 本文がなければ導出は成立しない（前付・奥付は欠けても結合を続行できる）
        def viewing_pdfs_ready?
          return true if File.exist?(pdf_path('_sections.pdf'))

          Common.log_warn('[print pdf] 閲覧用の本文 PDF が見つからないため、従来のレンダリング経路で生成します')
          false
        end

        # ================================================================
        # 従来フロー（full_bleed / 導出不能時）
        # ================================================================

        # 本文を --crop-marks --bleed 付きでレンダリングして結合する。
        #
        # 本文 entries は閲覧用と共用（entries.sections.js）なので、前付・奥付も
        # 一緒に組まれる。相乗りできていればそのページ範囲を切って並べ、
        # できていなければ従来どおり個別にレンダしてから結合する。
        def build_by_rendering!
          build_sections!

          sections_print = pdf_path('_sections_print.pdf')
          ranges = Build::PdfBuilder.embedded_special_page_ranges(sections_print) unless Common.traits.fixed?

          # 固定レイアウトの本は、前付と奥付をページの原稿として本文に持つ（picture-book-spec.md §6）
          segments = if Common.traits.fixed?
                       [Build::PdfMerger.whole_file_segment(:body, sections_print)]
                     elsif ranges
                       Build::PdfMerger.embedded_segments(sections_print, ranges)
                     else
                       Build::PdfBuilder.ensure_separate_render_is_safe!
                       build_front_and_tail!
                       Build::PdfMerger.separate_segments(front_matter: '_titlepage_legalpage_print.pdf',
                                                          body: '_sections_print.pdf',
                                                          colophon: '_colophon_print.pdf')
                     end
          merge_into_output_print!(segments, blank_page: method(:print_blank_page))
        end

        # 奥付前の白紙。塗り足しごと組んだ本文と同じ大きさで、トンボと仕上がり線を持つ（改善案 #232）。
        # crop_marks: false の本は仕上がりの大きさで組む（--bleed を付けない）ので、閲覧用と同じ白紙を使う。
        # 作れなければ仕上がりの大きさの白紙で代える（奥付を左ページに置くことを優先する）
        def print_blank_page
          return Build::PdfMerger.viewing_blank_page unless crop_marks?

          made = Build::Utilities.ensure_print_blank_page_pdf(
            pdf_path('_blank_before_colophon_print.pdf'),
            like: pdf_path('_sections_print.pdf'), bleed_mm:, crop_offset_mm: CROP_MARK_OFFSET_MM
          )
          return made if made

          Common.log_warn('[print pdf] 奥付前の白紙を入稿用の大きさで作れなかったため、仕上がりの大きさの白紙を使います')
          Build::PdfMerger.viewing_blank_page
        end

        # 本文セクションの入稿用 PDF を生成
        # 本文 entries（entries.sections.js）を共用し、出力だけ入稿用へ差し替える。
        #
        # 入稿用本文は最重量レンダリングで Chrome の一過性失敗により本文欠落（約4ページ）に
        # なる flaky があったため、本文ガードで検証・リトライし、回復不能ならビルドを中断する。
        def build_sections!
          Common.log_action('[print pdf] 本文 PDF をトンボ・塗り足し付きでビルドします…')
          sections_print = pdf_path('_sections_print.pdf')
          Build::Utilities.build_pdf_with_body_guard!(sections_print, min_pages: sections_min_pages) do
            config = Build::VivliostyleConfigWriter.write_config_only!(
              name: 'sections_print', entries_name: 'sections', output: sections_print
            )
            PdfCommands.execute_print_pdf({}, config_path: config, output_path: sections_print)
          end
        end

        # 入稿用本文 PDF の本文欠落判定に使う下限ページ数。
        # 閲覧用本文 _sections.pdf（既に生成済みの既知良）があればその半分、
        # 無ければ（print_pdf 単独ビルド）本文エントリ数の半分を下限にする。
        # いずれも degenerate（約4ページ）は確実に下回り、正常ビルドは余裕で上回る。
        # 固定レイアウトの本は 1 枚が 1 ページちょうどなので、ページの HTML の数そのもの
        def sections_min_pages
          return Build::PageSpreads.page_htmls(Common::BUILD_PDF_DIR, entries).size if Common.traits.fixed?

          viewing = Build::Utilities.page_count(pdf_path('_sections.pdf')).to_i
          return [(viewing * 0.5).floor, 5].max if viewing.positive?

          [(entries.size / 2.0).floor, 5].max
        end

        # 前付・奥付の入稿用 PDF を生成
        # print_pdf 単独ビルドでは特殊ページ HTML が pdf/ に未ステージのため、ここで届ける
        # （pdf 併用時は Step 9 でステージ済み・再コピーは冪等で無害）。
        def build_front_and_tail!
          Build::PdfBuilder.stage_special_pages!(%w[_titlepage _legalpage _colophon])

          build_print_pdf!(name: 'front_print', basenames: %w[_titlepage _legalpage],
                           output_basename: '_titlepage_legalpage_print.pdf')
          build_print_pdf!(name: 'colophon_print', basenames: %w[_colophon],
                           output_basename: '_colophon_print.pdf')
        end

        # 特殊ページの入稿用 PDF を用途別 config でビルドする
        def build_print_pdf!(name:, basenames:, output_basename:)
          entry_htmls = basenames.map { pdf_path("#{it}.html") }.select { File.exist?(it) }
          output = pdf_path(output_basename)
          config = Build::VivliostyleConfigWriter.write!(name:, entry_htmls:, output:)
          PdfCommands.execute_print_pdf({}, config_path: config, output_path: output)
        end

        # ================================================================
        # 共通の仕上げ
        # ================================================================

        # 結合対象を並び順のまま qpdf で結合し output_print.pdf を作る。
        # ※ print_pdf のカバーは本文と別ファイルで入稿するため結合しない
        #   （本文はトンボ・塗り足し付きでサイズが異なる）
        #
        # base_pdf に本文 PDF を指定するのが要点。qpdf はベース PDF の文書カタログを
        # 出力へ引き継ぐため、未指定（＝先頭の前付がベース）だと本文が持つ
        # named destinations（`/Dests`・数千件）が丸ごと捨てられ、リンクのクリック領域だけが
        # 残って目次・索引・用語集の全リンクが無反応になる（閲覧用 merge_all_pdfs! と同じ規約）。
        #
        # @param segments [Array<PdfMerger::Segment>] 結合順の区間（未生成のものは自動で除外）
        # @param blank_page [#call] 奥付前の白紙を作る手続き。既定は閲覧用と同じ白紙（導出の経路は、
        #   結合の後に全ページを広げてトンボを重ねるので、仕上がりの大きさの白紙でよい）
        # @return [Boolean] 結合に成功したか
        def merge_into_output_print!(segments, blank_page: Build::PdfMerger.method(:viewing_blank_page))
          existing = segments.select { File.exist?(it.path) }

          if existing.empty?
            Common.log_error('[print pdf] 結合対象の入稿用 PDF がありません')
            return false
          end

          # 奥付が偶数ページ（左ページ）に来るよう空白ページ挿入判定
          existing = Build::PdfMerger.insert_blank_page_before_colophon(existing, blank_page:)
          # 製本の方式（無線綴じ・中綴じ）の倍数へそろえる。くるみ表紙の背幅はそろえた後のページ数で求める。
          # 固定レイアウトの本はページを著者が並べるので足さず、足りないページ数を知らせる
          bookbinding = BuildPlan.current.features.bookbinding
          if Common.traits.fixed?
            report_fixed_page_count(existing.sum(&:pages), bookbinding)
          else
            existing = Build::PdfMerger.pad_for_bookbinding(existing, bookbinding, blank_page:)
          end
          base = Build::PdfMerger.base_pdf_for(existing)

          if Build::PdfMerger.merge_pdfs_with_qpdf!(existing, output: output_print_pdf, base_pdf: base)
            Common.log_success('[print pdf] output_print.pdf を生成しました')
            true
          else
            Common.log_error('[print pdf] 入稿用 PDF 結合に失敗しました')
            false
          end
        end

        # 固定レイアウトの本のページ数の知らせ（picture-book-spec.md §5.3）。白紙を最後に足すと奥付の後ろに
        # 白紙が並ぶので、vs は足さず、@page blank の書き足しを案内する。製本の方式を書いた本は
        # その倍数が要るので 🟡、書いていない本は中綴じの 4 の倍数を 💡 で示す（止めはしない）
        # @param total [Integer] 入稿用の本文のページ数
        # @param bookbinding [Symbol, nil] :perfect・:saddle・nil
        def report_fixed_page_count(total, bookbinding)
          multiple = CoverCommands::Spine::MULTIPLES.fetch(bookbinding || :saddle)
          short = (-total) % multiple
          return if short.zero? || total.zero?

          detail = "→ 奥付の前などに @page blank を #{short} つ書くと、白紙のページになります"
          if bookbinding
            rule = CoverCommands::Spine::PAGE_RULES.fetch(bookbinding)
            Common.log_warn("入稿用 PDF の本文は #{total} ページです。#{rule}のページが要ります（あと #{short} ページ）", detail:)
          else
            Common.log_always("💡 入稿用 PDF の本文は #{total} ページです。中綴じで刷るなら、ページ数を 4 の倍数にそろえてください（あと #{short} ページ）")
            Common.log_always("#{Common::DETAIL_INDENT}#{detail}")
          end
        end

        # 隠しノンブルを書き込む
        def stamp_nombre!
          return unless File.exist?(output_print_pdf)

          Build::NombreStamper.stamp!(output_print_pdf, bleed_mm:)
        end

        # 入稿用 PDF にアウトラインを付与する
        def add_outline!
          return unless File.exist?(output_print_pdf)

          # 固定レイアウトの本は title= を書いたページから作る。入稿用 PDF には表紙を綴じないので、ずらさない
          return Build::PageSpreads.add_outline!(output_print_pdf, entries) if Common.traits.fixed?

          chapter_htmls = Build::Utilities.outline_target_htmls(entries)

          return if chapter_htmls.empty?

          # 位置は入稿用 PDF の飛び先から読む。トンボ・塗り足しで座標がずれているので、閲覧用の値は使えない
          Build::OutlineExtractor.add_outline_from_headings!(output_print_pdf, chapter_htmls)
        end

        # 入稿用 PDF をルート直下の最終ファイル名へ移動する（P4 §3.4-6:
        # 最終成果物のリネーム時のみワークスペースからルートへ出る）
        def rename!
          return unless File.exist?(output_print_pdf)

          target_name = Common.generate_print_pdf_filename
          FileUtils.rm_f(target_name)
          FileUtils.mv(output_print_pdf, target_name)
          Common.log_success("入稿用 PDF をリネームしました: output_print.pdf → #{target_name}")
        end
      end
    end
  end
end
