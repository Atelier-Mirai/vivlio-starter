# frozen_string_literal: true

# ================================================================
# Test: build/vivliostyle_config_writer_test.rb
# ================================================================
# テスト対象:
#   Build::VivliostyleConfigWriter.config_content / write!
#   （P4 §3.2: workspace の用途別 entries / config 生成）
#
#   - config_content: title 合成・size プリセット/実寸・language 既定・
#     プレースホルダ・' エスケープ（後方一致バックリファレンス誤解釈の回避）
#   - write!: entries と config のペア生成（entries は config と同居・
#     path は cwd 相対 ./ 前置）
#
# 注: 旧ルート vivliostyle.config.js の全文生成（write_root_config!）は
#     手動フロー撤去（vivlioverso-manual-flow-removal-spec.md）で削除済み。
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'vivlio_starter/cli/loader'

module VivlioStarter
  module CLI
    class VivliostyleConfigWriterTest < Minitest::Test
      Writer = Build::VivliostyleConfigWriter
      LOG_METHODS = %i[log_info log_success log_warn log_error log_action].freeze

      def setup
        @temp_dir = Dir.mktmpdir('vs-config-writer')
        @original_dir = Dir.pwd
        Dir.chdir(@temp_dir)
        FileUtils.mkdir_p('config')
        %w[catalog page_presets].each { File.write("config/#{it}.yml", '{}') }
        @saved_logs = LOG_METHODS.to_h { [it, Common.method(it)] }
        LOG_METHODS.each { |m| Common.define_singleton_method(m) { |*_a, **_k| } }
      end

      def teardown
        @saved_logs.each { |m, impl| Common.define_singleton_method(m, impl) }
        Dir.chdir(@original_dir)
        FileUtils.rm_rf(@temp_dir)
        Common.reload_configuration!(silent: true) if File.file?('config/book.yml')
      end

      def write_book_yml(book: {}, page: {})
        File.write('config/book.yml', { 'book' => book, 'page' => page }.to_yaml)
        Common.reload_configuration!(silent: true)
      end

      # --- config_content ------------------------------------------------------

      def test_should_render_metadata_from_book_yml
        write_book_yml(book: { 'main_title' => 'はじめての技術書', 'subtitle' => '実践ガイド',
                               'author' => 'アトリヱ未來', 'language' => 'ja' },
                       page: { 'size' => 'A5' })

        content = Writer.config_content(entries_basename: 'entries.sections.js', output: 'x.pdf')

        assert_includes content, "import entries from './entries.sections.js';"
        assert_match(/title: 'はじめての技術書 実践ガイド',/, content)
        assert_match(/author: 'アトリヱ未來',/, content)
        assert_match(/language: 'ja',/, content)
        assert_match(/size: 'A5',/, content)
        assert_includes content, "'./x.pdf'"
      end

      # 綴じの向きは組方向から決まる（横書き＝左綴じ・縦書き＝右綴じ。BookTraits#binding）
      def test_should_render_reading_progression_from_the_writing_mode
        write_book_yml(page: { 'size' => 'A5' })
        assert_match(/readingProgression: 'ltr',/, Writer.config_content(entries_basename: 'e.js', output: 'x.pdf'))

        write_book_yml(page: { 'size' => 'A5', 'writing_mode' => 'vertical' })
        assert_match(/readingProgression: 'rtl',/, Writer.config_content(entries_basename: 'e.js', output: 'x.pdf'))
      end

      # size は実寸指定（プリセット名なし）でも "<width> <height>" として出る
      def test_should_render_literal_page_size
        write_book_yml(book: { 'main_title' => 'T' }, page: { 'width' => '128mm', 'height' => '188mm' })

        content = Writer.config_content(entries_basename: 'entries.sections.js', output: 'x.pdf')

        assert_match(%r{size: '128mm 188mm',}, content)
      end

      # 未設定のメタデータはプレースホルダへ寄せる（vivliostyle 11 スキーマが 1 文字以上を要求）
      def test_should_fall_back_to_placeholders
        write_book_yml(book: {})

        content = Writer.config_content(entries_basename: 'entries.sections.js', output: 'x.pdf')

        assert_match(/title: '書籍タイトル',/, content)
        assert_match(/author: '著者名',/, content)
        assert_match(/language: 'ja',/, content)
      end

      # title 内の ' を JS 文字列として安全にエスケープする
      # （gsub の置換文字列内 \' は後方一致と解釈されるため、ブロック形で回避している）
      def test_should_escape_single_quote_in_title
        write_book_yml(book: { 'main_title' => "It's a book" })

        content = Writer.config_content(entries_basename: 'entries.sections.js', output: 'x.pdf')

        assert_includes content, %q(title: 'It\\'s a book',)
      end

      # --- write! ---------------------------------------------------------------

      # entries と config をペアで生成し、entries は config と同居・path は ./ 前置
      def test_should_write_entries_and_config_pair
        write_book_yml(book: { 'main_title' => 'T' })
        File.write('11-intro.html', '<html><title>はじめに</title></html>')

        config_path = Writer.write!(name: 'sections', entry_htmls: ['11-intro.html'],
                                    output: File.join(Common::BUILD_PDF_DIR, '_sections.pdf'))

        assert_equal File.join(Common::BUILD_PDF_DIR, 'vivliostyle.config.sections.js'), config_path
        entries = File.read(File.join(Common::BUILD_PDF_DIR, 'entries.sections.js'))
        assert_includes entries, '"path": "./11-intro.html"'
        assert_includes entries, '"title": "はじめに"'
        config = File.read(config_path)
        assert_includes config, "import entries from './entries.sections.js';"
      end

      # --- workspaceDir の枝分け（build-target-parallelization-spec.md §3.1） -------

      # PDF 枝と EPUB 枝は別の workspaceDir を指す。1 つを共有したまま 2 つの
      # vivliostyle が同時に走ると、直下の publication.json を互いに上書きする。
      def test_should_point_pdf_and_epub_workspaces_at_different_directories
        write_book_yml(book: { 'main_title' => 'T' })

        pdf_config  = Writer.config_content(entries_basename: 'entries.sections.js', output: 'x.pdf')
        epub_config = Build::Epub::Config.generate_epub_config!(flavor: :epub, dir: '.')

        assert_includes pdf_config, "workspaceDir: '#{Common::BUILD_VIVLIOSTYLE_PDF_DIR}',"
        assert_includes File.read(epub_config), "workspaceDir: '#{Common::BUILD_VIVLIOSTYLE_EPUB_DIR}',"
        refute_equal Common::BUILD_VIVLIOSTYLE_PDF_DIR, Common::BUILD_VIVLIOSTYLE_EPUB_DIR
      end

      # PDF 枝は素材を workspaceDir へ写さない。描画はルートの実物を読み、写しは使われない
      # （写すとルート配下の画像・CSS・フォントが 1 回の起動ごとに 15,600 ファイル複製された）。
      # EPUB 枝は entryContext の中身を同梱するので、除く指定を入れない。足すのは、Vivliostyle の既定の
      # 素材の拡張子に無い動画（.mp4）だけ（video-spec.md §4.1）
      def test_should_skip_asset_copy_only_for_pdf_workspace
        write_book_yml(book: { 'main_title' => 'T' })

        pdf_config  = Writer.config_content(entries_basename: 'entries.sections.js', output: 'x.pdf')
        epub_config = File.read(Build::Epub::Config.generate_epub_config!(flavor: :epub, dir: '.'))

        assert_match(/copyAsset: \{ excludeFileExtensions: \['css', 'css\.map', 'png', 'jpg', .*'woff2'\] \},/, pdf_config)
        assert_includes epub_config, "copyAsset: { includeFileExtensions: ['mp4'] },"
        refute_includes epub_config, 'excludeFileExtensions'
      end

      # 資産への相対プレフィックス（ASSET_PREFIX）は消費者 dir の深さに依存するため、
      # workspaceDir も同じ 4 階層に置く。`.vivliostyle/pdf` のように 1 段深くすると壊れる。
      def test_should_keep_both_workspaces_at_the_same_depth_as_consumer_dirs
        depth = ->(path) { path.split('/').length }

        assert_equal depth.call(Common::BUILD_PDF_DIR),  depth.call(Common::BUILD_VIVLIOSTYLE_PDF_DIR)
        assert_equal depth.call(Common::BUILD_EPUB_DIR), depth.call(Common::BUILD_VIVLIOSTYLE_EPUB_DIR)
        assert_equal 4, depth.call(Common::BUILD_VIVLIOSTYLE_PDF_DIR)
      end
    end
  end
end
