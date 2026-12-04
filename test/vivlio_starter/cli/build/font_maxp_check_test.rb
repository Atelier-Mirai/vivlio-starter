# frozen_string_literal: true

# ================================================================
# Test: font_maxp_check_test.rb
# ================================================================
# 検証内容（改善案 #138・#227）:
#   - glyf の実際の点・輪郭・複合字の数が maxp を超える書体を不良とする（fontTools の maxp.recalc と同じ数え方）
#   - glyf を持つのに maxp が版 0.5（CFF 用）の書体も不良とする（#138）
#   - maxp が足りている書体は不良としない
#   - PDF では、不良の書体を使うページを添えて返す
# ================================================================

require_relative '../../../test_helper'
require 'open3'
require 'prawn'
require 'tmpdir'
require 'vivlio_starter/cli/build/font_maxp_check'

class FontMaxpCheckTest < Minitest::Test
  CHECK = VivlioStarter::CLI::Build::FontMaxpCheck

  # glyf・loca・head・maxp だけを持つ、小さな TrueType の書体を組む。
  # 字 1 は輪郭 2 本・点 6 個、字 2 は字 1 を 2 つ並べた複合字、字 3 は字 2 を部品に持つ複合字（深さ 2）
  def tiny_font(maxp)
    simple = [2, 0, 0, 10, 10, 3, 5, 0].pack('s>s>s>s>s>nnn') + ([1] * 6).pack('C*') + ([0] * 12).pack('s>*')
    # 部品: flags（語の引数・続きあり）・字の番号・引数 2 つ
    pair = [0x0001 | 0x0020, 1, 0, 0].pack('nns>s>') + [0x0001, 1, 10, 0].pack('nns>s>')
    double = [-1, 0, 0, 20, 10].pack('s>*') + pair
    nested = [-1, 0, 0, 20, 10].pack('s>*') + [0x0001, 2, 0, 0].pack('nns>s>')
    glyphs = ['', simple, double, nested].map { it + ("\0" * (-it.bytesize % 4)) }
    offsets = glyphs.each_with_object([0]) { |glyph, list| list << (list.last + glyph.bytesize) }

    head = ("\0" * 50) + [1, 0].pack('s>s>') # indexToLocFormat = 1（loca は 4 バイト）
    tables = { 'glyf' => glyphs.join, 'head' => head, 'loca' => offsets.pack('N*'), 'maxp' => maxp }
    directory_size = 12 + (tables.size * 16)
    position = directory_size
    records = tables.map do |tag, data|
      record = [tag, 0, position, data.bytesize].pack('a4NNN')
      position += data.bytesize + (-data.bytesize % 4)
      record
    end
    body = tables.values.map { it + ("\0" * (-it.bytesize % 4)) }.join
    [0x00010000, tables.size, 0, 0, 0].pack('Nnnnn') + records.join + body
  end

  # 版 1.0 の maxp（字は 4 つ）。最大値の欄は points・contours・composite points・composite contours・
  # zones…・elements・depth の順
  def maxp_v1(points:, contours:, composite_points:, composite_contours:, elements:, depth:)
    [0x00010000, 4, points, contours, composite_points, composite_contours, 2, 0, 0, 0, 0, 0, 0, elements, depth]
      .pack('Nn*')
  end

  def test_should_accept_a_font_whose_maxp_covers_every_glyph
    font = tiny_font(maxp_v1(points: 6, contours: 2, composite_points: 12, composite_contours: 4, elements: 2, depth: 2))

    assert_nil CHECK.shortfall(font)
  end

  def test_should_report_each_maxp_field_smaller_than_the_glyphs
    font = tiny_font(maxp_v1(points: 6, contours: 1, composite_points: 12, composite_contours: 4, elements: 2, depth: 1))

    actual, declared = CHECK.shortfall(font)

    assert_equal({ max_contours: 2, max_component_depth: 2 }, actual)
    assert_equal({ max_contours: 1, max_component_depth: 1 }, declared)
  end

  # 版 0.5 の maxp は字の数だけを持つ。glyf の書体では、Acrobat はどの字も描けない（#138）
  def test_should_report_a_glyf_font_with_a_version_half_maxp
    font = tiny_font([0x00005000, 4].pack('Nn'))

    actual, declared = CHECK.shortfall(font)

    assert_equal 6, actual[:max_points]
    assert_equal 0, declared[:max_points]
  end

  # Prawn が埋める字の組は ttfunk の Subset で作られ、maxp の最大値を実際より小さく書く（#139 と同じ）。
  # その形の PDF で、不良の書体と、それを使うページを返す。ttfunk が直ればこのテストは落ちるので、
  # そのときは SvgFontEmbedder.with_source_maxp が要るかも見直す
  def test_should_name_the_pages_that_use_a_broken_font
    font = File.expand_path('../../../../stylesheets/fonts/Noto_Serif_JP/NotoSerifJP-Regular.ttf', __dir__)
    skip '本文書体の実体が無い' unless File.exist?(font)

    Dir.mktmpdir do |dir|
      pdf = File.join(dir, 'book.pdf')
      Prawn::Document.generate(pdf) do
        text 'Helvetica'
        start_new_page
        font(font) { text '高橋' }
      end

      findings = CHECK.scan(pdf)

      assert_equal 1, findings.size
      assert_match(/NotoSerifJP-Regular\z/, findings.first.font_name)
      assert_equal [2], findings.first.pages, 'Helvetica だけのページは挙げない'
      assert_operator findings.first.actual[:max_contours], :>, findings.first.declared[:max_contours]
    end
  end

  # --- 今回の不良の実物（fixtures/maxp/README.md） ---

  FIXTURES = File.expand_path('../../fixtures/maxp', __dir__)

  def rejected_subset = File.binread(File.join(FIXTURES, 'rejected-subset-6c8858.ttf'))

  # 2 ページの PDF を組み、2 ページ目にだけ書体を Type0（子は CIDFontType2）で埋める。Chrome と同じ形
  def pdf_with_font(font, name)
    objects = [
      '<< /Type /Catalog /Pages 2 0 R >>',
      '<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>',
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Resources << >> >>',
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Resources << /Font << /F1 5 0 R >> >> /Contents 8 0 R >>',
      "<< /Type /Font /Subtype /Type0 /BaseFont /#{name} /Encoding /Identity-H /DescendantFonts [9 0 R] >>",
      "<< /Type /FontDescriptor /FontName /#{name} /Flags 4 /FontBBox [0 -120 1000 880] /ItalicAngle 0 " \
      '/Ascent 880 /Descent -120 /CapHeight 700 /StemV 80 /FontFile2 7 0 R >>',
      "<< /Length #{font.bytesize} /Length1 #{font.bytesize} >>\nstream\n#{font}\nendstream",
      "<< /Length 34 >>\nstream\nBT /F1 12 Tf 10 10 Td <0001> Tj ET\nendstream",
      "<< /Type /Font /Subtype /CIDFontType2 /BaseFont /#{name} /FontDescriptor 6 0 R " \
      '/CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /CIDToGIDMap /Identity >>'
    ]
    pdf = "%PDF-1.7\n".b
    offsets = objects.each_with_index.map do |body, index|
      offset = pdf.bytesize
      pdf << "#{index + 1} 0 obj\n".b << body.b << "\nendobj\n".b
      offset
    end
    xref = pdf.bytesize
    pdf << "xref\n0 #{objects.size + 1}\n0000000000 65535 f \n".b
    offsets.each { pdf << format("%010d 00000 n \n", it) }
    pdf << "trailer\n<< /Size #{objects.size + 1} /Root 1 0 R >>\nstartxref\n#{xref}\n%%EOF\n".b
  end

  # 技術書典の審査で Acrobat が拒んだ書体そのもの。輪郭 10 本の「高」に対して maxContours は 5
  def test_should_report_the_subset_that_acrobat_rejected_in_the_review
    assert_equal [{ max_contours: 10 }, { max_contours: 5 }], CHECK.shortfall(rejected_subset)
  end

  def test_should_find_the_rejected_subset_and_its_page_in_a_pdf
    Dir.mktmpdir do |dir|
      pdf = File.join(dir, 'book.pdf')
      File.binwrite(pdf, pdf_with_font(rejected_subset, 'HAAAAA+6c8858_NotoSerifJP-Regular'))

      findings = CHECK.scan(pdf)

      assert_equal 1, findings.size
      assert_equal 'HAAAAA+6c8858_NotoSerifJP-Regular', findings.first.font_name
      assert_equal [2], findings.first.pages, '書体を使わない 1 ページ目は挙げない'
      assert_equal 'HAAAAA+6c8858_NotoSerifJP-Regular（maxContours 10 > 5）: 2 ページ目 → vs clean で作り置きの図を消してから、組み直す',
                   CHECK.finding_line(findings.first)
    end
  end

  # qpdf が警告付きで読める PDF（終了コード 3）も調べる。失敗とみなすと、少し傷のある PDF を素通りさせる
  def test_should_scan_a_pdf_that_qpdf_reads_with_warnings
    Dir.mktmpdir do |dir|
      pdf = File.join(dir, 'book.pdf')
      File.binwrite(pdf, pdf_with_font(rejected_subset, 'HAAAAA+6c8858_NotoSerifJP-Regular').sub('/Length 34', '/Length 30'))
      _out, _err, status = Open3.capture3('qpdf', '--check', pdf)
      assert_equal 3, status.exitstatus, '前提: qpdf が警告を出す PDF'

      assert_equal [2], CHECK.scan(pdf).first&.pages
    end
  end

  # その書体の元になった、キャッシュの数式 SVG の字の組。こちらは点の数も足りない
  def test_should_report_the_subset_inside_the_stale_math_svg
    svg = File.read(File.join(FIXTURES, 'stale-math-6649a79a.svg'), encoding: 'utf-8')
    font = svg[/base64,([^"]+)"/, 1].unpack1('m')

    assert_equal [{ max_points: 118, max_contours: 10 }, { max_points: 93, max_contours: 5 }], CHECK.shortfall(font)
  end

  def test_should_suggest_rebuilding_figures_for_figure_subsets_and_repairing_other_fonts
    figure = CHECK::Finding.new(font_name: 'HAAAAA+6c8858_NotoSerifJP-Regular', actual: { max_contours: 10 },
                                declared: { max_contours: 5 }, pages: [18])
    book = figure.with(font_name: 'CAAAAA+MyFont-Regular')

    assert_equal 'HAAAAA+6c8858_NotoSerifJP-Regular（maxContours 10 > 5）: 18 ページ目 → vs clean で作り置きの図を消してから、組み直す',
                 CHECK.finding_line(figure)
    assert_includes CHECK.finding_line(book), 'maxp.recalc'
  end
end
