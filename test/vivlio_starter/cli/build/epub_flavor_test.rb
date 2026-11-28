# frozen_string_literal: true

# ================================================================
# Test: build/epub_flavor_test.rb
# ================================================================
# テスト対象:
#   Build::EpubFlow.prepare_pages! の出力先ごとの分岐（epub-kindle-target-split-spec.md §5-1）
#   - prepare_pages!(:epub の宣言)            … Kindle 専用 rewrite を行わない（クリーン）
#   - prepare_pages!(:kindle の宣言)          … 全 rewrite を行う（劣化）
#   - generate_epub_config!(flavor: :kindle)  … 表紙を embed しない（§1-6）
#   - convert_epub_to_kpf!                     … kindlepreviewer 未導入時は graceful skip（DI）・
#                                                変換の入口で落ちたときだけ 1 回やり直す
#   - 出力ファイル名                           … kindle → .kpf / 中間 -kindle.epub
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'nokogiri'
require 'vivlio_starter/cli/common'
require 'vivlio_starter/cli/build'
require 'vivlio_starter/cli/build/epub_flow'

module VivlioStarter
  module CLI
    class EpubFlavorTest < Minitest::Test
      LOG_METHODS = %i[log_info log_success log_warn log_error log_action log_summary].freeze

      # Kindle 専用 rewrite を一通り誘発する章 HTML（コラム枠・行番号コード・数式）。
      # 数式は 2 種入れる: 単純式（Kindle でテキスト化される）と複雑式（テキスト化不可＝
      # img のまま ex→em 変換を受ける）。WebP は外部ツール（magick）依存になるため含めない。
      FIXTURE_HTML = <<~HTML
        <html><body class="chapter">
        <div class="tip"><p>ヒント本文</p></div>
        <pre class="language-ruby line-numbers"><code class="language-ruby line-numbers">x = 1<span class="line-numbers-rows" aria-hidden="true"><span></span></span></code></pre>
        <p><img class="vs-math vs-math-inline" src="images/math/s.svg" style="height: 1.2ex;" alt="$E=mc^2$"></p>
        <p><img class="vs-math vs-math-inline" src="images/math/c.svg" style="height: 1.4ex; width: 1.4ex;" alt="$x^{y^z}$"></p>
        <ol class="vs-fancy-list vs-list-lower-alpha-paren2" type="a" style="counter-reset: vs-fancy 0"><li>選択肢イ</li></ol>
        <div class="outline-list"><ol><li>概要<ol><li>基本</li></ol></li></ol></div>
        <div id="rot-11-sample-1" class="rotate-table" style="--rotate-table-scale:70%;"><table><tr><td>スキルレベル</td><td>リモート勤務</td></tr></table></div>
        </body></html>
      HTML

      def setup
        @saved_logs = LOG_METHODS.to_h { [it, Common.method(it)] }
        LOG_METHODS.each { |name| Common.define_singleton_method(name) { |*, **| } }
      end

      def teardown
        @saved_logs&.each { |name, m| Common.define_singleton_method(name, m) }
      end

      # クリーン EPUB（:epub）は Kindle 専用 rewrite を行わない
      # （コードの行ブロック化は F 案で両フレーバ共通・番号は CSS カウンタなので実テキストなし）
      def test_epub_flavor_keeps_chapter_clean
        doc = build_entries_and_parse(:epub)

        refute_includes doc.at_css('body')['class'].to_s.split, 'vs-kindle',
                        'クリーン EPUB に vs-kindle マーカーは付かない'
        refute_nil doc.at_css('div.vs-code-epub > div.vs-code-line'),
                   'コードは行ブロック化される（F 案・両フレーバ共通）'
        assert_nil doc.at_css('pre.line-numbers'), '元の pre.line-numbers は残らない'
        assert_nil doc.at_css('span.vs-code-ln'), '行番号の実テキストは注入されない（CSS カウンタで描く）'
        assert_includes doc.at_css('img.vs-math-inline')['style'], 'ex', '数式の ex 単位は変換されない'
        assert_nil doc.at_css('span.vs-math-text'), 'クリーン EPUB では数式をテキスト化しない（SVG のまま）'
        assert_equal 2, doc.css('img.vs-math-inline').size, '数式は 2 件とも img のまま残る'
        assert_nil doc.at_css('.vs-adm-label'), 'admonition ラベルは注入されない'
        assert_nil doc.at_css('span.vs-li-marker'),
                   'リストの実体マーカーは注入されない（::before ＋ CSS カウンタで描く）'
      end

      # Kindle EPUB（:kindle）は全 rewrite を行う
      def test_kindle_flavor_applies_all_rewrites
        doc = build_entries_and_parse(:kindle)

        assert_includes doc.at_css('body')['class'].to_s.split, 'vs-kindle',
                        'Kindle EPUB に vs-kindle マーカーが付く'
        refute_nil doc.at_css('div.vs-code-epub > div.vs-code-line'), 'コードは行ブロックへ変換される'
        assert_nil doc.at_css('pre.line-numbers'), '元の pre.line-numbers は残らない'
        refute_nil doc.at_css('div.vs-code-line > span.vs-code-ln'),
                   '行番号の実テキスト span が注入される（KFX は ::before を描けない）'
        # 単純式はテキスト化され、テキストで表せない式（上下付きの 2 段入れ子）だけが
        # img として残り ex→em を受ける
        assert_equal '<i>E</i>=<i>mc</i><sup>2</sup>', doc.at_css('span.vs-math-text')&.inner_html,
                     '単純式はフォント追従するテキストへ変換される'
        assert_equal 1, doc.css('img.vs-math-inline').size, 'テキストで表せない式のみ img で残る'
        style = doc.at_css('img.vs-math-inline')['style']
        refute_includes style, 'ex', '残った数式の ex は em へ変換される'
        assert_includes style, 'em'
        assert_equal '【TIP】', doc.at_css('.tip > .vs-adm-head > .vs-adm-label')&.text, 'admonition ラベルが注入される'
        assert_equal '(a) ', doc.at_css('ol.vs-fancy-list span.vs-li-marker')&.text,
                     'fancy list の実体マーカーが注入される（KFX は ::before を破棄する）'
        assert_equal ['1. ', '1.1. '], doc.css('.outline-list span.vs-li-marker').map(&:text),
                     'outline-list の複合番号が注入される'
      end

      # ================================================================
      # 回転テーブル（kindle-rotate-table-image-spec.md）
      # ================================================================

      # クリーン EPUB は据え置く。あちらは CSS の 90 度回転が効いており、
      # 画像化すると拡大時に劣化する。
      def test_epub_flavor_keeps_the_rotate_table_as_a_real_table
        doc = build_entries_and_parse(:epub)

        refute_nil doc.at_css('div.rotate-table > table'), 'クリーン EPUB は表のまま残す'
        assert_nil doc.at_css('div.rotate-table img'), 'クリーン EPUB は画像化しない'
      end

      # Kindle は KFX が transform も position:absolute も解さないため、PDF で組まれた
      # ページの画像へ差し替える。alt には表のプレーンテキストを入れる（読み上げ・検索）。
      def test_kindle_flavor_replaces_the_rotate_table_with_the_pdf_page_image
        doc = with_rotate_table_image { build_entries_and_parse(:kindle) }

        image = doc.at_css('div.rotate-table > img')

        refute_nil image, 'Kindle は回転テーブルを画像へ差し替える'
        assert_equal 'images/_epub_assets/rot-11-sample-1.png', image['src']
        assert_equal 'スキルレベル リモート勤務', image['alt'], 'alt は表のプレーンテキスト'
        assert_nil doc.at_css('div.rotate-table table'), '元の表は残さない'
      end

      # 画像が用意できなかった（PDF を作らないビルド等）ときは素の表のまま残す。
      # 見た目は劣るが読めるので、ビルドは止めない。
      def test_kindle_flavor_falls_back_to_the_plain_table_without_an_image
        doc = build_entries_and_parse(:kindle)

        refute_nil doc.at_css('div.rotate-table > table'), '画像が無ければ素の表のまま残す'
        assert_nil doc.at_css('div.rotate-table img')
      end

      # 両フレーバとも body に vs-epub マーカーが付く（§6 A案・EPUB リフロー文脈の足場）。
      # Kindle のみ vs-kindle も追加される。
      def test_both_flavors_get_vs_epub_marker
        clean = build_entries_and_parse(:epub)
        assert_includes clean.at_css('body')['class'].to_s.split, 'vs-epub',
                        'クリーン EPUB にも vs-epub マーカーが付く'
        refute_includes clean.at_css('body')['class'].to_s.split, 'vs-kindle'

        kindle = build_entries_and_parse(:kindle)
        kindle_classes = kindle.at_css('body')['class'].to_s.split
        assert_includes kindle_classes, 'vs-epub', 'Kindle EPUB にも vs-epub が付く（基底マーカー）'
        assert_includes kindle_classes, 'vs-kindle', 'Kindle EPUB には vs-kindle も付く'
      end

      # Kindle config は表紙を埋め込まない（§1-6・二重表紙回避）
      def test_kindle_config_disables_cover_embed
        Dir.mktmpdir('vs-epub-config') do |dir|
          Dir.chdir(dir) do
            content = File.read(Build::Epub::Config.generate_epub_config!(flavor: :kindle))
            assert_includes content, 'kindle.embed: false', 'kindle は cover 非埋め込みのコメントを出す'
            refute_match(/^\s*cover: '/, content, 'kindle は cover: 行を出力しない')
          end
        end
      end

      # kindlepreviewer 未導入時は KPF 変換をスキップして false を返す（例外を出さない・DI）
      def test_kpf_conversion_skips_gracefully_when_previewer_missing
        Dir.mktmpdir('vs-kpf-skip') do |dir|
          epub = File.join(dir, 'book-kindle.epub')
          kpf  = File.join(dir, 'book.kpf')
          File.write(epub, 'dummy')

          result = Build::Epub::Kpf.convert_epub_to_kpf!(epub, kpf, command: 'vs-no-such-previewer-xyz')

          assert_equal false, result, '未導入時は false を返す'
          refute File.exist?(kpf), 'KPF は生成されない'
          assert File.exist?(epub), '中間 EPUB は残す（手動変換のため）'
        end
      end

      # KPF ではなく Mobi が出たときは、ツールが落ちたときと別の文面で伝える。
      # 引き金は同梱された SVG で、「変換に失敗しました」と流すと原因に辿り着けない。
      def test_missing_kpf_is_reported_as_enhanced_typesetting_when_a_mobi_appeared
        errors = capture_log_errors do
          Dir.mktmpdir('vs-kpf-mobi') do |dir|
            File.write(File.join(dir, 'book_epub.mobi'), 'dummy')
            Build::Epub::Kpf.report_missing_kpf(dir, 'book-kindle.epub')
          end
        end

        assert_equal 1, errors.size
        assert_includes errors.first, 'Enhanced Typesetting'
      end

      # Mobi すら出ていなければ、従来どおり「変換に失敗」と伝える。
      def test_missing_kpf_is_reported_as_a_failure_when_nothing_was_produced
        errors = capture_log_errors do
          Dir.mktmpdir('vs-kpf-none') { Build::Epub::Kpf.report_missing_kpf(it, 'book-kindle.epub') }
        end

        assert_equal 1, errors.size
        assert_includes errors.first, 'Kindle 変換に失敗しました'
      end

      # Kindle Previewer 4 はときどき変換の入口で落ちる（本の変換ログを残さずに終わる）。
      # そのときだけ 1 回やり直し、2 回目で KPF ができれば成功として返す。
      def test_kpf_conversion_retries_once_when_the_converter_aborts
        Dir.mktmpdir('vs-kpf-retry') do |dir|
          epub, kpf = kpf_paths(dir)
          command = fake_previewer(dir, %w[abort convert])
          warnings = capture_log(:log_warn) { assert Build::Epub::Kpf.convert_epub_to_kpf!(epub, kpf, command:) }

          assert_path_exists kpf
          assert_equal 2, conversion_count(dir), '1 回だけやり直す'
          assert_equal 1, warnings.count { it[:message].include?('もう一度変換します') }
        end
      end

      # 変換ログの注意は、コードの件数だけでなく説明文と出現箇所を並べる。
      # 一時ディレクトリのパスは削って EPUB の中のファイル名だけを残し、ほかの行のまとめ（W14002）は
      # 並べずに件数にだけ数え、vs が意図して起こすコード（W14016）は表示も件数もしない
      def test_kpf_log_summary_lists_descriptions_with_file_names
        Dir.mktmpdir('vs-kpf-log') do |dir|
          FileUtils.mkdir_p(File.join(dir, 'Logs'))
          File.write(File.join(dir, 'Logs', 'book_log.csv'), <<~CSV)
            ﻿"エラー: このエラーによって本の出版がブロックされます。"
            "タイプ","内容紹介","ソース ファイル","行番号","警告またはエラーの前のテキスト","推奨される修正"
            "注意","W14001: ハイパーリンクは解決されていません:  /private/var/T/kpr_cli_book/cTemp/mTemp/mobi-0/EPUB/25-cross-reference.xhtml#ruby-sample","","","",""
            "注意","W14002: 解決できないハイパーリンクがあります。","","","",""
            "注意","W14016: カバーが指定されていません","","","",""
          CSV

          summaries = capture_log(:log_summary) { Build::Epub::Kpf.summarize_kpf_logs(dir) }

          assert_equal '[KPF] 変換ログ: エラー 0 件・注意 2 件（注意は出版を止めません）', summaries.first[:message]
          assert_equal 'W14001 ハイパーリンクは解決されていません: 25-cross-reference.xhtml#ruby-sample', summaries.first[:detail]
        end
      end

      # Kindle 用 EPUB は表紙を埋め込まないので、W14016（カバーが指定されていません）は毎回出る。
      # それしか無ければ、変換ログの行そのものを出さない
      def test_kpf_log_summary_is_silent_when_only_the_expected_cover_notice_remains
        Dir.mktmpdir('vs-kpf-log-cover') do |dir|
          FileUtils.mkdir_p(File.join(dir, 'Logs'))
          File.write(File.join(dir, 'Logs', 'book_log.csv'), %("注意","W14016: カバーが指定されていません","","","",""\n))

          summaries = capture_log(:log_summary) { Build::Epub::Kpf.summarize_kpf_logs(dir) }

          assert_empty summaries
        end
      end

      # 2 回とも落ちたら諦めて失敗を伝える。やり直しは 1 回まで。
      def test_kpf_conversion_gives_up_after_the_second_abort
        Dir.mktmpdir('vs-kpf-give-up') do |dir|
          epub, kpf = kpf_paths(dir)
          command = fake_previewer(dir, %w[abort abort abort])
          errors = capture_log(:log_error) { refute Build::Epub::Kpf.convert_epub_to_kpf!(epub, kpf, command:) }

          assert_equal 2, conversion_count(dir), '3 回目は走らせない'
          assert_equal 1, errors.size
          assert_path_exists epub, '中間 EPUB は残す'
        end
      end

      # 変換を終えて KPF が出なかったとき（本の変換ログはある）は、やり直しても変わらない。
      def test_kpf_conversion_does_not_retry_when_the_book_was_converted
        Dir.mktmpdir('vs-kpf-no-retry') do |dir|
          epub, kpf = kpf_paths(dir)
          command = fake_previewer(dir, %w[reject convert])
          capture_log(:log_error) { refute Build::Epub::Kpf.convert_epub_to_kpf!(epub, kpf, command:) }

          assert_equal 1, conversion_count(dir)
        end
      end

      # ツールが落ちていれば、クラッシュレポートの場所と「もう一度ビルドすればよい」ことを添える。
      # vs の不具合と取り違えないためである。変換より前のレポートは添えない。
      def test_missing_kpf_points_to_the_crash_report_when_the_previewer_crashed
        Dir.mktmpdir('vs-kpf-crash') do |dir|
          reports = File.join(dir, 'reports')
          FileUtils.mkdir_p(reports)
          old = File.join(reports, 'KindlePreviewer4CLI-2026-10-01-120000.ips')
          File.write(old, '{}')
          File.utime(Time.now - 3600, Time.now - 3600, old)
          since = Time.now - 60
          crash = File.join(reports, 'KindlePreviewer4CLI-2026-10-12-170957.ips')
          File.write(crash, '{}')

          errors = capture_log(:log_error) do
            Build::Epub::Kpf.report_missing_kpf(File.join(dir, 'out'), 'book-kindle.epub', since:, report_dir: reports)
          end

          assert_includes errors.first[:message], 'Kindle 変換に失敗しました'
          assert_includes errors.first[:detail], 'vs の不具合ではありません'
          assert_includes errors.first[:detail], crash
          refute_includes errors.first[:detail], old
        end
      end

      # Kindle Previewer 3 のコマンドでは変換せず、4 への更新を案内して中間 EPUB を残す
      def test_should_not_convert_to_kpf_with_kindle_previewer_three
        Dir.mktmpdir('vs-kpf-previewer-3') do |dir|
          epub, kpf = kpf_paths(dir)
          command = File.join(dir, 'fake-kindlepreviewer')
          File.write(command, <<~SH)
            #!/bin/sh
            [ "$1" = "-help" ] && { echo "-convert -output -locale"; exit 0; }
            touch "#{dir}/converted"
          SH
          File.chmod(0o755, command)

          warnings = capture_log(:log_warn) { refute Build::Epub::Kpf.convert_epub_to_kpf!(epub, kpf, command:) }

          refute_path_exists File.join(dir, 'converted'), '3 では変換を走らせない'
          assert_equal 1, warnings.count { it[:message].include?('Kindle Previewer 4 が必要です') }
          assert_path_exists epub, '中間 EPUB は残す'
        end
      end

      # kindlepreviewer_available? は存在しないコマンドに false を返す（DI 用の存在チェック）
      def test_kindlepreviewer_available_is_false_for_missing_command
        refute Build::Epub::Kpf.kindlepreviewer_available?('vs-no-such-previewer-xyz')
      end

      # `-locale` は book.language から導出する（専用キーは設けない）。
      # 地域付き（ja-JP）は主要部分で解決し、kindlepreviewer が受け付けない綴りは en へ落とす
      # ——未対応の綴りを渡すと変換自体が失敗するため、既定へ寄せてビルドを止めない。
      def test_kpf_locale_is_derived_from_book_language
        {
          'ja' => 'ja', 'ja-JP' => 'ja', 'ja_JP' => 'ja',
          'en' => 'en', 'en-US' => 'en', 'zh-Hans' => 'zh', 'DE' => 'de',
          'ko' => 'en', 'ru' => 'en', '' => 'ja'
        }.each do |language, expected|
          with_book_language(language) do
            assert_equal expected, Build::Epub::Kpf.kpf_locale, "book.language: #{language.inspect}"
          end
        end
      end

      # 対応表は kindlepreviewer -help の記載と一致していること（版差の検知）。
      def test_kpf_locales_match_the_previewer_option
        assert_equal %w[de en es fr it ja nl pt zh], Build::Epub::Kpf::KPF_LOCALES.sort
      end

      # 出力ファイル名: kindle → .kpf、中間は -kindle.epub
      def test_kindle_output_filenames
        assert_equal '.kpf', File.extname(Common.generate_output_filename('kindle'))
        assert_equal Common.generate_output_filename('kindle'), Common.generate_kpf_filename
        assert_match(/-kindle\.epub\z/, Common.generate_kindle_epub_filename)
      end

      private

      # log_error の呼び出しを捕まえる。差し替えは必ず元へ戻す（他のテストへ漏らさない）。
      # 中間 EPUB と KPF の置き場。
      def kpf_paths(dir)
        epub = File.join(dir, 'book-kindle.epub')
        File.write(epub, 'dummy')
        [epub, File.join(dir, 'book.kpf')]
      end

      # 呼ばれるたびに outcomes の順でふるまう偽の kindlepreviewer。
      #   abort   … Summary_Log.csv だけ残して非 0 で終わる（変換の入口で落ちた形）
      #   reject  … 本の変換ログを残し、KPF を出さずに非 0 で終わる（変換を終えて弾かれた形）
      #   convert … 本の変換ログと KPF を出して 0 で終わる
      def fake_previewer(dir, outcomes)
        path = File.join(dir, 'fake-kindlepreviewer')
        File.write(path, <<~SH)
          #!/bin/sh
          [ "$1" = "-help" ] && { echo "--convert --output --locale"; exit 0; }
          count_file="#{dir}/count"
          n=$(( $(cat "$count_file" 2>/dev/null || echo 0) + 1 ))
          echo $n > "$count_file"
          out="$4"
          mkdir -p "$out"
          echo "Summary" > "$out/Summary_Log.csv"
          case $(echo "#{outcomes.join(' ')}" | cut -d' ' -f$n) in
            abort) exit 1 ;;
            reject) mkdir -p "$out/Logs"; echo "E21018" > "$out/Logs/book_log.csv"; exit 1 ;;
            convert) mkdir -p "$out/Logs" "$out/KPF"; echo "" > "$out/Logs/book_log.csv"; echo kpf > "$out/KPF/book.kpf"; exit 0 ;;
          esac
        SH
        File.chmod(0o755, path)
        path
      end

      def conversion_count(dir) = File.read(File.join(dir, 'count')).to_i

      # 指定したログ出力を、本文と detail の組で集める。
      def capture_log(name)
        messages = []
        saved = Common.method(name)
        Common.define_singleton_method(name) { |msg, detail: nil, **| messages << { message: msg, detail: detail.to_s } }
        yield
        messages
      ensure
        Common.define_singleton_method(name, saved)
      end

      def capture_log_errors
        messages = []
        saved = Common.method(:log_error)
        Common.define_singleton_method(:log_error) { |msg, **| messages << msg }
        yield
        messages
      ensure
        Common.define_singleton_method(:log_error, saved)
      end

      # book.language を差し替えて実行する。CONFIG は frozen な Data なので、
      # 参照元の Common.book_language ごとスタブする（設定の読み込み経路には触らない）。
      def with_book_language(language)
        resolved = language.to_s.strip.empty? ? 'ja' : language
        Common.stub(:book_language, resolved) { yield }
      end

      # FIXTURE_HTML を 1 章として EpubFlow.prepare_pages! にかけ、結果 DOM を返す。
      # collect_epub_htmls と InjectHeadingImages は環境依存（章収集・theme.css）を
      # 避けるためスタブし、フレーバ分岐そのものだけを検証する。
      # 抽出済みの回転テーブル画像が有る状態を作る（PDF 枝が用意した体）。
      def with_rotate_table_image
        Dir.mktmpdir('vs-rotate-image') do |dir|
          png = File.join(dir, 'rot-11-sample-1.png')
          File.binwrite(png, "\x89PNG\r\n\x1a\n")
          Build::RotateTableImages.stub(:available?, ->(id) { id == 'rot-11-sample-1' }) do
            Build::RotateTableImages.stub(:image_path, ->(_id) { png }) do
              return yield
            end
          end
        end
      end

      def build_entries_and_parse(flavor)
        Dir.mktmpdir('vs-epub-flavor') do |dir|
          path = File.join(dir, '11-sample.html')
          File.write(path, FIXTURE_HTML, encoding: 'utf-8')

          Build::Epub::Config.stub(:collect_epub_htmls, ->(_base, _entries) { [path] }) do
            Build::Transforms::Shared::InjectHeadingImages.stub(:call, ->(files, _ctx) { files }) do
              Build::EpubFlow.prepare_pages!(Build::OutputTarget.for(flavor), [], dir:)
            end
          end

          return Nokogiri::HTML5(File.read(path, encoding: 'utf-8'))
        end
      end
    end

    # ================================================================
    # Test: EPUB config メタデータのプレースホルダ化
    # ================================================================
    # vivliostyle 11 の config スキーマは author / language に 1 文字以上を要求する。
    # book.yml で著者名が空（vs new で未入力）でも EPUB を生成できるよう、
    # generate_epub_config! が空文字をプレースホルダへ寄せることを検証する回帰テスト。
    # （CONFIG 定数を最小 book.yml で差し替えるため、teardown で canonical へ復元する）
    # ================================================================
    class EpubConfigMetadataTest < Minitest::Test
      LOG_METHODS = %i[log_info log_success log_warn log_error log_action log_summary].freeze

      def setup
        @saved_logs = LOG_METHODS.to_h { [it, Common.method(it)] }
        LOG_METHODS.each { |name| Common.define_singleton_method(name) { |*, **| } }
        @original_dir = Dir.pwd
        @temp_dir = Dir.mktmpdir('vs-epub-meta')
        Dir.chdir(@temp_dir)
        FileUtils.mkdir_p('config')
        %w[book catalog page_presets].each { File.write("config/#{it}.yml", '{}') }
      end

      def teardown
        Dir.chdir(@original_dir)
        FileUtils.rm_rf(@temp_dir)
        # CONFIG 定数の汚染を canonical book.yml で復元（後続テストへの波及防止）
        Common.reload_configuration!(silent: true) if File.file?('config/book.yml')
        @saved_logs&.each { |name, m| Common.define_singleton_method(name, m) }
      end

      # 著者名が空文字でも author はプレースホルダへ寄せられ、空文字を出力しない
      def test_should_substitute_placeholder_when_author_is_empty
        write_book_yml(author: '', language: '')
        content = File.read(Build::Epub::Config.generate_epub_config!(flavor: :epub))

        assert_includes content, "author: '著者名'", '空 author はプレースホルダへ寄せる'
        refute_match(/author:\s*'',/, content, 'author: \'\' を出力しない（vivliostyle 11 が拒否）')
        assert_includes content, "language: 'ja'", '空 language は ja へ寄せる'
      end

      # 著者名が設定済みならその値をそのまま使う（プレースホルダで上書きしない）
      def test_should_keep_author_when_present
        write_book_yml(author: '早乙女 遙香', language: 'ja')
        content = File.read(Build::Epub::Config.generate_epub_config!(flavor: :epub))

        assert_includes content, "author: '早乙女 遙香'", '設定済み author はそのまま使う'
      end

      private

      # 最小 book.yml を書き出して CONFIG を再読み込みする。
      # cover 解決を避けるため output.epub.embed: false（cover 行はコメントになる）。
      def write_book_yml(author:, language:)
        config = {
          'book'   => { 'main_title' => 'テスト書籍', 'subtitle' => '', 'author' => author, 'language' => language },
          'output' => { 'epub' => { 'embed' => false } }
        }
        File.write('config/book.yml', config.to_yaml)
        Common.reload_configuration!(silent: true)
      end
    end
  end
end
