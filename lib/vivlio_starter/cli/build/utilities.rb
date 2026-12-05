# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/build/utilities.rb
# ================================================================
# 責務:
#   ビルドパイプラインで使用する共通ユーティリティを提供する。
#
# 提供機能:
#   - PDF 操作: ページ数取得、ページサイズ計算
#   - 章番号計算: keep オプション用の番号抽出
#   - 判型計算: config からページサイズを算出
#
# 依存:
#   - pdfinfo: ページ数取得（外部コマンド）
#   - Pdf.provider: pdfinfo が無いときのページ数取得（cli/pdf/provider.rb）
# ================================================================

module VivlioStarter
  module CLI
    module Build
      # ビルド共通ユーティリティモジュール
      module Utilities
        module_function

        # PDF のページ数を取得する。pdfinfo を優先し、無ければ Pdf.provider に任せる。
        def page_count(file)
          return nil unless File.exist?(file)

          # pdfinfo を優先
          if Common.external_command_available?('pdfinfo')
            info = `pdfinfo "#{file}" 2>/dev/null`
            pages = info[/^Pages:\s+(\d+)/i, 1]
            return pages.to_i if pages
          end

          require 'vivlio_starter/cli/pdf/provider'
          VivlioStarter::Pdf.provider.page_count(file)
        rescue StandardError
          nil
        end

        # 本文 PDF（閲覧用 _sections.pdf / 入稿用 _sections_print.pdf）の生成を、
        # 本文欠落に備えてリトライ付きで実行する。
        #
        # 背景: 入稿用本文はトンボ・塗り足し付きの最重量レンダリングで、Chrome の
        # 一過性失敗により本文欠落（数ページの degenerate）になる flaky があった。
        # 従来は失敗が握り潰され、merge が front+colophon だけで「成功」してしまい、
        # 約4ページの不正な PDF が出荷されていた。ここで本文相応のページ数を検証し、
        # 失敗・degenerate ならリトライ、回復不能ならビルドを明示的に中断する
        # （黙って本文欠落 PDF を残さない）。
        #
        # @param output_path [String] 検証対象の本文 PDF パス（block が生成する）
        # @param min_pages [Integer] 本文欠落とみなす下限（これ未満なら degenerate）
        # @param attempts [Integer] 最大試行回数
        # @yield 本文 PDF を生成する処理。最後の式は生成コマンドの成否（Boolean）を返すこと。
        # @return [true] 本文相応の PDF を生成できた場合
        def build_pdf_with_body_guard!(output_path, min_pages:, attempts: 3)
          attempts.times do |i|
            success = yield
            pages = page_count(output_path).to_i
            return true if success && File.exist?(output_path) && pages >= min_pages

            Common.log_warn(
              "[本文ガード] #{output_path} が生成失敗/本文欠落の疑い" \
              "（success=#{success}, #{pages}p < 想定 #{min_pages}p）。再ビルドします（#{i + 1}/#{attempts}）"
            )
          end

          Common.log_error("[本文ガード] #{output_path} の本文生成に繰り返し失敗しました。ビルドを中止します。")
          exit 1
        end

        # PDF アウトライン生成対象の章番号リストを取得。前書き・本文・付録・後書きのすべてが対象。
        # TOC (_toc.html) はアウトライン生成時に別途処理されるため、ここには含めない
        # @param entries_or_keep [Array<TokenResolver::Entry>, Array<String>, nil] Entry 配列または basename 配列
        # @return [Array<Integer>] アウトライン対象の章番号配列
        def chapter_numbers_for_outline(entries_or_keep = nil)
          resolve_entries(entries_or_keep).filter_map { it.number&.to_i }.uniq.sort
        end

        # PDF アウトライン抽出の対象 HTML を、ワークスペースの pdf/ から選ぶ。
        # 閲覧用（PdfMerger）と入稿用（PrintPdfBuilder）が同じ選び方を共有する——
        # 片方だけ直すと、同じ本なのに 2 つの PDF でしおりの構成が食い違う。
        # 見出しに飛び先を作る PdfBuilder.inject_heading_anchors! も、同じ選び方で HTML を選ぶ。
        #
        # 対象は「アウトライン対象の章番号を持つ HTML」＋「目次・用語集・索引」。
        # 前付（_titlepage / _legalpage）と奥付は、しおりに載せないので拾わない。
        #
        # @param entries_or_keep [Array<TokenResolver::Entry>, Array<String>, nil]
        # @return [Array<String>] 対象 HTML のパス配列
        def outline_target_htmls(entries_or_keep = nil)
          # chapter_numbers_for_outline は常に配列を返すため nil 判定は不要
          keep_numbers = chapter_numbers_for_outline(entries_or_keep)
          special_pages = [WholeTocGenerator::BASENAME, '_toc'] # 全巻目次は分冊の巻にだけある（multivolume-spec.md §9）
          special_pages.push('_glossarypage', '_indexpage') if Common.index_enabled?

          Dir.glob(File.join(Common::BUILD_PDF_DIR, '*.html')).select do |path|
            bn = File.basename(path, '.html')
            num = bn[/\A(\d+)(?=-|\z)/, 1]&.to_i # 番号だけの原稿（22.html）も拾う

            (num && keep_numbers.include?(num)) || special_pages.include?(bn)
          end
        end

        # Entry 配列または basename 配列を Entry 配列に解決
        # @param entries_or_keep [Array<TokenResolver::Entry>, Array<String>, nil]
        # @return [Array<TokenResolver::Entry>]
        def resolve_entries(entries_or_keep)
          raw = Array(entries_or_keep).compact
          if raw.empty?
            # 全ファイルを解決
            resolver = TokenResolver::Resolver.new
            Dir[File.join(Common::CONTENTS_DIR, '*.md')].map { resolver.resolve_file(it) }
          elsif raw.first.respond_to?(:kind)
            raw
          else
            resolver = TokenResolver::Resolver.new
            raw.map { resolver.resolve_file(it) }
          end
        end

        # 空白1ページPDFを生成
        def ensure_blank_page_pdf(path = 'blank_page.pdf')
          return path if File.exist?(path)

          w_pt, h_pt = Build::Utilities.page_size_points_from_config
          require 'vivlio_starter/cli/pdf/provider'
          VivlioStarter::Pdf.provider.ensure_blank_page_pdf(path, w_pt, h_pt)
        end

        # 塗り足しごと組んだ入稿用 PDF に差し込む白紙（改善案 #232）。like の 1 ページ目と同じ大きさで、
        # トンボ（CropMarksOverlay）と仕上がり線（TrimBox・BleedBox）を、導出の経路と同じ作り方で持たせる。
        # 大きさは book.yml から計算し直さず、組んだページから取る（Chrome の出力の端数と合わせるため）。
        # 仕上がり線は、トンボを重ねた後に書く（先に書くと qpdf --overlay がトンボを縮めて重ねる）。
        # 作れなければ nil（呼び出し側は白紙を足さない）
        # @param path [String] 出力先
        # @param like [String] 大きさを合わせる入稿用 PDF
        # @return [String, nil]
        def ensure_print_blank_page_pdf(path, like:, bleed_mm:, crop_offset_mm:)
          return path if File.exist?(path)

          width_pt, height_pt = Build::CropMarksOverlay.first_page_size(like)
          return nil unless width_pt

          work = "#{path}.tmp.pdf"
          FileUtils.rm_f(work)
          require 'vivlio_starter/cli/pdf/provider'
          VivlioStarter::Pdf.provider.ensure_blank_page_pdf(work, width_pt, height_pt)
          made = Build::CropMarksOverlay.apply!(work, bleed_mm:, crop_offset_mm:) &&
                 Build::PrintGeometry.finalize_boxes!(work, bleed_mm:, crop_offset_mm:)
          unless made
            FileUtils.rm_f(work)
            return nil
          end

          FileUtils.mv(work, path)
          path
        end

        # 現在の設定からページサイズ（文字列: mm/pt）を取得
        def page_size_strings_from_config
          result = Common.resolve_page_size(Common::CONFIG.page.to_h)
          if result.is_a?(Array) && result.size == 2 && result.all? do |dim|
            dim.to_s.strip.match?(/\A[0-9.]+(mm|pt)?\z/)
          end
            result
          else
            %w[182mm 257mm]
          end
        end

        # 現在の設定からページサイズ（pt）を取得
        def page_size_points_from_config
          width_s, height_s = page_size_strings_from_config
          mm_to_pt = Units::PT_PER_MM
          parse_len = lambda { |s|
            str = s.to_s.strip.downcase
            if str.end_with?('mm')
              str.sub(/mm\z/, '').to_f * mm_to_pt
            elsif str.end_with?('pt')
              str.sub(/pt\z/, '').to_f
            else
              str.to_f
            end
          }
          w_pt = parse_len.call(width_s)
          h_pt = parse_len.call(height_s)
          if w_pt <= 0 || h_pt <= 0 || w_pt.nan? || h_pt.nan?
            w_pt = 182.0 * mm_to_pt
            h_pt = 257.0 * mm_to_pt
          end
          [w_pt, h_pt]
        end
      end
    end
  end
end
