# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/lint.rb
# ================================================================
# 責務:
#   textlint を使用した Markdown ファイルの文章校正を実行する。
#   日本語技術文書向けのルールセットで文章品質をチェックする。
#
# 機能:
#   - contents/ 以下の Markdown ファイルを textlint で検査
#   - 章番号指定・範囲指定による部分検査
#   - 英語エラーメッセージの日本語翻訳
#
# 使用される textlint ルール:
#   - textlint-rule-preset-ja-technical-writing: 技術文書向け
#   - textlint-rule-prh: 表記揺れ検出
#
# 依存:
#   - textlint: npm グローバルインストール
#   - TextlintFormatter: エラーメッセージの日本語化
#   - Common: ファイル解決・ログ出力
# ================================================================

require 'json'
require 'open3'
require 'shellwords'
require 'rbconfig'
require 'tempfile'
require 'tmpdir'
require 'fileutils'
require 'yaml'

require_relative 'common'
require_relative 'masking'
require_relative 'textlint_formatter'
require_relative 'token_resolver'
require_relative 'guards'
require_relative 'lint/finding_rows'
require_relative 'lint/notation_guard'
require_relative 'lint/tokenizer'
require_relative 'lint/dict_manager'
require_relative 'lint/spell_checker'
require_relative 'lint/prose_checker'
require_relative 'lint/rulesets'
require_relative 'lint/code_language_detector'
require_relative 'index' # IndexCommands.without_excluded_chapters（index-term-spacing が索引の対象外の章を除く）

