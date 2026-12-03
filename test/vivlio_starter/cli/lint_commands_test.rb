# frozen_string_literal: true

# ================================================================
# Test: lint_commands_test.rb
# ================================================================
# テスト対象:
#   LintCommands（lib/vivlio_starter/cli/lint.rb）
#
# 検証内容:
#   - Markdown ファイル未検出時の警告
#   - textlint 実行結果の解析
#   - 終了コードの適切な設定
#
# テスト環境:
#   - VIVLIO_TEXTLINT_BIN をスタブ化
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'yaml'
require 'vivlio_starter/cli/lint'

module VivlioStarter
  module CLI
    # LintCommands のユニットテスト
    class LintCommandsTest < Minitest::Test
      def setup
        @original_pwd = Dir.pwd
        @tmpdir = Dir.mktmpdir('textlint-test')
        Dir.chdir(@tmpdir)
        setup_project_structure
        @textlint_bin = ENV['VIVLIO_TEXTLINT_BIN']
        ENV['VIVLIO_TEXTLINT_BIN'] = 'textlint'
      end

      def teardown
        ENV['VIVLIO_TEXTLINT_BIN'] = @textlint_bin
        Dir.chdir(@original_pwd)
        FileUtils.remove_entry(@tmpdir) if @tmpdir && File.exist?(@tmpdir)
      end

      def test_runner_warns_when_no_markdown_found
        FileUtils.rm_rf('contents')

        status = nil
        logged_warnings = []
        with_stubbed_textlint_available do
          Common.stub :log_warn, ->(msg) { logged_warnings << msg } do
            capture_io { status = LintCommands.execute_lint([], {}) }
          end
        end
        assert status.zero?, "ステータスは 0 であること"
        assert logged_warnings.any? { it.include?('検査対象となる Markdown ファイルが見つかりません。') },
               "Markdown 未検出の警告が出力されること: #{logged_warnings.inspect}"
      end

      # 独自ルール（交ぜ書き・対比）は「日本語校正」の一部なので、スペルチェックだけを
      # 走らせる --register では、textlint と一緒に止まる。
      # 仕様: lint-japanese-prose-rules-spec.md §5
      def test_prose_rules_follow_the_japanese_lint_scope
        File.write('contents/11-install.md', "だ円の面積を求めます。\n")

        stdout, = capture_io { LintCommands.execute_lint(['11-install'], { register: true }) }
        refute_match(/mazegaki/, stdout, '--register では日本語校正を走らせない')
        refute_match(/文章の品質チェックが完了しました/, stdout, '検査していない日本語校正の結果まで報告しない')

        fake_status = Struct.new(:success?).new(true)
        def fake_status.exitstatus = 0

        with_stubbed_textlint_available do
          Open3.stub(:capture3, ->(*_args) { ['[]', '', fake_status] }) do
            stdout, = capture_io { LintCommands.execute_lint(['11-install']) }
            assert_match(/\[mazegaki\] だ円 => 楕円/, stdout, '通常の実行では走る')
          end
        end
      end

      # 交ぜ書きは 1 対 1 の置換なので --fix で直す。対比は文脈依存なので直さない。
      def test_fix_option_rewrites_mazegaki_in_place
        path = 'contents/11-install.md'
        File.write(path, "だ円について、Ractor はスレッドと同様に共有しない。\n")

        fake_status = Struct.new(:success?).new(true)
        def fake_status.exitstatus = 0

        with_stubbed_textlint_available do
          Open3.stub(:capture3, ->(*_args) { ['[]', '', fake_status] }) do
            capture_io { LintCommands.execute_lint(['11-install'], { fix: true }) }
          end
        end

        assert_equal "楕円について、Ractor はスレッドと同様に共有しない。\n", File.read(path)
      end

      # 言語名のないコードブロックの言語推定（code-language-detection-spec.md）。
      # 推定器（Guesslang）は差し替えて Node なしで走らせる。
      class FakeCodeGuesser
        def available? = true

        def guess(requests)
          requests.to_h { [it.id, Lint::CodeLanguageGuesser::Guess.new(language: 'ruby', confidence: 0.9)] }
        end
      end

      def test_code_language_findings_are_reported_then_written_with_fix
        path = 'contents/11-install.md'
        File.write(path, "```\nputs 1\nputs 2\n```\n")
        fake_status = Struct.new(:success?).new(true)
        def fake_status.exitstatus = 0

        stdout = status = nil
        with_stubbed_textlint_available do
          Open3.stub(:capture3, ->(*_args) { ['[]', '', fake_status] }) do
            Lint::CodeLanguageGuesser.stub(:new, FakeCodeGuesser.new) do
              stdout, = capture_io { status = LintCommands.execute_lint(['11-install'], {}) }
              capture_io { LintCommands.execute_lint(['11-install'], { fix: true }) }
            end
          end
        end

        assert_match(%r{📄 contents/11-install\.md  \(コードブロックの言語名\)}, stdout)
        assert_match(/1件  ruby と推定  行: /, stdout)
        assert_match(/コードブロックの言語名: 1箇所/, stdout)
        assert_equal 1, status
        assert_equal "```ruby\nputs 1\nputs 2\n```\n", File.read(path)
      end

      # 「〜らしい」は著者への提案だけ。--fix では書き込まない
      class SuggestingGuesser
        def available? = true

        def guess(requests)
          requests.to_h { [it.id, Lint::CodeLanguageGuesser::Guess.new(language: 'css', confidence: 0.05)] }
        end
      end

      def test_code_language_suggestions_are_shown_but_not_written_with_fix
        path = 'contents/11-install.md'
        original = "```javascript\nlet a = 1\n```\n\n```\nlet element = document.getElementById(\"x\")\n```\n"
        File.write(path, original)
        fake_status = Struct.new(:success?).new(true)
        def fake_status.exitstatus = 0

        stdout = nil
        with_stubbed_textlint_available do
          Open3.stub(:capture3, ->(*_args) { ['[]', '', fake_status] }) do
            Lint::CodeLanguageGuesser.stub(:new, SuggestingGuesser.new) do
              stdout, = capture_io { LintCommands.execute_lint(['11-install'], { fix: true }) }
            end
          end
        end

        assert_match(/javascript らしい（言語名の付け忘れ？）  行: 5/, stdout)
        assert_match(/--fix では書き込まない/, stdout)
        assert_equal original, File.read(path)
      end

      def test_code_language_check_points_to_doctor_when_guesslang_is_missing
        File.write('contents/11-install.md', "```\nputs 1\nputs 2\n```\n")
        fake_status = Struct.new(:success?).new(true)
        def fake_status.exitstatus = 0
        missing = Object.new
        def missing.available? = false

        stdout = nil
        with_stubbed_textlint_available do
          Open3.stub(:capture3, ->(*_args) { ['[]', '', fake_status] }) do
            Lint::CodeLanguageGuesser.stub(:new, missing) do
              stdout, = capture_io { LintCommands.execute_lint(['11-install'], {}) }
            end
          end
        end

        assert_match(/言語名のないコードブロックが 1 個あります。vs doctor --fix で Guesslang を入れると/, stdout)
        refute_match(/コードブロックの言語名: /, stdout, '推定していないものは指摘に数えない')
      end

      # スペルチェックの件数は、表もサマリーも「同じ行の同じ語は 1 か所」で数える
      def test_spellcheck_summary_counts_a_word_once_per_line
        File.write('contents/11-install.md', "bandle と bandle を使います。\n")
        fake_status = Struct.new(:success?).new(true)
        def fake_status.exitstatus = 0

        stdout = nil
        with_stubbed_textlint_available do
          Open3.stub(:capture3, ->(*_args) { ['[]', '', fake_status] }) do
            stdout, = capture_io { LintCommands.execute_lint(['11-install']) }
          end
        end

        assert_match(/  1件  bandle/, stdout)
        assert_match(/- スペルチェック: 1箇所/, stdout)
      end

      # no-lint-start の閉じ忘れは日本語校正の行として 1 度だけ報告する
      def test_unclosed_suppression_is_reported_once
        File.write('contents/11-install.md', "<!-- no-lint-start -->\n本文です。\n")
        fake_status = Struct.new(:success?).new(true)
        def fake_status.exitstatus = 0

        stdout = nil
        with_stubbed_textlint_available do
          Open3.stub(:capture3, ->(*_args) { ['[]', '', fake_status] }) do
            stdout, = capture_io { LintCommands.execute_lint(['11-install']) }
          end
        end

        assert_equal 1, stdout.scan('閉じられていません').size, stdout
        assert_match(/\[unclosed-suppression\]/, stdout)
      end

      # textlint が無いときは、規則ごと入る vs doctor --fix を案内する
      def test_missing_textlint_points_to_doctor_fix
        File.write('contents/11-install.md', "本文です。\n")
        original = ENV.fetch(LintCommands::TEXTLINT_ENV_VAR, nil)
        ENV[LintCommands::TEXTLINT_ENV_VAR] = 'vs-test-no-such-textlint'
        status = nil
        stdout, stderr = capture_io { status = LintCommands.execute_lint(['11-install']) }

        assert_equal 1, status
        assert_match(/textlint が見つかりません/, stdout + stderr)
        assert_match(/vs doctor --fix/, stdout + stderr)
      ensure
        ENV[LintCommands::TEXTLINT_ENV_VAR] = original
      end

      # 辞書の specs が食い違うと textlint は辞書を読めずに止まる。生のスタックトレースではなく、
      # 項目の場所と直す所を 🔴 で示し、件数 0 を「課題なし」と言わない
      def test_prh_spec_failure_is_reported_and_not_called_a_clean_result
        File.write('contents/11-install.md', "ユーザが使います。\n")
        File.write('config/textlint_rewrite.yml', <<~YAML)
          rules:
            - expected: ユーザー
              patterns:
                - /ユーザ/
              specs:
                - from: ユーザーが使う
                  to:   ユーザーが使う
        YAML
        stderr = "Unexpected error during file processing: Error: Error while loading rule 'prh': ユーザー spec failed. " \
                 "\"ユーザーが使う\", expected \"ユーザーが使う\", but got \"ユーザーーが使う\", /(?:ユーザ)/gmu\n" \
                 "    at Rule.check (/opt/homebrew/lib/node_modules/prh/lib/rule.js:102:20)\n"
        fake_status = Struct.new(:success?).new(false)
        def fake_status.exitstatus = 1

        status = nil
        stdout = nil
        with_stubbed_textlint_available do
          Open3.stub(:capture3, ->(*_args) { ['', stderr, fake_status] }) do
            stdout, = capture_io { status = LintCommands.execute_lint(['11-install']) }
          end
        end

        assert_equal 1, status
        assert_match(%r{🔴 表記の辞書の specs が、規則を当てた結果と合いません（config/textlint_rewrite\.yml:6）}, stdout)
        assert_match(/規則を当てた結果: ユーザーーが使う/, stdout)
        refute_match(/rule\.js/, stdout, 'スタックトレースは見せない')
        refute_match(/課題は見つかりませんでした/, stdout, '日本語校正をしていないのに課題なしと言わない')
        assert_match(/🔴 日本語校正は実行できませんでした/, stdout)
      end

      # 検査の実装が textlint と独自ルールに分かれているのは都合であって、著者から見れば
      # 同じ「日本語校正」。1 ファイル 1 ブロックにまとめ、件数順に混ぜて並べる
      # （分けて出すと同じ原稿の見出しが 2 度現れ、どちらを先に直すのか読み取れない）
      def test_prose_findings_share_one_block_with_textlint
        path = 'contents/11-install.md'
        File.write(path, "だ円を描きます。\nだ円を測ります。\n全て正しい。\n")

        json = JSON.generate([{ 'filePath' => File.expand_path(path),
                                'messages' => [{ 'ruleId' => 'prh', 'message' => '全て => すべて', 'line' => 3 }] }])
        fake_status = Struct.new(:success?).new(false)
        def fake_status.exitstatus = 1

        stdout = nil
        with_stubbed_textlint_available do
          Open3.stub(:capture3, ->(*_args) { [json, '', fake_status] }) do
            stdout, = capture_io { LintCommands.execute_lint(['11-install']) }
          end
        end

        assert_equal 1, stdout.scan("📄 #{path}").size, '同じ原稿の見出しは 1 度だけ'
        assert_match(/📄 .*\(日本語校正\)/, stdout, 'ラベルは完了サマリーの内訳と同じ語')
        assert_operator stdout.index('[mazegaki]'), :<, stdout.index('[prh]'),
                        '2 件の独自校正が 1 件の textlint より先に出る（混ぜて件数順に並ぶ）'
      end

      def test_runner_invokes_textlint_with_resolved_targets
        FileUtils.touch('contents/11-install.md')
        FileUtils.touch('contents/21-customize.md')

        expected_command = nil
        fake_status = Struct.new(:success?).new(true)
        def fake_status.exitstatus
          0
        end

        returned_status = nil
        with_stubbed_textlint_available do
          Open3.stub(:capture3, ->(*args) do
            expected_command = args
            ['[]', 'STDERR', fake_status]
          end) do
            stdout, stderr = capture_io do
              returned_status = LintCommands.execute_lint(['11-install'], {})
            end
            # 出力は常に json 集約。空の結果（[]）を返し、章の解決とコマンドの組み立てを見る
            assert_match(/✏️ 文章の品質チェックが完了しました/, stdout)
            assert_equal 'STDERR', stderr
          end
        end
        assert_equal 0, returned_status

        # vs-lint コメント変換により一時ファイルが使用されるため、
        # 一時ファイルのパスパターンをチェック（出力は常に --format json）
        assert_equal 'textlint', expected_command[0]
        assert_equal '--config', expected_command[1]
        # ベースの .textlintrc.yml か、book.yml の lint 設定で生成される
        # 実行時設定（.textlintrc-runtime-*.yml）か、いずれも config/ 配下の textlintrc。
        # 利用者の book.yml(lint設定) にテストを結合させないため、パスパターンで検証する。
        config_dir = Regexp.escape(File.expand_path('config'))
        assert_match %r{\A#{config_dir}/\.textlintrc(-runtime-[\w-]+)?\.yml\z}, expected_command[2],
                     '--config に config/ 配下の textlintrc が渡されること'
        assert_equal '--format', expected_command[3]
        assert_equal 'json', expected_command[4]
        assert_match %r{/textlint_.*\.md\z}, expected_command[5], '一時ファイルのパスが渡されること'
      end

      def test_runner_returns_non_zero_status_on_failure
        FileUtils.touch('contents/11-install.md')

        failure_status = Struct.new(:success?).new(false)
        def failure_status.exitstatus
          3
        end

        returned_status = nil
        with_stubbed_textlint_available do
          stdout, stderr = capture_io do
            Open3.stub(:capture3, ->(*_) { ['', '', failure_status] }) do
              returned_status = LintCommands.execute_lint([], {})
            end
          end
          assert_match(/✏️ 文章の品質チェックが完了しました/, stdout)
          assert_empty(stderr)
        end
        assert_equal 3, returned_status
      end

      # --fix は「修正パス（--fix つき）→ 解析パス（--format json）」の 2 回実行になる。
      # 解析パスに --fix を付けてはならない（解析用の一時ファイルを直して捨てるだけの
      # no-op になる。lint-notation-guard-spec.md §2.3）。
      def test_fix_option_runs_fix_pass_then_analysis_pass
        FileUtils.touch('contents/11-install.md')

        commands = []
        fake_status = Struct.new(:success?).new(true)
        def fake_status.exitstatus
          0
        end

        returned_status = nil
        with_stubbed_textlint_available do
          Open3.stub(:capture3, ->(*args) do
            commands << args
            ['[]', 'STDERR', fake_status]
          end) do
            stdout, = capture_io do
              returned_status = LintCommands.execute_lint(['11-install'], { fix: true })
            end
            assert_match(/✏️ 文章の品質チェックが完了しました/, stdout)
          end
        end
        assert_equal 0, returned_status

        assert_equal 2, commands.size, '修正パスと解析パスで 2 回実行されること'
        fix_pass, analysis_pass = commands
        assert_includes fix_pass, '--fix', '修正パスには --fix が渡ること'
        refute_includes fix_pass, '--format', '修正パスは json 集約を取得しないこと'
        refute_includes analysis_pass, '--fix', '解析パスには --fix を渡さないこと'
        assert_includes analysis_pass, '--format', '解析パスは json 集約を取得すること'
      end

      # 一時ファイルは textlint の実行が終わるまで生存しなければならない。
      # Tempfile.new でパス文字列だけ保持すると、Tempfile オブジェクトの GC が
      # ファイナライザ経由でファイルを削除し、textlint が存在しないパスを黙って
      # 無視する（＝一部ファイルだけ検査されない）事故が実際に起きた。
      def test_converted_tempfiles_survive_garbage_collection
        FileUtils.touch('contents/11-install.md')
        FileUtils.touch('contents/21-customize.md')

        runner = LintCommands::LintRunner.new([], {})
        paths  = runner.send(:convert_vs_lint_comments, %w[contents/11-install.md contents/21-customize.md])
        GC.start

        paths.each do |path|
          assert File.exist?(path), "GC 後も一時ファイルが存在すること: #{path}"
        end
      ensure
        paths&.each { FileUtils.rm_f(it) }
      end

      def test_chapter_number_only_resolution
        setup_catalog(%w[91-appendix-a 93-appendix-d])
        FileUtils.touch('contents/91-appendix-a.md')
        FileUtils.touch('contents/92-appendix-c.md')
        FileUtils.touch('contents/93-appendix-d.md')

        expected_command = nil
        fake_status = Struct.new(:success?).new(true)
        def fake_status.exitstatus
          0
        end

        returned_status = nil
        with_stubbed_textlint_available do
          Open3.stub(:capture3, ->(*args) do
            expected_command = args
            ['[]', 'STDERR', fake_status]
          end) do
            stdout, stderr = capture_io do
              returned_status = LintCommands.execute_lint(['91', '93'], {})
            end
            assert_equal 'STDERR', stderr
          end
        end
        assert_equal 0, returned_status

        # vs-lint コメント変換により一時ファイルが使用されるため、
        # 一時ファイルの数が正しいことを確認
        temp_files = expected_command.select { it.match?(%r{/textlint_.*\.md\z}) }
        assert_equal 2, temp_files.length, '2つの一時ファイルが渡されること'
      end

      def test_numeric_only_chapter_resolution
        setup_catalog(%w[15])
        FileUtils.touch('contents/15.md')

        expected_command = nil
        fake_status = Struct.new(:success?).new(true)
        def fake_status.exitstatus
          0
        end

        returned_status = nil
        with_stubbed_textlint_available do
          Open3.stub(:capture3, ->(*args) do
            expected_command = args
            ['[]', 'STDERR', fake_status]
          end) do
            stdout, stderr = capture_io do
              returned_status = LintCommands.execute_lint(['15'], {})
            end
            assert_equal 'STDERR', stderr
          end
        end

        assert_equal 0, returned_status
        # vs-lint コメント変換により一時ファイルが使用される
        temp_files = expected_command.select { it.match?(%r{/textlint_.*\.md\z}) }
        assert_equal 1, temp_files.length, '1つの一時ファイルが渡されること'
      end

      def test_range_specification_resolution
        setup_catalog(%w[11-install 12-setup 13-build 21-customize])
        FileUtils.touch('contents/11-install.md')
        FileUtils.touch('contents/12-setup.md')
        FileUtils.touch('contents/13-build.md')
        FileUtils.touch('contents/21-customize.md')

        expected_command = nil
        fake_status = Struct.new(:success?).new(true)
        def fake_status.exitstatus
          0
        end

        returned_status = nil
        with_stubbed_textlint_available do
          Open3.stub(:capture3, ->(*args) do
            expected_command = args
            ['[]', 'STDERR', fake_status]
          end) do
            stdout, stderr = capture_io do
              returned_status = LintCommands.execute_lint(['11-13'], {})
            end
            assert_includes stdout, '💡 11-13 のうち、原稿のある 3 章（11-install, 12-setup, 13-build）を検査します'
            assert_equal 'STDERR', stderr
          end
        end
        assert_equal 0, returned_status

        # vs-lint コメント変換により一時ファイルが使用される
        # 11-13 の範囲なので3つのファイル
        temp_files = expected_command.select { it.match?(%r{/textlint_.*\.md\z}) }
        assert_equal 3, temp_files.length, '3つの一時ファイルが渡されること'
      end

      def test_mixed_target_resolution
        setup_catalog(%w[11-install 12-setup 21-customize 91-appendix-a])
        FileUtils.touch('contents/11-install.md')
        FileUtils.touch('contents/12-setup.md')
        FileUtils.touch('contents/21-customize.md')
        FileUtils.touch('contents/91-appendix-a.md')

        expected_command = nil
        fake_status = Struct.new(:success?).new(true)
        def fake_status.exitstatus
          0
        end

        returned_status = nil
        with_stubbed_textlint_available do
          Open3.stub(:capture3, ->(*args) do
            expected_command = args
            ['[]', 'STDERR', fake_status]
          end) do
            stdout, stderr = capture_io do
              returned_status = LintCommands.execute_lint(['11-install', '91', '11-12'], {})
            end
            assert_equal 'STDERR', stderr
          end
        end
        assert_equal 0, returned_status

        # vs-lint コメント変換により一時ファイルが使用される
        # 11-install, 91, 11-12(11と12) の指定
        # TokenResolver が重複を除去するかどうかに依存するため、
        # 一時ファイルが渡されていることだけを確認
        temp_files = expected_command.select { it.match?(%r{/textlint_.*\.md\z}) }
        assert temp_files.length >= 3, "少なくとも3つの一時ファイルが渡されること (実際: #{temp_files.length})"
      end

      def test_target_resolver_zero_pads_single_digit
        setup_catalog(%w[01-life])
        FileUtils.touch('contents/01-life.md')

        resolver = LintCommands::LintRunner::TargetResolver.new(['1'])
        result = resolver.resolve

        assert_equal [File.join('contents', '01-life.md')], result
      end

      def test_target_resolver_handles_descending_range
        setup_catalog(%w[03-c 04-d 05-e])
        FileUtils.touch('contents/03-c.md')
        FileUtils.touch('contents/04-d.md')
        FileUtils.touch('contents/05-e.md')

        resolver = LintCommands::LintRunner::TargetResolver.new(['5-3'])
        result = resolver.resolve

        assert_equal [
          File.join('contents', '03-c.md'),
          File.join('contents', '04-d.md'),
          File.join('contents', '05-e.md')
        ], result
      end

      def test_target_resolver_handles_comma_separated
        setup_catalog(%w[01-a 03-c 05-e])
        FileUtils.touch('contents/01-a.md')
        FileUtils.touch('contents/03-c.md')
        FileUtils.touch('contents/05-e.md')

        resolver = LintCommands::LintRunner::TargetResolver.new(['1,3,5'])
        result = resolver.resolve

        assert_equal [
          File.join('contents', '01-a.md'),
          File.join('contents', '03-c.md'),
          File.join('contents', '05-e.md')
        ], result
      end

      def test_target_resolver_warns_missing_file
        setup_catalog(%w[01-life])
        # ファイルを作成しない → missing 警告

        logged_warnings = []
        resolver = LintCommands::LintRunner::TargetResolver.new(['1'])
        Common.stub :log_warn, ->(msg) { logged_warnings << msg } do
          capture_io { resolver.resolve }
        end

        assert logged_warnings.any? { it.include?('見つかりません') },
               "missing 警告が出力されること: #{logged_warnings.inspect}"
      end

      def test_target_resolver_excludes_system_files
        setup_catalog(%w[01-life])
        FileUtils.touch('contents/01-life.md')

        # _toc はシステムファイルなので lint 対象外
        resolver = LintCommands::LintRunner::TargetResolver.new(['01-life', '_toc'])

        logged_errors = []
        result = Common.stub(:log_error, ->(_msg) { logged_errors << _msg }) do
          resolver.resolve
        end

        assert_empty logged_errors
        assert_equal [File.join('contents', '01-life.md')], result
      end

      def test_target_resolver_rejects_invalid_token
        resolver = LintCommands::LintRunner::TargetResolver.new(['foo'])

        logged_errors = []
        Common.stub :log_error, ->(msg, **) { logged_errors << msg } do
          capture_io do
            error = assert_raises(SystemExit) { resolver.resolve }
            assert_equal 1, error.status
          end
        end
        # vs build と同じ検査・同じ文面で止める（改善案 #113）
        assert logged_errors.any? { it.include?('指定した章が見つかりません: foo') },
               "章が見つからないエラーが出力されること: #{logged_errors.inspect}"
      end

      # sentence_length_max 指定時に、上限を上書きした一時 textlintrc を生成する
      # `<!-- no-lint -->` は textlint 側で効かない
      # （textlint-filter-rule-comments v1.3.0 に -next-line の実装が無い）。
      # 原稿は「一行だけ除外」を案内しているので、出力段で行ごと落として辻褄を合わせる
      def test_next_line_suppression_targets_only_the_following_line
        text = <<~MD
          # 見出し

          <!-- no-lint -->
          この行は抑止される。
          この行は抑止されない。

          <!-- no-lint -->
          ここも抑止される。
        MD

        runner = LintCommands::LintRunner.new([], {})

        assert_equal Set[4, 8], runner.send(:next_line_suppressions, text)
      end

      # prh の指摘のうち、辞書の語と空白だけ違うものは落とす。index-term-spacing が同じ箇所を
      # 指摘するので 2 度並べない（改善案 #102）。辞書に無い語の prh はそのまま残す
      def test_prh_rows_covered_by_index_term_spacing_are_dropped
        runner = LintCommands::LintRunner.new([], {})
        runner.instance_variable_set(:@dictionary_terms, ['CSS 組版'])
        result = { total: 3, fixable: 3, files: [{ path: 'a.md', rows: [
          { count: 2, label: '[prh] CSS組版 => CSS 組版', lines: [1, 2] },
          { count: 1, label: '[prh] 組み版 => 組版', lines: [3] }
        ] }] }

        runner.send(:drop_rows_covered_by_index_spacing!, result)

        assert_equal ['[prh] 組み版 => 組版'], result[:files].first[:rows].map { it[:label] }
        assert_equal 1, result[:total]
      end

      # フェンスの中のコメントは記法の例示であって指示ではない
      # （Tokenizer / ProseChecker と同じ扱い）
      def test_next_line_suppression_ignores_comments_inside_code_fences
        text = <<~MD
          ````markdown
          <!-- no-lint -->
          ````

          この行は抑止されない。
        MD

        runner = LintCommands::LintRunner.new([], {})

        assert_empty runner.send(:next_line_suppressions, text)
      end

      # 囲む形（disable / enable）は textlint 側が処理するので、こちらは拾わない
      def test_next_line_suppression_ignores_the_range_form
        text = "<!-- no-lint-start -->\n囲まれた行。\n<!-- no-lint-end -->\n"

        runner = LintCommands::LintRunner.new([], {})

        assert_empty runner.send(:next_line_suppressions, text)
      end

      # textlint のコメントフィルタは -next-line を実装していないため、--fix は
      # 著者が「ここは直すな」と書いた行をそのまま書き換えていた（実測: 丸数字を守る
      # コメントを置いた行が ① → （1） にされた）。行ごと目印へ逃がして守る
      def test_fix_pass_hides_lines_protected_by_a_next_line_comment
        Dir.mktmpdir do |dir|
          path = File.join(dir, 'chapter.md')
          tmp  = File.join(dir, 'textlint_tmp.md')
          body = "前の行です。\n<!-- no-lint -->\n①が愛器「リナ」です。\n後の行です。\n"
          File.write(path, body)
          File.write(tmp, body)

          runner = LintCommands::LintRunner.new([], {})
          spans = {}
          runner.send(:mask_hushed_lines!, path, tmp, spans)
          masked = File.read(tmp, encoding: 'UTF-8')

          refute_includes masked, '①が愛器', '守る行は textlint から隠す'
          assert_includes masked, '前の行です。', '他の行には触れない'
          assert_equal body.lines.size, masked.lines.size, '行数を変えない'
          assert_equal body, Lint::NotationGuard.restore_masked(masked, spans), '書き戻しで元へ戻る'
        end
      end

      # 守る行に数式があると、数式の目印の上から行ごと退避が重なる。復元を退避の順に行うと、
      # 数式の目印が行の退避に隠れたまま空振りし、原稿に `VSMATH0000` が残っていた（実測:
      # 「面積は $\pi r^2$ です」が「面積は VSMATH0000 です」になった）
      def test_fix_pass_restores_math_inside_a_line_protected_by_a_next_line_comment
        Dir.mktmpdir do |dir|
          path = File.join(dir, 'chapter.md')
          tmp  = File.join(dir, 'textlint_tmp.md')
          body = "<!-- no-lint -->\n面積は $\\pi r^2$ です。\n"
          File.write(path, body)
          masked, spans = Lint::NotationGuard.mask_for_fix(body)
          File.write(tmp, masked)

          runner = LintCommands::LintRunner.new([], {})
          runner.send(:mask_hushed_lines!, path, tmp, spans)
          restored = Lint::NotationGuard.restore_masked(File.read(tmp, encoding: 'UTF-8'), spans)

          assert_equal body, restored
        end
      end

      # trim_long_vowel は表示段の判定なので、--fix には効かず `ベクタ` が `ベクター` に
      # されていた。辞書から落とせば解析と修正の両方に同じように効く。
      # 落とすのは「X => Xー」の形だけで、綴りの誤りを直す項目は残す
      def test_trimmed_dictionary_drops_only_long_vowel_entries
        Dir.mktmpdir do |dir|
          File.write(File.join(dir, 'cho_on.yml'), {
            'version' => 1,
            'rules' => [
              { 'expected' => 'アクセサー', 'patterns' => ['/アクセサ(?!([ーァ-ヴ]))/'] },
              { 'expected' => 'サーバー', 'patterns' => ['サーバ'] },
              { 'expected' => 'プリフィックス', 'patterns' => ['プレフィックス'] }
            ]
          }.to_yaml)

          runner = LintCommands::LintRunner.new([], {})
          written = runner.send(:trimmed_dictionary, './cho_on.yml', dir)
          kept = YAML.safe_load_file(File.join(dir, File.basename(written)))['rules']

          assert_equal ['プリフィックス'], kept.map { it['expected'] }, '綴りの誤りを直す項目だけ残す'
          assert_match(%r{\A\./}, written, '設定と同じディレクトリを相対パスで指す')
        end
      end

      # 該当が無い辞書は写しを作らない（元のパスをそのまま読ませる）
      def test_trimmed_dictionary_returns_nil_when_nothing_to_drop
        Dir.mktmpdir do |dir|
          File.write(File.join(dir, 'idiom.yml'),
                     { 'version' => 1, 'rules' => [{ 'expected' => '汎用', 'patterns' => ['汎用的'] }] }.to_yaml)

          runner = LintCommands::LintRunner.new([], {})

          assert_nil runner.send(:trimmed_dictionary, './idiom.yml', dir)
        end
      end

      # 大文字と小文字だけを直す項目には、名前の一部（`javascript.info`）に当てない条件を書き足す。
      # 見出し語を省いた項目は、prh と同じく大小・全角へ広げてから書き足す。
      # 大小より多くを直す項目・正規表現の見出し語は触らない（改善案 #170）
      def test_trimmed_dictionary_guards_case_only_entries_against_name_parts
        Dir.mktmpdir do |dir|
          File.write(File.join(dir, 'web.yml'), {
            'version' => 1,
            'rules' => [
              { 'expected' => 'JavaScript', 'patterns' => ['Javascript', 'Java Script', 'javascript'] },
              { 'expected' => 'Markdown' },
              { 'expected' => 'UTF-16', 'patterns' => '/UTF16/i' }
            ]
          }.to_yaml)

          runner = LintCommands::LintRunner.new([], {})
          written = runner.send(:trimmed_dictionary, './web.yml', dir, long_vowel: false)
          js, md, utf = YAML.safe_load_file(File.join(dir, File.basename(written)))['rules']

          guard = ->(source) { "/(?<![A-Za-z0-9][.\\/])#{source}(?![.\\/][A-Za-z0-9])/" }
          assert_equal [guard.call('Javascript'), 'Java Script', guard.call('javascript')], js['patterns']
          assert_equal guard.call('[MmＭｍ][AaＡａ][RrＲｒ][KkＫｋ][DdＤｄ][OoＯｏ][WwＷｗ][NnＮｎ]'), md['pattern']
          assert_equal '/UTF16/i', utf['patterns']
        end
      end

      # 原稿ごとに、textlint が見る一時ファイルのパスへ紐づける
      def test_suppressed_lines_map_keys_on_the_temp_file
        Dir.mktmpdir do |dir|
          original = File.join(dir, '11-install.md')
          tmp      = File.join(dir, 'textlint_tmp.md')
          File.write(original, "<!-- no-lint -->\n抑止される行。\n")
          FileUtils.touch(tmp)

          runner = LintCommands::LintRunner.new([], {})
          map = runner.send(:suppressed_lines_map, [original], [tmp])

          assert_equal Set[2], map[File.expand_path(tmp)]
        end
      end

      # 1.0 の前の抑止コメントは、置き換え先を添えて 1 ファイル 1 件の 🟡 で知らせる。
      # コードブロックの中（記法の例示）は案内しない
      def test_should_point_retired_suppression_markers_to_their_replacements
        Dir.mktmpdir do |dir|
          path = File.join(dir, '31-lint.md')
          File.write(path, <<~MD)
            <!-- vs-lint-disable-next-line -->
            抑えていたつもりの行。
            <!-- vs-lint-disable -->
            <!-- vs-lint-enable -->

            ```markdown
            <!-- vs-lint-disable -->
            ```
          MD
          warnings = []
          runner = LintCommands::LintRunner.new([], {})

          Common.stub(:log_warn, ->(msg, detail: nil) { warnings << [msg, detail] }) do
            runner.send(:warn_retired_suppression_markers, [path])
          end

          assert_equal 1, warnings.size
          message, detail = warnings.first
          assert_includes message, '廃止した抑止コメントが 3 か所'
          assert_includes detail, 'L1: <!-- vs-lint-disable-next-line --> → <!-- no-lint -->'
          assert_includes detail, 'L3: <!-- vs-lint-disable --> → <!-- no-lint-start -->'
          assert_includes detail, 'L4: <!-- vs-lint-enable --> → <!-- no-lint-end -->'
          refute_includes detail, 'L7:'
        end
      end

      # --fix で行番号から戻せなかった textlint の記法は、廃止した vs-lint-* ではなく
      # no-lint 系へ戻す（vs-lint-* を書くと、次の lint で抑止が効かない）
      def test_should_write_textlint_markers_back_as_no_lint
        runner = LintCommands::LintRunner.new([], {})
        source = "<!-- textlint-disable-next-line -->\nA\n<!-- textlint-disable -->\nB\n<!-- textlint-enable -->\n"

        assert_equal "<!-- no-lint -->\nA\n<!-- no-lint-start -->\nB\n<!-- no-lint-end -->\n",
                     runner.send(:rewrite_textlint_to_no_lint, source)
      end

      # generate_runtime_config は、元設定と同じディレクトリに一時ファイルを作る
      # （相対パスの辞書を解決させるため）。本番は run_textlint の ensure が消すが、
      # テストはそこを通らない。消さずに Dir.mktmpdir を抜けると、後始末と Tempfile の
      # ファイナライザが同じファイルを消しにいき、まれに Errno::ENOENT で落ちる。
      # 生成したパスは @runtime_config_path に残す（生成先を確かめるテストが使う）。
      def runtime_config(base, **options)
        runner = LintCommands::LintRunner.new([], {})
        @runtime_config_path = runner.send(:generate_runtime_config, base, **options)
        YAML.safe_load_file(@runtime_config_path)
      ensure
        runner&.instance_variable_get(:@runtime_configs)&.each(&:unlink)
      end

      # 独自ルールで置き換えた textlint のルールは、著者の設定に依らず常に切る。
      # 上限（lint.sentence_length_max）は ProseChecker が book.yml から直接受け取るので、
      # 実行時 textlintrc へ書き戻すものは無い
      def test_generate_runtime_config_disables_superseded_rules
        Dir.mktmpdir do |dir|
          base = File.join(dir, '.textlintrc.yml')
          preset = { 'sentence-length' => { 'max' => 80 } }
          File.write(base, { 'rules' => { 'preset-ja-technical-writing' => preset,
                                          'prh' => { 'rulePaths' => ['./textlint_rewrite.yml'] } } }.to_yaml)

          cfg = runtime_config(base)
          assert_equal false, cfg.dig('rules', 'preset-ja-technical-writing', 'sentence-length'),
                       '著者が上限を書いていても切る（独自ルールと二重に指摘しない）'
          assert_equal false, cfg.dig('rules', 'preset-ja-technical-writing', 'ja-no-mixed-period')
          assert_includes cfg.dig('rules', 'prh', 'rulePaths'), './textlint_rewrite.yml', '既存設定を保持'
          assert_equal dir, File.dirname(@runtime_config_path), '元設定と同じディレクトリに生成（相対パス保持）'
        end
      end

      # 読点の上限は上流の max-ten を切って独自の規則で数えるが、上限は .textlintrc.yml の
      # max-ten.max から読む（31 章の説明どおりの場所）
      def test_ten_limit_is_read_from_textlintrc_and_upstream_max_ten_is_disabled
        File.write('config/.textlintrc.yml', { 'rules' => { 'preset-ja-technical-writing' => { 'max-ten' => { 'max' => 1 } } } }.to_yaml)
        File.write('contents/11-install.md', "コミットし、実行し、閉じます。\n")
        fake_status = Struct.new(:success?).new(true)
        def fake_status.exitstatus = 0

        stdout = nil
        with_stubbed_textlint_available do
          Open3.stub(:capture3, ->(*_args) { ['[]', '', fake_status] }) do
            stdout, = capture_io { LintCommands.execute_lint(['11-install']) }
          end
        end

        assert_match(/\[max-ten\] 一文の読点が 2 個あります（上限 1 個/, stdout)
        assert_equal false, runtime_config('config/.textlintrc.yml').dig('rules', 'preset-ja-technical-writing', 'max-ten'),
                     '上流の max-ten は切る（二重に指摘しない）'
      end

      # 1.0 より前の雛形は preset-japanese を併用していた。更新していないプロジェクトでも
      # 二重に指摘されないよう、同じルールを持つ両方のプリセットへ当てる
      def test_generate_runtime_config_disables_superseded_rules_in_legacy_preset
        Dir.mktmpdir do |dir|
          base = File.join(dir, '.textlintrc.yml')
          File.write(base, { 'rules' => { 'preset-ja-technical-writing' => {}, 'preset-japanese' => true } }.to_yaml)

          cfg = runtime_config(base)

          assert_equal false, cfg.dig('rules', 'preset-ja-technical-writing', 'sentence-length')
          assert_equal false, cfg.dig('rules', 'preset-japanese', 'sentence-length')
          assert_equal false, cfg.dig('rules', 'preset-japanese', 'no-kanji-lookalikes'),
                       '独自ルール kanji-lookalike と二重に指摘しない'
        end
      end

      # 設定に無いプリセットは足さない。足すと、著者が外したプリセットが丸ごと読み込まれる
      def test_generate_runtime_config_does_not_add_unconfigured_presets
        Dir.mktmpdir do |dir|
          base = File.join(dir, '.textlintrc.yml')
          File.write(base, { 'rules' => { 'preset-ja-technical-writing' => {} } }.to_yaml)

          cfg = runtime_config(base)

          refute cfg['rules'].key?('preset-japanese')
          refute cfg['rules'].key?('preset-ja-spacing')
          assert_equal false, cfg.dig('rules', 'preset-ja-technical-writing', 'sentence-length')
        end
      end

      # 雛形の .textlintrc.yml は preset-japanese を読まない（11 ルールが重複していたため）。
      # 文体の混在検出は preset-ja-technical-writing 側を自動判定にして引き継ぐ
      def test_scaffold_textlintrc_loads_each_rule_once
        cfg = YAML.safe_load_file(File.expand_path('../../../config/.textlintrc.yml', __dir__))
        rules = cfg['rules']

        refute rules.key?('preset-japanese')
        mix = rules.dig('preset-ja-technical-writing', 'no-mix-dearu-desumasu')
        assert_equal %w[preferInBody preferInHeader preferInList].to_h { [it, ''] },
                     mix.slice('preferInBody', 'preferInHeader', 'preferInList')
      end

      # book.yml の値から :off / 数値 / nil への解釈
      def test_sentence_length_max_interprets_zero_as_off
        runner = LintCommands::LintRunner.new([], {})
        original = Common::CONFIG

        # nil は「書かなかった」と同じなので既定値（ConfigKeys の 100）が入る。
        # '' は明示的な空文字なので既定値に戻らず、blank? として nil に落ちる。
        default = ConfigKeys::KEYS[%i[lint sentence_length_max]].default
        { 0 => :off, '0' => :off, 80 => 80, '80' => 80, nil => default, '' => nil }.each do |raw, expected|
          merged = Common.merge_hardcoded_defaults(lint: { sentence_length_max: raw })
          Common.install_configuration!(Common.wrap_config(merged).freeze)

          actual = runner.send(:sentence_length_max)
          # Minitest 6 は assert_equal に nil を期待させると失敗する（5 では警告どまり）。
          # 期待値の表に nil が混ざっているので、そこだけ assert_nil へ振り分ける
          if expected.nil?
            assert_nil actual, "入力 #{raw.inspect}"
          else
            assert_equal expected, actual, "入力 #{raw.inspect}"
          end
        end
      ensure
        Common.install_configuration!(original)
      end

      # 小説の組は、技術書の用語の辞書（spellcheck-tech-word）を切り、同梱のひらく漢字・閉じる漢字の
      # 辞書を prh から外す。著者の辞書は同じファイル名でも残す（novel-vertical-spec.md §10.6）
      def test_novel_ruleset_drops_tech_word_and_the_open_close_dictionary
        original = Common::CONFIG
        Dir.mktmpdir do |dir|
          base = File.join(dir, '.textlintrc.yml')
          paths = ['./textlint_rewrite.yml', './textlint_dictionaries/prh_idiom.yml',
                   './textlint_dictionaries/prh_open_close.yml', './my/prh_open_close.yml']
          File.write(base, { 'rules' => { 'spellcheck-tech-word' => true, 'prh' => { 'rulePaths' => paths } } }.to_yaml)

          # spellcheck-tech-word は vs の規則を --rulesdir で読み込むので、切るときは読み込まない
          # （上流の規則はどの組でも実行時 textlintrc から外す。v2-master-merge-spec.md §3.5）
          { 'novel' => [[], paths - ['./textlint_dictionaries/prh_open_close.yml']],
            'technical' => [['--rulesdir', LintCommands::OWN_TEXTLINT_RULES_DIR], paths] }
            .each do |ruleset, (rule_args, rule_paths)|
            Common.install_configuration!(Common.wrap_config(Common.merge_hardcoded_defaults(lint: { ruleset: })).freeze)
            cfg = runtime_config(base)
            runner = LintCommands::LintRunner.new([], {})

            refute cfg['rules'].key?('spellcheck-tech-word'), ruleset
            assert_equal rule_args, runner.stub(:config_path, base) { runner.send(:own_rule_args) }, ruleset
            assert_equal rule_paths, cfg.dig('rules', 'prh', 'rulePaths'), ruleset
          end
        end
      ensure
        Common.install_configuration!(original)
      end

      # スペース許容指定時に、preset-ja-spacing の該当ルールを設定レベルで無効化する
      def test_generate_runtime_config_allows_spacing
        Dir.mktmpdir do |dir|
          base = File.join(dir, '.textlintrc.yml')
          File.write(base, { 'rules' => { 'preset-ja-spacing' => { 'jaSpacing' => true } } }.to_yaml)

          spacing = runtime_config(base, allow_code_space: true, allow_ja_en_space: true)
                    .dig('rules', 'preset-ja-spacing')
          assert_equal false, spacing['ja-space-around-code']
          assert_equal false, spacing['ja-space-between-half-and-full-width']
          assert_equal true, spacing['jaSpacing'], '既存の設定は保持'
        end
      end

      # プリセットを `true` で有効にしている設定でも、入れ子のルールを切れる
      def test_generate_runtime_config_allows_spacing_when_preset_is_true
        Dir.mktmpdir do |dir|
          base = File.join(dir, '.textlintrc.yml')
          File.write(base, { 'rules' => { 'preset-ja-spacing' => true } }.to_yaml)

          spacing = runtime_config(base, allow_code_space: true, allow_ja_en_space: true)
                    .dig('rules', 'preset-ja-spacing')
          assert_equal false, spacing['ja-space-around-code']
          assert_equal false, spacing['ja-space-between-half-and-full-width']
        end
      end

      # 著者がプリセットごと切っている（`false` にした・行ごと消した）なら、触らない。
      # 入れ子のルールを書き込むと、textlint は rules に名前のあるプリセットを読むので、
      # 2 つを切るつもりで残る 10 ルールを点け直してしまう
      def test_generate_runtime_config_keeps_disabled_spacing_preset_off
        Dir.mktmpdir do |dir|
          base = File.join(dir, '.textlintrc.yml')
          File.write(base, { 'rules' => { 'preset-ja-spacing' => false, 'prh' => true } }.to_yaml)

          cfg = runtime_config(base, allow_code_space: true, allow_ja_en_space: true)

          assert_equal false, cfg.dig('rules', 'preset-ja-spacing'),
                       '切ってあるプリセットを書き戻して復活させない'
        end
      end

      def test_generate_runtime_config_does_not_add_absent_spacing_preset
        Dir.mktmpdir do |dir|
          base = File.join(dir, '.textlintrc.yml')
          File.write(base, { 'rules' => { 'prh' => true } }.to_yaml)

          cfg = runtime_config(base, allow_code_space: true, allow_ja_en_space: true)

          refute cfg['rules'].key?('preset-ja-spacing'),
                 '読み込んでいないプリセットに、切る対象は無い'
        end
      end

      # book.yml の disabled_rules は実行時 textlintrc でも切る。表示から落とすだけだと
      # --fix には効かず、「一つ」が「1つ」へ書き換わっていた（arabic-kanji-numbers・実測）
      def test_generate_runtime_config_disables_book_disabled_rules
        original = Common::CONFIG
        names = %w[arabic-kanji-numbers ja-spacing/ja-space-around-code spellcheck-tech-word]
        Common.install_configuration!(
          Common.wrap_config(Common.merge_hardcoded_defaults(lint: { disabled_rules: names })).freeze
        )

        Dir.mktmpdir do |dir|
          base = File.join(dir, '.textlintrc.yml')
          File.write(base, { 'rules' => { 'preset-ja-technical-writing' => { 'no-doubled-joshi' => false },
                                          'preset-ja-spacing' => true,
                                          'spellcheck-tech-word' => true } }.to_yaml)

          rules = runtime_config(base)['rules']

          assert_equal false, rules.dig('preset-ja-technical-writing', 'arabic-kanji-numbers'),
                       '短縮名は読み込んでいるプリセットで切る'
          assert_equal false, rules.dig('preset-ja-spacing', 'ja-space-around-code'), '完全名はそのプリセットで切る'
          refute rules['preset-ja-technical-writing'].key?('ja-space-around-code'), '完全名を他のプリセットへ広げない'
          refute rules.key?('spellcheck-tech-word'), '上流の spellcheck-tech-word は読み込まない（vs の規則が代わる）'
          assert_equal false, rules.dig('preset-ja-technical-writing', 'no-doubled-joshi'), '既存の設定は保持'
          refute rules.key?('preset-japanese'), '読み込んでいないプリセットは足さない'
        end
      ensure
        Common.install_configuration!(original)
      end

      # 規則の組（lint.ruleset）が切る規則は、disabled_rules と合わせて実行時 textlintrc でも切る。
      # minimal はプリセットごと切り、表記の揺れ（prh）と誤字（spellcheck-tech-word）は残す
      def test_generate_runtime_config_disables_the_rules_of_the_ruleset
        original = Common::CONFIG
        Common.install_configuration!(
          Common.wrap_config(Common.merge_hardcoded_defaults(lint: { ruleset: 'minimal',
                                                                    disabled_rules: ['spellcheck-tech-word'] })).freeze
        )

        Dir.mktmpdir do |dir|
          base = File.join(dir, '.textlintrc.yml')
          File.write(base, { 'rules' => { 'preset-ja-technical-writing' => { 'no-doubled-joshi' => false },
                                          'preset-ja-spacing' => true, 'prh' => { 'rulePaths' => [] },
                                          'spellcheck-tech-word' => true } }.to_yaml)

          rules = runtime_config(base)['rules']

          assert_equal false, rules['preset-ja-technical-writing'], '文体の規則はプリセットごと切る'
          assert_equal false, rules['preset-ja-spacing']
          assert_equal({ 'rulePaths' => [] }, rules['prh'], '表記の揺れは残す')
          refute rules.key?('spellcheck-tech-word'), '上流の規則は外す（切るかは own_rule_args が決める）'
        end
      ensure
        Common.install_configuration!(original)
      end

      # spellcheck-tech-word は vs の規則（lint/textlint_rules）を --rulesdir で読み込み、上流の規則は
      # 実行時 textlintrc から外す。--rulesdir の規則は設定の false で切れないので、
      # .textlintrc.yml か規則の組か book.yml の lint.disabled_rules で切ったときは読み込まない（改善案 #170）
      def test_should_load_own_spellcheck_rule_instead_of_upstream
        original = Common::CONFIG
        rules_dir = LintCommands::OWN_TEXTLINT_RULES_DIR
        assert_path_exists File.join(rules_dir, 'spellcheck-tech-word.js')

        Dir.mktmpdir do |dir|
          base = File.join(dir, '.textlintrc.yml')
          File.write(base, { 'rules' => { 'spellcheck-tech-word' => true } }.to_yaml)
          refute runtime_config(base)['rules'].key?('spellcheck-tech-word'), '上流の規則は読み込まない'

          own_rule_args = lambda do |textlintrc, disabled, ruleset: 'technical'|
            Common.install_configuration!(
              Common.wrap_config(Common.merge_hardcoded_defaults(lint: { ruleset:, disabled_rules: disabled })).freeze
            )
            File.write(base, textlintrc.to_yaml)
            runner = LintCommands::LintRunner.new([], {})
            runner.stub(:config_path, base) { runner.send(:own_rule_args) }
          end

          assert_equal ['--rulesdir', rules_dir], own_rule_args.call({ 'rules' => { 'spellcheck-tech-word' => true } }, [])
          assert_empty own_rule_args.call({ 'rules' => { 'spellcheck-tech-word' => false } }, [])
          assert_empty own_rule_args.call({ 'rules' => {} }, [])
          assert_empty own_rule_args.call({ 'rules' => { 'spellcheck-tech-word' => true } }, ['spellcheck-tech-word'])
          # 小説の組は技術書の用語の辞書を切る（v2-master-merge-spec.md §3.5）
          assert_empty own_rule_args.call({ 'rules' => { 'spellcheck-tech-word' => true } }, [], ruleset: 'novel')
        end
      ensure
        Common.install_configuration!(original)
      end

      # 知らない組の名前は、書ける名前を添えて止める
      def test_should_stop_with_the_valid_names_for_an_unknown_ruleset
        original = Common::CONFIG
        Common.install_configuration!(
          Common.wrap_config(Common.merge_hardcoded_defaults(lint: { ruleset: 'technicl' })).freeze
        )

        error = assert_raises(LintCommands::LintError) { LintCommands::LintRunner.new([], {}).send(:disabled_rules) }
        assert_includes error.message, 'technicl'
        assert_includes error.message, 'technical・minimal・novel'
      ensure
        Common.install_configuration!(original)
      end

      # no-mix-dearu-desumasu も vs の規則に差し替える。点け消しは spellcheck-tech-word と別々で、
      # 著者の選択肢は、選択肢を埋めた規則のファイルを作って届ける（改善案 #196）
      def test_should_load_own_no_mix_rule_with_author_options
        original = Common::CONFIG
        Dir.mktmpdir do |dir|
          base = File.join(dir, '.textlintrc.yml')
          own_rule_args = lambda do |preset, disabled = [], ruleset: 'technical'|
            Common.install_configuration!(
              Common.wrap_config(Common.merge_hardcoded_defaults(lint: { disabled_rules: disabled, ruleset: })).freeze
            )
            File.write(base, { 'rules' => { 'preset-ja-technical-writing' => preset } }.to_yaml)
            runner = LintCommands::LintRunner.new([], {})
            runner.stub(:config_path, base) { runner.send(:own_rule_args) }
          end

          assert_equal ['--rulesdir', LintCommands::NO_MIX_RULES_DIR], own_rule_args.call(true)
          assert_equal ['--rulesdir', LintCommands::NO_MIX_RULES_DIR], own_rule_args.call({ 'max-ten' => false })
          assert_empty own_rule_args.call({ 'no-mix-dearu-desumasu' => false })
          assert_empty own_rule_args.call(false)
          assert_empty own_rule_args.call(true, ['no-mix-dearu-desumasu'])
          assert_empty own_rule_args.call(true, ['ja-technical-writing/no-mix-dearu-desumasu'])
          # 規則の組がプリセットごと切るときも読み込まない（v2-master-merge-spec.md §8.14）
          assert_empty own_rule_args.call(true, ruleset: 'novel')
          assert_empty own_rule_args.call(true, ruleset: 'minimal')

          _, rules_dir = own_rule_args.call({ 'no-mix-dearu-desumasu' => { 'preferInBody' => 'である' } })
          generated = File.read(File.join(rules_dir, 'no-mix-dearu-desumasu.js'))
          assert_includes generated, '.withOptions({"preferInBody":"である"})'
          FileUtils.rm_rf(rules_dir)

          File.write(base, { 'rules' => { 'preset-ja-technical-writing' => true } }.to_yaml)
          assert_equal false, runtime_config(base).dig('rules', 'preset-ja-technical-writing', 'no-mix-dearu-desumasu'),
                       '上流の規則は切る'
        end
      ensure
        Common.install_configuration!(original)
      end

      # 上流ルールの取りこぼしは、著者の allowlist ではなく実行時 textlintrc の
      # filters.allowlist.allow で打ち消す。著者の指定は残したまま合算する
      def test_generate_runtime_config_adds_builtin_allowlist
        Dir.mktmpdir do |dir|
          base = File.join(dir, '.textlintrc.yml')
          filters = { 'allowlist' => { 'allowlistConfigPaths' => ['./textlint_allowlist.yml'],
                                       'allow' => ['既定'] } }
          File.write(base, { 'filters' => filters, 'rules' => {} }.to_yaml)

          allowlist = runtime_config(base).dig('filters', 'allowlist')

          assert_equal ['./textlint_allowlist.yml'], allowlist['allowlistConfigPaths'], '著者の指定は触らない'
          assert_includes allowlist['allow'], '既定', '著者の allow も残す'
          assert_includes allowlist['allow'], '/[0-9]+%/', '半角 % を全角へ促す上流ルールを打ち消す'
        end
      end

      # 著者が allowlist フィルタごと外していても、ツール側の打ち消しは効かせる
      def test_generate_runtime_config_creates_allowlist_filter_when_missing
        Dir.mktmpdir do |dir|
          base = File.join(dir, '.textlintrc.yml')
          File.write(base, { 'filters' => { 'comments' => true }, 'rules' => {} }.to_yaml)

          filters = runtime_config(base)['filters']

          assert_empty LintCommands::LintRunner::BUILTIN_ALLOWLIST - filters.dig('allowlist', 'allow')
          assert_equal true, filters['comments'], '既存のフィルタは保持'
        end
      end

      # trim_long_vowel が有効なときだけ、上流の「末尾に長音を足す」項目を打ち消す。
      # 以前は表示の段で落としていたため、`ディレクタ` が表示に出ないのに --fix で
      # `ディレクター` にされていた（実測）
      def test_generate_runtime_config_adds_trim_allowlist_only_when_trim_long_vowel
        original = Common::CONFIG
        trim = LintCommands::LintRunner::TRIM_LONG_VOWEL_ALLOWLIST

        { true => true, false => false }.each do |setting, expected|
          Common.install_configuration!(
            Common.wrap_config(Common.merge_hardcoded_defaults(lint: { trim_long_vowel: setting })).freeze
          )
          Dir.mktmpdir do |dir|
            base = File.join(dir, '.textlintrc.yml')
            File.write(base, { 'rules' => {} }.to_yaml)

            allow = runtime_config(base).dig('filters', 'allowlist', 'allow')

            assert_equal expected, (trim - allow).empty?, "trim_long_vowel: #{setting}"
          end
        end
      ensure
        Common.install_configuration!(original)
      end

      # trim_long_vowel が項目を落とすのは同梱の辞書だけ。著者の textlint_rewrite.yml まで落とすと、
      # 著者が意図して書いた `ユーザ => ユーザー` が黙って消え、同じ項目の敬称の検出も巻き添えになる
      def test_trim_long_vowel_dictionaries_leaves_the_author_dictionary
        Dir.mktmpdir do |dir|
          FileUtils.mkdir_p(File.join(dir, 'textlint_dictionaries'))
          long_vowel = { 'version' => 1, 'rules' => [{ 'expected' => 'サーバー', 'patterns' => ['サーバ'] }] }
          File.write(File.join(dir, 'textlint_dictionaries', 'cho_on.yml'), long_vowel.to_yaml)
          author = { 'version' => 1, 'rules' => [{ 'expected' => 'ユーザー', 'patterns' => ['/ユーザ(?!ー)/'] }] }
          File.write(File.join(dir, 'textlint_rewrite.yml'), author.to_yaml)
          rules = { 'prh' => { 'rulePaths' => ['./textlint_dictionaries/cho_on.yml', './textlint_rewrite.yml'] } }

          runner = LintCommands::LintRunner.new([], {})
          runner.send(:trim_dictionaries!, rules, dir, long_vowel: true)
          bundled, rewrite = rules.dig('prh', 'rulePaths')

          refute_equal './textlint_dictionaries/cho_on.yml', bundled, '同梱の辞書は写しへ差し替える'
          assert_equal './textlint_rewrite.yml', rewrite, '著者の辞書はそのまま読ませる'
        end
      end

      # `fix: false` の項目は指摘だけにする。--fix が「猫はいる」を「猫入る」に、「あんなに」を
      # 「あん何」に書き換えていた（改善案 #159）。修正パスの設定だけが、その項目を外した写しを読む。
      # 著者の辞書の項目にも効く（印を書いたのは著者なので）
      def test_fix_config_drops_report_only_entries_from_every_dictionary
        Dir.mktmpdir do |dir|
          FileUtils.mkdir_p(File.join(dir, 'textlint_dictionaries'))
          bundled = { 'version' => 1, 'rules' => [
            { 'expected' => '入る', 'fix' => false, 'patterns' => 'はいる' },
            { 'expected' => 'あらかじめ', 'patterns' => '予め' }
          ] }
          File.write(File.join(dir, 'textlint_dictionaries', 'open_close.yml'), bundled.to_yaml)
          author = { 'version' => 1, 'rules' => [{ 'expected' => '下さい', 'fix' => false, 'patterns' => 'ください' }] }
          File.write(File.join(dir, 'textlint_rewrite.yml'), author.to_yaml)
          base = File.join(dir, '.textlintrc.yml')
          paths = ['./textlint_dictionaries/open_close.yml', './textlint_rewrite.yml']
          File.write(base, { 'rules' => { 'prh' => { 'rulePaths' => paths } } }.to_yaml)

          runner = LintCommands::LintRunner.new([], {})
          analysis = YAML.safe_load_file(runner.send(:generate_runtime_config, base))
          fix = YAML.safe_load_file(runner.send(:generate_runtime_config, base, for_fix: true))
          read_rules = ->(path) { YAML.safe_load_file(File.expand_path(path, dir))['rules'] }
          fix_bundled, fix_author = fix.dig('rules', 'prh', 'rulePaths')

          assert_equal paths, analysis.dig('rules', 'prh', 'rulePaths'), '解析パスは辞書をそのまま読む（指摘は出す）'
          assert_equal ['あらかじめ'], read_rules.(fix_bundled).map { it['expected'] }, '同梱の辞書から印の項目を外す'
          assert_empty read_rules.(fix_author), '著者の辞書の印の項目も外す'
        ensure
          runner&.instance_variable_get(:@runtime_configs)&.each(&:unlink)
          runner&.instance_variable_get(:@trimmed_dictionaries)&.each(&:unlink)
        end
      end

      # `fix: false` の項目の指摘は、--fix を走らせても残るので「自動修正可能」に数えない。
      # 指摘の行そのものは残す。見出し語が正規表現でも、指摘された語で照らし合わせる
      def test_should_not_count_report_only_findings_as_fixable
        Dir.mktmpdir do |dir|
          FileUtils.mkdir_p(File.join(dir, 'textlint_dictionaries'))
          dictionary = { 'version' => 1, 'rules' => [
            { 'expected' => '入る', 'fix' => false, 'patterns' => 'はいる' },
            { 'expected' => '何', 'fix' => false, 'patterns' => '/(?<![んみ])なに/' }
          ] }
          File.write(File.join(dir, 'textlint_dictionaries', 'open_close.yml'), dictionary.to_yaml)
          base = File.join(dir, '.textlintrc.yml')
          File.write(base, { 'rules' => { 'prh' => { 'rulePaths' => ['./textlint_dictionaries/open_close.yml'] } } }.to_yaml)
          rows = [{ count: 2, label: '[prh] はいる => 入る', lines: [3, 5] },
                  { count: 1, label: '[prh] なに => 何', lines: [7] },
                  { count: 4, label: '[prh] 予め => あらかじめ', lines: [1, 2, 4, 6] }]
          result = { files: [{ path: '11-intro.md', rows: }], total: 7, fixable: 7 }

          runner = LintCommands::LintRunner.new([], {})
          runner.stub(:config_path, base) { runner.send(:discount_report_only_fixes!, result) }

          assert_equal 4, result[:fixable], '印の項目の 3 件を外す'
          assert_equal 7, result[:total], '指摘の件数は変えない'
          assert_equal 3, result[:files].first[:rows].size
        end
      end

      private

      def setup_project_structure
        FileUtils.mkdir_p('contents')
        FileUtils.mkdir_p('config/textlint_dictionaries')

        File.write('config/.textlintrc.yml', "rules: {}\n")
        File.write('config/textlint_allowlist.yml', "allow: []\n")
        File.write('config/textlint_rewrite.yml', "rules: []\n")
        File.write('config/catalog.yml', "CHAPTERS:\n  - 11-install\n")

        File.write('config/textlint_dictionaries/prh.yml', "version: 1\nrules: []\n")
        File.write('config/textlint_dictionaries/icsmedia.yml', "version: 1\nrules: []\n")
        File.write('config/textlint_dictionaries/js_primer.yml', "version: 1\nrules: []\n")
      end

      # テスト用 catalog.yml を指定された章リストで生成する
      def setup_catalog(chapters)
        yaml = "CHAPTERS:\n" + chapters.map { "  - #{it}" }.join("\n") + "\n"
        File.write('config/catalog.yml', yaml)
      end

      def with_stubbed_textlint_available
        runner = LintCommands::LintRunner
        original = runner.instance_method(:ensure_textlint_available!)
        runner.define_method(:ensure_textlint_available!) { nil }
        yield
      ensure
        runner.define_method(:ensure_textlint_available!) do |*args, &block|
          original.bind(self).call(*args, &block)
        end
      end
    end
  end
end
