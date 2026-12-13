# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/doctor.rb
# ================================================================
# 責務:
#   Vivlio Starter の動作に必要な外部ツールの診断と自動インストールを行う。
#   診断は「存在」だけでなく「実際に起動できるか」を --version 実起動で確認する
#   （command_runnable? / cli_tool_ok?）。これにより Homebrew cask の壊れたラッパー
#   （実体を失った .app を指し exit 126）や dylib 切れ等の「在るのに動かない」も検出する。
#   あわせて config/ 配下の設定ファイルを診断し、--fix 時は scaffold から
#   復元する（doctor-restore-and-plugin-tools-spec.md Phase 5）。
#   書籍プロジェクトの中では、本が 2.0 の vs で組める状態か（1.x の配置のままでないか・theme.name の
#   テーマがあり、契約の版が合うか）も示す（v2-migration-plan.md §5.7 の後）。
#
# 診断対象ツール:
#   - Xcode Command Line Tools (macOS): ビルドツールチェーン
#   - node: JavaScript ランタイム（Vivliostyle CLI の依存）
#   - vivliostyle: PDF 生成エンジン
#   - textlint: 文章校正ツール
#   - qpdf: PDF 分割・結合・ページ操作（11 以上必須。入稿用 PDF 導出の
#     --update-from-json / --overlay を使用する）
#   - pdfinfo / pdftoppm (poppler): PDF メタデータ取得・ページ画像化
#   - gs (Ghostscript): PDF 圧縮
#   - imagemagick: 画像変換・リサイズ・図解注釈（showcase）の元画像取り込み
#   - inkscape: ImageMagick が SVG を読む際の delegate（カバー生成の
#     ラスタライズ・フォールバック用。主経路は rsvg-convert）
#   - rsvg-convert (librsvg): EPUB 扉絵/節絵・図解注釈（showcase）の合成画像
#     ラスタライズ・カバー SVG 変換の主経路
#   - vips (libvips): 高速画像処理（Enhanced Mode の OCR 用）
#   - tesseract / tesseract-lang: OCR エンジンと日本語データ（Enhanced Mode 用）
#   - mecab: 索引機能の読み自動推測・vs furigana（振り仮名の語と読み）
#   - guesslang (@vscode/vscode-languagedetection): vs lint のコードブロックの言語推定（npm パッケージ）
#   - mathjax (mathjax-full): 数式の SVG 化（npm パッケージ）
#   - waifu2x-ncnn-vulkan: AI 画像拡大（オプション）
#   - kindlepreviewer (Kindle Previewer 4): Kindle(KPF) 変換（任意・targets: kindle 用）
#   - ffmpeg / ffprobe: 動画のポスター画像の切り出し・.mp4 への変換・検査（原稿に動画がある本だけ。video-spec.md §5.2）
#   - Google Fonts 用 SSL 証明書 (macOS): Web フォント取得
#
# 自動インストール:
#   - macOS + Homebrew 環境でのみ対応
#   - --fix オプションで不足ツールを自動インストール
#   - Node.js ツール（vivliostyle, textlint）は npm -g でインストール
#   - Kindle Previewer は、book.yml の targets に kindle があるときだけ --fix が Homebrew cask で入れる
#     （無ければ入れ方を 💡 で案内する。PDF だけの人に 490MB のアプリを入れない）
#
# 依存:
#   - Common: ログ出力
#   - Homebrew: macOS でのパッケージ管理
#   - npm: Node.js パッケージ管理
# ================================================================

require 'date'
require 'rbconfig'
require 'fileutils'
require 'net/http'
require 'uri'
require 'tempfile'
require 'digest'
require 'shellwords'
require 'open-uri'
require 'tmpdir'
require 'json'
require 'yaml'

require_relative 'guards'
require_relative 'theme'
require_relative 'v1_migration'
require_relative 'doctor/config_salvager'
require_relative 'doctor/tool_upgrader'
require_relative 'build/targets'
require_relative 'lint/code_language_guesser'
require_relative 'pre_process/video_transformer'

