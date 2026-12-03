# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/samovar/open_command.rb
# ================================================================
# 責務:
#   生成されたPDFを開く（macOS専用）
#   vs pdf:open のショートハンド
# ================================================================

require_relative '../guards'
require_relative 'vs_command'

module VivlioStarter
  module CLI
    module SamovarCommands
      # open コマンド - 生成されたPDFを開く
      class OpenCommand < VsCommand
        self.description = '生成された PDF を開きます（macOS 専用）'

        # options を位置引数より先に宣言する。逆順だと Samovar が `--help` を
        # PDF ファイル名（target）として消費してしまう（契約テスト CL-01 で検出）
        options do
          option '-h/--help', 'このコマンドの使い方を表示', key: :help
        end

        one :target, 'PDFファイル名か分冊の巻の id（省略時はビルド生成物を自動選択）', required: false

        def call
          if options[:help]
            print_usage
            return 0
          end

          # 前提条件の検証（ProjectRoot ○）
          # target は拡張子省略・sources/ 探索などの自動解決があるため
          # PdfArtifactCheck は適用せず、解決失敗はドメイン層のメッセージに委ねる
          guard_failure = Guards.precheck(Guards::RelaxedCheck.new(Guards::ProjectRootCheck.new))
          return guard_failure if guard_failure

          PdfCommands.execute_open_pdf({}, target)
          0
        rescue StandardError => e
          Common.log_error("open 実行中にエラー: #{e.message}")
          Common.log_error(e.backtrace.join("\n")) if ENV['VS_DEBUG']
          1
        end

        private

        def print_usage
          puts <<~USAGE
            vs open - 生成されたPDFを開く（macOS専用）

            Usage: vs open [TARGET] [-h/--help]

            引数:
              TARGET  PDFファイル名（拡張子 .pdf は省略可）、または分冊の巻の id
                      省略時はビルド生成物を自動選択（分冊の本では最後に組んだ巻か合本）
                      プロジェクトルート → sources/ の順で探索

            例:
              vs open                    # ビルド生成物を自動選択
              vs open vol1               # 巻 vol1 の PDF を開く（vs build vol1 で組んだもの）
              vs open 01-quickstart      # 01-quickstart.pdf を開く
              vs open 01-quickstart.pdf  # 同上
              vs open quickstart         # sources/quickstart.pdf を開く
          USAGE
        end
      end
    end
  end
end
