# frozen_string_literal: true

# ================================================================
# Test: open_commands_test.rb
# ================================================================
# テスト対象:
#   PDF ファイルを開くロジック（lib/vivlio_starter/cli/pdf.rb）
#
# 検証内容:
#   - 圧縮版 PDF が新しい場合の優先選択
#   - 圧縮版が存在しない場合のフォールバック
#   - 複数 PDF ファイルの選択ロジック
#   - 分冊の本: 巻の id で開く・省けば最後に組んだ巻か合本を開く・組んでいない巻は案内して止める
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'vivlio_starter/cli/common'
require 'vivlio_starter/cli/pdf'
require 'vivlio_starter/cli/loader'

module VivlioStarter
  module CLI
    # PDF オープン機能のユニットテスト
    class OpenCommandsTest < Minitest::Test
      # 圧縮版 PDF が新しい場合に優先して開くことを確認
      def test_open_pdf_prefers_compressed_when_newer
        within_temp_dir do
          setup_pdf_files
          FileUtils.touch('output.pdf', mtime: Time.now - 60)
          FileUtils.touch('output_compressed.pdf', mtime: Time.now)

          opened = run_opener_and_capture

          assert_equal ['output_compressed.pdf'], opened
        end
      end

      # 圧縮版が存在しない場合、通常版を開くことを確認
      def test_open_pdf_uses_fallback_when_compressed_missing
        within_temp_dir do
          setup_pdf_files(include_compressed: false)

          opened = run_opener_and_capture

          assert_equal ['output.pdf'], opened
        end
      end

      # 明示的に指定したPDFパスを開くことを確認
      def test_open_pdf_with_explicit_path
        within_temp_dir do
          write_file('sample.pdf')

          opened = run_opener_and_capture(explicit_path: 'sample.pdf')

          assert_equal ['sample.pdf'], opened
        end
      end

      # --- 分冊の本 ---

      VOLUME_CATALOG = <<~YAML
        VOLUMES:
          - name: 第1分冊
            id: vol1
            CHAPTERS:
              - 01-intro
          - name: 第2分冊
            id: vol2
            CHAPTERS:
              - 11-apply
      YAML

      # vs build vol1 と同じ語で、その巻の PDF を開く
      def test_should_open_volume_pdf_by_volume_id
        within_volume_book do
          vol1 = output_pdf('vol1')
          write_file(vol1)
          write_file(output_pdf('vol2'))

          assert_equal [vol1], run_opener_and_capture(explicit_path: 'vol1')
          assert_equal [vol1], run_opener_and_capture(explicit_path: 'VOL1')
        end
      end

      # 省けば、合本と各巻のうち最後に組んだ PDF を開く（巻だけを組む本には合本の PDF が無い）
      def test_should_open_newest_volume_or_combined_pdf_without_target
        within_volume_book do
          vol1 = output_pdf('vol1')
          vol2 = output_pdf('vol2')
          FileUtils.touch(vol2, mtime: Time.now - 60)
          FileUtils.touch(vol1, mtime: Time.now)

          assert_equal [vol1], run_opener_and_capture

          combined = output_pdf(:combined)
          FileUtils.touch(combined, mtime: Time.now + 60)

          assert_equal [combined], run_opener_and_capture
        end
      end

      # まだ組んでいない巻は、組み方を添えて止める
      def test_should_guide_to_build_when_volume_pdf_is_missing
        within_volume_book do
          details = []
          error = Common.stub(:log_error, ->(_msg, detail: nil) { details << detail }) do
            assert_raises(SystemExit) { run_opener_and_capture(explicit_path: 'vol2') }
          end

          assert_equal 1, error.status
          assert_includes details.join, 'vs build vol2'
        end
      end

      private

      def within_volume_book
        within_temp_dir do
          FileUtils.mkdir_p('config')
          File.write('config/catalog.yml', VOLUME_CATALOG)
          yield
        ensure
          Build::Volumes.select!(nil)
        end
      end

      # その巻（:combined は合本）を組んだときの出力ファイル名
      def output_pdf(id)
        selection = id == :combined ? :combined : Build::Volumes.find(id)
        Build::Volumes.with_selection(selection) { Common.generate_output_filename('pdf') }
      end

      # PdfOpener をスタブ化して開かれたパスを収集する
      def run_opener_and_capture(explicit_path: nil)
        opener = VivlioStarter::CLI::PdfCommands::PdfOpener.new({}, explicit_path)
        opened = []

        capture_io do
          opener.stub(:macos?, true) do
            opener.stub(:close_existing_windows_if_needed, nil) do
              opener.stub(:position_window, nil) do
                opener.stub(:open_pdf, proc { |path| opened << path }) do
                  opener.call
                end
              end
            end
          end
        end

        opened
      end

      # 一時ディレクトリで検証を実行する
      def within_temp_dir
        Dir.mktmpdir do |dir|
          Dir.chdir(dir) { yield dir }
        end
      end

      # テスト用の PDF ファイルを生成する
      def setup_pdf_files(include_compressed: true)
        write_file('output.pdf')
        write_file('output_compressed.pdf') if include_compressed
      end

      # ヘルパ: 空ファイルを生成
      def write_file(path)
        FileUtils.mkdir_p(File.dirname(path)) unless File.dirname(path) == '.'
        FileUtils.touch(path)
      end
    end
  end
end