module VivlioStarter
  module CLI
    # textlint による文章校正コマンド
    module LintCommands
      TEXTLINT_CONFIG_PATH = File.join(Common::CONFIG_DIR, '.textlintrc.yml')

      # textlint 用サポート YAML（allowlist/prh）の既定パス
      TEXTLINT_ALLOWLIST_RELATIVE = File.join(Common::CONFIG_DIR, 'textlint_allowlist.yml')
      # 索引・用語集の辞書（index-term-spacing が照らし合わせる）
      INDEX_TERMS_RELATIVE = File.join(Common::CONFIG_DIR, 'index_glossary_terms.yml')
      TEXTLINT_REWRITE_RELATIVE   = File.join(Common::CONFIG_DIR, 'textlint_rewrite.yml')

      TEXTLINT_ENV_VAR = 'VIVLIO_TEXTLINT_BIN'

      # vs の側で組み直した textlint の規則（`--rulesdir` で読み込む）。規則の名前はファイル名から付く。
      # `spellcheck-tech-word` は上流の規則の照合の仕方を直したもの（改善案 #170。
      # 中身と理由は lint/textlint_rules/spellcheck-tech-word.js の冒頭）
      OWN_TEXTLINT_RULES_DIR = File.expand_path('lint/textlint_rules', __dir__)
      SPELLCHECK_TECH_WORD_RULE = 'spellcheck-tech-word'

      # `no-mix-dearu-desumasu` は上流の規則を包み、カギかっこの中を見せず、リードを地の文と別に見るもの
      # （改善案 #196。理由は lint/textlint_rules/no_mix/no-mix-dearu-desumasu.js の冒頭）。
      # `--rulesdir` は置き場ごとの読み込みなので、別々に点け消しできるよう置き場を分けてある。
      # 設定の選択肢（preferInBody など）は `--rulesdir` の規則に届かないので、選択肢を埋めた規則の
      # ファイルを一時ディレクトリに作って読み込ませる（LintRunner#no_mix_rules_dir）
      NO_MIX_RULE = 'no-mix-dearu-desumasu'
      NO_MIX_PRESET = 'preset-ja-technical-writing'
      NO_MIX_RULES_DIR = File.join(OWN_TEXTLINT_RULES_DIR, 'no_mix')

      def self.execute_lint(targets, options = {})
        LintRunner.new(targets, options).call
      end

      # text:lint 実行ロジックをまとめたランナー
      class LintRunner
        attr_reader :targets, :options

        def initialize(targets, options)
          @targets = Array(targets)
          @options = normalize_options(options)
          @trimmed_dictionaries = []
          @runtime_configs = []
        end

        # 日本語校正だけ・スペルチェックだけを選ぶオプションは置かない。原稿を直すときは
        # どちらの指摘も見るうえ、textlint が無い環境は `vs doctor --fix` で直せる。
        # --register は検査ではなく登録の操作なので、別の流れ（register_unknown_words）に分ける。
        def call
          return register_unknown_words if options[:register]

          ensure_textlint_available!
          ensure_config_present!
          ensure_support_yaml_files!

          files = target_files
          return 0 if files.empty?

          # 交ぜ書きの置換を先に済ませてから textlint を走らせる。逆順にすると
          # textlint が見る原稿と、置換後に残る原稿が食い違う。
          prose_fixed = options[:fix] ? apply_prose_fixes!(files) : []
          lint_info   = run_textlint(files)
          prose_info  = run_prose_check(files).merge(fixed_files: prose_fixed)
          # 表示は 2 つの検査が揃ってから。混ぜて並べるので、片方だけでは順序が決まらない
          print_prose_report(files, lint_info, prose_info)
          spell_info = run_spellcheck(files)
          code_info  = run_code_language_check(files)

          print_combined_summary(lint_info, prose_info, spell_info, code_info)
          [lint_info[:exit], prose_info[:exit], spell_info[:exit], code_info[:exit]].max
        rescue LintError => e
          Common.log_error(e.message)
          1
        end

        # 1.0 の前の抑止コメント（`<!-- vs-lint-disable -->` など）が原稿に残っていたら、
        # 置き換え先を添えて知らせる。もう指摘は止めないので、黙っていると抑えていたつもりの
        # 指摘が理由もわからず出てくる。コードブロックの中（記法の例示）は見ない。
        def warn_retired_suppression_markers(files)
          files.each do |path|
            found = Masking.each_prose_line(File.read(path, encoding: 'UTF-8')).filter_map do |line, lineno|
              replacement = Lint::NotationGuard.retired_suppression_replacement(line)
              "L#{lineno}: #{line.strip} → #{replacement}" if replacement
            end
            next if found.empty?

            Common.log_warn(
              "#{Common.relative_path_from_root(path) || path}: 廃止した抑止コメントが #{found.size} か所あります（指摘は抑止されません）",
              detail: "#{found.join("\n")}\n→ 右の書き方に置き換えてください"
            )
          end
        end

        # textlint 本体を実行して結果サマリーを返す。
        # 出力は常にルール単位の集約表示（textlint --format json を取得して整形）。
        #
        # --fix 指定時は「修正パス → 解析パス」の 2 段構成を採る。修正パスは記法ガードを
        # 通さない一時ファイルを textlint に直させて原稿へ書き戻し、解析パスはガード済みの
        # 一時ファイルから残存指摘を集める。ガードによる記法の中和は非可逆なので、
        # ガード済みの内容を原稿へ書き戻すことはできない（両立させるための 2 パス）。
        # 仕様: lint-notation-guard-spec.md §2.3
        def run_textlint(files)
          fixed_files = options[:fix] ? apply_textlint_fixes!(files) : []

          converted_files = convert_vs_lint_comments(files)
          # textlint は一時ファイルを検査するため、出力の一時パスを元ファイル名へ戻すマップ
          path_map = files.zip(converted_files).to_h { |orig, tmp| [File.expand_path(tmp), orig] }
          hushed = suppressed_lines_map(files, converted_files)
          run_textlint_aggregated(converted_files, path_map, hushed).merge(fixed_files: fixed_files)
        ensure
          cleanup_temp_files(converted_files) if converted_files
          @runtime_configs.each(&:unlink)
          @runtime_configs.clear
          FileUtils.rm_rf(@no_mix_dir) if @no_mix_dir
          @trimmed_dictionaries.each(&:unlink)
          @trimmed_dictionaries.clear
        end

        # ルール単位で集約した独自表示（--format json で取得して整形）
        def run_textlint_aggregated(files, path_map = {}, suppressed_lines = {})
          command = build_command(files, format: 'json')
          stdout, stderr, status = Open3.capture3(*command)

          # ルールの無効化と末尾長音の抑止は、実行時 textlintrc（generate_runtime_config）が
          # 担う。ここで落とすのは次行抑止の行だけ——修正パスも同じ行を退避している
          result = TextlintFormatter.aggregate_json(stdout, suppressed_lines: suppressed_lines)
          if result.nil?
            # JSON を読めない＝textlint 自体が止まった（辞書の specs の食い違いなど）。
            # 日本語校正は行われていないので、件数 0 を「課題なし」と取り違えないよう failed を立てる
            report_textlint_failure(stdout, stderr)
            return { exit: [textlint_exit(status), 1].max, lint_count: 0, fixable_count: 0, rows_by_file: {},
                     failed: true }
          end
          $stderr.print(stderr) unless stderr.nil? || stderr.empty?

          # 一時ファイルのパスを元ファイル名へ戻す
          result[:files].each { |f| f[:path] = path_map[File.expand_path(f[:path])] || f[:path] }
          drop_rows_covered_by_index_spacing!(result)
          discount_report_only_fixes!(result)
          # 無効化で除外した分は問題数に数えない（残り 0 なら成功扱い）
          { exit: result[:total].positive? ? 1 : 0, lint_count: result[:total], fixable_count: result[:fixable],
            rows_by_file: result[:files].to_h { [it[:path], it[:rows]] } }
        end

        # prh（textlint_rewrite.yml）の指摘のうち、辞書の語と空白だけが違うものを落とす。
        # 同じ箇所を index-term-spacing も指摘するので、2 度並べない（改善案 #102）
        PRH_ROW = /\A\[prh\] (.+?) => (.+)\z/

        def drop_rows_covered_by_index_spacing!(result)
          return if disabled_rules.include?(Lint::ProseChecker::INDEX_TERM_SPACING_RULE)

          terms = dictionary_terms.to_set
          result[:files].each do |file|
            covered, kept = file[:rows].partition do |row|
              (m = PRH_ROW.match(row[:label].to_s)) && terms.include?(m[2]) && m[1].gsub(/\s/, '') == m[2].gsub(/\s/, '')
            end
            next if covered.empty?

            file[:rows] = kept
            dropped = covered.sum { it[:count] }
            result[:total] -= dropped
            result[:fixable] = [result[:fixable] - dropped, 0].max
          end
        end

        # 辞書の `fix: false` の項目（REPORT_ONLY_KEY）の指摘を、「自動修正可能」の件数から外す。
        # textlint の出力では prh の指摘はどれも直し方を持つので、数えたままだと
        # `vs lint --fix` を勧めておいて、走らせても残ることになる。指摘そのものは残す。
        def discount_report_only_fixes!(result)
          matchers = report_only_matchers
          return if matchers.empty?

          result[:files].each do |file|
            file[:rows].each do |row|
              m = PRH_ROW.match(row[:label].to_s)
              next unless m && matchers.any? { |pattern, expected| expected == m[2] && pattern.match?(m[1]) }

              result[:fixable] = [result[:fixable] - row[:count], 0].max
            end
          end
        end

        # `fix: false` の項目の [見出し語の正規表現, 直す先] の一覧。辞書は .textlintrc.yml の
        # prh.rulePaths から読む。読めない辞書・Ruby で読めない正規表現は飛ばす（件数がずれるだけ）
        def report_only_matchers
          dir = File.dirname(config_path)
          rule_paths = (YAML.safe_load_file(config_path) || {}).dig('rules', 'prh', 'rulePaths')
          Array(rule_paths).flat_map do |rule_path|
            data = YAML.safe_load_file(File.expand_path(rule_path.to_s, dir))
            entries = data.is_a?(Hash) ? Array(data['rules']) : []
            entries.select { report_only_entry?(it) }.flat_map do |rule|
              Array(rule['patterns'] || rule['pattern']).filter_map do |pattern|
                regexp = prh_pattern_regexp(pattern)
                [regexp, rule['expected'].to_s] if regexp
              end
            end
          rescue StandardError
            []
          end
        rescue StandardError
          []
        end

        # prh の見出し語（`はいる`・`/(?<![んみ])なに/`）を、指摘された語の全体に当てる正規表現にする
        def prh_pattern_regexp(pattern)
          source = pattern.to_s
          body = source[%r{\A/(.*)/[a-z]*\z}m, 1]
          Regexp.new("\\A(?:#{body || Regexp.escape(source)})\\z")
        rescue RegexpError
          nil
        end

        # textlint では扱えない指摘（交ぜ書き・二通りに読める対比）を当てる。
        # 件数は「日本語校正」へ合算する——著者から見れば textlint の指摘と区別する
        # 理由がない。表示も同じ理由で 1 つの表へ混ぜる（print_prose_report）。
        # 仕様: lint-japanese-prose-rules-spec.md §5
        def run_prose_check(files)
          findings_by_file = files.to_h { [it, check_prose(it)] }
                                  .reject { |_path, findings| findings.empty? }

          all = findings_by_file.values.flatten
          { exit: all.empty? ? 0 : 1,
            prose_count: all.size,
            fixable_count: all.count { Lint::ProseChecker::FIXABLE_RULES.include?(it.rule) },
            rows_by_file: findings_by_file.transform_values { Lint::ProseChecker.aggregate(it) },
            findings_by_file: findings_by_file }
        end

        # 交ぜ書きと康煕部首の置換を原稿へ適用する（--fix 指定時のみ）。
        # 対比の指摘は自動修正しない（どちらが X するのかは著者しか知らないため）。
        # @return [Array<String>] 実際に書き換えた原稿パス
        def apply_prose_fixes!(files)
          fix_mazegaki        = !disabled_rules.include?(Lint::ProseChecker::MAZEGAKI_RULE)
          fix_kanji_lookalike = !disabled_rules.include?(Lint::ProseChecker::KANJI_LOOKALIKE_RULE)
          fix_index_spacing   = !disabled_rules.include?(Lint::ProseChecker::INDEX_TERM_SPACING_RULE)
          fix_affix_spacing   = !disabled_rules.include?(Lint::ProseChecker::AFFIX_SPACING_RULE)
          fix_hiragana_spacing = !disabled_rules.include?(Lint::ProseChecker::HIRAGANA_SPACING_RULE)
          return [] unless fix_mazegaki || fix_kanji_lookalike || fix_index_spacing || fix_affix_spacing || fix_hiragana_spacing

          files.filter_map do |path|
            original = File.read(path, encoding: 'UTF-8')
            fixed    = original
            fixed    = Lint::ProseChecker.fix_mazegaki(fixed, prose_allowlist) if fix_mazegaki
            fixed    = Lint::ProseChecker.fix_kanji_lookalike(fixed, prose_allowlist) if fix_kanji_lookalike
            fixed    = Lint::ProseChecker.fix_index_term_spacing(fixed, index_terms_for(path), prose_allowlist) if fix_index_spacing
            fixed    = Lint::ProseChecker.fix_affix_spacing(fixed, prose_allowlist) if fix_affix_spacing
            fixed    = Lint::ProseChecker.fix_hiragana_spacing(fixed, prose_allowlist) if fix_hiragana_spacing
            next if fixed == original

            atomic_write(path, fixed)
            path
          end
        end

        def check_prose(path)
          Lint::ProseChecker.check(path, disabled_rules: disabled_rules, allowlist: prose_allowlist,
                                         parenthetical_max: parenthetical_length_max,
                                         sentence_max: sentence_length_max,
                                         index_terms: index_terms_for(path),
                                         ten_max: ten_max,
                                         web_novel: Common.web_novel?,
                                         vertical: Common.traits.vertical?)
        end

        # その原稿で照らし合わせる索引・用語集の辞書の語（index-term-spacing・改善案 #102）。
        # 索引の機能を切った本と、索引の対象から外した章（見本の章など）では照らさない
        # ——索引に拾われなくても困らない箇所を指摘しても、著者の手間になるだけなので
        def index_terms_for(path)
          return [] unless Common.index_enabled?

          chapter = File.basename(path.to_s, '.md')
          return [] if IndexCommands.without_excluded_chapters([chapter]).empty?

          dictionary_terms
        end

        # 辞書で索引・用語集に載せている語（使っていない語は含めない）
        def dictionary_terms
          @dictionary_terms ||= begin
            path = Common.resolve_path_from_root(INDEX_TERMS_RELATIVE)
            data = File.exist?(path) ? YAML.safe_load_file(path, permitted_classes: [Date, Time]) : {}
            Array(data&.dig('terms')).reject { it['flags'].to_s.empty? }.filter_map { it['term'] }
          rescue StandardError
            []
          end
        end

        # config/textlint_allowlist.yml の語で交ぜ書きの指摘を黙らせる。
        # textlint と同じファイルを読むので、著者が窓口を二度覚えなくて済む。
        def prose_allowlist
          @prose_allowlist ||=
            Lint::ProseChecker.allowlist_from(Common.resolve_path_from_root(TEXTLINT_ALLOWLIST_RELATIVE))
        end

        # vs の規則を読み込む textlint の引数。`.textlintrc.yml` で `spellcheck-tech-word` を
        # 点けていて、規則の組（lint.ruleset。小説の組は切る）と book.yml の lint.disabled_rules で
        # 切っていないときだけ読み込む。`--rulesdir` の規則は設定の `false` では切れない
        # （textlint 16.1 で実測）ので、切るときは読み込まない（v2-master-merge-spec.md §3.5）
        def own_rule_args
          @own_rule_args ||= begin
            rules = (YAML.safe_load_file(config_path) || {})['rules'] || {}
            enabled = rules[SPELLCHECK_TECH_WORD_RULE] && !disabled_rules.include?(SPELLCHECK_TECH_WORD_RULE)
            args = enabled ? ['--rulesdir', OWN_TEXTLINT_RULES_DIR] : []
            no_mix = no_mix_setting(rules)
            no_mix ? args + ['--rulesdir', no_mix_rules_dir(no_mix)] : args
          end
        end

        # `.textlintrc.yml` に書いた no-mix-dearu-desumasu の設定。切ってあれば nil。
        # プリセットだけを書いて規則を書いていなければ true（プリセットの既定値で動く。textlint と同じ）
        # 規則の組（minimal・novel）がプリセットごと切ったときも nil。設定の側ではプリセットを外すが、
        # `--rulesdir` の規則は設定の外で読むので、ここで読み込まない（spellcheck-tech-word と同じ。
        # v2-master-merge-spec.md §8.14）
        # @return [Hash, true, nil]
        def no_mix_setting(rules)
          preset = rules[NO_MIX_PRESET]
          return nil unless preset
          return nil if disabled_rules.intersect?([NO_MIX_PRESET, NO_MIX_RULE,
                                                   "#{NO_MIX_PRESET.delete_prefix('preset-')}/#{NO_MIX_RULE}"])

          setting = preset.is_a?(Hash) ? preset.fetch(NO_MIX_RULE, true) : true
          setting.is_a?(Hash) || setting == true ? setting : nil
        end

        # 規則の置き場。選択肢が無ければ（true なら）同梱のまま使い、規則がプリセットの既定値を読む
        def no_mix_rules_dir(setting)
          return NO_MIX_RULES_DIR unless setting.is_a?(Hash)

          @no_mix_dir = Dir.mktmpdir('vs-no-mix-')
          file = "#{NO_MIX_RULE}.js"
          File.write(File.join(@no_mix_dir, file),
                     "module.exports = require(#{File.join(NO_MIX_RULES_DIR, file).to_json}).withOptions(#{setting.to_json});\n")
          @no_mix_dir
        end

        # 切る規則の名前。規則の組（lint.ruleset）が切るものと、book.yml の
        # lint.disabled_rules（選んだ組からさらに外す指定）を合わせる（v2-architecture-spec.md §6）。
        # textlint の設定・独自の規則・--fix のどれもここを読むので、組は全部に同じに効く
        def disabled_rules
          @disabled_rules ||= (ruleset_disabled_rules + Array(Common::CONFIG.lint.disabled_rules).map(&:to_s)).uniq
        end

        # 規則の組が切る規則の名前。知らない組の名前は、書ける名前を添えて止める
        def ruleset_disabled_rules
          Lint::Rulesets.disabled_by(Common::CONFIG.lint.ruleset)
        rescue KeyError => e
          raise LintError, "#{e.message}\n→ 書ける値: #{Lint::Rulesets.names.join('・')}"
        end

        # book.yml lint.trim_long_vowel（末尾長音を足す指摘を抑止：技術者向け文体）
        def trim_long_vowel?
          Common.truthy?(Common::CONFIG.lint.trim_long_vowel)
        end

        # 日本語校正の指摘を、原稿 1 ファイルにつき 1 つの表で出す。
        #
        # **textlint と独自校正を混ぜる。** 検査の実装が 2 つに分かれているのは
        # 都合であって、著者にとっては同じ「日本語校正」である（完了サマリーでも
        # 1 つの件数へ合算している）。分けて出すと同じ原稿の見出しが 2 度現れ、
        # どちらを先に直すのか・全部でいくつあるのかが読み取れなくなる。
        #
        # 並べ替えは混ぜたあとで一度だけ行う。だから両検査は畳んだ行を返すだけにして、
        # 順序と行番号の整形は FindingRows へ預けてある。
        def print_prose_report(files, lint_info, prose_info)
          merge_rows(files, lint_info[:rows_by_file], prose_info[:rows_by_file]).each do |path, rows|
            Common.log_always "📄 #{path}  (日本語校正)"
            Lint::FindingRows.arrange(rows, path: path).each do |row|
              Common.log_always format('  %3d件  %s', row[:count], row[:label])
              Common.log_always format('         行: %s', row[:lines])
            end
            Common.log_always ''
          end

          Lint::ProseChecker.print_ambiguous_hint(prose_info[:findings_by_file] || {})
        end

        # 検査ごとの { パス => 行 } を 1 つに畳む。並びは検査対象の順（＝章の順）。
        # files に無いパスも落とさない——textlint が返すパスは一時ファイル経由で
        # 戻したものなので、取りこぼすと指摘が黙って消える。
        def merge_rows(files, *sources)
          collected = sources.compact.each_with_object({}) do |rows_by_file, memo|
            rows_by_file.each { |path, rows| (memo[path] ||= []).concat(rows) }
          end
          (files + collected.keys).uniq.filter_map { |path| [path, collected[path]] if collected[path] }.to_h
        end

        def textlint_exit(status) = status.success? ? 0 : (status.exitstatus || 1)

        # prh が辞書を読むときに specs を試して食い違ったときの textlint の出力
        #   Error while loading rule 'prh': ユーザー spec failed. "ユーザーが使う",
        #   expected "ユーザーが使う", but got "ユーザーーが使う", /(?:ユーザ)/gmu
        PRH_SPEC_FAILURE = /'prh': (?<expected>.+?) spec failed\. "(?<from>.*?)", expected "(?<to>.*?)", but got "(?<got>.*?)"/

        # textlint が止まったことを 🔴 で知らせる。生の出力は英語のスタックトレースで、どの辞書の
        # どの項目を直せばよいかが読み取れない。prh の specs の食い違いは読み解いて、項目の場所と
        # 直す所を示す。それ以外の失敗は、手がかりとして出力の先頭だけを添える。
        def report_textlint_failure(stdout, stderr)
          output = [stdout, stderr].compact.join
          m = PRH_SPEC_FAILURE.match(output)
          unless m
            Common.log_error('textlint が止まったため、日本語校正を行えませんでした',
                             detail: output.lines.reject { it.match?(/\A\s+at /) }.first(5).join)
            return
          end

          where = spec_location(m[:from])
          detail = ["「#{m[:expected]}」の項目の例: #{m[:from]}",
                    "to に書いた結果: #{m[:to]}",
                    "規則を当てた結果: #{m[:got]}",
                    '→ patterns の正規表現か、specs の to を直してください']
          Common.log_error("表記の辞書の specs が、規則を当てた結果と合いません#{"（#{where}）" if where}",
                           detail: detail.join("\n"))
        end

        # specs の食い違った例（from）が書いてある辞書の場所。著者の辞書を先に探す
        # @return [String, nil] 例: "config/textlint_rewrite.yml:7"
        def spec_location(from)
          pattern = /\A\s*-?\s*from:\s*["']?#{Regexp.escape(from)}["']?\s*\z/
          bundled = Dir.glob(File.join(Common::CONFIG_DIR, BUNDLED_DICTIONARY_DIR, '*.yml'))
          [TEXTLINT_REWRITE_RELATIVE, *bundled.sort].each do |relative|
            path = Common.resolve_path_from_root(relative)
            next unless path && File.file?(path)

            found = File.foreach(path, encoding: 'UTF-8').with_index(1).find { |line, _| pattern.match?(line.chomp) }
            return "#{Common.relative_path_from_root(path) || relative}:#{found.last}" if found
          end
          nil
        end

        # 言語名のないコードブロックの言語を推定して知らせる（code-language-detection-spec.md）。
        # --fix なら推定した言語名を原稿の開始行へ書き込む。
        # 候補の言語は本全体の明示からも決めるので、検査の対象が一部の章でも全章を読む。
        def run_code_language_check(files)
          texts  = files.to_h { [it, File.read(it, encoding: 'UTF-8')] }
          result = Lint::CodeLanguageDetector.findings(texts, book_languages: book_code_languages(texts),
                                                              guesser: Lint::CodeLanguageGuesser.new)
          fixed_files = options[:fix] ? write_code_languages!(texts, result.findings) : []
          print_code_language_report(result)

          # 「〜らしい」は --fix で書き込まないので、--fix のあとも残る
          all = result.findings.values.flatten
          estimated = all.count { !it.suggested? }
          count = options[:fix] ? all.size - estimated : all.size
          { exit: count.positive? ? 1 : 0, code_count: count, fixable_count: options[:fix] ? 0 : estimated,
            fixed_files: fixed_files }
        rescue Lint::CodeLanguageGuesser::Error => e
          Common.log_warn("[コードブロック] #{e.message}")
          { exit: 0, code_count: 0, fixable_count: 0, fixed_files: [] }
        end

        # 本全体（catalog.yml の全章）で明示されている言語。読めなければ検査対象の章だけで決める。
        # TargetResolver を通さないのは、見つからない章の警告が検査対象の解決と二重に出るため。
        def book_code_languages(texts)
          checked = texts.keys.to_set { File.expand_path(it) }
          others = TokenResolver::Resolver.new.resolve([])
                                          .select { it.path.start_with?(Common::CONTENTS_DIR) && it.exists? }
                                          .map(&:path).reject { checked.include?(File.expand_path(it)) }
          Lint::CodeLanguageDetector.book_languages(texts.values + others.map { File.read(it, encoding: 'UTF-8') })
        rescue StandardError
          Lint::CodeLanguageDetector.book_languages(texts.values)
        end

        # 推定した言語名を原稿へ書き込む。「〜らしい」は著者が確かめるものなので書き込まない
        # @return [Array<String>] 書き込んだ原稿のパス
        def write_code_languages!(texts, findings)
          findings.filter_map do |path, list|
            estimated = list.reject(&:suggested?)
            next if estimated.empty?

            atomic_write(path, Lint::CodeLanguageDetector.write_languages(texts[path], estimated.to_h { [it.line, it.language] }))
            path
          end
        end

        # 章ごとに、推定した言語と開始行を表で出す（スペルチェックと同じ形）
        def print_code_language_report(result)
          verb = options[:fix] ? 'を書き込みました' : 'と推定'
          result.findings.each do |path, list|
            Common.log_always "📄 #{path}  (コードブロックの言語名)"
            rows = list.group_by { [it.language, it.suggested?] }.map do |(language, suggested), found|
              label = suggested ? "#{language} らしい（言語名の付け忘れ？）" : "#{language} #{verb}"
              { count: found.size, label:, lines: found.map(&:line) }
            end
            arranged = Lint::FindingRows.arrange(rows, path: path)
            # ラベルに全角の字が混ざる（「らしい（言語名の付け忘れ？）」）ので、表示幅で揃える
            display_width = ->(text) { text.each_char.sum { it.ascii_only? ? 1 : 2 } }
            width = arranged.map { display_width.(it[:label]) }.max
            arranged.each do |row|
              padding = ' ' * (width - display_width.(row[:label]))
              Common.log_always format('  %3d件  %s%s  行: %s', row[:count], row[:label], padding, row[:lines])
            end
            Common.log_always ''
          end

          all = result.findings.values.flatten
          if all.any? { !it.suggested? } && !options[:fix]
            Common.log_always '💡 コードブロックに言語名を書くと色分けされます（「〜と推定」は vs lint --fix で書き込めます）'
          end
          if all.any?(&:suggested?)
            Common.log_always '🤔 「〜らしい」は確かめきれなかったものです。--fix では書き込まないので、見て言語名を書いてください'
          end
          if all.any? && !(options[:fix] && all.none?(&:suggested?))
            Common.log_always '   色を付けない文字（実行結果・ディレクトリの木など）は ```text と書くと、指摘は出なくなります'
            Common.log_always ''
          end
          return unless result.unguessed.positive?

          Common.log_always "💡 言語名のないコードブロックが #{result.unguessed} 個あります。" \
                            'vs doctor --fix で Guesslang を入れると、言語を推定して知らせます'
          Common.log_always ''
        end

        private

        def print_combined_summary(lint_info, prose_info, spell_info, code_info)
          lint_count  = lint_info[:lint_count].to_i + prose_info[:prose_count].to_i
          spell_count = spell_info[:spell_count].to_i
          code_count  = code_info[:code_count].to_i
          fixable     = lint_info[:fixable_count].to_i + prose_info[:fixable_count].to_i + code_info[:fixable_count].to_i
          total       = lint_count + spell_count + code_count

          Common.log_always ''
          Common.log_always '✏️ 文章の品質チェックが完了しました'
          # 修正パスが原稿を直したファイル数。以降のサマリーは「修正後に残った指摘」を指す。
          # 和集合を取るのは、textlint・交ぜ書き・言語名が同じ原稿を直しうるため（二重に数えない）。
          fixed = (Array(lint_info[:fixed_files]) | Array(prose_info[:fixed_files]) |
                   Array(code_info[:fixed_files])).size
          Common.log_always "🔧 #{fixed}ファイルへ自動修正を適用しました" if fixed.positive?
          if total.positive?
            Common.log_warn("#{total}箇所に改善提案があります")
            Common.log_always "   - 日本語校正: #{lint_count}箇所" if lint_count.positive?
            Common.log_always "   - スペルチェック: #{spell_count}箇所" if spell_count.positive?
            Common.log_always "   - コードブロックの言語名: #{code_count}箇所" if code_count.positive?
            if fixable.positive? && !options[:fix]
              Common.log_always "💡 そのうち#{fixable}箇所は自動修正可能です。"
              Common.log_always '   vs lint --fix'
            else
              Common.log_always '💡 表記揺れや文法上の改善点を修正してからもう一度実行してください。'
            end
          elsif !lint_info[:failed]
            Common.log_result('文章チェックで課題は見つかりませんでした。', status: :success)
          end
          return unless lint_info[:failed]

          # 日本語校正が止まったときは、件数が 0 でも「課題なし」とは言えない
          Common.log_error('日本語校正は実行できませんでした。上の 🔴 を直してから、もう一度 vs lint を実行してください。')
        end

        def normalize_options(raw)
          return {} if raw.nil?

          raw.to_h.each_with_object({}) do |(key, value), memo|
            sym_key = begin
              key.to_sym
            rescue StandardError
              key
            end
            memo[sym_key] = value
          end
        end

        def ensure_textlint_available!
          return if Common.external_command_available?(textlint_command)

          raise LintError, <<~MSG.strip
            textlint が見つかりません。
            → vs doctor --fix を実行すると、textlint と校正の規則をインストールします。
          MSG
        end

        def ensure_config_present!
          path = config_path
          return if File.file?(path)

          display_path = Common.relative_path_from_root(path) || path
          raise LintError, "textlint 設定ファイルが見つかりません: #{display_path}\n→ vs doctor --fix を実行すると、雛形から戻せます。"
        end

        # textlint 用サポート YAML (allowlist/prh) の存在・パースを検証する
        def ensure_support_yaml_files!
          [TEXTLINT_ALLOWLIST_RELATIVE, TEXTLINT_REWRITE_RELATIVE].each do |rel|
            path = Common.resolve_path_from_root(rel)
            display = Common.relative_path_from_root(path) || path

            unless path && File.file?(path)
              raise LintError, "textlint サポート用設定ファイルが見つかりません: #{display}\n→ vs doctor --fix を実行すると、雛形から戻せます。"
            end

            begin
              yaml_text = File.read(path, encoding: 'UTF-8')
              YAML.safe_load(yaml_text, permitted_classes: [], aliases: true)
            rescue StandardError => e
              raise LintError, "textlint サポート用設定ファイルの読み込みに失敗しました: #{display} (#{e.class}: #{e.message})"
            end
          end
        end

        def run_spellcheck(files)
          all_errors = find_spelling_errors(files, Lint::DictManager.new)
          Lint::SpellChecker.print_errors(all_errors)

          # 表と同じく、同じ行の同じ語は 1 か所と数える（SpellChecker.aggregate）。
          # 数え方が違うと、表は「1件」なのにサマリーは「2箇所」になる
          spell_count = all_errors.values.sum { |errors| errors.uniq { [it[:word], it[:line]] }.size }
          { exit: spell_count.positive? ? 1 : 0, spell_count: spell_count }
        rescue StandardError => e
          Common.log_warn("[spellcheck] スペルチェック中にエラーが発生しました: #{e.message}")
          { exit: 0, spell_count: 0 }
        end

        # @return [Hash{String => Array<Hash>}] 原稿のパス → 綴りの誤りの一覧（誤りの無い原稿は含まない）
        def find_spelling_errors(files, dict)
          config     = Common::CONFIG.spellcheck
          word_map   = dict.build_word_map(config)
          check_code = Common.truthy?(config&.check_code_blocks)
          # 綴りの候補を探す索引は全原稿で 1 つにする。章をまたいで同じ未知語が出ても探し直さない
          suggester  = Lint::SpellChecker::Suggester.new(word_map)

          files.each_with_object({}) do |path, all_errors|
            errors = Lint::SpellChecker.check(path, word_map, check_code_blocks: check_code, suggester:)
            all_errors[path] = errors unless errors.empty?
          end
        end

        # --register: スペルチェックで指摘された語を表示し、ユーザー辞書へまとめて登録する。
        # 登録の操作なので、日本語校正と言語名の検査は走らせず、完了サマリーも出さない
        # （出すと、検査していない日本語校正まで「課題は見つかりませんでした」と表示する）。
        # textlint を使わないので、textlint の有無も確かめない。
        def register_unknown_words
          files = target_files
          return 0 if files.empty?

          dict = Lint::DictManager.new
          all_errors = find_spelling_errors(files, dict)
          Lint::SpellChecker.print_errors(all_errors)

          words = all_errors.values.flatten.filter_map { it[:word] }.uniq
          added = dict.register_user_words(words)
          if added.empty?
            Common.log_result('登録すべき新しい語はありませんでした（すべて登録済み）。', status: :success)
          else
            Common.log_result("ユーザー辞書へ #{added.size} 語を登録しました", status: :success)
            Common.log_always "   ファイル: #{dict.user_dict_path}"
            Common.log_always "   登録語: #{added.join(', ')}"
          end
          # 登録が目的のため、未知語があっても成功（次の vs lint では指摘されない）
          0
        end

        # 検査する原稿。1.0 の前の抑止コメントが残っていれば、ここで一度だけ警告する。
        def target_files
          files = TargetResolver.new(targets).resolve
          if files.empty?
            Common.log_warn('検査対象となる Markdown ファイルが見つかりません。')
          else
            warn_retired_suppression_markers(files)
          end
          files
        end

        # 集約表示のため出力は常に json で取得する。
        # --fix は付けない（自動修正は apply_textlint_fixes! の修正パスが担う。
        # ここで付けると解析用の一時ファイルを直して捨てるだけの no-op になる）。
        def build_command(files, format: 'json')
          cmd = [textlint_command, '--config', effective_config_path, *own_rule_args]
          cmd += ['--format', format]
          cmd + files
        end

        def config_path
          path = TEXTLINT_CONFIG_PATH
          resolved = Common.resolve_path_from_root(path)
          resolved || File.expand_path(path)
        end

        # 実際に textlint へ渡す設定パス。book.yml の lint.* で文体の上書きが指定されていれば、
        # 既定 textlintrc にその上書きを反映した一時設定を生成して使う（なければ既定をそのまま）。
        # 独自ルールで置き換えた textlint のルール。**常に切る**——著者の設定に依らない。
        #
        # `ja-no-space-around-slash` は「スラッシュの前後に空きを入れるな」としか言えず、
        # `EPUB / Kindle` のような欧文の並列（本書で 270 件）や `しきい周波数 / Hz` と
        # いう単位の除算まで叩いてしまう。和文どうしのときだけ `・` / `／` を薦める
        # `slash-between-japanese`（ProseChecker）へ寄せた。
        #
        # `ja-no-space-around-parentheses` はかっこの隣の空白をすべて叩き、`--fix` で削る。
        # `**DTP ソフト**（InDesign） — 紙面を…` のような区切りの空白まで詰めてしまうので、
        # 区切り記号の隣を許容する `space-around-brackets`（ProseChecker）へ寄せた。
        #
        # `no-kanji-lookalikes` は `kanji-lookalike`（ProseChecker）へ移した。雛形はもう
        # `preset-japanese` を読まないが、`.textlintrc.yml` を更新していないプロジェクト
        # では残っているので、二重に指摘しないよう切る。
        #
        # `ja-no-mixed-period` は段落の末尾が句点でなければ一律に叩き、**体言止めを知らない**。
        # `**用途**: PDF閲覧、電子配布` のような定義、図に添えるキャプション、読点で終えて
        # 次のブロックへ続ける書き方まで「句点を付けよ」と言う（実測: 本書 39 件のうち 12 件）。
        # 末尾が用言か体言かを見る `missing-period`（ProseChecker）へ寄せた。
        #
        # `sentence-length` は**記法を外したあとの素の文字数**を数える。バッククォートは
        # 落ちるのに中身は残るため、`:::{.sideimage-right}` のようなインラインコードが
        # 21 字として効いていた。設定の `skipPatterns` では届かない——数える時点で
        # コードだった痕跡が無いため。和文で測る同名の独自ルール（ProseChecker）へ寄せた。
        SUPERSEDED_TEXTLINT_RULES = {
          'preset-ja-spacing' => %w[ja-no-space-around-slash ja-no-space-around-parentheses],
          'preset-japanese' => %w[no-kanji-lookalikes sentence-length],
          'preset-ja-technical-writing' => %w[ja-no-mixed-period sentence-length ja-no-weak-phrase max-ten
                                              no-mix-dearu-desumasu]
        }.freeze

        # 上流ルールの取りこぼしを打ち消す、vs lint 自身の除外リスト。
        #
        # `config/textlint_allowlist.yml` は**著者が「この本ではこう書く」と決めた語**を並べる
        # 場所で、ツールの不具合を書く場所ではない。新しい本を作るたび同じ 1 行を書き写させる
        # のもおかしい。そこでツール側の打ち消しはここに持ち、実行時 textlintrc の
        # `filters.allowlist.allow` へ注ぐ。**フィルタ経由なので `--fix` にも効く**
        # （textlint はフィルタで消えた指摘の修正を当てない）。
        #
        # 辞書の項目そのものが誤っているなら、まず辞書を直す——ここへ書くのは、
        # `spellcheck-tech-word` のように**項目単位で切れないルール**に限る。
        # このルールは `context.options` を読まないため、設定では手が届かない。
        # ここに並ぶのは「上流が間違っている」もので、**本の方針は書かない**。
        # `マスター => マスタ` のような長音の扱いは、逆の方針を採る本が実在するので
        # 著者の `textlint_allowlist.yml` の側に置く（ツールが決めてよい話ではない）。
        #
        # 継ぎ目の誤検出が多いのは、prh も spellcheck-tech-word も**語の切れ目を見ずに
        # 部分文字列で照合する**ため。日本語は語を空白で区切らないので、複合語の継ぎ目に
        # 見出し語と同じ並びが偶然現れる。語を 1 つずつ足しても追いつかないので、
        # **継ぎ目の形**で書く。
        BUILTIN_ALLOWLIST = [
          # `%([^0-9]) => ％$1`（technical-word-rules）。直後が和文のときだけ全角を促されるが、
          # 技術書では半角 % が普通で、`shift-y=N%` のように CSS の値でもある。
          # 直後に何が続くかは見ない——`10%・` `0%（` のほか `**両裾の 10%**から` のように
          # 強調の閉じが挟まる形もあり、綴りを数え上げてもきりがないため
          '/[0-9]+%/',
          # `対処方 => 対処法`。「対処方法」はごく普通の日本語で、その中の 3 字に当たる
          '/対処方法/',
          # `レビューア|レビューワー|… => レビュア`（校閲者の意）。
          # 「プレビュー＋アプリ」「レビュー＋ワークフロー」の継ぎ目に当たる。
          # どちらも校閲者とは関係が無い
          '/プレビューア/',
          '/レビューワーク/',
          # `リーダ([^ー]) => リーダー$1`（読み手・指導者の意）が「リーダビリティー」（可読性）の
          # 頭に当たる。別語なので、長音の文体をどちらに決めた本でも誤検出になる
          '/リーダビリティ/',
          # 「使うべきではない言葉」の項目。**`expected` が置換語ではなくメッセージ文**で、
          # spellcheck-tech-word はそれをそのまま修正テキストに使う。`--fix` を当てると
          # 「手酷い失敗」が「手使うべきではない言葉なので修正してください失敗」になる（実測）。
          #
          # 語の選び方の良し悪しという価値判断で、綴りの誤りでも表記ゆれでもない。文脈も
          # 見ないので「Rust は知らない」と「知らない記法」を区別できず、「常識的な判断を
          # すると」のようなごく普通の文まで叩く。全部まとめて黙らせる。
          # 誇大表現を見たいなら、`--fix` を持たない独自ルールとして実装するのが筋
          '/知らない|知らなさそう|常識的|酷い|最強|最も優れた/',
          # `チェーン => チェイン`。ツールチェーン・ブロックチェーンのように、技術書では
          # 「チェーン」が定着している（外来語の表記としても長音を添えるのが原則）。
          # 打ち消すだけでなく、逆向きの `チェイン => チェーン` を prh_web_technology.yml
          # に置いて正しい綴りを主張している。ここはその一方の口を塞ぐためのもの
          '/チェーン/',
          # `インタフェイス|インターフェイス|インターフェース|インターフェィス => インタフェース`。
          # **同梱の辞書どうしが逆を向いている**——prh_web_technology.yml は
          # `インターフェース|インタフェース => インターフェイス` と言う。直しても直しても
          # もう一方に叱られるので、どちらを採るにせよツール側で決着を付けるしかない。
          #
          # 採るのは prh 側（インターフェイス）。テクニカルコミュニケーター協会の
          # 「外来語（カタカナ）表記ガイドライン 第 3 版」が、長音は「ー」で書くという
          # 原則の**例外**として `インターフェイス（interface）[59.1%]` を名指しで挙げている
          # （数字は利用者アンケートの支持率。内閣告示第二号 2Ⅲ3 注 2 の「『エイ』と書く慣用が
          # ある場合はそれによる」に当たる）。上流の出どころは WEB+DB PRESS 編集部の
          # 用語統一ファイルで、JIS 寄りの雑誌のハウススタイル。
          #
          # JIS 表記で通す本は prh_web_technology.yml の項目を逆へ向ける
          '/インターフェイス/',
          # `\bRuby\b => Ruby`（大文字小文字を無視）。正規表現の `\b` はハイフンを語の
          # 切れ目とみなすので、`ruby-build`・`ruby-vips` のような**小文字が正しい名前**の
          # 頭に当たる。gem や Homebrew の formula には `ruby-` で始まるものが多く、
          # 語を 1 つずつ足しても追いつかないため、継ぎ目の形で書く。
          # 素の `ruby` は引き続き `Ruby` へ直すよう促される
          '/ruby-[a-z]/',
          # `パソコン => PC`。綴りの誤りでも表記ゆれでもなく、**語の言い換え**である。
          # 二つの語は指す範囲も語感も違う——「パソコン教室」（街の学習教室）と
          # 「PC 教室」（学校の特別教室）は別のものを指し、「パソコン・スマホ」を
          # 「PC・スマホ」にすると読者に向けた語り口が変わる。
          # どちらを使うかは本の読者層で決まるので、上流が一律に寄せてよい話ではない。
          # チェーンと違って**正しい綴りが一方に決まらない**ため、逆向きの規則は置かない
          '/パソコン/',
          # 英字の語のすぐ後ろのかっこに書いた読み（「**Unicode**（ユニコード）」「Zed（ゼッド）」）。
          # 読みは語の綴りの言い換えではなく発音を示したもので、`ユニコード => Unicode` と直すと
          # 「Unicode（Unicode）」になる（改善案 #170）。同じ項目が prh の同梱辞書と
          # spellcheck-tech-word の辞書の両方にある。prh は文の切れ目（`**` の前後）より先を
          # 見られず、辞書の側では「語のすぐ後ろのかっこ」を書けないので、全文を見るここで外す。
          # 強調・コードの閉じ（`**`・`` ` ``）はかっこの前に挟まってよい。中身がカタカナだけの
          # かっこに限る（「Ruby（2024 年）」のような補足は今までどおり点検する）
          '/(?<=[A-Za-z0-9#+][*_`]*[（(])[ァ-ヶー・]+(?=[）)])/',
          # `no-doubled-conjunction`（同じ接続詞の連続）。形態素解析（kuromoji）が「じゃんけん」の頭の
          # 「じゃ」を接続詞に切るので、同じ段落に「じゃんけん」が 2 回あると接続詞の連続と読む（改善案 #181）。
          # 「接続詞の後ろにひらがなが続く形」でまとめて外すと、「でもそれは…」のような本物の連続まで
          # 見逃すので、語で書く。4 冊でこの形の誤検出は「じゃんけん」だけだった
          '/じゃんけん/',
          # `ja-no-abusage` の「目に止まる → 目に留まる」が、「100日目に止まった」の「日目」の「目」に
          # 当たる（改善案 #195）。数のあとの「日目・回目・番目・度目」は順番を表す語で、「目」ではない
          '/[0-9０-９]+[日回番度]目に止ま/',
          # `ja-no-redundant-expression` の「命令を実行 → 命令する」。計算機の「命令を実行する」は
          # CPU が命令を処理することで、「命令する」（指図する）に直すと意味が変わる（改善案 #195）
          '/命令を実行/',
          # `no-doubled-conjunction`。「専攻に進み、そこではじめて…。…そこで…」の前の「そこで」は「そこ（場所）＋で」
          # だが、形態素解析は接続詞と読む（改善案 #196）。文の途中（「、」のすぐ後ろ）の「そこで」より後ろにある
          # 同じ行の「そこで」だけを外す。語でまとめて外すと、「そこで…。そこで…」の本物の連続まで見逃す
          '/(?<=、そこで[^\n]*)そこで/',
          # `no-unmatched-pair`。顔文字の `:-(`。上流は開きのかっこの次の字の位置で指摘するので、次の字まで覆う
          # （改善案 #196）。鼻の無い `:(` は「例:(補足」の閉じ忘れと見分けられないので入れない
          '/[:;]-\([\s\S]?/'
        ].freeze

        # 上流（technical-word-rules）の「末尾に長音を足す」項目を、`lint.trim_long_vowel` が
        # 有効なときに打ち消す。
        #
        # 末尾長音の抑止は、prh の同梱辞書なら写しから項目を落とせる（trimmed_dictionary）が、
        # 上流は辞書に手が届かない。以前はここを表示の段（出力のメッセージが「X => Xー」の形か）
        # で落としていたため、**表示に出ないのに `--fix` だけが直していた**（実測:
        # `ディレクタ` → `ディレクター`、`ベンダ` → `ベンダー`。既定で有効な設定なので全書籍が該当）。
        # しかも `メンバ([^ー]) => メンバー$1` は後続の 1 字を巻き込むので「X => Xー」の形に
        # ならず、長音を省く文体を選んでいても指摘・修正されていた。
        #
        # 上流 22 項目のうち、末尾（-er / -or）の長音を足すものはこの 5 つ。`スタンドアロン` →
        # `スタンドアローン` や `パタン` → `パターン` のような語中の綴りの違いは、長音の文体の話では
        # ないので入れない。
        #
        # **語幹に長音を含む語を数え落とさないこと。** はじめは「見出し語に `ー` を含まないもの」で
        # 絞って 3 件としたが、`リーダ` `メーカ` はそれ自体が `ー` を含むため漏れていた（実測で発覚）。
        # 見出し語の綴り（先読みと捕獲を外したもの）に `ー` を足すと期待の綴りになるか、で数える。
        TRIM_LONG_VOWEL_ALLOWLIST = [
          '/ディレクタ(?!ー)/',
          '/ベンダ(?!ー)/',
          '/メンバ(?!ー)/',
          '/メーカ(?!ー)/',
          '/リーダ(?!ー)/'
        ].freeze

        # 実行時 textlintrc は常に生成する。上書きが 1 つも指定されていなくても、
        # SUPERSEDED_TEXTLINT_RULES を切る必要があるため。
        def effective_config_path
          @effective_config_path ||= generate_runtime_config(
            config_path,
            allow_code_space: allow_space_around_code?,
            allow_ja_en_space: allow_space_between_ja_en?
          )
        end

        # 修正パス（--fix）に渡す実行時 textlintrc。解析パスと同じ設定から、辞書の
        # `fix: false` の項目だけを外す（REPORT_ONLY_KEY）
        def fix_config_path
          @fix_config_path ||= generate_runtime_config(
            config_path,
            allow_code_space: allow_space_around_code?,
            allow_ja_en_space: allow_space_between_ja_en?,
            for_fix: true
          )
        end

        # book.yml lint.sentence_length_max。
        #   未指定 … nil（ProseChecker の既定 100 字）
        #   0      … :off（一文の長さを検査しない）
        #   正の数 … その値を上限にする
        # 0 を「制限しない」に当てるのは、上限を変えるのも検査を切るのも
        # 同じキーで済み、disabled_rules を知らなくてよくなるため。
        def sentence_length_max
          value = Common::CONFIG.lint.sentence_length_max
          return nil if Common.blank?(value)

          count = value.to_i
          return :off if count.zero?

          count.positive? ? count : nil
        end

        # 一文の読点の上限。上流の max-ten は切って独自の規則で数えるが（SUPERSEDED_TEXTLINT_RULES）、
        # 上限を書く場所は今までどおり .textlintrc.yml の preset-ja-technical-writing.max-ten.max に置く。
        # プリセットか規則を false にしてあれば数えない。
        # @return [Integer, :off, nil] nil は既定（3）。読めない設定も既定で数える
        def ten_max
          return @ten_max if defined?(@ten_max)

          @ten_max = begin
            preset = (YAML.safe_load_file(config_path) || {}).dig('rules', 'preset-ja-technical-writing')
            # プリセットに max-ten の項目が無ければ、上流の既定どおり有効
            setting = preset.is_a?(Hash) ? preset.fetch('max-ten', true) : preset
            max = setting.is_a?(Hash) ? setting['max'] : nil
            if [false, nil].include?(setting) then :off
            elsif max.is_a?(Integer) && max.positive? then max
            end
          rescue StandardError
            nil
          end
        end

        # book.yml lint.parenthetical_length_max。読み方は sentence_length_max と同じで、
        # 0 は「補足の長さを検査しない」、未指定は ProseChecker の既定（60 字）。
        def parenthetical_length_max
          value = Common::CONFIG.lint.parenthetical_length_max
          return nil if Common.blank?(value)

          count = value.to_i
          return :off if count.zero?

          count.positive? ? count : nil
        end

        # book.yml lint.allow_space_around_code（インラインコード前後のスペースを許容）
        def allow_space_around_code? = Common.truthy?(Common::CONFIG.lint.allow_space_around_code)

        # book.yml lint.allow_space_between_ja_en（全角と半角の間のスペースを許容）
        def allow_space_between_ja_en? = Common.truthy?(Common::CONFIG.lint.allow_space_between_ja_en)

        # 既定 textlintrc に文体の上書きを反映した一時設定を config/ 直下に生成する。
        # 設定レベルで無効化するため、隠すだけの出力フィルタと違い --fix でも変更されない。
        # 相対パス（prh.rulePaths / allowlistConfigPaths）が壊れないよう、元の設定と同じ
        # ディレクトリへ書き出す。後始末は run_textlint の ensure で行う。
        # for_fix は修正パスの設定（辞書から `fix: false` の項目を外す）。
        def generate_runtime_config(base_path, allow_code_space: false, allow_ja_en_space: false, for_fix: false)
          cfg = YAML.safe_load_file(base_path) || {}
          rules = (cfg['rules'] ||= {})

          SUPERSEDED_TEXTLINT_RULES.each do |preset, names|
            preset_rules = configured_preset_rules(rules, preset)
            names.each { preset_rules[it] = false } if preset_rules
          end

          apply_disabled_rules!(rules)
          drop_ruleset_dictionaries!(rules, File.dirname(base_path))
          # 上流の規則は読み込まない（vs の規則と二重に指摘される）。点けるかは own_rule_args が決める
          rules.delete(SPELLCHECK_TECH_WORD_RULE)
          apply_builtin_allowlist!(cfg)
          trim_dictionaries!(rules, File.dirname(base_path), long_vowel: trim_long_vowel?, for_fix:)
          apply_spacing_allowances!(rules, allow_code_space, allow_ja_en_space)

          tmp = Tempfile.new(['.textlintrc-runtime-', '.yml'], File.dirname(base_path))
          tmp.write(cfg.to_yaml)
          tmp.close
          @runtime_configs << tmp
          tmp.path
        end

        # book.yml の allow_space_* を、preset-ja-spacing の該当ルールを切る形で反映する。
        #
        # **プリセットが有効なときだけ書き込む。** 著者が `.textlintrc.yml` から
        # preset-ja-spacing を消したり `false` にしたりしてプリセットごと止めている場合、
        # 入れ子のルールを書き込むとプリセットが復活する（textlint は rules に名前が
        # あるプリセットを読み込む）。2 つのルールを切るつもりで、残る 10 ルールを
        # 黙って点け直すことになる——切ってあるなら、切るものは無い。
        def apply_spacing_allowances!(rules, allow_code_space, allow_ja_en_space)
          return unless allow_code_space || allow_ja_en_space

          spacing = configured_preset_rules(rules, 'preset-ja-spacing')
          return unless spacing

          spacing['ja-space-around-code'] = false if allow_code_space
          spacing['ja-space-between-half-and-full-width'] = false if allow_ja_en_space
        end

        # book.yml lint.disabled_rules を実行時 textlintrc でも切る。
        #
        # **表示段の抑止だけでは `--fix` に効かない。** 以前は TextlintFormatter が切ったルールの
        # 指摘を表示から落としていたが、`--fix` は textlint に原稿を直接直させるので、設定で
        # 切っていないルールの修正はそのまま当たった。実測: disabled_rules に arabic-kanji-numbers
        # を書いた本で、`vs lint` は無指摘なのに `vs lint --fix` が「一つ」を「1つ」へ書き換えて
        # いた。いまは**ここだけ**で切る（表示の段の除外は撤去した。残すと、ここの取りこぼしを
        # 隠して `--fix` との食い違いを見えなくするため）。
        #
        # 名前の読み方は、指摘の `[ ]` に出るルール名に合わせる。
        #   - `ja-technical-writing/arabic-kanji-numbers` … そのプリセットのルールだけを切る
        #   - `arabic-kanji-numbers`（短縮名）… 読み込んでいる全プリセットで切る
        #   - `prh`・`spellcheck-tech-word`（プリセットの外のルール）… ルールごと切る
        # プリセットに無い名前を書いても textlint は黙って無視する（実測）ので、独自ルールの
        # 名前（mazegaki など）がここを通っても害は無い。
        def apply_disabled_rules!(rules)
          presets = rules.keys.select { it.start_with?('preset-') }

          disabled_rules.each do |name|
            preset_prefix, rule = name.split('/', 2)
            if rule
              preset_rules = configured_preset_rules(rules, "preset-#{preset_prefix}")
              preset_rules[rule] = false if preset_rules
            elsif rules.key?(name)
              rules[name] = false
            else
              presets.each do |preset|
                preset_rules = configured_preset_rules(rules, preset)
                preset_rules[name] = false if preset_rules
              end
            end
          end
        end

        # BUILTIN_ALLOWLIST（と、trim_long_vowel が有効なら TRIM_LONG_VOWEL_ALLOWLIST）を
        # 実行時 textlintrc の `filters.allowlist.allow` へ足す。
        # 著者が allowlist フィルタごと消していても打ち消しは要るので、無ければ作る。
        # 著者の `allowlistConfigPaths` は触らない（両者は合算される）。
        def apply_builtin_allowlist!(cfg)
          filters = (cfg['filters'] ||= {})
          filters['allowlist'] = {} unless filters['allowlist'].is_a?(Hash)
          allow = filters['allowlist']['allow']
          builtin = trim_long_vowel? ? BUILTIN_ALLOWLIST + TRIM_LONG_VOWEL_ALLOWLIST : BUILTIN_ALLOWLIST
          filters['allowlist']['allow'] = Array(allow) | builtin
        end

        # 同梱の辞書の置き場（config/ からの相対）。trim_long_vowel が項目を落とすのはここだけ
        BUNDLED_DICTIONARY_DIR = 'textlint_dictionaries'

        # 辞書の項目に `fix: false` と書くと、指摘はするが `--fix` では書き換えない。
        # prh はこのキーを読まないので、修正パスに渡す辞書の写しからその項目を外して実現する。
        #
        # 同梱の辞書では、ひらがなを漢字へ直す項目（`はいる => 入る`・`なに => 何`）に付けた。
        # ひらがなの綴りは別の語の途中にも現れ、prh は語の切れ目を見ない。`--fix` が
        # 「猫はいる」を「猫入る」に、「あんなに」を「あん何」に書き換え、著者が紙面を読むまで
        # 気づかなかった（改善案 #159。haruka_mirai の 5 か所）。
        # 著者の辞書（`textlint_rewrite.yml`）の項目にも効く——書いた著者が選んだ印だから。
        REPORT_ONLY_KEY = 'fix'

        # 辞書の写しを作り、そちらを読ませる。
        #   - trim_long_vowel が有効なら、同梱の辞書から末尾長音の項目を落とす（解析・修正の両方）
        #   - 修正パスでは、どの辞書からも `fix: false` の項目を落とす
        #   - どの辞書でも、大文字と小文字だけを直す項目を名前の一部に当てない（guard_name_parts）
        def trim_dictionaries!(rules, dir, long_vowel: false, for_fix: false)
          prh = rules['prh']
          return unless prh.is_a?(Hash)

          bundled = File.join(File.expand_path(dir), BUNDLED_DICTIONARY_DIR, '')
          prh['rulePaths'] = Array(prh['rulePaths']).map do |rule_path|
            trim_long_vowel = long_vowel && File.expand_path(rule_path.to_s, dir).start_with?(bundled)
            trimmed_dictionary(rule_path, dir, long_vowel: trim_long_vowel, report_only: for_fix) || rule_path
          end
        end

        # 末尾長音を足す項目（`サーバ => サーバー`）を落とした辞書の写しを作り、そちらを読ませる。
        #
        # **表示段の抑止だけでは `--fix` に効かない。** textlint はフィルタで消えた指摘の
        # 修正を当てないが、`trim_long_vowel` はフィルタではなく独自の出力段の判定なので、
        # `--fix` が素通りして `ベクタ` を `ベクター` へ、`コンテナ` を `コンテナー` へ
        # 直していた（実測）。辞書から落とせば解析と修正のどちらにも同じように効く。
        #
        # 落とすのは「X => Xー」の形だけで、綴りの誤りを直す項目は残す——実測では
        # `prh_cho_on.yml` の 321 項目のうち 314 件が該当し、残る 7 件（`プリフィックス`・
        # `クォート`・`ガベージコレクション` など）は末尾長音の話ではない。
        #
        # **落とすのは同梱の辞書だけ。** 著者の `textlint_rewrite.yml` まで落とすと、著者が
        # 意図して書いた規則が黙って消える（実測: 本書の `ユーザ => ユーザー` が落ち、同じ項目の
        # `ユーザーさん`（敬称）の検出まで巻き添えになっていた）。この設定が黙らせたいのは
        # 同梱の長音辞書の一般則で、著者が「この本ではこう書く」と決めた表記ではない。
        # 規則の組が外す同梱の prh の辞書を、prh.rulePaths から除く（Lint::Rulesets::DICTIONARY_TABLE）。
        # 小説の組は、ひらく漢字・閉じる漢字の辞書を読まない（novel-vertical-spec.md §10.6）。
        # 外すのは同梱の辞書（config/textlint_dictionaries/）だけで、著者の辞書はファイル名が
        # 同じでも残す（trim_dictionaries! の長音の辞書と同じ線）
        def drop_ruleset_dictionaries!(rules, dir)
          dropped = Lint::Rulesets.dropped_dictionaries(Common::CONFIG.lint.ruleset)
          prh = rules['prh']
          return if dropped.empty? || !prh.is_a?(Hash)

          bundled = File.join(File.expand_path(dir), BUNDLED_DICTIONARY_DIR, '')
          prh['rulePaths'] = Array(prh['rulePaths']).reject do |rule_path|
            path = File.expand_path(rule_path.to_s, dir)
            path.start_with?(bundled) && dropped.include?(File.basename(path))
          end
        end

        # （辞書の選び分けは trim_dictionaries! が行う）
        #
        # 1 つの辞書から項目を落とした写しを作り、設定へ書く相対パスを返す。
        # long_vowel は末尾長音の項目を、report_only は `fix: false` の項目を落とす。
        # 残した項目には、名前の一部を外す条件を書き足す（guard_name_parts。解析・修正の両方・どの辞書にも）。
        # 変わる所が無い辞書・読めない辞書は nil（呼び出し側が元のパスをそのまま使う）。
        def trimmed_dictionary(rule_path, dir, long_vowel: true, report_only: false)
          source = File.expand_path(rule_path.to_s, dir)
          data   = YAML.safe_load_file(source)
          entries = data.is_a?(Hash) ? data['rules'] : nil
          return nil unless entries.is_a?(Array)

          kept = entries.reject { (long_vowel && long_vowel_entry?(it)) || (report_only && report_only_entry?(it)) }
                        .map { guard_name_parts(it) }
          return nil if kept == entries

          tmp = Tempfile.new(['prh-trimmed-', '.yml'], dir)
          tmp.write(data.merge('rules' => kept).to_yaml)
          tmp.close
          @trimmed_dictionaries << tmp
          "./#{File.basename(tmp.path)}"
        rescue StandardError => e
          Common.log_debug("[lint] 辞書を絞り込めませんでした: #{rule_path} (#{e.message})")
          nil
        end

        # 「X => Xー」（末尾に長音を足すだけ）の項目か。
        # 正規表現で書かれた綴り（`/アクセサ(?!([ーァ-ヴ]))/`）は、囲みと後読みを外して比べる。
        def long_vowel_entry?(rule)
          expected = rule['expected'].to_s
          Array(rule['patterns'] || rule['pattern']).any? do |pattern|
            base = pattern.to_s.sub(%r{\A/}, '').sub(%r{/[imx]*\z}, '').sub(/\(\?!.*\)\z/, '')
            expected == "#{base}ー"
          end
        end

        # 名前の一部（`.`・`/` で前後の英数字とつながった語）を外す前後の条件。
        # 同梱の spellcheck-tech-word.js の partOfName と同じ判定（改善案 #170）
        NAME_PART_BEFORE = '(?<![A-Za-z0-9][.\/])'
        NAME_PART_AFTER  = '(?![.\/][A-Za-z0-9])'

        # 大文字と小文字だけを直す項目（`javascript => JavaScript`・見出し語を省いた `Markdown`）に、
        # 名前の一部では当てない条件を書き足す。`javascript.info`・`markdown/` のような
        # ファイル名・パッケージ名・リポジトリの名前の一部は、小文字が正しい綴り。
        #
        # spellcheck-tech-word.js と同じ判定にそろえる。同じ語が二つの規則の辞書にあり、
        # 片方だけが外すと指摘が残る（実測: `javascript.info` を prh だけが指摘した）。
        # 辞書の項目を語ごとに書き直すのでなく、形で決めて写しに書き足す。
        #
        # 書き足すのは、字どおりの綴りで直す先と大小だけが違うものと、見出し語を省いた項目
        # （prh は直す先の大小・全角を広げて当てる）。正規表現で書いた見出し語（`/UTF16/i`）は、
        # 大小だけの直しか読み取れないので触らない。
        def guard_name_parts(rule)
          return rule unless rule.is_a?(Hash)

          expected = rule['expected'].to_s
          return rule unless expected.match?(/\A[\x20-\x7e]+\z/)

          key = rule.key?('patterns') ? 'patterns' : 'pattern'
          patterns = rule[key]
          if patterns.nil?
            return rule.merge('pattern' => name_guarded(spread_alpha_num(expected)))
          end

          guarded = Array(patterns).map do |pattern|
            literal = pattern.is_a?(String) && !pattern.match?(%r{\A/.*/[a-z]*\z})
            literal && pattern.downcase == expected.downcase ? name_guarded(escape_prh(pattern)) : pattern
          end
          guarded == Array(patterns) ? rule : rule.merge(key => patterns.is_a?(Array) ? guarded : guarded.first)
        end

        def name_guarded(source) = "/#{NAME_PART_BEFORE}#{source}#{NAME_PART_AFTER}/"

        # prh の escapeSpecialChars と同じ字を逃がす（字どおりの見出し語を正規表現にするため）
        def escape_prh(text) = text.gsub(%r{[\\*+.?{}()|^$\[\]/]}) { "\\#{it}" }

        # prh の spreadAlphaNum と同じ広げ方（見出し語を省いた項目は、直す先の大小・全角に当たる）。
        # 英数字でない字は逃がす（prh は逃がさないが、`.` を任意の 1 字にしないため）
        def spread_alpha_num(text)
          text.each_char.map do |char|
            if char.match?(/[A-Za-z]/)
              up = char.upcase
              down = char.downcase
              "[#{up}#{down}#{(up.ord + 0xFEE0).chr('UTF-8')}#{(down.ord + 0xFEE0).chr('UTF-8')}]"
            elsif char.match?(/[0-9]/)
              "[#{char}#{(char.ord + 0xFEE0).chr('UTF-8')}]"
            else
              escape_prh(char)
            end
          end.join
        end

        # `fix: false`（指摘だけで --fix では書き換えない）の項目か
        def report_only_entry?(rule) = rule.is_a?(Hash) && rule[REPORT_ONLY_KEY] == false

        # 設定に書かれているプリセットのルール表を返す（`true` は空の表へ広げる）。
        # 書かれていない・`false` のプリセットは nil を返し、呼び出し側は何も足さない——
        # ここで表を作ると、著者が外したプリセットが丸ごと読み込まれてしまう。
        def configured_preset_rules(rules, preset)
          case rules[preset]
          when Hash then rules[preset]
          when true then rules[preset] = {}
          end
        end

        def textlint_command
          ENV.fetch(TEXTLINT_ENV_VAR, 'textlint')
        end

        # `<!-- no-lint -->` の直後の行番号を、原稿ごとに集める。
        #
        # **textlint 側でこの記法は効かない。** 変換先の `<!-- textlint-disable-next-line -->` を
        # `textlint-filter-rule-comments`（v1.3.0）が実装しておらず、無効なコメントとして
        # 黙って捨てられる（囲む形の disable/enable は効く）。原稿は「一行だけ除外」を
        # 案内しているので、**出力段で行ごと落として辻褄を合わせる**。
        #
        # 一時ファイルへ disable/enable を挿し込む手は採れない——行数が変わり、
        # 報告される行番号が原稿とずれる。
        # @return [Hash] { 一時ファイルの絶対パス => 抑止する行番号の Set }
        def suppressed_lines_map(files, converted_files)
          files.zip(converted_files).to_h do |original, tmp|
            [File.expand_path(tmp), next_line_suppressions(File.read(original, encoding: 'UTF-8'))]
          end
        rescue StandardError => e
          # 抑止情報が作れなくても検査は続ける（指摘が余分に出るだけで、止まるよりよい）
          Common.log_debug("[lint] 抑止行の収集に失敗しました: #{e.message}")
          {}
        end

        # 抑止コメントの次の行番号を集める。コメント自身の行は数えない。
        #
        # コード領域の中は見ない——校正の使い方を解説する原稿はフェンスの中へ
        # コメントを書き写すので、それを本物の指示と取ると例示が抑止として働く
        # （Tokenizer / ProseChecker と同じ扱いに揃える）。
        def next_line_suppressions(text)
          hushed  = Set.new
          pending = false
          prose   = Set.new
          Masking.each_prose_line(text) { |_line, lineno| prose << lineno }

          text.each_line.with_index(1) do |line, lineno|
            next unless prose.include?(lineno)

            if pending
              hushed << lineno
              pending = false
            end
            # 行全体がマーカーのときだけ効かせる（ProseChecker の DISABLE_* と同じ理由）
            pending = true if Lint::NotationGuard::SUPPRESS_NEXT_LINE.match?(line)
          end

          hushed
        end

        # 抑止コメントを textlint ネイティブ記法に変換する
        # @param files [Array<String>] 対象ファイルパスの配列
        # @param guard [Boolean] VFM 記法を中和するか（解析パスは true、修正パスは false）
        # @return [Array<String>] 変換後のファイルパスの配列（一時ファイル）
        def convert_vs_lint_comments(files, guard: true)
          files.map do |path|
            content = File.read(path, encoding: 'UTF-8')
            converted = rewrite_vs_lint_to_textlint(content, guard: guard)

            # Tempfile.new は不可: パス文字列だけ返すと Tempfile オブジェクトが GC され、
            # ファイナライザが textlint 実行前にファイルを削除してしまう（textlint は
            # 存在しないパスを黙って無視するため、一部ファイルだけ検査されない事故になる）。
            # Tempfile.create はファイナライザを登録せず、削除は cleanup_temp_files だけが担う。
            file = Tempfile.create(['textlint_', '.md'], encoding: 'UTF-8')
            file.write(converted)
            file.close
            file.path
          end
        end

        # 抑止コメントを textlint コメントに置換する。
        # あわせて VFM 記法を中和する（guard: true）。記法は機械データであって文ではなく、
        # textlint に読ませると誤検出になるため、textlint へ渡す前にここで落とす。
        # 中和は非可逆なので、原稿へ書き戻す修正パス（--fix）は guard: false で呼ぶ。
        # @param source [String] 元のMarkdown内容
        # @param guard [Boolean] VFM 記法を中和するか
        # @return [String] 変換後のMarkdown内容
        def rewrite_vs_lint_to_textlint(source, guard: true)
          source = Lint::NotationGuard.mark_leads(Lint::NotationGuard.strip_notation(source), source) if guard
          source.lines.map { convert_suppression_line(it) }.join
        end

        # 抑止コメントの行を textlint ネイティブ記法へ置き換える（マーカー以外はそのまま）。
        # 改行は元の行から引き継ぐ——行数が変わると、書き戻しの行番号がずれる。
        def convert_suppression_line(line)
          _, native = Lint::NotationGuard::SUPPRESS_TO_TEXTLINT.find { |pattern, _| pattern.match?(line) }
          native ? "#{native}#{line[/\R\z/]}" : line
        end

        # --- 修正パス（--fix） ------------------------------------------------

        # textlint の自動修正を原稿へ実際に適用する（--fix 指定時のみ）。
        # 一時ファイルを直させてから書き戻すのは、textlint に原稿を直接掴ませないため
        # （プロセス実行中に中断されても原稿が半端な状態で残らない）。
        # @param files [Array<String>] 対象の原稿パス
        # @return [Array<String>] 実際に書き戻した原稿パス
        def apply_textlint_fixes!(files)
          # 記法ガードは通さない。中和は非可逆で、ガード済みの内容は原稿へ書き戻せない。
          # **退避が可逆なものだけは別**——数式と値つきの属性記法は、修正パスでも守る。
          # 守らないと prh が中の半角記号を全角へ「直し」、`$(1/2)πr³$` が `$（1/2）πr³$` に、
          # `{width=20%}` が `{width=20％}` になって壊れる（どちらも実測）。
          converted = convert_vs_lint_comments(files, guard: false)
          masked_spans = mask_for_fix_in_place!(converted)
          files.zip(converted, masked_spans).each { |path, tmp, spans| mask_hushed_lines!(path, tmp, spans) }
          baselines = converted.map { File.read(it, encoding: 'UTF-8') }

          command = [textlint_command, '--config', fix_config_path, *own_rule_args, '--fix', *converted]
          stdout, stderr, = Open3.capture3(*command)
          # --fix の終了コードと出力は判定に使わない。残存指摘の判定は解析パスが行う。
          Common.log_debug(stdout) unless stdout.nil? || stdout.empty?
          # specs の食い違いは解析パスが読み解いて 🔴 で示すので、ここでは生の出力を重ねない
          $stderr.print(stderr) unless stderr.nil? || stderr.empty? || PRH_SPEC_FAILURE.match?(stderr)

          write_back_fixes(files, converted, baselines, masked_spans)
        ensure
          cleanup_temp_files(converted) if converted
        end

        # textlint が実際に書き換えた一時ファイルだけを原稿へ書き戻す。
        # 未変更のファイルへは触れない（原稿の mtime とコメント書式を無用に変えない）。
        # @return [Array<String>] 書き戻した原稿パス
        # `<!-- no-lint -->` が守る行を、修正パスの間だけ目印へ退避する。
        #
        # **textlint のコメントフィルタは `-next-line` を実装していない**
        # （textlint-filter-rule-comments v1.3.0）。解析パスは出力段で行ごと落として辻褄を
        # 合わせているが（`next_line_suppressions`）、`--fix` にはその段が無いため、
        # 著者が「ここは直すな」と書いた行がそのまま書き換えられていた（実測: 丸数字を
        # 守るコメントを置いた行が `①` → `（1）` にされた。図に描かれた丸バッジと
        # 本文の呼び名が食い違う）。
        #
        # 行を丸ごと目印へ逃がせば textlint は中身を見られず、書き戻しで元へ戻る。
        # 数式・属性記法と同じ仕掛けなので、復元は `restore_masked` が一括で行う。
        # 行数は保たれる（目印の後ろに元の改行を残すため）。
        # @param spans [Hash] 退避表。ここへ書き足す（呼び出し側が復元に使う）
        def mask_hushed_lines!(path, tmp, spans)
          hushed = next_line_suppressions(File.read(path, encoding: 'UTF-8'))
          return if hushed.empty?

          lines = File.readlines(tmp, encoding: 'UTF-8')
          hushed.each do |lineno|
            original = lines[lineno - 1]
            next if original.nil?

            key = format('%s%04d', Lint::NotationGuard::HUSHED_PLACEHOLDER, spans.size)
            spans[key] = original
            lines[lineno - 1] = "#{key}#{original[/\R\z/]}"
          end
          File.write(tmp, lines.join, encoding: 'UTF-8')
        end

        # 一時ファイルの数式・属性記法を目印へ退避する（修正パス専用）。
        # @return [Array<Hash>] ファイルごとの { 目印 => 原文 }
        def mask_for_fix_in_place!(converted)
          converted.map do |tmp|
            masked, spans = Lint::NotationGuard.mask_for_fix(File.read(tmp, encoding: 'UTF-8'))
            File.write(tmp, masked, encoding: 'UTF-8')
            spans
          end
        end

        def write_back_fixes(files, converted, baselines, math_spans)
          files.zip(converted, baselines, math_spans).filter_map do |original, tmp, baseline, spans|
            fixed = File.read(tmp, encoding: 'UTF-8')
            next if fixed == baseline

            restored = Lint::NotationGuard.restore_masked(fixed, spans)
            restored = restore_marker_lines(original, restored)
            atomic_write(original, rewrite_textlint_to_no_lint(restored))
            original
          end
        end

        # 抑止コメントを、著者が書いた綴りへ戻す。
        #
        # **文字列だけでは戻せない。** 著者が textlint の記法（`<!-- textlint-disable -->`）を
        # 直に書いていることもあり、どちらから来た行かは文字列からは分からない。
        # 著者の原稿を勝手に別の綴りへ直すことになるので、原稿側の行を控えて行番号で戻す。
        #
        # 置き換えるのは、書き換え後もマーカー行のままの行だけにする——`--fix` が行数を
        # 変えた場合でも、本文を潰さない側に倒す。
        # @param original_path [String] 原稿のパス（著者が書いた綴りの出どころ）
        # @param fixed [String] textlint が修正した内容
        # @return [String]
        def restore_marker_lines(original_path, fixed)
          authored = File.readlines(original_path, encoding: 'UTF-8')
                         .each_with_index
                         .select { |line, _| Lint::NotationGuard.suppression_marker?(line) }
          return fixed if authored.empty?

          lines = fixed.lines
          authored.each do |line, index|
            lines[index] = line if Lint::NotationGuard::TEXTLINT_MARKER_LINE.match?(lines[index].to_s)
          end
          lines.join
        end

        # 行番号で戻せなかった textlint の記法を、本書の抑止コメントへ戻す
        # （rewrite_vs_lint_to_textlint の逆）。next-line を先に処理する（後続の disable
        # パターンが next-line 形を食わないように）。著者が textlint の記法を直に書いていた
        # 場合も `no-lint` 系へそろうが、働きは同じなので許容する。
        # @param source [String] textlint が修正した内容
        # @return [String] 原稿へ書き戻す内容
        def rewrite_textlint_to_no_lint(source)
          source
            .gsub(/<!--\s*textlint-disable-next-line\s*-->/, '<!-- no-lint -->')
            .gsub(/<!--\s*textlint-disable\s*-->/, '<!-- no-lint-start -->')
            .gsub(/<!--\s*textlint-enable\s*-->/, '<!-- no-lint-end -->')
        end

        # 原稿を同一ディレクトリの一時ファイル経由で置換する。
        # File.write の直書きだと書き込み中に Ctrl+C を受けた原稿が半端な状態で残るため、
        # rename によるアトミック置換にする（旧内容のままか新内容へ完全置換済みかの
        # どちらかにしかならない）。パーミッションは元ファイルから引き継ぐ。
        def atomic_write(path, content)
          mode = File.stat(path).mode & 0o7777
          # Tempfile.create（ファイナライザなし）。rename で移動した後に GC の削除が走る余地を残さない。
          tmp  = Tempfile.create(['.vs-lint-fix-', '.md'], File.dirname(path), encoding: 'UTF-8')
          begin
            tmp.write(content)
            tmp.close
            File.chmod(mode, tmp.path)
            File.rename(tmp.path, path)
          ensure
            # rename 済みなら既に存在しない。失敗・中断時に原稿の隣へ残さないための保険。
            FileUtils.rm_f(tmp.path)
          end
        end

        # 一時ファイルをクリーンアップする
        # @param temp_files [Array<String>] 一時ファイルパスの配列
        def cleanup_temp_files(temp_files)
          temp_files.each do |path|
            FileUtils.rm_f(path)
          rescue StandardError => e
            Common.log_warn("[lint] 一時ファイルの削除に失敗しました: #{path} (#{e.message})")
          end
        end

        # TokenResolver を用いた Markdown 対象ファイルの解決
        #
        # ゼロ埋め・レンジ展開・カンマ区切りなどの正規化を TokenResolver に委譲し、
        # lint 対象は contents/ 配下の利用者原稿（*.md）に限定する。
        class TargetResolver
          def initialize(raw_targets)
            @raw_targets = Array(raw_targets)
            @resolver = TokenResolver::Resolver.new
          end

          # プロジェクトルートからの相対 Markdown パスの配列を返す
          def resolve
            # --- Phase: Validation ---
            reject_unknown_targets!
            entries = resolve_entries
            reject_invalid_entries!(entries)

            # --- Phase: contents/ 配下のみに限定 ---
            content_entries = entries.select { it.path.start_with?(Common::CONTENTS_DIR) }
            existing, missing = content_entries.partition(&:exists?)
            missing.each { Common.log_warn("見つかりません: #{it.path}") }

            # --- Phase: 相対パス化 ---
            root = Pathname.new('.')
            existing.map { Pathname.new(it.path).cleanpath.relative_path_from(root).to_s }.sort
          end

          private

          attr_reader :raw_targets, :resolver

          # TokenResolver で Entry 配列を取得する
          # 引数なし → catalog.yml 全章、引数あり → トークン解決
          def resolve_entries
            raw_targets.empty? ? resolver.resolve([]) : resolver.resolve(raw_targets)
          end

          # invalid な Entry が含まれていれば即座にエラー終了する
          def reject_invalid_entries!(entries)
            invalid = entries.reject(&:valid?)
            return if invalid.empty?

            Common.log_error("不正な章指定が含まれています: #{invalid.map(&:slug).join(', ')}")
            exit 1
          end

          # 打ち間違い・章の無い範囲は、vs build と同じ検査・同じ文面で止める（改善案 #113）。
          # lint は読むだけなので、catalog.yml に無い原稿も対象に含める
          def reject_unknown_targets!
            exit 1 if Guards.precheck(Guards::ChapterTargetCheck.new(raw_targets, scope: :contents))

            Guards::ChapterTargetCheck.range_notices(raw_targets, verb: '検査', scope: :contents)
                                      .each { Common.log_always(it) }
          end
        end
      end

      class LintError < StandardError; end
    end
  end
end
