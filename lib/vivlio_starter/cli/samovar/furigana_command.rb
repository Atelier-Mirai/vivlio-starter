# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/samovar/furigana_command.rb
# ================================================================
# 責務:
#   Samovar CLI の furigana コマンド（半自動の振り仮名）。
#
# 公開コマンド:
#   - furigana:      サブコマンドの一覧
#   - furigana:auto: 振る語と読みを調べ、_furigana_review.md を書く（原稿は変えない）
#
# 仕様: furigana-spec.md
# ================================================================

require_relative '../furigana'
require_relative '../guards'
require_relative 'vs_command'

module VivlioStarter
  module CLI
    module SamovarCommands
      # furigana コマンド - サブコマンドの一覧
      class FuriganaCommand < VsCommand
        self.description = '振り仮名のサブコマンド一覧を表示します'

        options do
          option '-h/--help', 'このコマンドの使い方を表示', key: :help
        end

        def call
          puts <<~HELP
            振り仮名のコマンド:

              vs furigana:auto [章]  - 振る語と読みを調べ、確認用のファイルを書く（原稿は変えない）

            ワークフロー:
              1. config/book.yml の furigana.level に、対象の読者を書く（例: grade4）
              2. vs furigana:auto    → _furigana_review.md を生成
              3. _furigana_review.md を確かめて直す（[f]=振る、[ ]=今回は振らない、[n]=今後も振らない）

            章の指定:
              vs furigana:auto 12          # 12 章だけ
              vs furigana:auto --level grade4   # 基準をその回だけ変える

            MeCab が要ります（vs doctor で確かめられます）。
          HELP
          0
        end
      end

      # furigana:auto コマンド - 振る語と読みを調べ、レビューのファイルを書く
      class FuriganaAutoCommand < VsCommand
        self.description = '振り仮名を振る語と読みを調べ、確認用のファイルを書きます（原稿は変えません）'

        options do
          option '--level <value>', '振り仮名の基準をこの回だけ変える（grade1〜grade6・junior・non_joyo）', key: :level
          option '--force', '直された _furigana_review.md も作り直す', default: false, key: :force
          option '-h/--help', 'このコマンドの使い方を表示', key: :help
        end

        many :files, '対象の章（省略時は全章）'

        def call
          return print_usage if options[:help]

          guard_failure = Guards.precheck(
            Guards::ProjectRootCheck.new,
            Guards::CatalogFileCheck.new,
            Guards::RelaxedCheck.new(Guards::CatalogEntriesCheck.new),
            Guards::ContentsDirCheck.new
          )
          return guard_failure if guard_failure

          Furigana::Auto.run(files || [], level: options[:level], force: options[:force])
        end
      end
    end
  end
end
