# frozen_string_literal: true

# ================================================================
# Test: build/print_blank_page_test.rb
# ================================================================
# 塗り足しごと組んだ入稿用 PDF の奥付前の白紙（改善案 #232）。
#   - 白紙は組んだページと同じ大きさで、トンボと仕上がり線（TrimBox・BleedBox）を持つ
#   - 入稿用の区間列には渡した白紙が入り、閲覧用は仕上がりの大きさの白紙のまま
#   - crop_marks: false の本は仕上がりの大きさで組むので、閲覧用と同じ白紙を使う
#   - 製本の方式（v2 の binding）で足す白紙も、同じ手続きで作る
# ================================================================

require_relative '../../../test_helper'
require 'prawn'
require 'pdf/reader'
require 'tmpdir'

require 'vivlio_starter/cli'

class TestPrintBlankPage < Minitest::Test
  Build = VivlioStarter::CLI::Build

  BLEED_MM = 3.0
  CROP_OFFSET_MM = 13.0
  PT_PER_MM = 72 / 25.4
  MARGIN_PT = (BLEED_MM + CROP_OFFSET_MM) * PT_PER_MM
  BLEED_PT = BLEED_MM * PT_PER_MM
  # 塗り足しごと組んだ B5 のページ（Chrome の出力の端数を含む大きさ）
  PAGE_W = 606.614
  PAGE_H = 819.21

  def test_should_make_a_blank_as_large_as_the_rendered_pages_with_marks_and_boxes
    Dir.mktmpdir do |dir|
      like = File.join(dir, '_sections_print.pdf')
      Prawn::Document.generate(like, page_size: [PAGE_W, PAGE_H], margin: 0) { it.text 'body' }
      path = File.join(dir, '_blank_before_colophon_print.pdf')

      made = capture_io do
        @made = Build::Utilities.ensure_print_blank_page_pdf(path, like:, bleed_mm: BLEED_MM,
                                                                   crop_offset_mm: CROP_OFFSET_MM)
      end
      assert_equal path, @made, made.join

      page = PDF::Reader.new(path).pages.first
      media = page.attributes[:MediaBox].map(&:to_f)
      assert_in_delta PAGE_W, media[2] - media[0], 0.01, '組んだページと同じ幅'
      assert_in_delta PAGE_H, media[3] - media[1], 0.01, '組んだページと同じ高さ'
      assert_boxes_in_delta [MARGIN_PT, MARGIN_PT, PAGE_W - MARGIN_PT, PAGE_H - MARGIN_PT], page.attributes[:TrimBox]
      assert_boxes_in_delta [MARGIN_PT - BLEED_PT, MARGIN_PT - BLEED_PT, PAGE_W - MARGIN_PT + BLEED_PT, PAGE_H - MARGIN_PT + BLEED_PT],
                            page.attributes[:BleedBox]
      refute_empty stroked_lines(page), 'トンボを描いている'
      refute_path_exists "#{path}.tmp.pdf", '作業用のファイルを残さない'
    end
  end

  def test_should_reuse_the_blank_once_made
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'blank.pdf')
      File.write(path, 'made')

      assert_equal path, Build::Utilities.ensure_print_blank_page_pdf(path, like: File.join(dir, 'none.pdf'),
                                                                            bleed_mm: BLEED_MM, crop_offset_mm: CROP_OFFSET_MM)
      assert_equal 'made', File.read(path)
    end
  end

  # 大きさを合わせるページが読めなければ作らない（呼び出し側が仕上がりの大きさの白紙で代える）
  def test_should_not_make_a_blank_without_a_page_to_match
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'blank.pdf')

      capture_io do
        assert_nil Build::Utilities.ensure_print_blank_page_pdf(path, like: File.join(dir, 'none.pdf'),
                                                                      bleed_mm: BLEED_MM, crop_offset_mm: CROP_OFFSET_MM)
      end
      refute_path_exists path
    end
  end

  # 入稿用の区間列には渡した白紙が入る。渡さなければ閲覧用（仕上がりの大きさ）の白紙
  def test_should_insert_the_given_blank_before_the_colophon
    segments = [segment(:front_matter, 2), segment(:body, 8), segment(:colophon, 1)]

    Build::PdfMerger.stub(:chapter_pagebreak_any?, false) do
      given = Build::PdfMerger.insert_blank_page_before_colophon(segments, blank_page: -> { 'print_blank.pdf' })
      assert_equal 'print_blank.pdf', given.find { it.role == :blank }.path

      Build::Utilities.stub(:ensure_blank_page_pdf, 'viewing_blank.pdf') do
        default = Build::PdfMerger.insert_blank_page_before_colophon(segments)
        assert_equal 'viewing_blank.pdf', default.find { it.role == :blank }.path
      end
    end
  end

  # 製本の方式（cover-spread-spec.md §4.7）で足す白紙も、奥付前の白紙と同じ手続きで作る（v2 で足した製本の白紙に #232 を当てる）
  def test_should_pad_for_bookbinding_with_the_given_blank
    segments = [segment(:front_matter, 2), segment(:body, 31), segment(:colophon, 1)]

    capture_io do
      padded = Build::PdfMerger.pad_for_bookbinding(segments, :saddle, blank_page: -> { 'print_blank.pdf' })
      assert_equal ['print_blank.pdf'] * 2, padded.select { it.role == :blank }.map(&:path)

      Build::Utilities.stub(:ensure_blank_page_pdf, 'viewing_blank.pdf') do
        default = Build::PdfMerger.pad_for_bookbinding(segments, :saddle)
        assert_equal ['viewing_blank.pdf'] * 2, default.select { it.role == :blank }.map(&:path)
      end
    end
  end

  # crop_marks: false の本は --bleed を付けずに仕上がりの大きさで組むので、閲覧用と同じ白紙を使う
  def test_should_use_the_viewing_blank_without_crop_marks
    builder = Build::PrintPdfBuilder.new([], derive: false)

    builder.stub(:crop_marks?, false) do
      Build::PdfMerger.stub(:viewing_blank_page, 'viewing_blank.pdf') do
        assert_equal 'viewing_blank.pdf', builder.send(:print_blank_page)
      end
    end
  end

  def test_should_fall_back_to_the_viewing_blank_when_the_print_blank_cannot_be_made
    builder = Build::PrintPdfBuilder.new([], derive: false)

    builder.stub(:crop_marks?, true) do
      builder.stub(:bleed_mm, BLEED_MM) do
        Build::Utilities.stub(:ensure_print_blank_page_pdf, nil) do
          Build::PdfMerger.stub(:viewing_blank_page, 'viewing_blank.pdf') do
            out, err = capture_io { assert_equal 'viewing_blank.pdf', builder.send(:print_blank_page) }
            assert_includes out + err, '仕上がりの大きさの白紙を使います'
          end
        end
      end
    end
  end

  private

  def segment(role, pages) = Build::PdfMerger::Segment.new(role:, path: "#{role}.pdf", range: '1-z', pages:)

  def assert_boxes_in_delta(expected, actual)
    refute_nil actual
    expected.zip(actual.map(&:to_f)).each { |want, got| assert_in_delta want, got, 0.01 }
  end

  # ページの内容に描いた線（m … l … S）の数。トンボは qpdf --overlay で Form XObject として重なる
  def stroked_lines(page)
    page.xobjects.values.flat_map { it.unfiltered_data.scan(/ l\b/) } + page.raw_content.scan(/ l\b/)
  end
end
