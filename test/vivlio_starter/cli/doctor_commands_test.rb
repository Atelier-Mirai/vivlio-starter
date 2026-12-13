# frozen_string_literal: true

# ================================================================
# Test: doctor_commands_test.rb
# ================================================================
# テスト対象:
#   DoctorCommands モジュール（lib/vivlio_starter/cli/doctor.rb）
#
# 検証内容:
#   - 全ツール揃っている場合の正常終了
#   - --fix オプションでの設定ファイル診断・復元の起動
#   - macOS 環境での Homebrew インストール処理
#   - OCR ツールのプラグイン連動診断（PT-01 / PT-02）
#
# テスト環境:
#   - ホスト OS をスタブ化（darwin/linux）
#   - command_exists? をスタブ化
#   - diagnose_config_files! をスタブ化（テスト実行ディレクトリの config/ に
#     復元処理が走らないよう隔離する）
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'vivlio_starter/cli'
require 'vivlio_starter/cli/doctor'

module VivlioStarter
  module CLI
    # DoctorCommands のユニットテスト
    class DoctorCommandsTest < Minitest::Test
      # --fix のテストが、開発機の PATH にある本物の Vivliostyle の vs 別名を消さないようにする。
      # 別名を外す処理そのものは vivliostyle_vs_alias_test.rb が一時フォルダで確かめる。
      # Homebrew の formula も、開発機の記録を見ず、@installed_formulae にあるものだけを入っている扱いにする
      def run(...)
        @installed_formulae = []
        DoctorCommands.stub(:vivliostyle_vs_aliases, []) do
          DoctorCommands.stub(:brew_formula_installed?, ->(package) { @installed_formulae.include?(package) }) { super }
        end
      end

      # 前のツールの依存として入った formula は brew install しない（ghostscript が tesseract を
      # 連れてくる）。入れ直しているように見える「already installed」の警告を出さない
      def test_doctor_fix_skips_formulae_already_pulled_in_as_dependencies
        calls = []
        @installed_formulae = %w[tesseract]
        DoctorCommands.stub(:system, ->(*args) { calls << args.last }) do
          DoctorCommands.install_brew_formulae!(%w[gs tesseract])
        end

        assert_equal ["brew install ghostscript"], calls
      end

      # 接続できない先は :unreachable（閉じたポートへ接続して、オフラインと同じ失敗を起こす）
      def test_should_tell_unreachable_network_from_invalid_certificate
        assert_equal :unreachable, DoctorCommands.ssl_certificate_status('https://127.0.0.1:1/')
      end

      # オフラインでは証明書を確かめられないので、🟡 で知らせ、不足（🔴）に数えない
      def test_should_not_count_certificate_as_missing_when_offline
        warnings = []
        errors = []
        ready = Common.stub(:log_warn, ->(msg, **) { warnings << msg }) do
          Common.stub(:log_error, ->(msg, **) { errors << msg }) do
            DoctorCommands.stub(:ssl_certificate_status, :unreachable) { DoctorCommands.diagnose_ssl_certificate({}) }
          end
        end

        assert ready
        assert_empty errors
        assert_match(/ネットワークに接続できないため、確かめていません/, warnings.join)
      end

      # 証明書で検証できないときは、不足に数えて --fix の対象にする
      def test_should_count_certificate_as_missing_when_invalid
        errors = []
        ready = Common.stub(:log_error, ->(msg, **) { errors << msg }) do
          DoctorCommands.stub(:ssl_certificate_status, :invalid) { DoctorCommands.diagnose_ssl_certificate({}) }
        end

        refute ready
        assert_match(/Google Fonts 用 SSL 証明書: 未設定/, errors.join)
      end

      # すべてのツールが揃っている場合、正常終了することを確認
      def test_doctor_reports_success_when_environment_complete
        with_host_os('linux') do
          stub_logging do
            DoctorCommands.stub :diagnose_config_files!, nil do
              DoctorCommands.stub :tesseract_language_available?, true do
                DoctorCommands.stub :command_exists?, ->(_) { true } do
                  # 機能チェック（cli_tool_ok? → command_runnable?）も全て起動可能に固定する
                  DoctorCommands.stub :command_runnable?, ->(*, **) { true } do
                    DoctorCommands.stub :kindlepreviewer_functional?, true do
                      DoctorCommands.stub :waifu2x_available?, true do
                        DoctorCommands.stub :install_waifu2x_macos!, ->(*) { flunk('install_waifu2x_macos! should not be called when waifu2x is available') } do
                          capture_io { DoctorCommands.execute_doctor(options_context) }
                        end
                      end
                    end
                  end
                end
              end
            end
          end
        end
      end

      # quiet（vs new の最後の診断が内側から渡す）は、揃っているツールの ✅ を並べず、揃っていることを
      # 1 行で言う（改善案.md #87。25 行の ✅ で画面が埋まっていた）
      def test_doctor_quiet_reports_only_the_summary_when_environment_complete
        lines = []
        with_host_os('linux') do
          DoctorCommands.stub :diagnose_config_files!, nil do
            DoctorCommands.stub :tesseract_language_available?, true do
              DoctorCommands.stub :command_exists?, ->(_) { true } do
                DoctorCommands.stub :command_runnable?, ->(*, **) { true } do
                  DoctorCommands.stub :kindlepreviewer_functional?, true do
                    DoctorCommands.stub :waifu2x_available?, true do
                      Common.with_emit_sink(lines) { DoctorCommands.execute_doctor(options_context(quiet: true)) }
                    end
                  end
                end
              end
            end
          end
        end

        refute lines.any? { it.match?(/\A✅ .+: OK/) }, "個々の ✅ は出さない:\n#{lines.join("\n")}"
        assert_includes lines, '✅ 執筆に使うツールは揃っています'
      end

      # --fix 実行時に設定ファイルの診断・復元（diagnose_config_files!）が起動することを確認するテスト。
      # ※ 開発環境の Node.js やツールの有無に依存せずテストをパスさせるため、
      #    mathjax_full_available? も true にスタブ化しています。
      def test_doctor_fix_diagnoses_config_files_when_environment_complete
        with_host_os('darwin') do
          diagnose_called = false

          stub_logging do
            DoctorCommands.stub :ssl_certificate_status, :ok do
              DoctorCommands.stub :tesseract_language_available?, true do
                DoctorCommands.stub :waifu2x_available?, true do
                        DoctorCommands.stub :mathjax_full_available?, true do
                        DoctorCommands.stub :command_exists?, ->(_) { true } do
                          DoctorCommands.stub :command_runnable?, ->(*, **) { true } do
                            DoctorCommands.stub :kindlepreviewer_functional?, true do
                              DoctorCommands.stub :diagnose_config_files!, ->(_opts) { diagnose_called = true } do
                                capture_io { DoctorCommands.execute_doctor(options_context(fix: true, yes: true)) }
                              end
                            end
                          end
                        end
                      end
                end
              end
            end
          end

          assert diagnose_called, 'config files should be diagnosed when --fix succeeds without reinstall'
        end
      end

      def test_doctor_reports_missing_textlint_without_fix
        with_host_os('linux') do
          outputs = []

          # 診断の締めは log_result（❗ 不足あり）で出るため、両方のチャネルを拾う
          Common.stub :log_result, ->(message, **) { outputs << message } do
            Common.stub :log_always, ->(message) { outputs << message } do
              stub_logging_without_echo do
              DoctorCommands.stub :diagnose_config_files!, nil do
                DoctorCommands.stub :tesseract_language_available?, true do
                  DoctorCommands.stub :waifu2x_available?, true do
                    DoctorCommands.stub :command_exists?, ->(cmd) { cmd != 'textlint' } do
                      DoctorCommands.stub :command_runnable?, ->(cmd, **) { cmd != 'textlint' } do
                        DoctorCommands.execute_doctor(options_context)
                      end
                    end
                  end
                end
              end
              end
            end
          end

          assert outputs.any? { |msg| msg.include?('textlint') }
        end
      end

      def test_doctor_fix_installs_textlint_when_missing
        with_host_os('darwin') do
          system_calls = []
          npm_env = nil
          textlint_installed = false
          diagnose_called = false

          stub_logging do
            DoctorCommands.stub :ssl_certificate_status, :ok do
              DoctorCommands.stub :tesseract_language_available?, true do
                DoctorCommands.stub :waifu2x_available?, true do
                  # 存在チェック・機能チェックとも同じ述語（textlint は install 後に true）で駆動する
                  tool_present = ->(cmd, **) { cmd == 'textlint' ? textlint_installed : true }
                  DoctorCommands.stub :command_exists?, tool_present do
                   DoctorCommands.stub :command_runnable?, tool_present do
                    DoctorCommands.stub :diagnose_config_files!, ->(_opts) { diagnose_called = true } do
                      DoctorCommands.stub :system, lambda { |*args|
                        cmd = args.last # brew には環境変数（ToolUpgrader::INSTALL_ENV）が先に付く
                        system_calls << cmd
                        npm_env = args.first if cmd.start_with?('npm install')

                        case cmd
                        when /xcode-select -p/ then true
                        when /which brew/ then true
                        when /brew install/ then true
                        when /which npm/ then true
                        when /npm install -g /
                          textlint_installed = true
                          true
                        else
                          true
                        end
                      } do
                        capture_io { DoctorCommands.execute_doctor(options_context(fix: true, yes: true)) }
                      end
                    end
                   end
                  end
                end
              end
            end
          end

          npm_install_cmd = system_calls.find { |cmd| cmd.include?('npm install') && cmd.include?('-g') }
          refute_nil npm_install_cmd, 'npm install -g should be invoked'

          expected_packages = VivlioStarter::CLI::DoctorCommands::TEXTLINT_NPM_PACKAGES
          expected_packages.each do |pkg|
            assert_includes npm_install_cmd, pkg, "npm install -g command should include #{pkg}"
          end

          assert diagnose_called, 'config files should be diagnosed before tool installation'
          # npm の「新しい大版が出ています」のお知らせを出させない（改善案.md #87）
          assert_equal 'false', npm_env['npm_config_update_notifier']
        end
      end

      def test_tesseract_language_available_detects_japanese_data
        DoctorCommands.stub :command_exists?, true do
          DoctorCommands.stub :capture_command, "List of available languages in /opt/homebrew/share/tessdata/ (3):\neng\njpn\nosd\n" do
            assert_equal(true, DoctorCommands.send(:tesseract_language_available?, 'jpn'))
          end
        end
      end

      def test_doctor_fix_installs_vips_when_missing
        with_host_os('darwin') do
          system_calls = []
          vips_installed = false
          brew_env = nil

          stub_logging do
            DoctorCommands.stub :ssl_certificate_status, :ok do
              DoctorCommands.stub :tesseract_language_available?, true do
                DoctorCommands.stub :waifu2x_available?, true do
                        DoctorCommands.stub :mathjax_full_available?, true do
                        DoctorCommands.stub :diagnose_config_files!, nil do
                          # 存在・機能チェックとも同じ述語（vips は install 後に true）で駆動する
                          tool_present = ->(cmd, **) { cmd == 'vips' ? vips_installed : true }
                          DoctorCommands.stub :command_exists?, tool_present do
                           DoctorCommands.stub :command_runnable?, tool_present do
                            DoctorCommands.stub :system, lambda { |*args|
                              cmd = args.last # brew には環境変数（ToolUpgrader::INSTALL_ENV）が先に付く
                              system_calls << cmd

                              case cmd
                              when /xcode-select -p/ then true
                              when /which brew/ then true
                              when 'brew install vips'
                                vips_installed = true
                                brew_env = args.first
                                true
                              else
                                true
                              end
                            } do
                              capture_io { DoctorCommands.execute_doctor(options_context(fix: true, yes: true)) }
                            end
                           end
                          end
                        end
                  end
                end
              end
            end
          end

          assert_includes(system_calls, 'brew install vips')
          # Homebrew 7 の [y/n] を尋ね直させない（改善案.md #87）
          assert_equal '1', brew_env['HOMEBREW_NO_ASK']
        end
      end

      def test_doctor_fix_installs_tesseract_language_data_when_missing
        with_host_os('darwin') do
          system_calls = []
          tesseract_installed = false
          tesseract_lang_installed = false

          stub_logging do
            DoctorCommands.stub :ssl_certificate_status, :ok do
              DoctorCommands.stub :waifu2x_available?, true do
                      DoctorCommands.stub :mathjax_full_available?, true do
                      DoctorCommands.stub :diagnose_config_files!, nil do
                        DoctorCommands.stub :tesseract_language_available?, lambda { |language|
                          language == 'jpn' && tesseract_lang_installed
                        } do
                          # 存在・機能チェックとも同じ述語（tesseract は install 後に true）で駆動する
                          tool_present = ->(cmd, **) { cmd == 'tesseract' ? tesseract_installed : true }
                          DoctorCommands.stub :command_exists?, tool_present do
                           DoctorCommands.stub :command_runnable?, tool_present do
                            DoctorCommands.stub :system, lambda { |*args|
                              cmd = args.last # brew には環境変数（ToolUpgrader::INSTALL_ENV）が先に付く
                              system_calls << cmd

                              case cmd
                              when /xcode-select -p/ then true
                              when /which brew/ then true
                              when 'brew install tesseract'
                                tesseract_installed = true
                                true
                              when 'brew install tesseract-lang'
                                tesseract_lang_installed = true
                                true
                              else
                                true
                              end
                            } do
                              capture_io { DoctorCommands.execute_doctor(options_context(fix: true, yes: true)) }
                            end
                           end
                          end
                        end
                      end
                end
              end
            end
          end

          assert_includes(system_calls, 'brew install tesseract')
          assert_includes(system_calls, 'brew install tesseract-lang')
        end
      end


      # --fix 指定が非 macOS 環境ではインストールを試みず終了することを確認
      def test_doctor_fix_on_non_macos_aborts_install
        with_host_os('linux') do
          system_calls = []

          stub_logging do
            DoctorCommands.stub :diagnose_config_files!, nil do
              DoctorCommands.stub :command_exists?, ->(_) { false } do
                DoctorCommands.stub :command_runnable?, ->(*, **) { false } do
                  DoctorCommands.stub :waifu2x_available?, false do
                    DoctorCommands.stub :install_waifu2x_macos!, ->(*) { flunk('install_waifu2x_macos! should not be called on non-macOS') } do
                      DoctorCommands.stub :system, ->(*args) { system_calls << args.last; false } do
                        capture_io { DoctorCommands.execute_doctor(options_context(fix: true)) }
                      end
                    end
                  end
                end
              end
            end
          end

          refute system_calls.any? { |cmd| cmd.include?('brew install') }
        end
      end

      # PT-01: プラグイン未導入なら OCR ツールの不足は :error にせず 🟡 注記で案内する
      def test_should_report_ocr_tools_as_optional_note_when_plugin_absent
        with_host_os('linux') do
          errors = []
          warns = []

          # inkscape（任意ツール）は本テストの対象外。実プロセス起動に依存しないよう
          # runnable 扱いにして inkscape 由来の注記を抑止する。
          with_stubs(ocr_test_stubs(errors:, warns:, plugin_installed: false)) do
            DoctorCommands.execute_doctor(options_context)
          end

          refute errors.any? { it.include?('tesseract') || it.include?('vips') },
                 'プラグイン未導入時は OCR ツールの不足を 🔴 にしない'
          assert warns.any? { it.include?('任意ツール') },
                 'プラグイン未導入時は OCR ツールを 🟡 任意ツールとして案内する'
        end
      end

      # PT-02: プラグイン導入済みなら OCR ツールの不足は通常どおり :error として報告する
      def test_should_report_ocr_tools_as_missing_when_plugin_installed
        with_host_os('linux') do
          errors = []
          warns = []

          # inkscape（任意ツール）は本テストの対象外。実プロセス起動に依存しないよう
          # runnable 扱いにして inkscape 由来の注記を抑止する。
          with_stubs(ocr_test_stubs(errors:, warns:, plugin_installed: true)) do
            DoctorCommands.execute_doctor(options_context)
          end

          assert errors.any? { it.include?('tesseract') }, 'プラグイン導入時は tesseract の不足を 🔴 で報告する'
          assert errors.any? { it.include?('vips') }, 'プラグイン導入時は vips の不足を 🔴 で報告する'
          refute warns.any? { it.include?('任意ツール') }, 'プラグイン導入時は 🟡 任意ツール注記を出さない'
        end
      end

      # ffmpeg は原稿に動画がある本でだけ見る（video-spec.md §5.2）。動画の無い本では何も言わない。
      # ポスター画像を書いていない動画か .mp4 でない動画があれば不足に数え、どれも poster= のある .mp4 なら 🟡
      def test_should_diagnose_ffmpeg_only_for_a_book_with_videos
        results = %i[none required optional].to_h do |demand|
          errors = []
          warns = []
          with_host_os('linux') do
            with_stubs(ocr_test_stubs(errors:, warns:, plugin_installed: false) +
                       [[DoctorCommands, :ffmpeg_demand, demand], [DoctorCommands, :ffmpeg_ok?, false]]) do
              capture_io { DoctorCommands.execute_doctor(options_context) }
            end
          end
          [demand, (errors + warns).grep(/ffmpeg/)]
        end

        assert_empty results[:none], '動画の無い本では ffmpeg について何も出さない'
        assert_equal ['ffmpeg: 見つかりません（ポスター画像を書いていない動画か、.mp4 でない動画があります）'], results[:required]
        assert_equal ['ffmpeg が入っていないので、動画の符号化と、ポスター画像との縦横比を検査しません'], results[:optional]
      end
      
      # 中断ビルド等で壊れた Vivliostyle Chrome（残骸 zip・Framework 欠落）を
      # --fix で掃除し、健全な版は保持することを検証する。
      def test_doctor_repairs_broken_vivliostyle_chrome_on_fix
        Dir.mktmpdir do |home|
          chrome = File.join(home, 'browsers', 'chrome')
          healthy_fw = File.join(chrome, 'mac_arm-149', 'app', 'Frameworks',
                                 'Chrome Framework.framework', 'Versions', '149')
          FileUtils.mkdir_p(healthy_fw)
          FileUtils.touch(File.join(healthy_fw, 'Chrome Framework'))
          FileUtils.mkdir_p(File.join(chrome, 'mac_arm-146', 'app', 'MacOS')) # Framework 欠落
          FileUtils.touch(File.join(chrome, '146-chrome-mac-arm64.zip')) # 展開途中の残骸

          DoctorCommands.stub :vivliostyle_browsers_cache_dir, File.join(home, 'browsers') do
            broken = DoctorCommands.send(:broken_vivliostyle_chrome_entries)
            assert_includes broken, File.join(chrome, '146-chrome-mac-arm64.zip')
            assert_includes broken, File.join(chrome, 'mac_arm-146')
            refute_includes broken, File.join(chrome, 'mac_arm-149')

            stub_logging { DoctorCommands.send(:handle_vivliostyle_chrome, { fix: true }) }

            refute Dir.exist?(File.join(chrome, 'mac_arm-146')), '壊れた版は削除される'
            refute File.exist?(File.join(chrome, '146-chrome-mac-arm64.zip')), '残骸 zip は削除される'
            assert Dir.exist?(File.join(chrome, 'mac_arm-149')), '健全な版は保持される'
          end
        end
      end

      # --fix なしでは Chrome キャッシュを削除しない（診断のみ）。
      def test_doctor_does_not_delete_chrome_without_fix
        Dir.mktmpdir do |home|
          chrome = File.join(home, 'browsers', 'chrome')
          FileUtils.mkdir_p(chrome)
          zip = File.join(chrome, '146.zip')
          FileUtils.touch(zip)

          DoctorCommands.stub :vivliostyle_browsers_cache_dir, File.join(home, 'browsers') do
            stub_logging { DoctorCommands.send(:handle_vivliostyle_chrome, { fix: false }) }
            assert File.exist?(zip), '--fix なしでは削除しない'
          end
        end
      end

      # vs build の始めに、壊れた Chrome を自動で削除する。直近に書き込まれたもの（別の本の
      # ビルドが取得・展開している最中のもの）は削除しない
      def test_build_repairs_only_stale_broken_chrome
        Dir.mktmpdir do |home|
          chrome = File.join(home, 'browsers', 'chrome')
          FileUtils.mkdir_p(File.join(chrome, 'mac_arm-146', 'app', 'MacOS')) # Framework 欠落
          old_zip = File.join(chrome, '146-chrome-mac-arm64.zip')
          fresh_zip = File.join(chrome, '155-chrome-mac-arm64.zip')
          [old_zip, fresh_zip].each { FileUtils.touch(it) }
          long_ago = Time.now - (DoctorCommands::CHROME_DOWNLOAD_GRACE_SEC + 60)
          [old_zip, File.join(chrome, 'mac_arm-146')].each { File.utime(long_ago, long_ago, it) }

          removed = nil
          out, = capture_io do
            DoctorCommands.stub(:vivliostyle_browsers_cache_dir, File.join(home, 'browsers')) do
              removed = DoctorCommands.repair_vivliostyle_chrome!
            end
          end

          assert_match(/壊れた Vivliostyle の Chrome を削除しました/, out)
          assert_equal 2, removed
          refute File.exist?(old_zip), '古い残骸は削除する'
          refute Dir.exist?(File.join(chrome, 'mac_arm-146')), '古い壊れた版は削除する'
          assert File.exist?(fresh_zip), '取得の途中かもしれない新しいものは残す'
        end
      end

      # 壊れたものが無ければ、何も表示しない
      def test_build_stays_silent_when_chrome_is_healthy
        Dir.mktmpdir do |home|
          DoctorCommands.stub(:vivliostyle_browsers_cache_dir, File.join(home, 'browsers')) do
            out, = capture_io { assert_equal 0, DoctorCommands.repair_vivliostyle_chrome! }
            assert_empty out
          end
        end
      end

      # KPF の変換に使うのは Kindle Previewer 4 の CLI だけ。3 のアプリは更新の案内にだけ使う
      def test_should_use_only_version_four_for_kpf_conversion
        assert_includes DoctorCommands::KINDLE_PREVIEWER_APP_BIN, 'KindlePreviewer4CLI'
        refute_includes DoctorCommands::KINDLE_PREVIEWER_APP_BIN, 'Previewer 3'
      end

      # kindlepreviewer ラッパーを bin_dir に実行可能な sh シムとして作成する
      def test_create_kindlepreviewer_wrapper_writes_executable_shim
        Dir.mktmpdir do |bin_dir|
          app_bin = DoctorCommands::KINDLE_PREVIEWER_APP_BIN
          wrapper = nil
          stub_logging do
            wrapper = DoctorCommands.create_kindlepreviewer_wrapper!(app_bin, bin_dir)
          end

          assert_equal File.join(bin_dir, 'kindlepreviewer'), wrapper
          assert File.exist?(wrapper), 'ラッパーが作成されること'
          assert File.executable?(wrapper), 'ラッパーに実行権限が付くこと'
          content = File.read(wrapper)
          assert_includes content, '#!/bin/sh'
          assert_includes content, %("#{app_bin}" "$@"), 'アプリ内 CLI を引数透過で呼ぶこと'
        end
      end

      # 本が Kindle を選んでいないときは、Kindle の話をしない（vs new の診断にも出ない）。
      # 選んだ著者には、vs build・vs preflight の終わりに入れ方を知らせる（改善案.md #87）
      def test_should_stay_silent_about_kindle_when_not_requested
        [true, false].each do |is_macos|
          Common.stub :log_always, ->(msg) { flunk("Kindle を選んでいない人に言わない: #{msg}") } do
            Common.stub :log_warn, ->(msg, **) { flunk("Kindle を選んでいない人に言わない: #{msg}") } do
              DoctorCommands.report_kindle_previewer_optional(is_macos)
            end
          end
        end
      end

      # macOS で、本が Kindle を選んでいるのに入っていなければ、--fix で入れられると 🟡 で示す
      def test_should_point_to_fix_when_kindle_is_requested_on_macos
        captured = nil
        Common.stub :log_warn, ->(msg, **kw) { captured = [msg, kw[:detail].to_s] } do
          DoctorCommands.report_kindle_previewer_optional(true, kindle_wanted: true)
        end

        assert_includes captured[0], 'Kindle Previewer'
        assert_includes captured[1], 'vs doctor --fix'
      end

      # targets に kindle があるかは、その場の config/book.yml をビルドと同じ規則で読む
      # （vs new から同じプロセスで呼ばれたときも、作ったばかりの本の設定を見る）
      def test_should_read_kindle_target_from_the_book_in_the_current_directory
        Dir.mktmpdir do |dir|
          Dir.chdir(dir) do
            refute DoctorCommands.send(:kindle_target_requested?), 'プロジェクトの外では false'

            FileUtils.mkdir_p('config')
            File.write('config/book.yml', "output:\n  targets: pdf, epub, kindle\n")
            assert DoctorCommands.send(:kindle_target_requested?)

            File.write('config/book.yml', "output:\n  targets: [pdf, kindle]\n")
            assert DoctorCommands.send(:kindle_target_requested?), '配列でも読む'

            File.write('config/book.yml', "output:\n  targets: pdf\n")
            refute DoctorCommands.send(:kindle_target_requested?)
          end
        end
      end

      # Kindle Previewer は Homebrew の cask で入れ、続けて kindlepreviewer コマンドのラッパーを作る
      def test_should_install_kindle_previewer_with_homebrew_cask
        calls = []
        linked = false
        stub_logging do
          DoctorCommands.stub :system, ->(*args) { calls << args; true } do
            DoctorCommands.stub :link_kindlepreviewer_macos!, -> { linked = true } do
              DoctorCommands.send(:install_kindle_previewer_macos!)
            end
          end
        end

        env, command = calls.first
        assert_equal 'brew install --cask kindle-previewer', command
        assert_equal '1', env['HOMEBREW_NO_ASK']
        assert linked, 'アプリを入れたらラッパーを作る'
      end

      # macOS でアプリはあるがコマンドだけが無いときは、--fix でラッパーを作れることだけを示す
      def test_should_hint_fix_for_wrapper_when_app_is_installed_on_macos
        captured = nil
        Common.stub :log_warn, ->(msg, **kw) { captured = [msg, kw[:detail].to_s] } do
          DoctorCommands.report_kindle_previewer_optional(true, app_installed: true)
        end

        assert_includes captured[1], 'vs doctor --fix'
        refute_includes captured[1], DoctorCommands::KINDLE_PREVIEWER_DOWNLOAD_URL
      end

      # macOS 以外で Kindle を選んでいれば、手動セットアップ（KDP からの導入）を案内する
      def test_report_kindle_previewer_optional_hints_manual_on_non_macos
        captured = nil
        Common.stub :log_warn, ->(msg, **kw) { captured = [msg, kw[:detail].to_s] } do
          DoctorCommands.report_kindle_previewer_optional(false, kindle_wanted: true)
        end

        assert_includes captured[1], 'KDP'
        assert_includes captured[1], DoctorCommands::KINDLE_PREVIEWER_DOWNLOAD_URL
      end

      # 4 が無く、3 のアプリがあるときだけ「古い」と判定する
      def test_kindle_previewer_is_outdated_only_when_version_three_remains_without_four
        Dir.mktmpdir do |dir|
          app_3 = File.join(dir, 'Kindle Previewer 3.app')
          FileUtils.mkdir_p(app_3)

          DoctorCommands.stub :kindle_previewer_app_bin, nil do
            assert DoctorCommands.kindle_previewer_outdated?(app_3)
            refute DoctorCommands.kindle_previewer_outdated?(File.join(dir, 'none.app'))
          end
          DoctorCommands.stub :kindle_previewer_app_bin, DoctorCommands::KINDLE_PREVIEWER_APP_BIN do
            refute DoctorCommands.kindle_previewer_outdated?(app_3)
          end
        end
      end

      # 3 を呼ぶラッパーが残っていれば、--fix で 4 へ向け直す対象にする
      def test_should_detect_wrapper_still_pointing_to_version_three
        Dir.mktmpdir do |dir|
          refute DoctorCommands.kindlepreviewer_wrapper_outdated?(dir), 'ラッパーが無ければ対象外'

          wrapper = File.join(dir, 'kindlepreviewer')
          File.write(wrapper, %(#!/bin/sh\n"/Applications/Kindle Previewer 3.app/Contents/MacOS/Kindle Previewer 3" "$@"\n))
          assert DoctorCommands.kindlepreviewer_wrapper_outdated?(dir)

          File.write(wrapper, %(#!/bin/sh\n"#{DoctorCommands::KINDLE_PREVIEWER_APP_BIN}" "$@"\n))
          refute DoctorCommands.kindlepreviewer_wrapper_outdated?(dir)
        end
      end

      # 更新の案内は、コマンドと「ラッパーの張り直し」の両方を示す。
      # 4 へ上げると 3 の実行ファイルが消え、ラッパーが宙に浮くため。
      def test_report_kindle_previewer_outdated_shows_both_steps
        captured = nil
        Common.stub :log_warn, ->(msg, **kw) { captured = [msg, kw[:detail].to_s] } do
          DoctorCommands.report_kindle_previewer_outdated
        end

        assert_includes captured[0], 'Kindle Previewer 3'
        assert_includes captured[1], DoctorCommands::KINDLE_PREVIEWER_DOWNLOAD_URL
        assert_includes captured[1], 'vs doctor --fix'
      end

      # 診断の表示に版を出す（配布元の最新版より古いことに気づけるように）。
      # 版が読めなければ、「4」とだけ出す
      def test_should_show_kindle_previewer_version_in_label
        bin = '/Applications/Kindle Previewer 4.app/Contents/MacOS/KindlePreviewer4CLI'
        DoctorCommands.stub :kindle_previewer_app_bin, bin do
          DoctorCommands.stub :kindle_previewer_version, '4.0.3' do
            assert_equal 'Kindle Previewer 4.0.3', DoctorCommands.kindle_previewer_label
          end
          DoctorCommands.stub :kindle_previewer_version, nil do
            assert_equal 'Kindle Previewer 4', DoctorCommands.kindle_previewer_label
          end
        end
      end

      # Rosetta の判定が要るのは Apple Silicon の macOS だけ。
      # それ以外は x86_64 の変換自体が要らないので、常に「よし」とする。
      def test_rosetta_is_only_required_on_apple_silicon_macos
        DoctorCommands.stub :apple_silicon?, true do
          File.stub :exist?, false do
            refute DoctorCommands.rosetta_ready?(true), 'Apple Silicon の macOS では実体を見る'
          end
          File.stub :exist?, true do
            assert DoctorCommands.rosetta_ready?(true), '実体があれば導入済み'
          end
          refute_path_exists '/no/such/path' # File.stub を抜けたことの確認
          assert DoctorCommands.rosetta_ready?(false), 'macOS 以外では判定しない'
        end

        DoctorCommands.stub :apple_silicon?, false do
          File.stub :exist?, false do
            assert DoctorCommands.rosetta_ready?(true), 'Intel Mac では判定しない'
          end
        end
      end

      # Rosetta の案内は、そのまま貼れるコマンドと、入れないと何が起きるかを示す。
      def test_report_rosetta_missing_shows_the_command_and_the_symptom
        captured = nil
        Common.stub :log_warn, ->(msg, **kw) { captured = [msg, kw[:detail].to_s] } do
          DoctorCommands.report_rosetta_missing
        end

        assert_includes captured[0], 'Rosetta 2'
        assert_includes captured[1], 'softwareupdate --install-rosetta'
        assert_includes captured[1], 'bad CPU type in executable'
      end

      # inkscape が起動不能（不在・半壊ラッパー）でも、他が揃っていれば
      # 🔴 ハードエラーにせず 🟡 任意ツール注記に留め、🎉 成功で終わることを確認する
      # （カバー SVG の主経路は rsvg-convert のため inkscape は任意）。
      def test_broken_inkscape_is_optional_note_not_hard_error
        with_host_os('linux') do
          errors = []
          warns = []
          successes = []

          stubs = [
            [Common, :log_error, ->(msg, **) { errors << msg }],
            [Common, :log_warn, ->(msg, **) { warns << msg }],
            [Common, :log_always, ->(msg, **) { successes << msg }],
            # 診断の締めは log_result（✅ 問題なし）で出る
            [Common, :log_result, ->(msg, **) { successes << msg }],
            [Common, :log_info, nil],
            [DoctorCommands, :diagnose_config_files!, nil],
            [DoctorCommands, :pdf_plugin_installed?, true],
            [DoctorCommands, :tesseract_language_available?, true],
            [DoctorCommands, :waifu2x_available?, true],
            [DoctorCommands, :mathjax_full_available?, true],
            [DoctorCommands, :kindlepreviewer_functional?, true],
            # inkscape のみ起動不能、他は全て存在＋起動可能とする
            [DoctorCommands, :command_runnable?, ->(cmd, **) { cmd != 'inkscape' }],
            [DoctorCommands, :command_exists?, ->(_) { true }]
          ]
          with_stubs(stubs) { DoctorCommands.execute_doctor(options_context) }

          refute errors.any? { it.include?('inkscape') }, 'inkscape の不在を 🔴 にしない（任意ツール）'
          assert warns.any? { it.include?('inkscape') }, 'inkscape の不在は 🟡 任意ツールとして案内する'
          assert successes.any? { it.include?('すべての必要ツール') },
                 'inkscape 以外が揃っていれば診断は成功で終わる'
        end
      end

      # command_runnable? は「存在し、かつ実際に起動できる」ときだけ true を返す。
      # POSIX の true/false を実プロセスで叩き、presence だけでなく終了ステータスまで
      # 見ていることを確認する（壊れた inkscape ラッパー＝存在するが exit 126 の検出根拠）。
      def test_command_runnable_true_when_command_exits_zero
        assert DoctorCommands.command_runnable?('true'), 'exit 0 のコマンドは runnable と判定すべき'
      end

      # 存在するが非ゼロ終了するコマンド（壊れたラッパー相当）は runnable ではない
      def test_command_runnable_false_when_command_exits_nonzero
        refute DoctorCommands.command_runnable?('false'), 'exit 非0 のコマンドは runnable でないと判定すべき'
      end

      # そもそも存在しないコマンドは runnable ではない（presence チェックで弾く）
      def test_command_runnable_false_when_command_absent
        refute DoctorCommands.command_runnable?('vs-nonexistent-command-xyz'),
               '存在しないコマンドは runnable でないと判定すべき'
      end

      # --- phase: 非 macOS での --fix の案内（release-1.0-considerations.md A-2） ---
      #
      # 主対象は macOS + Homebrew だが、本体は Ruby と Node で書かれているので
      # 外部ツールさえ揃えば動く見込みがある。「対応していません」で終わらせると
      # その道を試す人が何を入れればよいか分からないので、不足分を種別ごとに示す。

      # 不足ツールを種別ごとに並べ、npm と OS のパッケージ管理を書き分ける
      def test_manual_install_plan_groups_missing_tools_by_kind
        plan = DoctorCommands.manual_install_plan(%w[vivliostyle gs qpdf])

        assert_equal ['@vivliostyle/cli'], plan[:npm]
        assert_equal %w[ghostscript qpdf], plan[:brew].sort
      end

      # 検査名とパッケージ名は 1 対 1 ではない（poppler は 3 コマンドを提供する）。
      # どれが欠けても poppler 1 件として案内する。
      def test_manual_install_plan_maps_multiple_checks_to_one_package
        %w[pdfinfo pdftoppm pdftotext].each do |check|
          assert_equal ['poppler'], DoctorCommands.manual_install_plan([check])[:brew],
                       "#{check} は poppler として案内されるべき"
        end
      end

      # パッケージ名が Symbol のもの（textlint 一式）はラベルで案内する
      def test_manual_install_plan_uses_label_for_symbolic_packages
        assert_equal ['textlint 一式'], DoctorCommands.manual_install_plan(%w[textlint])[:npm]
      end

      # 不足が無ければ空（案内するものが無い）
      def test_manual_install_plan_is_empty_when_nothing_missing
        assert_empty DoctorCommands.manual_install_plan([])
      end

      # 案内には「何を入れるか」と「入れたあと何をするか」の両方を出す。
      # 出現位置だけ示して次の一手が無いと、著者はそこで止まる。
      def test_report_manual_install_plan_shows_packages_and_next_step
        output, = capture_io { DoctorCommands.report_manual_install_plan(%w[vivliostyle gs]) }

        assert_includes output, 'macOS（Homebrew）のみ対応'
        assert_includes output, '@vivliostyle/cli'
        assert_includes output, 'ghostscript'
        assert_includes output, 'vs doctor', '再実行の案内を出す'
      end

      # 導入元を特定できない検査名だけなら、その旨を言って黙らない
      def test_report_manual_install_plan_speaks_up_when_nothing_matches
        output, = capture_io { DoctorCommands.report_manual_install_plan(%w[vs-unknown-check]) }

        assert_includes output, '特定できませんでした'
      end

      private

      # 複数の Minitest スタブをネスト（ピラミッド）にせず畳み込んで適用する。
      # specs は [receiver, method, value] の配列。value が Proc ならその戻り値、
      # それ以外は定数としてスタブされる（Minitest#stub と同じ意味）。
      # 全スタブを積んだ状態で block を実行する。
      #
      # 例:
      #   with_stubs([[Common, :log_error, ->(m, **) { errs << m }],
      #               [DoctorCommands, :command_runnable?, ->(c) { c != 'inkscape' }]]) do
      #     DoctorCommands.execute_doctor(options_context)
      #   end
      def with_stubs(specs, &block)
        return block.call if specs.empty?

        receiver, method, value = specs.first
        receiver.stub(method, value) { with_stubs(specs[1..], &block) }
      end

      def options_context(opts = {})
        { options: { fix: false, yes: false }.merge(opts) }
      end

      # OCR 任意ツール診断テスト（PT-01/PT-02）共通のスタブ一式。
      # tesseract / vips のみ不在、それ以外は存在＋起動可能。inkscape / kindlepreviewer は
      # 本テストの対象外なので常に「動作可能」扱いにして注記を抑止する。
      def ocr_test_stubs(errors:, warns:, plugin_installed:)
        # ツールの有無は「tesseract / vips だけ不可」で統一（存在チェック・機能チェック共通）。
        available = ->(cmd, **) { !%w[tesseract vips].include?(cmd) }
        [
          [Common, :log_error, ->(msg, **) { errors << msg }],
          [Common, :log_warn, ->(msg, **) { warns << msg }],
          [Common, :log_always, nil],
          [Common, :log_info, nil],
          [DoctorCommands, :diagnose_config_files!, nil],
          [DoctorCommands, :pdf_plugin_installed?, plugin_installed],
          [DoctorCommands, :tesseract_language_available?, false],
          [DoctorCommands, :waifu2x_available?, true],
          [DoctorCommands, :mathjax_full_available?, true],
          [DoctorCommands, :kindlepreviewer_functional?, true],
          [DoctorCommands, :command_runnable?, available],
          [DoctorCommands, :command_exists?, available]
        ]
      end

      # 指定した host_os を一時的に設定
      def with_host_os(value)
        original = RbConfig::CONFIG['host_os']
        RbConfig::CONFIG['host_os'] = value
        yield
      ensure
        RbConfig::CONFIG['host_os'] = original
      end

      # ログ出力を抑制
      def stub_logging
        Common.stub :log_always, nil do
          Common.stub :log_info, nil do
            Common.stub :log_warn, nil do
              Common.stub :log_error, nil do
                Common.stub :log_action, nil do
                  yield
                end
              end
            end
          end
        end
      end

      def stub_logging_without_echo
        Common.stub :log_info, nil do
          Common.stub :log_warn, nil do
            Common.stub :log_error, nil do
              Common.stub :log_action, nil do
                yield
              end
            end
          end
        end
      end

      # 成功として扱う system 呼び出し
      def command_system_success(cmd)
        case cmd
        when /which/
          true
        when /convert/ # ImageMagick 判定
          true
        else
          true
        end
      end

      # 不足を想定した system 呼び出し（--fix 非対応判定用）
      def command_system_missing(cmd)
        case cmd
        when /which/
          false
        else
          false
        end
      end
    end
  end
end
