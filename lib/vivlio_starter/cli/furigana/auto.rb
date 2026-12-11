# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/furigana/auto.rb
# ================================================================
# 責務:
#   vs furigana:auto の本体。章の原稿から振る語を集め、_furigana_review.md を書く。原稿は変えない。
#
# 止める場合（どれも 🔴 で、次に打つことを添える）:
#   - 基準の水準（furigana.level）が無い・知らない値
#   - MeCab が無い（語に分けられないと何も決められない）
#   - 著者の辞書 config/furigana.yml が読めない
#   - レビューのファイルを著者が直している（--force で作り直す）
#
# 仕様: furigana-spec.md §2
# ================================================================

require_relative '../common'
require_relative '../token_resolver'
require_relative 'plan'
require_relative 'review'

module VivlioStarter
  module CLI
    module Furigana
      # vs furigana:auto
      module Auto
        module_function

        INDENT = Common::DETAIL_INDENT

        # 2 節に入った固有名詞のラベル（著者の辞書に 1 回書けば済むことを案内する）
        PROPER_LABELS = %w[人名 地名 固有名詞].freeze

        # @param tokens [Array<String>] 章の指定（無ければ全部の章）
        # @param level [String, nil] --level の値（無ければ furigana.level）
        # @param force [Boolean] 直されたレビューのファイルも作り直すか
        # @param analyzer [Analyzer] MeCab の窓口（テストでは差し替える）
        # @param web_novel [Boolean] 投稿サイトの記法で書く本か（notation.web_novel）
        # @return [Integer] 終了コード
        def run(tokens, level: nil, force: false, analyzer: Analyzer.new, web_novel: Common.web_novel?)
          # --- 設定と道具の確かめ ---
          level ||= Common::CONFIG&.dig(:furigana, :level)
          return report_missing_level if level.to_s.strip.empty?
          return report_unknown(level) unless Target.valid?(level)

          repeat = Common::CONFIG&.dig(:furigana, :repeat).to_s
          return report_unknown_repeat(repeat) unless Plan::REPEATS.include?(repeat)

          return report_missing_mecab unless analyzer.available?

          dictionary = Dictionary.load
          return report_edited if !force && File.exist?(Review::PATH) && Review.edited?(File.read(Review::PATH))

          # --- 章を読み、書き込む語を決める ---
          paths = chapter_paths(tokens)
          plan = plan_for(paths, level:, repeat:, dictionary:, analyzer:)
          # 章を指定したときは、apply が同じ章を読み直せるよう、要約値の行に残す
          chapters = tokens.empty? ? nil : paths.map { File.basename(it, '.md') }

          # --- レビューのファイルを書く ---
          if plan.words.empty?
            Common.log_result("振り仮名を振る語はありませんでした（#{settings(level, repeat)}）", status: :success)
            return 0
          end

          File.write(Review::PATH, Review.render(plan, level:, repeat:, web_novel:, chapters:))
          report_written(plan, settings(level, repeat))
          0
        rescue DictionaryError => e
          Common.log_error(e.message, detail: ['YAML の書き方を直してから、もう一度 vs furigana:auto を実行してください'])
          1
        end

        # 対象の章の原稿のパス（目録の順）
        def chapter_paths(tokens)
          TokenResolver::Resolver.new.resolve(tokens).select { it.valid? && it.exists? }.map(&:path)
        end

        # 章の原稿から、書き込む出現と語ごとのまとめを決める（apply も同じ決め方で決め直す）
        # @return [Plan]
        def plan_for(paths, level:, repeat:, dictionary:, analyzer:)
          scanner = Scanner.new(Reading.new(target: Target.new(level), dictionary:, analyzer:))
          Plan.new(paths.flat_map { scanner.scan(File.basename(it), File.read(it)) }, repeat:)
        end

        # --- 出力 ---

        # 出力の括弧の中に書く設定（基準 grade1・範囲 all）
        def settings(level, repeat) = "基準 #{level}・範囲 #{repeat}"

        def report_written(plan, settings)
          auto_count = plan.auto_words.sum { it.writes.size }
          Common.log_result("#{Review::PATH} を書きました（#{settings}）", status: :success)
          Common.log_always("#{INDENT}自動で読みを決めた語: #{plan.auto_words.size} 語・#{auto_count} か所")

          unless plan.ask_words.empty?
            detail = []
            if plan.ask_words.any? { PROPER_LABELS.include?(it.label) }
              detail << '人名・地名は config/furigana.yml の readings: に書くと（例: 真琴: まこと）、次から自動で振ります'
            end
            Common.log_warn("読みを書いてほしい語が #{plan.ask_words.size} 語あります（#{Review::PATH} の 2 節）",
                            detail:)
          end

          if plan.hidden_count.positive?
            Common.log_always("💡 見出し・表・角括弧の中には書き込みません（対象の語が #{plan.hidden_count} か所ありました）")
          end
          Common.log_always("#{INDENT}確かめたら: vs furigana:apply")
        end

        def report_missing_level
          Common.log_error('振り仮名の基準が決まっていません', detail: [
            'config/book.yml に、振り仮名を振る漢字を、対象の読者に合わせて書いてください',
            '例: furigana:',
            '      level: grade5   # 小学 5 年生以上で習う漢字に振る',
            '使える値: kindergarten（すべての漢字と片仮名だけの語に振る） / grade1〜grade6（小学 N 年生以上で習う漢字に振る。grade1 はすべての漢字） / junior_high（中学以上で習う漢字に振る） / high_school（常用漢字の外の漢字に振る）',
            '1 回だけ試すなら: vs furigana:auto --level grade5'
          ])
          1
        end

        def report_unknown(level)
          Common.log_error("振り仮名の基準「#{level}」は使えません", detail: [
            '使える値: kindergarten（すべての漢字と片仮名だけの語に振る） / grade1〜grade6（小学 N 年生以上で習う漢字に振る。grade1 はすべての漢字） / junior_high（中学以上で習う漢字に振る） / high_school（常用漢字の外の漢字に振る）',
            '例: vs furigana:auto --level grade5'
          ])
          1
        end

        def report_unknown_repeat(repeat)
          Common.log_error("furigana.repeat の値「#{repeat}」は使えません", detail: [
            'config/book.yml の furigana.repeat を、chapter（章ごとに最初の 1 回だけ）か all（出てくるたびに）にしてください'
          ])
          1
        end

        # apply も、書き込む場所を auto と同じ語の区切りで決め直すので MeCab が要る
        def report_missing_mecab(command = 'vs furigana:auto')
          Common.log_error("#{command} には MeCab が要ります（原稿を語に分けて読みを決めるため）", detail: [
            'macOS: brew install mecab mecab-ipadic',
            'Ubuntu: sudo apt-get install mecab libmecab-dev mecab-ipadic-utf8',
            'そのあと: gem install natto',
            '入ったかの確かめ: vs doctor'
          ])
          1
        end

        def report_edited
          Common.log_error("#{Review::PATH} は編集されています。上書きしませんでした", detail: [
            '直した内容を原稿に書き込むなら: vs furigana:apply',
            '直した内容を捨てて作り直すなら: vs furigana:auto --force'
          ])
          1
        end
      end
    end
  end
end