module VivlioStarter
  module CLI
    # 環境診断・ツールインストールコマンド
    module DoctorCommands
      module_function

      # scaffold 側 config/ への絶対パス（設定ファイル復元の供給元）
      SCAFFOLD_CONFIG_DIR = File.expand_path('../../project_scaffold/config', __dir__).freeze

      # 必須 YAML（Common::REQUIRED_YAML_FILES）以外で scaffold から復元する設定ファイル。
      # 破損判定はせず「欠落時のみ」復元する（spec §3.1）
      OPTIONAL_CONFIG_FILES = %w[textlint_allowlist.yml textlint_rewrite.yml .textlintrc.yml _README.md].freeze

      # 欠落時のみ scaffold から再帰コピーで復元する辞書ディレクトリ（中身の個別検証はしない）
      CONFIG_DIR_ENTRIES = %w[spellcheck_dictionaries textlint_dictionaries].freeze

      # Enhanced Mode（vivlio-starter-pdf）専用の OCR 系ツール。
      # プラグイン未導入時は不足してもエラー扱いせず 🟡 注記に回す（spec §5.1）。
      # poppler（pdfinfo / pdftoppm）は本体のビルドでも使うため含めない
      OCR_OPTIONAL_TOOLS = %w[tesseract tesseract-lang vips].freeze

      # Kindle Previewer 同梱の CLI（targets: kindle の KPF 変換専用の任意ツール）。
      # Build::Epub::Kpf::KINDLEPREVIEWER_COMMAND と同値だが、doctor を軽量に保つため
      # epub/kpf.rb を require せず独立に持つ。kindle を使わない利用者には不足を
      # ハードエラーにせず 🟡 注記に回す。
      KINDLEPREVIEWER_COMMAND = 'kindlepreviewer'
      # macOS の Kindle Previewer 4 のアプリ内 CLI 実行ファイル（ラッパーが呼ぶ実体）。
      # KPF の変換には、Amazon が必須としている 4 だけを使う。
      KINDLE_PREVIEWER_APP_BIN = '/Applications/Kindle Previewer 4.app/Contents/MacOS/KindlePreviewer4CLI'

      # Kindle Previewer 3 のアプリ。変換には使わず、4 への更新を案内するために存在を確かめる。
      KINDLE_PREVIEWER_3_APP = '/Applications/Kindle Previewer 3.app'

      # Kindle Previewer の配布ページ（Amazon KDP）。
      #
      # macOS 以外の人と、Kindle Previewer 3 から 4 へ上げる人に示す。macOS で targets に kindle が
      # あれば、--fix が Homebrew の cask で入れる（改善案.md #87）。cask は Amazon の配布より遅れる
      # ことがある（2026-10-13 に cask は 4.0.1、Amazon は 4.0.3）が、入れたあとはアプリに付いている
      # 更新機能が新しい版へ追随する。インストーラーは管理者のパスワードを求めるので、端末が
      # あるときだけ入れる。
      KINDLE_PREVIEWER_DOWNLOAD_URL = 'https://kdp.amazon.co.jp/ja_JP/help/topic/G202131170'

      # 不足一覧（missing）での呼び名。アプリそのものと Rosetta 2 は、コマンドの kindlepreviewer
      # （ラッパー）とは入れ方が違うので分けて積む。
      KINDLE_PREVIEWER_APP = 'kindle-previewer-app'
      KINDLE_PREVIEWER_CASK = 'kindle-previewer'
      ROSETTA = 'rosetta'
      # 動画の道具（ffmpeg と ffprobe。Homebrew の formula は ToolUpgrader::TOOLS の ffmpeg）
      FFMPEG = 'ffmpeg'

      # 壊れて見える Chrome のキャッシュでも、これより新しいものは取得・展開の途中とみなして削除しない（秒）。
      # Chrome の取得と展開は数分で終わるので、10 分あれば別の本のビルドの途中のものを消さない
      CHROME_DOWNLOAD_GRACE_SEC = 600

      # Vivliostyle CLI が要求する Node.js の下限の**予備**。
      #
      # 本来の下限は、ビルドで実際に使われる Vivliostyle の package.json（engines.node）から
      # 読む（node_requirement）。著者の Vivliostyle は `npm install -g` で最新が入り、
      # Vivlio Starter のリリースとは別に新しくなるので、固定値では追随できない。
      # これは package.json が見つからない・読めないときにだけ使う。
      # doctor_node_version_test がリポジトリの node_modules の engines と突き合わせる。
      NODE_MIN_VERSION = '22.12.0'

      # Node.js の下限と、それを求めているもの（案内に「誰の要求か」を添えるため）。
      NodeRequirement = Data.define(:min_version, :requester)

      # Rosetta 2（macOS の x86_64 変換ランタイム）の実体。
      #
      # **同じディレクトリに入る `RosettaLinux` は Linux VM 用の別物**で、これだけあっても
      # Intel のアプリは動かない。実体はこのランタイムなので、その有無で判定する。
      # 新しい Apple Silicon 機では既定で入っていないことがあり、`softwareupdate` に
      # `--install-rosetta` は残っている（実測 2026-09-22・macOS 27）。
      ROSETTA_RUNTIME = '/Library/Apple/usr/libexec/oah/libRosettaRuntime'

      # 機能チェック（--version 実起動）でのバージョン確認フラグ。既定は --version。
      # poppler 系（pdfinfo / pdftoppm / pdftotext）は --version を解さず -v が正しい
      # （実測 exit 差。--version では exit 1 になり「見つかりません」と誤報する）。
      VERSION_ARGS = { 'pdfinfo' => '-v', 'pdftoppm' => '-v', 'pdftotext' => '-v', 'ffmpeg' => '-version',
                       'ffprobe' => '-version' }.freeze

      # Enhanced Mode プラグインの gem 名（Pdf::PLUGIN_GEM_NAME と同値。
      # provider.rb は pdf/reader 等の重い require を伴うため doctor からは参照しない）
      PDF_PLUGIN_GEM_NAME = 'vivlio-starter-pdf'

      # textlint と推奨ルール一式（npm -g）。定義の正典は ToolUpgrader
      # （vs upgrade の更新と --fix のインストールで共用し、二重管理しない）
      TEXTLINT_NPM_PACKAGES = ToolUpgrader::TEXTLINT_NPM_PACKAGES

      # 環境診断を実行し、不足ツールを報告・インストールする
      #
      # @param command [Hash, Object, nil] コマンドコンテキスト
      #   - Hash: { options: { fix: true, yes: true } }
      #   - Object: #options で Hash を返すオブジェクト
      # @return [void]
      #
      # オプション:
      #   - :fix [Boolean] 不足ツールを自動インストール（macOS + Homebrew のみ）
      #   - :yes [Boolean] 確認プロンプトをスキップ
      #
      # 戻り値:
      #   - 「必要ツールがすべて揃っているか」の Boolean
      #     （vs upgrade のツール更新後の再診断が終了コード判定に使う。
      #       doctor コマンド自身は戻り値を終了コードへ反映しない）
      def execute_doctor(command = nil)
        options = extract_options(command)

        missing = []
        os = RbConfig::CONFIG['host_os']
        is_macos = os =~ /darwin/i

        Common.log_always('🔎 環境診断を開始します…')

        # --- Phase: 設定ファイル診断・復元（書籍プロジェクト内のみ）---
        diagnose_config_files!(options)
        diagnose_book_layout!(options)

        # --- Phase: 外部ツール診断 ---
        # macOS では Xcode Command Line Tools が多くのビルドツールの前提条件
        if is_macos
          clt_ok = system('xcode-select -p >/dev/null 2>&1')
          if clt_ok
            report_ok('✅ Xcode Command Line Tools: OK', options)
          else
            Common.log_error('Xcode Command Line Tools: 見つかりません')
            missing << 'xcode-command-line-tools'
          end
        end

        # コマンド存在チェック定義
        checks = {
          'node' => 'node',
          'textlint' => 'textlint',
          'vivliostyle' => 'vivliostyle',
          # VFM（Markdown → HTML 変換の中核）。Vivliostyle CLI とは別パッケージで、
          # @vivliostyle/vfm を入れないと PATH に現れない。不在だと変換のリダイレクトが
          # 0 バイトの HTML を作り、本文が空のまま本が組み上がる（Guards::VfmCheck 参照）
          'vfm' => 'vfm',
          'qpdf' => 'qpdf',
          'pdfinfo' => 'pdfinfo',
          'pdftoppm' => 'pdftoppm',
          # PDF のしおり（アウトライン）生成で本文の位置を引くのに使う。poppler の
          # 同じ formula から入るが、上 2 つだけ見て 3 つ目を見ないのは検査として片手落ち
          'pdftotext' => 'pdftotext',
          'gs' => 'gs', # Ghostscript
          'imagemagick' => nil,
          # inkscape はここには含めない。カバー SVG ラスタライズの主経路は rsvg-convert で、
          # inkscape は ImageMagick の SVG フォールバックでしか使われない任意ツールのため、
          # kindlepreviewer と同様にループ外で個別に診断する（ハードエラーにしない）。
          'vips' => 'vips',
          'tesseract' => 'tesseract',
          'tesseract-lang' => nil,
          'waifu2x' => nil,
          'mecab' => 'mecab', # 索引の読み自動推測・交ぜ書き検出の第 2 層・vs furigana
          'mathjax' => nil, # 数式の SVG 化用（mathjax-full・npm パッケージ）
          'mermaid' => nil, # ```mermaid の図化用（@mermaid-js/mermaid-cli・mmdc）
          'guesslang' => nil, # vs lint のコードブロックの言語推定用（@vscode/vscode-languagedetection）
          # EPUB 扉絵/節絵・図解注釈（showcase）の合成画像ラスタライズ用（librsvg）
          'rsvg-convert' => 'rsvg-convert'
        }

        plugin_installed = pdf_plugin_installed?
        ocr_optional_missing = []

        checks.each do |label, cmd|
          ok = case label
               when 'imagemagick'
                 cli_tool_ok?('magick') || cli_tool_ok?('convert')
               when 'tesseract-lang'
                 tesseract_language_available?('jpn')
               when 'waifu2x'
                 waifu2x_available?
               when 'mathjax'
                 mathjax_full_available?
               when 'guesslang'
                 guesslang_available?
               when 'mermaid'
                 mmdc_available?
               else
                 cli_tool_ok?(cmd)
               end

          if ok
            report_ok("✅ #{label}: OK", options)
          elsif OCR_OPTIONAL_TOOLS.include?(label) && !plugin_installed
            # Enhanced Mode 専用ツールはプラグイン未導入の利用者にとってノイズのため
            # エラーにせず、後段でまとめて 🟡 注記を出す（spec §5.1）
            ocr_optional_missing << label
          else
            Common.log_error("#{label}: 見つかりません")
            missing << label
          end
        end

        # node は「在る」だけでは足りない。古い版だと ✅ のまま vivliostyle が動かない。
        # 不足ではないので missing には積まず、ビルドも止めない（Kindle Previewer の版と同じ扱い）。
        unless missing.include?('node')
          installed_node = node_version
          requirement = node_requirement
          report_node_outdated(installed_node, requirement) if node_too_old?(installed_node, requirement)
        end

        # inkscape は任意ツール（カバー SVG ラスタライズの主経路は rsvg-convert。inkscape は
        # ImageMagick の SVG フォールバックでしか使われない）。存在＋起動可能なら ✅、
        # 壊れ/不在は --fix(macOS) で復旧を試み、それ以外は 🟡 案内（ハードエラーにしない）。
        # command_runnable? を使うのは、半壊ラッパー（在るのに exit 126）まで見抜くため。
        inkscape_ok = command_runnable?('inkscape')
        report_ok('✅ inkscape: OK', options) if inkscape_ok

        # kindlepreviewer（Kindle Previewer 4）は targets: kindle 専用の任意ツール。
        # 存在すれば ✅、無ければ後段で 🟡 案内（ハードエラーにはしない）。
        # シムだけ残って .app 本体が消えた inkscape 型の半壊を見抜くため機能チェックする。
        kindle_previewer_present = kindlepreviewer_functional?
        kindle_wanted = kindle_target_requested?
        # Kindle を選んだ本の --fix では、Rosetta 2 を案内でなく導入に回す（後段）
        install_rosetta = options[:fix] && kindle_wanted && $stdin.tty? && !rosetta_ready?(is_macos)
        if kindle_previewer_present
          report_ok("✅ kindlepreviewer (#{kindle_previewer_label}): OK", options)
          # 「在るが動かない」は ✅ の後に注記する。不足ではないので
          # missing には積まず、ビルドも止めない。
          report_rosetta_missing unless rosetta_ready?(is_macos) || install_rosetta
        end

        missing << 'ssl-certificates' if is_macos && !diagnose_ssl_certificate(options)

        # Vivliostyle の headless Chrome キャッシュの健全性（中断ビルド等で壊れた残骸を掃除）
        # ※ missing.empty? の早期 return より前に実行し、他ツールが揃っていても修復できるようにする
        handle_vivliostyle_chrome(options)
        # Vivliostyle CLI の別名 vs（Vivlio Starter の vs とぶつかる）。同じく早期 return より前に
        # 見て、ほかのツールが揃っている人（vs upgrade の再診断を含む）からも外す
        handle_vivliostyle_vs_aliases(options)

        report_ocr_optional_tools(ocr_optional_missing)
        # --fix 時は OCR ツールも従来どおり先回りインストールする（spec §5.1）
        missing.concat(ocr_optional_missing) if options[:fix]

        # kindlepreviewer が不足の場合、アプリが入っていれば --fix(macOS) で対象に積み、
        # 後段でコマンドのラッパーだけを作る。アプリが無く、本が Kindle を選んでいれば
        # （targets に kindle）、--fix が Homebrew の cask でアプリから入れる。選んでいなければ
        # 入れず、Kindle にも出すときの入れ方を案内する（改善案.md #87）。
        unless kindle_previewer_present
          app_installed = !kindle_previewer_app_bin.nil?
          if options[:fix] && is_macos && app_installed
            missing << KINDLEPREVIEWER_COMMAND
          elsif options[:fix] && is_macos && kindle_wanted && $stdin.tty?
            missing << KINDLE_PREVIEWER_APP
          elsif kindle_previewer_outdated?
            report_kindle_previewer_outdated
          else
            report_kindle_previewer_optional(is_macos, app_installed:, kindle_wanted:)
          end
        end
        # Kindle Previewer の変換部分は Intel 版なので、Kindle を選んだ Apple シリコンの Mac には
        # Rosetta 2 も要る。--fix なら入れる（パスワードを尋ねるので端末があるときだけ）
        missing << ROSETTA if install_rosetta

        # inkscape も同方式（任意ツール）。--fix(macOS) なら復旧を試み、それ以外は 🟡 案内。
        unless inkscape_ok
          if options[:fix] && is_macos
            missing << 'inkscape'
          else
            report_inkscape_optional(is_macos)
          end
        end

        # ffmpeg（動画）は、原稿に動画がある本でだけ見る（video-spec.md §5.2）。動画の無い本では何も出さず、
        # --fix も入れない（Homebrew の ffmpeg は依存が多い）。ポスター画像を書いていない動画か .mp4 でない動画が
        # あれば、無いと組めないので不足に数える。どれも poster= のある .mp4 なら、検査を飛ばすことを 🟡 で示す
        video_demand = ffmpeg_demand
        unless video_demand == :none
          if ffmpeg_ok?
            report_ok('✅ ffmpeg: OK', options)
          elsif video_demand == :required
            Common.log_error('ffmpeg: 見つかりません（ポスター画像を書いていない動画か、.mp4 でない動画があります）')
            missing << FFMPEG
          elsif options[:fix] && is_macos
            missing << FFMPEG
          else
            Common.log_warn('ffmpeg が入っていないので、動画の符号化と、ポスター画像との縦横比を検査しません',
                            detail: '→ vs doctor --fix で入れてください')
          end
        end
        
        os_family = detect_os_family(os)
        waifu2x_install_root = nil
        if options[:fix] && missing.include?('waifu2x')
          if os_family != :macos
            Common.log_warn('waifu2x の自動インストールは現在 macOS のみ対応しています。Linux / Windows では手動セットアップを行ってください。')
          elsif install_waifu2x_macos! do |paths|
                  waifu2x_install_root = paths[:install]
                end
            missing.delete('waifu2x') if waifu2x_available?
          else
            Common.log_warn('waifu2x の自動インストールに失敗しました。手動セットアップを確認してください。')
          end
        end

        if missing.empty?
          # quiet（vs new から）は個々の ✅ を出していないので、揃っていることを 1 行で言う
          Common.log_result(options[:quiet] ? '執筆に使うツールは揃っています' : 'すべての必要ツールが見つかりました',
                            status: :success)
          return true
        end

        # 「不足あり」も結末なので log_result で締める（❗ = 実行は成立したが要対応）
        Common.log_result("不足しているツール: #{describe_missing(missing).join(', ')}（#{missing.size} 件）",
                          status: :warning)

        unless options[:fix]
          Common.log_always('ヒント: macOS の場合は `vs doctor --fix` で自動修正を試行できます')
          if missing.include?('xcode-command-line-tools')
            Common.log_always('  Xcode Command Line Tools は手動でも `xcode-select --install` で導入できます')
          end
          return false
        end

        # --fix: 自動インストール試行
        unless is_macos
          report_manual_install_plan(missing)
          return false
        end

        # 先に CLT を処理（GUI 承認が必要）
        if missing.include?('xcode-command-line-tools')
          proceed = options[:yes]
          if !proceed && $stdin.tty?
            proceed = Common.confirm?('Xcode Command Line Tools をインストールしますか？')
          end
          if proceed
            Common.log_always('Xcode Command Line Tools のインストーラを起動します…')
            system('xcode-select --install >/dev/null 2>&1 || true')
            # ポーリングで最大 5 分間待機（5 秒間隔）
            waited = 0
            until system('xcode-select -p >/dev/null 2>&1') || waited >= 300
              sleep 5
              waited += 5
            end
            if system('xcode-select -p >/dev/null 2>&1')
              Common.log_always('✅ Xcode Command Line Tools が確認できました')
              missing.delete('xcode-command-line-tools')
            else
              Common.log_warn('インストールの確認ができませんでした。インストーラ完了後に再実行してください。')
            end
          else
            Common.log_always('Xcode Command Line Tools の自動インストールをスキップします。必要に応じて `xcode-select --install` を実行してください。')
          end
        end

        unless command_exists?('brew')
          Common.log_always('Homebrew が見つかりません。自動インストールを試みます。')
          proceed = options[:yes]
          if !proceed && $stdin.tty?
            proceed = Common.confirm?('Homebrew をインストールしますか？')
          end
          if proceed
            begin
              # 公式インストーラ実行（要ネットワーク）
              cmd = '/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'
              system(cmd)
            rescue StandardError => e
              Common.log_warn("Homebrew のインストールでエラー: #{e}")
            end
            # PATH 調整（Apple Silicon / Intel を想定）
            brew_bins = ['/opt/homebrew/bin', '/usr/local/bin']
            brew_bin = brew_bins.find { |p| File.exist?(File.join(p, 'brew')) }
            ENV['PATH'] = [brew_bin, ENV.fetch('PATH', nil)].compact.join(':') if brew_bin
          else
            Common.log_always('Homebrew をインストールしないため、自動インストール処理を中止します。手動で https://brew.sh/ を参照してください。')
            return false
          end
          unless command_exists?('brew')
            Common.log_always('Homebrew コマンドが見つかりませんでした。シェルの再起動や PATH 設定を確認してください。')
            return false
          end
        end

        Common.log_always('🛠 不足しているツールをインストールします…')
        begin
          # Node.js。npm で入れるツール（vivliostyle・textlint など）の前提なので最初に入れる。
          # 版を固定せず最新の node を入れる——Vivliostyle CLI は Node 22.12 以上を要求し、
          # 以前優先していた node@20 はこれを満たさないうえ、Homebrew で無効化される。
          if missing.include?('node')
            Common.log_always('node をインストールします…')
            ok = system(ToolUpgrader::INSTALL_ENV, 'brew install node')
            Common.log_always('node の Homebrew インストールに失敗しました。手動インストールをご検討ください。') unless ok
          end

          # qpdf / poppler(pdfinfo, pdftoppm) / ghostscript / imagemagick / librsvg /
          # vips / tesseract(+lang) / mecab(+ipadic)。
          install_brew_formulae!(missing)

          # Inkscape（任意・カバー SVG フォールバック用）。半壊 cask も復旧できるよう force 対応。
          install_inkscape_macos! if missing.include?('inkscape')

          # mathjax-full（数式の SVG 化用・npm パッケージ）
          if missing.include?('mathjax')
            if command_exists?('npm')
              Common.log_always('数式の SVG 化用 mathjax-full をインストールします…')
              system(ToolUpgrader::INSTALL_ENV, 'npm install --loglevel=error -g mathjax-full')
            else
              Common.log_always('npm が見つかりません。node のインストール後に `npm install -g mathjax-full` を実行してください。')
            end
          end

          # @mermaid-js/mermaid-cli（```mermaid の図化用・mmdc・npm パッケージ）
          if missing.include?('mermaid')
            if command_exists?('npm')
              Common.log_always('mermaid の図化用 @mermaid-js/mermaid-cli をインストールします…')
              system(ToolUpgrader::INSTALL_ENV, 'npm install --loglevel=error -g @mermaid-js/mermaid-cli')
            else
              Common.log_always('npm が見つかりません。node のインストール後に `npm install -g @mermaid-js/mermaid-cli` を実行してください。')
            end
          end

          # Guesslang（vs lint のコードブロックの言語推定用・npm パッケージ）
          if missing.include?('guesslang')
            if command_exists?('npm')
              Common.log_always('コードブロックの言語推定用 Guesslang（@vscode/vscode-languagedetection）をインストールします…')
              system(ToolUpgrader::INSTALL_ENV, "npm install --loglevel=error -g #{Lint::CodeLanguageGuesser::PACKAGE}")
            else
              Common.log_always('npm が見つかりません。node のインストール後に ' \
                                "`npm install -g #{Lint::CodeLanguageGuesser::PACKAGE}` を実行してください。")
            end
          end

          # Kindle Previewer: targets に kindle があればアプリから入れ、CLI を呼ぶラッパーを作る
          install_kindle_previewer_macos! if missing.include?(KINDLE_PREVIEWER_APP)
          link_kindlepreviewer_macos! if missing.include?(KINDLEPREVIEWER_COMMAND)
          install_rosetta_macos! if missing.include?(ROSETTA)

          install_ssl_certificates! if missing.include?('ssl-certificates')
        rescue StandardError => e
          Common.log_warn("brew 実行でエラー: #{e}")
        end

        # Vivliostyle CLI / VFM（npm -g）。VFM は CLI に同梱されないため別に入れる
        begin
          if missing.include?('vivliostyle')
            if command_exists?('npm')
              Common.log_always('Vivliostyle CLI(@vivliostyle/cli) をグローバルインストールします…')
              system(ToolUpgrader::INSTALL_ENV, 'npm install --loglevel=error -g @vivliostyle/cli')
              # 入れると別名の vs も作られるので、すぐ外す（診断の段はもう過ぎている）
              remove_vivliostyle_vs_aliases!
            else
              Common.log_always('npm が見つかりません。node のインストール後に `npm install -g @vivliostyle/cli` を実行してください。')
            end
          end

          if missing.include?('vfm')
            if command_exists?('npm')
              Common.log_always('VFM(@vivliostyle/vfm) をグローバルインストールします…')
              system(ToolUpgrader::INSTALL_ENV, 'npm install --loglevel=error -g @vivliostyle/vfm')
            else
              Common.log_always('npm が見つかりません。node のインストール後に `npm install -g @vivliostyle/vfm` を実行してください。')
            end
          end
        rescue StandardError => e
          Common.log_warn("npm 実行でエラー: #{e}")
        end

        # textlint と推奨ルール
        begin
          if missing.include?('textlint')
            if command_exists?('npm')
              Common.log_always('textlint と推奨 Textlint ルールをグローバルインストールします…')
              packages = TEXTLINT_NPM_PACKAGES.map { |pkg| Shellwords.escape(pkg) }.join(' ')
              system(ToolUpgrader::INSTALL_ENV, "npm install --loglevel=error -g #{packages}")
            else
              Common.log_always('npm が見つかりません。node のインストール後に `npm install -g textlint textlint-rule-preset-ja-technical-writing ...` を実行してください。')
            end
          end
        rescue StandardError => e
          Common.log_warn("npm 実行でエラー: #{e}")
        end

        # 再診断
        Common.log_always('🔁 インストール後の再診断…')
        still_missing = []
        checks.each do |label, cmd|
          ok = case label
               when 'imagemagick'
                 cli_tool_ok?('magick') || cli_tool_ok?('convert')
               when 'tesseract-lang'
                 tesseract_language_available?('jpn')
               when 'waifu2x'
                 waifu2x_available? || (waifu2x_install_root && waifu2x_present_at?(waifu2x_install_root, os_family))
               when 'mathjax'
                 mathjax_full_available?
               when 'guesslang'
                 guesslang_available?
               when 'mermaid'
                 mmdc_available?
               else
                 cli_tool_ok?(cmd)
               end
          still_missing << label unless ok
        end
        still_missing << FFMPEG if missing.include?(FFMPEG) && !ffmpeg_ok?
        still_missing << 'ssl-certificates' if is_macos && ssl_certificate_status == :invalid
        # プラグイン未導入の利用者には OCR ツールの不足を ❗ として残さない（spec §5.1）
        still_missing.reject! { OCR_OPTIONAL_TOOLS.include?(it) } unless plugin_installed

        # inkscape は任意ツール。--fix で導入を試みてもなお壊れている場合はハード ❗ ではなく
        # 🟡 で補足する（主経路は rsvg-convert なのでカバー生成自体は可能）。
        if missing.include?('inkscape') && !command_runnable?('inkscape')
          report_inkscape_optional(is_macos, install_failed: true)
        end

        if still_missing.empty?
          Common.log_always('✅ すべてのツールがインストールされました')
          true
        else
          Common.log_always("❗ まだ見つからないツールがあります: #{describe_missing(still_missing).join(', ')}。手動でのセットアップをご確認ください。")
          false
        end
      end
      module_function :execute_doctor

      # 非 macOS で `--fix` が呼ばれたときの案内。
      #
      # **自動導入は行わないが、突き放さない。** 主対象は macOS + Homebrew だが、
      # 本体は Ruby と Node で書かれているので、外部ツールさえ揃えば動く見込みがある。
      # 「対応していません」で終わらせると、その道を試す人が何を入れればよいか
      # 分からない——不足しているものを種別ごとに並べ、手動導入の道しるべにする。
      #
      # パッケージ名の正典は ToolUpgrader::TOOLS であり、ここでは持たない
      # （二重管理にすると、片方だけ更新されて案内が実態とずれる）。
      #
      # @param missing [Array<String>] 不足している検査名
      def report_manual_install_plan(missing)
        Common.log_always('自動インストールは macOS（Homebrew）のみ対応です。')
        Common.log_always('  Linux / Windows は未検証ですが、下記を手動で導入すれば動作する見込みです。')

        plan = manual_install_plan(missing)
        if plan.empty?
          Common.log_always('  （不足しているツールの導入元が特定できませんでした）')
          return false
        end

        plan.each do |kind, packages|
          Common.log_always("  #{MANUAL_INSTALL_LABELS.fetch(kind, kind.to_s)}: #{packages.join(' ')}")
        end
        Common.log_always('  導入後に `vs doctor` を再実行すると、揃ったかどうかを確認できます。')
        false
      end

      # 手動導入の案内で使う種別名。npm と gem はどの環境でも同じコマンドで入るが、
      # brew / cask は環境ごとに置き換えが要るので、そのことが分かる書き方にする。
      MANUAL_INSTALL_LABELS = {
        npm: 'npm install -g',
        gem: 'gem install',
        brew: 'パッケージ管理（apt / dnf / winget など）',
        cask: 'アプリケーション（各配布元から）',
        manual: '手動導入'
      }.freeze

      # 不足している検査名から、種別ごとのパッケージ名を組み立てる。
      # @return [Hash<Symbol, Array<String>>]
      def manual_install_plan(missing)
        DoctorCommands::ToolUpgrader::TOOLS.each_with_object({}) do |tool, plan|
          next unless tool.checks.any? { missing.include?(it) }

          name = tool.package.is_a?(Symbol) ? tool.label : tool.package
          (plan[tool.kind] ||= []) << name
        end.transform_values(&:uniq)
      end

      module_function :report_manual_install_plan, :manual_install_plan

      def extract_options(command_or_ctx)
        source =
          if command_or_ctx.nil?
            {}
          elsif command_or_ctx.is_a?(Hash)
            command_or_ctx[:options] || command_or_ctx
          elsif command_or_ctx.respond_to?(:options)
            command_or_ctx.options || {}
          else
            command_or_ctx
          end

        symbolize_option_keys(source || {})
      end
      module_function :extract_options

      def symbolize_option_keys(hash)
        return {} unless hash.respond_to?(:each_with_object)

        hash.each_with_object({}) do |(key, value), result|
          sym_key = key.is_a?(String) ? key.to_sym : key
          result[sym_key || key] = value
        end
      end
      module_function :symbolize_option_keys
    end
  end
