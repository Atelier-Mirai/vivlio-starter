# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/guards.rb
# ================================================================
# 責務:
#   各コマンドの実行前に「成立するための最低限の前提条件」を検証し、
#   違反時はスタックトレースではなく行動可能なメッセージで早期に停止する。
#
# 設計（precondition-guard-spec.md）:
#   - Guard 層: コマンド冒頭で致命的な前提だけを高速検証（違反で GuardError）
#   - Check 層: 単一責務の検証オブジェクト群（preflight / doctor からも再利用可能）
#
# 依存:
#   - Common: ログ出力・パス定数
#   - TokenResolver / Build::CatalogLoader: カタログ解析
# ================================================================

require_relative 'token_resolver'
require_relative 'build/catalog_loader'
require_relative 'chapter_names'
require_relative 'pre_process/issue_registry'
require_relative 'guards/base_check'
require_relative 'guards/relaxed_check'
require_relative 'guards/project_root_check'
require_relative 'guards/catalog_file_check'
require_relative 'guards/catalog_entries_check'
require_relative 'guards/catalog_section_check'
require_relative 'guards/volume_definition_check'
require_relative 'guards/fixed_layout_catalog_check'
require_relative 'guards/fixed_page_check'
require_relative 'guards/chapter_file_name_check'
require_relative 'guards/duplicate_number_check'
require_relative 'guards/duplicate_slug_check'
require_relative 'guards/chapter_target_check'
require_relative 'guards/orphan_file_check'
require_relative 'guards/contents_dir_check'
require_relative 'guards/node_check'
require_relative 'guards/vfm_check'
require_relative 'guards/images_dir_check'
require_relative 'guards/image_filename_check'
require_relative 'guards/manuscript_scope'
require_relative 'guards/code_fence_check'
require_relative 'guards/stray_page_break_check'
require_relative 'guards/container_scanner'
require_relative 'guards/container_fence_check'
require_relative 'guards/container_class_check'
require_relative 'guards/text_table_check'
require_relative 'guards/vertical_parts_check'
require_relative 'guards/video_check'
require_relative 'guards/pdf_artifact_check'
require_relative 'guards/config_validity_check'
require_relative 'guards/trait_combination_check'
require_relative 'guards/bookbinding_check'

module VivlioStarter
  module CLI
    module Guards
      # 前提条件違反（:error）が1件以上ある場合に送出される。
      # 各コマンドの call で捕捉し、メッセージ表示の上で終了コード 1 を返す。
      class GuardError < StandardError; end

      # コマンド冒頭で Check 群をまとめて実行する入口
      module Guard
        module_function

        # 全 Check を実行し、違反を 🔴（error）/ 🟡（warn）でログ出力する。
        # @param checks [Array<BaseCheck>] 実行する Check 群
        # @raise [GuardError] :error 違反が1件以上あれば送出（本処理に入らせない）
        def run!(*checks)
          violations = checks.flat_map(&:validate)
          warns, errors = violations.partition(&:warn?)

          warns.each  { Common.log_warn(it.message, detail: join_detail(it.detail)) }
          errors.each { Common.log_error(it.message, detail: join_detail(it.detail)) }

          # 🟡 警告は停止させないため、そのままでは preflight の最終判定に載らない
          # （発生源次第で最終行が変わる非対称の解消・preflight-chapter-summary-spec.md §0-2）。
          # Guard は特定の章に紐付かない横断的な検査なので chapter は nil のままにする。
          # :error は GuardError で即停止しサマリーへ到達しないため記録しない。
          warns.each do |violation|
            PreProcessCommands::IssueRegistry.record(
              severity: :warn, category: :guard, message: violation.message
            )
          end

          return if errors.empty?

          raise GuardError,
                "前提条件を満たしていません（エラー #{errors.size} 件 / 警告 #{warns.size} 件）"
        end

        # Common.format_detail は改行区切りの String を期待するため、
        # Check が行の配列で detail を返した場合はここで連結する
        def join_detail(detail) = detail.is_a?(Array) ? detail.join("\n") : detail
      end

      module_function

      # 原稿の中身を点検する検査の並び。build と preflight が同じものを使う
      # （原稿を点検する指摘は両方で同じものを出す・terminal-output-notes.md §1）。
      # 閉じ忘れ（コードフェンス・コンテナ）は 🔴 で止め、改ページの取り残し・未知のクラス・
      # 並べられない :::{.text-table}・:::{.table-text}・縦書きの本で使えない部品は 🟡。
      # 動画の書き方の誤り（ファイルが無い・.mp4 でない・行の途中など。video-spec.md §6.1）は 🔴。
      # 検査を足すときは、ここへ 1 つ足せば両方のコマンドに効く。
      # @param paths [Array<String>, nil] 調べる原稿。nil なら contents/ の全原稿
      # @return [Array<BaseCheck>]
      def manuscript_checks(paths = nil)
        [
          CodeFenceCheck.new(paths:),
          StrayPageBreakCheck.new(paths:),
          ContainerFenceCheck.new(paths:),
          ContainerClassCheck.new(paths:),
          TextTableCheck.new(paths:),
          VerticalPartsCheck.new(paths:),
          VideoCheck.new(paths:)
        ]
      end

      # コマンドの call 冒頭用ヘルパー。Guard を実行し、
      # 違反時は終了コード 1 を返す（合格時は nil）。違反は Guard.run! が 1 件ずつ 🔴 で出しているので、
      # 「前提条件を満たしていません（エラー N 件）」の要約は重ねて出さない（改善案 #113）。
      #
      # 使用例:
      #   guard_failure = Guards.precheck(Guards::ProjectRootCheck.new)
      #   return guard_failure if guard_failure
      def precheck(*checks)
        Guard.run!(*checks)
        nil
      rescue GuardError
        1
      end
    end
  end
end