end

module VivlioStarter
  module CLI
    module DoctorCommands
      module_function

      # 証明書を確かめるために接続する先（Google Fonts の CSS）
      GOOGLE_FONTS_PROBE_URL = 'https://fonts.googleapis.com/css2?family=Roboto&display=swap'

      # 別の Ruby で接続する（--fix が SSL_CERT_FILE を設定した後の再診断にも、その値が効く）。
      # 終了コード 2 は「接続そのものができない」。証明書の誤りや HTTP のエラーは 1 になる
      SSL_PROBE_SCRIPT = <<~'RUBY'
        require 'open-uri'
        begin
          URI.open(ARGV.fetch(0), open_timeout: 10, read_timeout: 10) { exit(it.status.first == '200' ? 0 : 1) }
        rescue OpenSSL::SSL::SSLError
          exit(1)
        rescue SocketError, SystemCallError, Timeout::Error
          exit(2)
        end
      RUBY

      # Google Fonts へ HTTPS で接続できるか。
      #
      # オフラインのときは :unreachable として、証明書の不足と分ける。分けないと、ネットワークが
      # 無いだけで 🔴 の不足に数え、--fix が openssl@3 と ca-certificates を入れ直そうとする。
      # @return [Symbol] :ok / :invalid（証明書で検証できない）/ :unreachable（接続できない）
      def ssl_certificate_status(url = GOOGLE_FONTS_PROBE_URL)
        system('ruby', '-e', SSL_PROBE_SCRIPT, url, out: File::NULL, err: File::NULL)
        case $?&.exitstatus
        in 0 then :ok
        in 2 then :unreachable
        else :invalid
        end
      rescue StandardError
        :invalid
      end

      # 証明書の行を出し、不足でなければ true。接続できないときは確かめられないので、不足に数えない
      def diagnose_ssl_certificate(options)
        case ssl_certificate_status
        in :ok
          report_ok('✅ Google Fonts 用 SSL 証明書: OK', options)
          true
        in :unreachable
          Common.log_warn('Google Fonts 用 SSL 証明書: ネットワークに接続できないため、確かめていません',
                          detail: 'ネットワークに接続してから vs doctor を実行してください')
          true
        in :invalid
          Common.log_error('Google Fonts 用 SSL 証明書: 未設定 (Google Fonts のダウンロードに必要)')
          false
        end
      end

      def install_ssl_certificates!
        Common.log_always('Google Fonts 用に ca-certificates / openssl@3 を設定します…')
        system('brew update >/dev/null 2>&1')
        system(ToolUpgrader::INSTALL_ENV, 'brew install openssl@3') unless system('brew list --versions openssl@3 >/dev/null 2>&1')
        system(ToolUpgrader::INSTALL_ENV, 'brew reinstall ca-certificates')

        openssl_prefix = capture_command('brew --prefix openssl@3').strip
        if openssl_prefix.empty?
          openssl_prefix = File.join(capture_command('brew --prefix').strip, 'opt',
                                     'openssl@3')
        end

        cert_file = File.join(openssl_prefix, 'etc', 'openssl@3', 'cert.pem')
        cert_dir  = File.join(openssl_prefix, 'etc', 'openssl@3', 'certs')

        if File.file?(cert_file)
          ENV['SSL_CERT_FILE'] = cert_file
          ENV['SSL_CERT_DIR'] = cert_dir if Dir.exist?(cert_dir)

          persist_env('SSL_CERT_FILE', cert_file)
          persist_env('SSL_CERT_DIR', cert_dir) if Dir.exist?(cert_dir)

          Common.log_always("✅ SSL_CERT_FILE を #{cert_file} に設定しました")
          Common.log_always("✅ SSL_CERT_DIR を #{cert_dir} に設定しました") if Dir.exist?(cert_dir)
        else
          Common.log_warn("証明書ファイルが見つかりませんでした。#{openssl_prefix} に openssl@3 が存在するか確認してください。")
        end
      end

      def capture_command(cmd)
        `#{cmd}`
      rescue StandardError
        ''
      end

      def persist_env(key, value)
        return if value.nil? || value.empty?

        line = %(export #{key}="#{value}")
        profiles = %w[~/.zshrc ~/.bash_profile ~/.bashrc]
        profiles.each do |path|
          expanded = File.expand_path(path)
          begin
            if File.exist?(expanded)
              next if File.read(expanded, encoding: 'utf-8').include?(line)

              File.open(expanded, 'a', encoding: 'utf-8') do |f|
                f.puts unless File.read(expanded, encoding: 'utf-8').end_with?("\n")
                f.puts(line)
              end
            else
              FileUtils.mkdir_p(File.dirname(expanded))
              File.write(expanded, "#{line}\n", mode: 'a', encoding: 'utf-8')
            end
          rescue StandardError => e
            Common.log_warn("環境変数 #{key} の永続化に失敗しました (#{expanded}): #{e.class}: #{e.message}")
          end
        end
      end

      # ============================================================
      # 設定ファイルの診断・復元（spec §3 機能 A / §3D 機能 D）
      # ============================================================
      # 旧 copy_textlint_* 群はここへ統合した（scaffold ルート直下を参照して
      # いたため実際には何もコピーされない不具合も同時に解消）。

      # config/ 配下を診断し、--fix 時は scaffold から復元する。
      # 無関係なディレクトリに config/ を生成しないため、書籍プロジェクトの
      # 痕跡（config/ または vivliostyle.config.js）が無い場所では何もしない。
      def diagnose_config_files!(options)
        return unless book_project_dir?

        # --- Phase: 検出 ---
        # 必須 YAML は破損（YAML 解析不能）まで判定し、その他は欠落のみを見る
        broken = {}
        Common::REQUIRED_YAML_FILES.each do |path|
          case Guards::ConfigValidityCheck.diagnose(path)
          in [:ok, _] then next
          in [:missing, _]
            broken[path] = :missing
            Common.log_error("設定ファイルが見つかりません: #{path}")
          in [:corrupt, detail]
            broken[path] = :corrupt
            Common.log_error("設定ファイルが不正です: #{path}（YAML 解析に失敗）", detail:)
          end
        end

        missing_files = missing_optional_config_files
        missing_dirs = missing_config_dirs
        missing_files.each { Common.log_warn("設定ファイルが見つかりません: config/#{it}") }
        missing_dirs.each  { Common.log_warn("設定ディレクトリが見つかりません: config/#{it}/") }

        if broken.empty? && missing_files.empty? && missing_dirs.empty?
          report_ok('✅ config/ 設定ファイル: OK', options)
          return
        end

        unless options[:fix]
          Common.log_always('        修復するには vs doctor --fix を実行してください（破損ファイルはバックアップを取得します）')
          return
        end

        return unless confirm_config_restore?(options)

        # --- Phase: 復元 ---
        FileUtils.mkdir_p(Common::CONFIG_DIR)
        broken.each { |path, status| restore_required_yaml!(path, corrupt: status == :corrupt) }
        missing_files.each { restore_scaffold_file!(it) }
        missing_dirs.each  { restore_scaffold_dir!(it) }
      rescue StandardError => e
        Common.log_warn("設定ファイルの診断・復元に失敗しました: #{e.class}: #{e.message}")
      end

      # 本が 2.0 の vs で組める状態かを示す（v2-migration-plan.md §5.7 の後）。どれも止めずに示す。
      #   - 1.x の配置のまま: vs build などが 🔴 で止めるのと同じ判定・同じ文面を 🟡 で
      #   - theme.name のテーマが本の themes/ に無い・契約の版や requires_vs: が合わない: vs build が
      #     🔴 で止める誤り（Theme.resolve が上げる Theme::Error）を 🟡 で
      # 1.x の配置の本は themes/ を持たないので、テーマの誤りは重ねて出さない
      def diagnose_book_layout!(options)
        return unless File.file?(File.join(Common::CONFIG_DIR, 'book.yml'))

        if V1Migration.legacy?
          message, detail = V1Migration.unmigrated_notice
          Common.log_warn(message, detail:)
          return
        end

        # 判型が決まらない本（vs build などは 🔴 で止まる）。doctor は止めずに同じ文面を 🟡 で示す
        message, detail = Common.page_size_notice
        Common.log_warn(message, detail:) if message

        name = book_theme_name
        Theme.resolve(name, root: Dir.pwd)
        report_ok("✅ テーマ #{name}: OK", options)
      rescue Theme::Error => e
        Common.log_warn(e.message, detail: e.detail)
      end

      # book.yml の theme.name（書いていなければ既定）。doctor は設定の読み込みに依らず動くので、
      # Common::CONFIG ではなくファイルを直に読む
      def book_theme_name
        book = YAML.safe_load_file(File.join(Common::CONFIG_DIR, 'book.yml'), permitted_classes: [Date, Time], aliases: true)
        theme = book['theme'] if book.is_a?(Hash)
        name = (theme['name'] if theme.is_a?(Hash)).to_s.strip
        name.empty? ? Theme::DEFAULT_NAME : name
      rescue StandardError
        Theme::DEFAULT_NAME
      end

      # 書籍プロジェクトの中かどうか（復元対象の config/ か、プロジェクトの
      # 目印である vivliostyle.config.js があれば対象とみなす）
      def book_project_dir? = Dir.exist?(Common::CONFIG_DIR)

      def missing_optional_config_files
        OPTIONAL_CONFIG_FILES.reject { File.file?(File.join(Common::CONFIG_DIR, it)) }
                             .select { File.file?(File.join(SCAFFOLD_CONFIG_DIR, it)) }
      end

      def missing_config_dirs
        CONFIG_DIR_ENTRIES.reject { Dir.exist?(File.join(Common::CONFIG_DIR, it)) }
                          .select { Dir.exist?(File.join(SCAFFOLD_CONFIG_DIR, it)) }
      end

      # 復元の最終確認。--yes または非対話（パイプ実行・CI）では自動で進める。
      # 破損ファイルは必ず .bak へ退避するため、非対話でも非破壊（spec §3.2）
      def confirm_config_restore?(options)
        return true if options[:yes] || !$stdin.tty?

        return true if Common.confirm?('設定ファイルを初期状態から復元しますか？（破損ファイルはバックアップを取得します）')

        Common.log_always('設定ファイルの復元をスキップしました。')
        false
      end

      # 必須 YAML 1 件を復元する。破損時は必ず .bak へ退避した上で（spec §3.2）、
      # サルベージ（機能 D）→ 失敗なら素の scaffold 復元の順で試みる。
      def restore_required_yaml!(path, corrupt:)
        scaffold_path = File.join(SCAFFOLD_CONFIG_DIR, File.basename(path))
        return Common.log_warn("scaffold に同名ファイルがないため復元できません: #{path}") unless File.file?(scaffold_path)

        backup_path = nil
        salvaged = nil
        if corrupt
          corrupt_content = File.read(path, encoding: 'utf-8')
          backup_path = backup_corrupt_file!(path)
          # サルベージは best-effort。失敗は握りつぶして素の scaffold 復元へ進む（spec §3D.1）
          salvaged = begin
            ConfigSalvager.salvage(path, corrupt_content, scaffold_path)
          rescue StandardError => e
            Common.log_debug("サルベージに失敗したため初期状態から復元します: #{e.class}: #{e.message}")
            nil
          end
        end

        if salvaged
          File.write(path, salvaged.content, encoding: 'utf-8')
          Common.log_always("✅ #{salvaged.summary}")
          salvaged.notes.each { Common.log_always("        #{it}") }
        else
          # book.yml はテンプレートのため、素の復元でもプレースホルダを既定値へ展開する
          content = if File.basename(path) == 'book.yml'
                      ConfigSalvager.render_book_yml(scaffold_path)
                    else
                      File.read(scaffold_path, encoding: 'utf-8')
                    end
          File.write(path, content, encoding: 'utf-8')
          Common.log_always("✅ #{path} を初期状態から復元しました")
        end
        Common.log_always("        以前の設定は #{backup_path} から書き戻せます") if backup_path
      end

      # 破損ファイルを <path>.bak.<timestamp> へ退避する（機能 A の安全規約）
      def backup_corrupt_file!(path)
        backup_path = "#{path}.bak.#{Time.now.strftime('%Y%m%d_%H%M%S')}"
        FileUtils.mv(path, backup_path)
        Common.log_always("        破損したファイルを #{backup_path} へ退避しました")
        backup_path
      end

      def restore_scaffold_file!(basename)
        FileUtils.cp(File.join(SCAFFOLD_CONFIG_DIR, basename), File.join(Common::CONFIG_DIR, basename))
        Common.log_always("✅ config/#{basename} を初期状態から復元しました")
      end

      def restore_scaffold_dir!(basename)
        FileUtils.cp_r(File.join(SCAFFOLD_CONFIG_DIR, basename), File.join(Common::CONFIG_DIR, basename))
        Common.log_always("✅ config/#{basename}/ を初期状態から復元しました")
      end

      # ============================================================
      # プラグイン外部ツールの診断統合（spec §5 機能 C）
      # ============================================================

      # Enhanced Mode プラグインの導入有無（OCR ツールの診断ラベル出し分け用）。
      # provider.rb と異なり require はせず、インストール済み gemspec の有無のみを見る
      # （doctor は判定だけが目的で、プラグイン本体や HexaPDF のロードは不要なため）
      def pdf_plugin_installed?
        Gem.path.any? { Dir.glob(File.join(it, 'specifications', "#{PDF_PLUGIN_GEM_NAME}-*.gemspec")).any? }
      rescue StandardError
        false
      end

      # プラグイン未導入時の OCR ツール案内（不足でもエラー扱いにしない / spec §5.2）
      def report_ocr_optional_tools(labels)
        return if labels.empty?

        lines = []
        lines << '- tesseract / tesseract-lang（OCR エンジン）' if labels.intersect?(%w[tesseract tesseract-lang])
        lines << '- vips（画像処理）' if labels.include?('vips')
        lines << "gem install #{PDF_PLUGIN_GEM_NAME} 後、vs doctor --fix でまとめて導入できます"
        Common.log_warn('任意ツール（pdf:read Enhanced Mode 用・vivlio-starter-pdf 利用時に必要）:',
                        detail: lines.join("\n"))
      end

      # kindlepreviewer 未導入時の案内（targets: kindle の KPF 変換時のみ必要・不足はエラーにしない）。
      #
      # 本が Kindle を選んでいなければ何も言わない。vs new で Kindle の話をされても著者の体験が
      # 悪くなるだけだった（改善案.md #87・ユーザーの指摘）。Kindle を選んだ著者には、vs build・
      # vs preflight の終わりに Build::KindlePreviewerNotice が入れ方を知らせる。
      # 選んでいれば 🟡 で、macOS なら --fix で入れられることを、ほかの OS なら配布ページを示す。
      # アプリが入っていてコマンドだけが無い macOS では、--fix でラッパーを作れることを示す。
      def report_kindle_previewer_optional(is_macos, app_installed: false, kindle_wanted: false)
        if is_macos && app_installed
          Common.log_warn('kindlepreviewer コマンドの作成または更新が必要です（Kindle Previewer はインストール済みです）',
                          detail: 'vs doctor --fix で実行できます')
        elsif kindle_wanted && is_macos
          Common.log_warn('Kindle Previewer が入っていません（output.targets に kindle があります）',
                          detail: 'vs doctor --fix で入れられます（管理者のパスワードを尋ねられます）')
        elsif kindle_wanted
          Common.log_warn('Kindle Previewer が入っていません（output.targets に kindle があります）',
                          detail: "Amazon KDP の配布ページから入れ、kindlepreviewer コマンドに PATH を通してください: #{KINDLE_PREVIEWER_DOWNLOAD_URL}")
        end
      end

      # 本の設定で Kindle を選んでいるか（output.targets に kindle）。ビルドと同じ Build::Targets で判じる。
      # vs new から同じプロセスで呼ばれたときは Common::CONFIG がプロジェクトを作る前の設定のままなので、
      # その場の config/book.yml を読み直す。プロジェクトの外や、読めないときは false。
      def kindle_target_requested?
        path = File.join('config', 'book.yml')
        return false unless File.file?(path)

        config = YAML.load_file(path, aliases: true, symbolize_names: true)
        config.is_a?(Hash) && Build::Targets.resolve(config).kindle
      rescue StandardError
        false
      end

      # Kindle Previewer を Homebrew の cask で入れ、kindlepreviewer コマンドのラッパーを作る。
      # cask は Amazon の配布より遅れることがあるが、入れたあとはアプリの更新機能が追随する。
      def install_kindle_previewer_macos!
        Common.log_always('Kindle Previewer をインストールします（output.targets に kindle があるため・Homebrew cask）…')
        unless system(ToolUpgrader::INSTALL_ENV, "brew install --cask #{KINDLE_PREVIEWER_CASK}")
          Common.log_warn('Kindle Previewer を入れられませんでした',
                          detail: "brew install --cask #{KINDLE_PREVIEWER_CASK} を実行してから、vs doctor --fix を実行してください")
          return false
        end

        link_kindlepreviewer_macos!
      end

      # Rosetta 2 を入れる。管理者のパスワードを尋ねるので、端末があるときだけ呼ばれる。
      def install_rosetta_macos!
        Common.log_always('Rosetta 2 をインストールします（Kindle Previewer の変換に要ります・パスワードを尋ねられます）…')
        return true if system('sudo', 'softwareupdate', '--install-rosetta', '--agree-to-license')

        report_rosetta_missing
        false
      end

      # Kindle Previewer 3 だけがあるとき、4 への更新を促す。3 では KPF に変換しない。
      #
      # Amazon が必須としているのも、読者が入手できるのも 4 である。加えて **4 は SVG の
      # 扱いが変わっており、3 で KPF になっていた本が 4 では Enhanced Typesetting を
      # 失う**（`kindle-css-compatibility-notes.md` §5.5）。手元と読者で版が違うと、
      # 確かめたはずのものが確かめられていないことになる。
      #
      # 更新するとラッパーの向き先（3 の実行ファイル）が消えるため、`--fix` の再実行も
      # 併せて案内する。
      def report_kindle_previewer_outdated
        Common.log_warn(
          'Kindle Previewer 3 がインストールされています。Kindle Previewer 4 が必要です',
          detail: "→ Amazon KDP の配布ページからインストールしてください: #{KINDLE_PREVIEWER_DOWNLOAD_URL}\n" \
                  "  更新後に vs doctor --fix を実行してください" \
                  "（kindlepreviewer コマンドを 4 へ向け直します）。"
        )
      end

      # Apple Silicon で Rosetta 2 が無ければ導入を促す。
      #
      # **Kindle Previewer は外側だけが Apple Silicon 対応で、変換の実体は Intel のまま
      # である**（4.0.1 の実測: バンドル内の実行ファイル 122 本のうち 114 本が x86_64 専用。
      # `Server_KRF4`・同梱 JRE・`kindlegen`・`phantomjs` がここに含まれる）。Rosetta が
      # 無いと `bad CPU type in executable` で KPF 変換だけが落ちる。
      #
      # 導入は管理者のパスワードを尋ねるので、`--fix` が入れるのは、Kindle を選んだ本で端末があるときだけ。
      def report_rosetta_missing
        Common.log_warn(
          'Rosetta 2 が入っていません（Kindle Previewer の変換部分は Intel 版のままです）',
          detail: "→ sudo softwareupdate --install-rosetta --agree-to-license\n" \
                  '  入れないと KPF 変換が `bad CPU type in executable` で失敗します。'
        )
      end

      # inkscape 不在/破損時の 🟡 案内（任意ツール）。
      # カバー SVG のラスタライズ主経路は rsvg-convert なので、無くてもカバー生成は通る。
      # 半壊 cask（記録は在るのに app 本体が消え、ラッパーが exit 126）の復旧には
      # 通常の brew install ではなく --force 再インストールが要る点を明示する。
      #
      # @param is_macos [Boolean]
      # @param install_failed [Boolean] --fix で導入を試みた後の案内か（見出しを変える）
      def report_inkscape_optional(is_macos, install_failed: false)
        heading = if install_failed
                    '任意ツール inkscape の導入に失敗しました（主経路は rsvg-convert なのでカバー生成は可能）:'
                  else
                    '任意ツール inkscape（ImageMagick の SVG フォールバック用・主経路は rsvg-convert）:'
                  end
        detail = if is_macos
                   "macOS では次で導入/復旧できます:\n" \
                     '  brew reinstall --cask --force inkscape   # 半壊 cask（app 本体欠落）の復旧\n' \
                     '  brew install --cask inkscape             # 未導入からの新規インストール'
                 else
                   'https://inkscape.org/ から導入し、inkscape に PATH を通してください。'
                 end
        Common.log_warn(heading, detail:)
      end

      # inkscape を macOS へ導入/復旧する（任意ツール）。
      # 通常の `brew install --cask inkscape` を先に試し、失敗（半壊 cask のアップグレード扱いで
      # purge に失敗する等）した場合は `brew reinstall --cask --force inkscape` で復旧する。
      #
      # @return [Boolean] 導入/復旧に成功したか
      def install_inkscape_macos!
        unless command_exists?('brew')
          Common.log_warn('Homebrew が見つからないため inkscape を導入できません。')
          return false
        end

        Common.log_always('Inkscape を導入します（Homebrew cask）…')
        return true if system(ToolUpgrader::INSTALL_ENV, 'brew install --cask inkscape')

        # 半壊 cask（記録は在るのに /Applications/Inkscape.app が無い等）は通常インストールが
        # アップグレード扱いになり purge に失敗する。--force 再インストールで上書き復旧する。
        Common.log_warn('通常インストールに失敗しました。壊れた cask を --force で再インストールします…')
        system(ToolUpgrader::INSTALL_ENV, 'brew reinstall --cask --force inkscape')
      end

      # 入っている Kindle Previewer のアプリ内 CLI を呼ぶ kindlepreviewer コマンドを、
      # Homebrew の bin へ作る（アプリ単体では CLI が PATH に乗らないため）。
      # アプリ本体は入れない——配布元から入れてもらう（KINDLE_PREVIEWER_DOWNLOAD_URL）。
      def link_kindlepreviewer_macos!
        app_bin = kindle_previewer_app_bin
        unless app_bin
          Common.log_warn("Kindle Previewer の実行ファイルが見つかりません: #{KINDLE_PREVIEWER_APP_BIN}")
          return false
        end

        bin_dir = homebrew_bin_dir
        unless bin_dir
          Common.log_warn('Homebrew の bin ディレクトリを特定できず、kindlepreviewer ラッパーを作成できません。')
          return false
        end

        !create_kindlepreviewer_wrapper!(app_bin, bin_dir).nil?
      end

      # アプリ内 CLI（app_bin）を引数透過で呼ぶ kindlepreviewer ラッパーを bin_dir に作成する。
      # 既存の手動セットアップと同形の sh ラッパーを生成し、実行権限を付与する。
      # @return [String, nil] 作成したラッパーのパス（失敗時 nil）
      def create_kindlepreviewer_wrapper!(app_bin, bin_dir)
        wrapper = File.join(bin_dir, 'kindlepreviewer')
        File.write(wrapper, %(#!/bin/sh\n"#{app_bin}" "$@"\n))
        FileUtils.chmod('+x', wrapper)
        Common.log_always("kindlepreviewer ラッパーを作成しました: #{wrapper}")
        wrapper
      rescue StandardError => e
        Common.log_warn("kindlepreviewer ラッパー作成に失敗: #{e}")
        nil
      end

      # Homebrew の bin ディレクトリ（PATH 上）を返す。特定できなければ nil。
      def homebrew_bin_dir
        prefix = `brew --prefix 2>/dev/null`.strip
        return nil if prefix.empty?

        bin = File.join(prefix, 'bin')
        Dir.exist?(bin) ? bin : nil
      end

      # 原稿が ffmpeg をどれだけ要るか（PreProcessCommands::VideoTransformer.ffmpeg_demand）。本の外では :none
      def ffmpeg_demand
        return :none unless book_project_dir?

        texts = Dir.glob(File.join(Common::CONTENTS_DIR, '*.md')).map { File.read(it, encoding: 'utf-8') }
        PreProcessCommands::VideoTransformer.ffmpeg_demand(texts)
      rescue StandardError
        :none
      end

      # ffmpeg と ffprobe（同じ formula に入る）の両方が起動できるか
      def ffmpeg_ok? = cli_tool_ok?('ffmpeg') && cli_tool_ok?('ffprobe')

      # 不足しているツールの表示名マッピングを返します。
      # ※ img2pdfは依存排除されたため削除されています。
      def describe_missing(keys)
        return [] unless keys

        label_map = {
          'xcode-command-line-tools' => 'Xcode Command Line Tools',
          'node' => 'node',
          'vivliostyle' => 'Vivliostyle CLI',
          'vfm' => 'VFM (@vivliostyle/vfm)',
          'textlint' => 'textlint',
          'qpdf' => 'qpdf',
          'pdfinfo' => 'pdfinfo (poppler)',
          'pdftoppm' => 'pdftoppm (poppler)',
          'pdftotext' => 'pdftotext (poppler)',
          'gs' => 'Ghostscript',
          'imagemagick' => 'ImageMagick',
          'inkscape' => 'Inkscape',
          'vips' => 'vips (libvips)',
          'tesseract' => 'Tesseract OCR',
          'tesseract-lang' => 'Tesseract 日本語学習データ',
          'waifu2x' => 'waifu2x-ncnn-vulkan',
          'ssl-certificates' => 'Google Fonts 用 SSL 証明書',
          'mecab' => 'MeCab (索引の読み推測・交ぜ書き検出・vs furigana 用)',
          'mathjax' => '数式SVG化 (mathjax-full)',
          'mermaid' => 'mermaid 図化 (mmdc・@mermaid-js/mermaid-cli)',
          'guesslang' => 'Guesslang (vs lint のコードブロックの言語推定・@vscode/vscode-languagedetection)',
          'kindlepreviewer' => 'Kindle Previewer (kindlepreviewer・targets: kindle 用)',
          KINDLE_PREVIEWER_APP => 'Kindle Previewer（targets: kindle）',
          ROSETTA => 'Rosetta 2（Kindle Previewer の変換用）',
          FFMPEG => 'ffmpeg（動画のポスター画像と .mp4 への変換）'
        }
        keys.uniq.map { |key| label_map[key] || key }
      end

      # 探し方は Common に 1 つだけある。ここに名前を残すのは、テストが診断の各経路を
      # DoctorCommands.stub :command_exists? で差し替えるため。
      def command_exists?(cmd) = Common.external_command_available?(cmd)

      # 足りないツールの formula を入れる。formula 名の正典は ToolUpgrader::TOOLS（vs upgrade と
      # 共用し、二重管理しない）。前のツールの依存として入ったものは飛ばす（ghostscript は
      # tesseract に依存する）。入っている formula を brew install すると「already installed」の
      # 警告と `brew reinstall` の案内が出て、入れ直しているように読まれた（改善案.md #87）
      def install_brew_formulae!(missing)
        ToolUpgrader.brew_install_packages(missing).each do |package|
          next if brew_formula_installed?(package)

          system(ToolUpgrader::INSTALL_ENV, "brew install #{package}")
        end
      end

      # Homebrew の formula が入っているか（コマンドの有無でなく、Homebrew の記録で見る）
      def brew_formula_installed?(package)
        Kernel.system('brew', 'list', '--formula', '--versions', package, out: File::NULL, err: File::NULL)
      end

      # コマンドが存在し、かつ実際に起動できるかを検証する。
      # presence チェック（command_exists?）は「ファイルが在り実行ビットが立つ」だけを見るため、
      # Homebrew cask のラッパーが削除済みアプリ本体を exec する等の「在るのに動かない」壊れ方を
      # 見抜けない（例: /opt/homebrew/bin/inkscape が欠落した Inkscape.app を指し exit 126）。
      # version_arg の実起動で終了ステータスまで確認し、壊れたラッパーを MISSING として扱う。
      def command_runnable?(cmd, version_arg: '--version')
        return false unless command_exists?(cmd)

        require 'open3'
        _out, _err, status = Open3.capture3(cmd, version_arg)
        status.success?
      rescue StandardError
        false
      end

      # CLI ツールが存在し、かつ実際に起動できるか（--version 実起動で確認）。
      # ツールごとの正しいバージョン確認フラグ（VERSION_ARGS）を使う。
      # これにより「バイナリは在るが dylib 切れ/ダングリング symlink で起動失敗」も
      # 「見つかりません」として拾える（presence だけの command_exists? では素通りしていた）。
      def cli_tool_ok?(cmd) = command_runnable?(cmd, version_arg: VERSION_ARGS.fetch(cmd, '--version'))

      # kindlepreviewer（Kindle Previewer）が実際に使えるかを機能チェックする。
      # kindlepreviewer は GUI アプリ（.app）を呼ぶラッパーシムなので、inkscape 同様
      # 「シムだけ残って .app 本体が消えた」半壊がある。--version は GUI を起動しかねないため
      # 実起動はせず、シムの存在に加えてシムが呼ぶ .app 実体の存在まで確認する。
      def kindlepreviewer_functional?
        return false unless command_exists?(KINDLEPREVIEWER_COMMAND)

        !kindle_previewer_app_bin.nil? && !kindlepreviewer_wrapper_outdated?
      end

      # kindlepreviewer ラッパーが Kindle Previewer 3 を呼ぶままか。4 へ更新した Mac では、
      # ラッパーの向き先だけが 3 のまま残るので、--fix で作り直す対象にする。
      def kindlepreviewer_wrapper_outdated?(search_path = ENV.fetch('PATH', ''))
        wrapper = search_path.split(File::PATH_SEPARATOR)
                             .map { File.join(it, KINDLEPREVIEWER_COMMAND) }
                             .find { File.file?(it) }
        !wrapper.nil? && File.binread(wrapper, 1024).include?('Previewer 3'.b)
      end

      # 導入済みの Kindle Previewer を人が読む名前で返す（診断表示用）。
      # 版まで出すのは、配布元の最新版より古いことに著者が気づけるようにするため
      # （Homebrew の cask から入れた 4.0.1 が、Amazon の 4.0.3 より古いままだった）。
      def kindle_previewer_label
        bin = kindle_previewer_app_bin
        return 'Kindle Previewer' unless bin

        "Kindle Previewer #{kindle_previewer_version(bin) || 4}"
      end

      # アプリの Info.plist から版（`4.0.3` など）を読む。読めなければ nil。
      def kindle_previewer_version(app_bin)
        require 'open3'
        plist = File.join(app_bin[/\A.*?\.app/], 'Contents', 'Info.plist')
        out, status = Open3.capture2('plutil', '-extract', 'CFBundleShortVersionString', 'raw', '-o', '-', plist)
        status.success? && !out.strip.empty? ? out.strip : nil
      rescue StandardError
        nil
      end

      # 導入済みの Kindle Previewer 4 の実行ファイルを返す。無ければ nil。
      def kindle_previewer_app_bin = File.exist?(KINDLE_PREVIEWER_APP_BIN) ? KINDLE_PREVIEWER_APP_BIN : nil

      # 導入済みの Node.js の版。`node --version` の `v26.9.0` から取り出す。取れなければ nil。
      def node_version
        require 'open3'
        out, status = Open3.capture2('node', '--version')
        return nil unless status.success?

        text = out.strip.delete_prefix('v')
        Gem::Version.correct?(text) ? Gem::Version.new(text) : nil
      rescue StandardError
        nil
      end

      # ビルドで実際に使われる Vivliostyle が求める Node.js の下限。
      #
      # engines.node が `>=22.12.0` の形なら、その値を使う。package.json が見つからない、
      # または書式が想定外（`^20 || >=22` のような範囲）なら、予備の NODE_MIN_VERSION に戻る。
      # @return [NodeRequirement]
      def node_requirement
        fallback = NodeRequirement.new(min_version: Gem::Version.new(NODE_MIN_VERSION), requester: 'Vivliostyle')
        path = vivliostyle_package_json
        return fallback unless path

        package = JSON.parse(File.read(path, encoding: 'utf-8'))
        minimum = package.dig('engines', 'node').to_s[/\A>=\s*(\d+(?:\.\d+){0,2})\s*\z/, 1]
        return fallback unless minimum

        NodeRequirement.new(min_version: Gem::Version.new(minimum),
                            requester: "Vivliostyle CLI #{package['version']}".strip)
      rescue StandardError
        fallback
      end

      # ビルドで実際に使われる Vivliostyle CLI の package.json。探す順はビルドの
      # `npx vivliostyle` と同じで、プロジェクトの node_modules が先、無ければ PATH 上の
      # `vivliostyle` の実体から親をたどる（グローバル導入なら実体は
      # `<npm root -g>/@vivliostyle/cli/dist/cli.js`）。見つからなければ nil。
      def vivliostyle_package_json
        local = File.join('node_modules', '@vivliostyle', 'cli', 'package.json')
        return local if File.file?(local)

        bin = ENV.fetch('PATH', '').split(File::PATH_SEPARATOR)
                 .map { File.join(it, 'vivliostyle') }
                 .find { File.file?(it) && File.executable?(it) }
        return nil unless bin

        dir = File.dirname(File.realpath(bin))
        until dir == File.dirname(dir)
          candidate = File.join(dir, 'package.json')
          return candidate if File.file?(candidate) && JSON.parse(File.read(candidate))['name'] == '@vivliostyle/cli'

          dir = File.dirname(dir)
        end
        nil
      rescue StandardError
        nil
      end

      # 下限より古いか。版が分からないときは言い立てない（false）。
      def node_too_old?(version, requirement) = !version.nil? && version < requirement.min_version

      # 古い Node.js の更新を案内する。**`--fix` でも自動では更新しない。** --fix は不足しているツールを
      # インストールするもので、更新は vs upgrade の役割である。vs upgrade は Homebrew の Node.js を
      # Vivliostyle CLI と一緒に更新するので、brew upgrade node だけを示すより版が食い違わない。
      def report_node_outdated(version, requirement)
        minimum = requirement.min_version
        Common.log_warn(
          "Node.js #{version} は #{requirement.requester} の要求を満たしません（#{minimum} 以上が必要です）",
          detail: "→ vs upgrade\n" \
                  "  Homebrew 以外（nvm など）でインストールした場合は、そのツールで #{minimum} 以上へ更新してください。"
        )
      end

      # Kindle Previewer 3 だけがあるか（4 がインストールされていない）。
      def kindle_previewer_outdated?(app_3 = KINDLE_PREVIEWER_3_APP)
        kindle_previewer_app_bin.nil? && File.exist?(app_3)
      end

      # Apple Silicon で Rosetta 2 が使えるか。Intel Mac と非 macOS では常に true
      # （そもそも x86_64 の変換が要らない）。
      def rosetta_ready?(is_macos)
        return true unless is_macos && apple_silicon?

        File.exist?(ROSETTA_RUNTIME)
      end

      # Ruby 自身が Rosetta 下で動いていれば host_cpu は x86_64 になるが、
      # その場合 Rosetta は当然入っているので、判定を飛ばして差し支えない。
      def apple_silicon? = RbConfig::CONFIG['host_cpu'].to_s.start_with?('arm')

      # Vivliostyle が PDF レンダリングに使う headless Chrome のキャッシュを点検し、
      # 中断したダウンロード/展開で壊れた残骸があれば（--fix 時に）掃除する。
      # ビルドを Ctrl+C で中断すると不完全な Chrome が残り、起動失敗 →「PDFの生成に失敗」
      # （本文欠落）になるため、著者がキャッシュを手で消さずに済むよう doctor が面倒を見る。
      # 掃除後は次回ビルドで自動的に正しい Chrome が再取得される。
      def handle_vivliostyle_chrome(options)
        broken = broken_vivliostyle_chrome_entries
        if broken.empty?
          Common.log_info('Vivliostyle の Chrome キャッシュは正常です')
          return
        end

        if options[:fix]
          broken.each { |path| FileUtils.rm_rf(path) }
          Common.log_success(
            "不完全な Vivliostyle Chrome を削除しました（次回ビルド時に自動再取得されます・#{broken.size}件）"
          )
        else
          Common.log_warn(
            'Vivliostyle の Chrome が不完全です（ビルド中断などで破損）。`vs doctor --fix` で修復できます。'
          )
        end
      end

      # 揃っているツールの ✅ 行。quiet（vs new の最後の診断が内側から渡す。コマンドの
      # オプションには出さない）では出さない——25 行の ✅ が並び、作ったばかりの著者が読む
      # 必要の無い行で画面が埋まっていた（改善案.md #87）。🔴・🟡 と最後の結果は出す。
      def report_ok(message, options)
        Common.log_always(message) unless options[:quiet]
      end

      # Vivliostyle CLI は 3.0.0 から、`vivliostyle` の別名として `vs` も入れる（package.json の
      # bin にだけあり、説明書きには無い）。Vivlio Starter の vs と同じ名前なので、PATH の順番や
      # zsh が覚えたコマンドの場所しだいでこちらが動き、`vs build` が Vivliostyle の
      # 「No input is set」で落ちる。何も入っていない Mac で、gem install → vs new → vs build を
      # 1 つのウィンドウで打つと起きた（改善案.md #87）。Vivliostyle は `vivliostyle` で使えるので、
      # 別名だけを外す。--fix でないときは知らせるに留める。
      def handle_vivliostyle_vs_aliases(options)
        aliases = vivliostyle_vs_aliases
        return if aliases.empty?

        if options[:fix]
          remove_vivliostyle_vs_aliases!(aliases)
        else
          Common.log_warn('Vivliostyle CLI の別名 vs が、Vivlio Starter の vs とぶつかります',
                          detail: 'vs doctor --fix で外せます（Vivliostyle は vivliostyle で使えます）')
        end
      end

      # PATH 上の `vs` のうち、Vivliostyle CLI を指すリンク。Vivlio Starter の vs（rbenv の shim や
      # gem の bin）はリンクでないか、別の場所を指すので含まない。
      # @return [Array<String>]
      def vivliostyle_vs_aliases
        ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).uniq
           .map { File.join(it, 'vs') }
           .select { vivliostyle_vs_alias?(it) }
      end

      def vivliostyle_vs_alias?(path)
        File.symlink?(path) && File.realpath(path).include?("#{File::SEPARATOR}@vivliostyle#{File::SEPARATOR}cli#{File::SEPARATOR}")
      rescue SystemCallError
        false
      end

      # 別名を外したことは、Vivliostyle の vs を使っていた人のために必ず知らせる。
      # 外したあとは、そのシェルが覚えていた場所が無くなるので、zsh は PATH を探し直して
      # Vivlio Starter の vs を見つける（rehash は要らない）。
      def remove_vivliostyle_vs_aliases!(aliases = vivliostyle_vs_aliases)
        aliases.each do |path|
          File.unlink(path)
          Common.log_always("✅ Vivliostyle CLI の別名 vs を外しました（#{path}）")
          Common.log_always("#{Common::DETAIL_INDENT}Vivlio Starter の vs とぶつかるためです。Vivliostyle は vivliostyle で使えます")
        rescue SystemCallError => e
          Common.log_warn("Vivliostyle CLI の別名 vs を外せませんでした（#{e.message}）",
                          detail: "rm #{path} で外してください")
        end
      end

      # 壊れた Chrome のキャッシュを、vs build の始めに自動で削除する（著者が vs doctor --fix を
      # 打たずに済むように）。Vivliostyle は Chrome が無ければ取得し直すので、削除するだけでよい。
      # 別の本の vs build が取得・展開している最中のものも壊れて見えるので、直近に書き込まれたもの
      # （CHROME_DOWNLOAD_GRACE_SEC 以内）は削除しない。
      # @return [Integer] 削除した数
      def repair_vivliostyle_chrome!(now: Time.now)
        stale = broken_vivliostyle_chrome_entries.select { now - File.mtime(it) > CHROME_DOWNLOAD_GRACE_SEC }
        return 0 if stale.empty?

        stale.each { FileUtils.rm_rf(it) }
        Common.log_always('✅ ビルドの中断で壊れた Vivliostyle の Chrome を削除しました（必要な版は、このビルドで取得し直します）')
        stale.size
      rescue SystemCallError
        0
      end

      # vivliostyle のブラウザキャッシュ内で「不完全な Chrome」のパス一覧を返す。
      # 中断時は (1) 展開途中の .zip が残り（成功時は削除される）、(2) バージョン
      # ディレクトリの Framework 本体が欠落する。健全な版は対象に含めない。
      def broken_vivliostyle_chrome_entries
        base = vivliostyle_browsers_cache_dir
        return [] unless Dir.exist?(base)

        entries = Dir.glob(File.join(base, '**', '*.zip'))
        Dir.glob(File.join(base, 'chrome', '*')).each do |version_dir|
          next unless File.directory?(version_dir)

          entries << version_dir unless chrome_framework_present?(version_dir)
        end
        entries.uniq
      end

      # vivliostyle が Chrome を保存するキャッシュディレクトリ（macOS）。
      def vivliostyle_browsers_cache_dir
        File.join(Dir.home, 'Library', 'Caches', 'vivliostyle', 'browsers')
      end

      # バージョンディレクトリ配下に Chrome の Framework 本体があるか（= 展開が完了しているか）。
      def chrome_framework_present?(version_dir)
        pattern = File.join(version_dir, '**', 'Frameworks', '*Framework.framework', 'Versions', '*', '*Framework')
        !Dir.glob(pattern).empty?
      end

      # mathjax-full（数式 SVG 化用の npm パッケージ）が解決できるか。
      # 数式は前処理で Node 上の MathJax を「SVG 生成器」として呼び出すため、
      # node の存在に加え mathjax-full がローカル/グローバルの node_modules にあるかを見る。
      # 未導入時は数式が SVG 化されず、Vivliostyle の MathJax 経路（PDF のみ）へ縮退する。
      def mathjax_full_available?
        return false unless command_exists?('node')

        local = File.join(Dir.pwd, 'node_modules', 'mathjax-full')
        return true if File.directory?(local)

        global = capture_command('npm root -g 2>/dev/null').to_s.strip
        !global.empty? && File.directory?(File.join(global, 'mathjax-full'))
      rescue StandardError
        false
      end

      # Guesslang（vs lint のコードブロックの言語推定用）が使えるか。
      # 探す場所は vs lint と同じ（プロジェクトの node_modules → npm のグローバル）。
      # 未導入時は、言語名のないコードブロックの言語推定だけが飛ばされる（lint は止まらない）。
      def guesslang_available? = Lint::CodeLanguageGuesser.new.available?

      # mmdc（@mermaid-js/mermaid-cli）が解決でき起動できるか。
      # ```mermaid の図化は前処理で mmdc を呼ぶため、node の存在に加え mmdc 本体を見る。
      # プロジェクト直下の node_modules/.bin を優先し、無ければ PATH 上の mmdc を確認する
      # （MermaidRenderer#resolve_mmdc_command と同じ解決順）。未導入時は図化されず
      # ```mermaid はコードブロックのまま残る（ビルドは止まらない）。
      def mmdc_available?
        return false unless command_exists?('node')

        local = File.join(Dir.pwd, 'node_modules', '.bin', 'mmdc')
        return true if File.executable?(local)

        command_runnable?('mmdc')
      rescue StandardError
        false
      end

      def tesseract_language_available?(language)
        return false unless command_exists?('tesseract')

        output = capture_command('tesseract --list-langs 2>/dev/null')
        output.lines.map(&:strip).include?(language.to_s)
      rescue StandardError
        false
      end

      def waifu2x_available?
        os_family = detect_os_family(RbConfig::CONFIG['host_os'])
        paths = waifu2x_paths(os_family)

        candidates = [ENV.fetch('WAIFU2X_BIN', nil),
                      'waifu2x-ncnn-vulkan',
                      'waifu2x-ncnn-vulkan.exe']

        if paths
          %w[waifu2x-ncnn-vulkan waifu2x-ncnn-vulkan.exe].each do |name|
            candidates << File.join(paths[:bin], name)
            candidates << File.join(paths[:bundle], name)
          end
          candidates << paths[:binary]
        end

        candidates.compact.any? { |cmd| command_exists?(cmd) }
      end

      def detect_os_family(host_os)
        case host_os
        when /mswin|mingw|cygwin/i then :windows
        when /darwin/i then :macos
        when /linux/i then :linux
        else :unknown
        end
      end

      def install_waifu2x_macos!
        paths = waifu2x_paths(:macos)
        unless paths
          Common.log_warn('macOS 用のインストール先を決定できませんでした')
          return false
        end

        FileUtils.mkdir_p(paths[:bin])
        FileUtils.mkdir_p(paths[:bundle])

        release = fetch_waifu2x_release
        return false unless release

        asset = Array(release['assets']).find { |a| a['name'].to_s.include?('macos') }
        unless asset
          Common.log_warn('macOS 用 waifu2x アセットが見つかりませんでした')
          return false
        end

        Dir.mktmpdir('waifu2x-install') do |tmpdir|
          archive_path = File.join(tmpdir, asset['name'])
          return false unless download_asset(asset['browser_download_url'], archive_path)

          return false unless verify_asset_digest(asset['digest'], archive_path)

          extracted_dir = File.join(tmpdir, 'extracted')
          FileUtils.mkdir_p(extracted_dir)
          return false unless extract_archive(archive_path, extracted_dir)

          payload_root = detect_payload_root(extracted_dir)
          return false unless payload_root

          # 既存の waifu2x 一式を削除
          clean_waifu2x_bins(paths[:bin], paths[:bundle])
          FileUtils.rm_rf(paths[:bundle])
          FileUtils.mkdir_p(paths[:bundle])

          Dir.children(payload_root).each do |child|
            src = File.join(payload_root, child)
            dst = File.join(paths[:bundle], child)
            FileUtils.cp_r(src, dst, preserve: true, remove_destination: true)
          end

          binary_path = locate_waifu2x_binary(paths[:bundle], :macos)
          unless binary_path
            Common.log_warn('waifu2x 実行ファイルが見つかりませんでした')
            return false
          end

          FileUtils.chmod(0o755, binary_path)

          Common.log_always("✅ waifu2x を #{paths[:bundle]} に配置しました")
          Common.log_always("   実行ファイル: #{binary_path}")
          unless path_included?(paths[:bin])
            if ensure_zsh_path(paths[:bin])
              Common.log_always('💡 ~/.zshrc に PATH を追記しました。新しいシェルで有効になります')
            else
              Common.log_always(path_hint_message(paths[:bin], :macos))
            end
          end
          yield(paths) if block_given?
          return true
        end
      rescue StandardError => e
        Common.log_warn("waifu2x 自動インストールで例外: #{e.class}: #{e.message}")
        false
      end

      def waifu2x_paths(os_family = :macos)
        return nil unless os_family == :macos

        base_dir = File.join(Dir.home, '.local')
        bin_dir = File.join(base_dir, 'bin')
        bundle_dir = File.join(bin_dir, 'waifu2x')
        binary_path = File.join(bundle_dir, 'waifu2x-ncnn-vulkan')
        { install: bundle_dir, bin: bin_dir, bundle: bundle_dir, binary: binary_path }
      end

      def fetch_waifu2x_release
        uri = URI.parse('https://api.github.com/repos/nihui/waifu2x-ncnn-vulkan/releases/tags/20250915')
        response = uri.open('User-Agent' => 'vivlio-starter')
        JSON.parse(response.read)
      rescue StandardError => e
        Common.log_warn("waifu2x リリース情報の取得に失敗しました: #{e.class}: #{e.message}")
        nil
      end

      def download_asset(url, destination)
        URI.parse(url).open('User-Agent' => 'vivlio-starter') do |data|
          File.open(destination, 'wb') { |f| IO.copy_stream(data, f) }
        end
        true
      rescue StandardError => e
        Common.log_warn("waifu2x アセットのダウンロードに失敗しました: #{e.class}: #{e.message}")
        false
      end

      def verify_asset_digest(digest_field, file_path)
        return true unless digest_field.to_s.start_with?('sha256:')

        expected = digest_field.split(':', 2).last
        actual = Digest::SHA256.file(file_path).hexdigest
        return true if actual.casecmp?(expected)

        Common.log_warn('ダウンロードした waifu2x アセットの SHA256 が一致しません')
        false
      end

      def extract_archive(archive_path, destination, os_family = :macos)
        if os_family == :windows
          extract_with_powershell(archive_path, destination)
        else
          extract_with_unzip(archive_path, destination)
        end
      end

      def extract_with_unzip(archive_path, destination)
        cmd = ['unzip', '-qq', archive_path, '-d', destination]
        system(*cmd)
      rescue Errno::ENOENT
        Common.log_warn('unzip コマンドが見つかりません。手動で解凍してください。')
        false
      end

      def extract_with_powershell(archive_path, destination)
        ps = %(powershell -NoLogo -NoProfile -Command "Expand-Archive -Force -LiteralPath '#{archive_path.gsub("'",
                                                                                                               "''")}' -DestinationPath '#{destination.gsub(
                                                                                                                 "'", "''"
                                                                                                               )}'")
        system(ps)
      rescue Errno::ENOENT
        Common.log_warn('PowerShell が見つかりません。手動で解凍してください。')
        false
      end

      def detect_payload_root(extracted_dir)
        entries = Dir.children(extracted_dir)
        return extracted_dir if entries.empty?

        first = File.join(extracted_dir, entries.first)
        File.directory?(first) ? first : extracted_dir
      rescue StandardError
        nil
      end

      def locate_waifu2x_binary(install_root, os_family)
        pattern = os_family == :windows ? 'waifu2x-ncnn-vulkan.exe' : 'waifu2x-ncnn-vulkan'
        Dir.glob(File.join(install_root, '**', pattern)).find { |path| File.file?(path) }
      end

      def waifu2x_present_at?(install_root, os_family)
        return false unless install_root && File.directory?(install_root)

        binary = locate_waifu2x_binary(install_root, os_family)
        models = Dir.glob(File.join(install_root, 'models-*')).any? { |path| File.directory?(path) }
        binary && models
      end

      def clean_waifu2x_bins(bin_dir, bundle_dir)
        targets = []
        targets.concat(Dir.glob(File.join(bin_dir, 'waifu2x*')))
        targets << File.join(bin_dir, 'waifu2x-ncnn-vulkan.cmd')
        targets << File.join(bin_dir, 'waifu2x-ncnn-vulkan.exe')
        targets << bundle_dir
        targets.uniq.each do |path|
          next unless path.start_with?(bin_dir)

          FileUtils.rm_rf(path)
        end
      end

      def ensure_zsh_path(bin_dir)
        zshrc = File.join(Dir.home, '.zshrc')
        export_line = %(export PATH="#{bin_dir}:$PATH")

        contents = File.exist?(zshrc) ? File.read(zshrc) : ''
        return true if contents.include?(bin_dir)

        FileUtils.mkdir_p(File.dirname(zshrc)) unless File.directory?(File.dirname(zshrc))
        File.open(zshrc, 'a', encoding: 'utf-8') do |file|
          file.puts "\n# Added by vs doctor"
          file.puts export_line
        end
        true
      rescue StandardError => e
        Common.log_warn("PATH 追記に失敗しました: #{e.class}: #{e.message}")
        false
      end

      def path_included?(dir)
        normalized = File.expand_path(dir)
        ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).any? do |entry|
          next if entry.nil? || entry.empty?

          File.expand_path(entry) == normalized
        end
      end

      def path_hint_message(bin_dir, os_family)
        display_path = case os_family
                       when :windows then '%LOCALAPPDATA%\\vs\\bin'
                       when :macos, :linux then '$HOME/.local/bin'
                       else bin_dir
                       end
        "💡 PATH に #{display_path} を追加すると waifu2x-ncnn-vulkan が利用可能になります"
      end
    end
  end
end
