# frozen_string_literal: true

# ================================================================
# Test: build/pdf_merger_bookbinding_test.rb
# ================================================================
# テスト対象:
#   Build::PdfMerger.pad_for_bookbinding（入稿用の本文を製本の方式の倍数にそろえる）
#
# 検証内容（cover-spread-spec.md §4.7・§5 の S8b-1 の完了の条件）:
#   - 奥付のある本・無い本で、無線綴じ（偶数）と中綴じ（4 の倍数）のそろえ方
#   - 白紙は奥付の前（無ければ最後）に足し、足したら 💡 で枚数を示す
#   - 奥付前の白紙（insert_blank_page_before_colophon）の後に通しても、奥付は偶数ページのまま
#   - 方式を書かない本は何も変えない。数えられない区間があれば、そろえずに 🟡
#   - 無線綴じで表紙込み 20 ページ未満は 🟡
# ================================================================

require 'test_helper'
require 'vivlio_starter/cli/common'
require 'vivlio_starter/cli/build'

module VivlioStarter
  module CLI
    class PdfMergerBookbindingTest < Minitest::Test
      Merger = Build::PdfMerger
      BLANK = '_blank_for_bookbinding.pdf'

      def test_should_leave_a_book_without_bookbinding_unchanged
        segments = book(front: 2, body: 97, colophon: 1)
        result, lines = pad(segments, nil)

        assert_same segments, result
        assert_empty lines
      end

      # 奥付のある本: 奥付前の白紙で奥付が偶数ページに来ているので、無線綴じは足さない
      def test_should_add_nothing_to_a_perfect_bound_book_with_a_colophon
        segments = with_paged_colophon { Merger.insert_blank_page_before_colophon(book(front: 2, body: 98, colophon: 1)) }
        result, lines = pad(segments, :perfect)

        assert_equal 102, result.sum(&:pages)
        assert_equal segments, result
        assert_empty lines
      end

      # 奥付のある本の中綴じ: 足すのは 2 枚。奥付の前に足すので、奥付は最後の偶数ページのまま
      def test_should_add_two_pages_before_the_colophon_for_saddle_stitch
        segments = with_paged_colophon { Merger.insert_blank_page_before_colophon(book(front: 2, body: 98, colophon: 1)) }
        result, lines = pad(segments, :saddle)

        assert_equal 104, result.sum(&:pages)
        assert_equal %i[front_matter body blank blank blank colophon], result.map(&:role)
        assert_equal [BLANK, BLANK], result[3, 2].map(&:path)
        assert_predicate result.sum(&:pages), :even?
        assert_equal ['💡 中綴じは 4 の倍数のページで製本するので、白紙のページを 2 枚足しました（本文 104 ページ）'], lines
      end

      # 奥付の無い本: 白紙は最後に足す
      def test_should_add_blank_pages_at_the_end_of_a_book_without_a_colophon
        perfect, perfect_lines = pad(book(front: 2, body: 99), :perfect)
        saddle, = pad(book(front: 2, body: 99), :saddle)

        assert_equal [%i[front_matter body blank], 102], [perfect.map(&:role), perfect.sum(&:pages)]
        assert_equal [%i[front_matter body blank blank blank], 104], [saddle.map(&:role), saddle.sum(&:pages)]
        assert_equal ['💡 無線綴じは偶数のページで製本するので、白紙のページを 1 枚足しました（本文 102 ページ）'], perfect_lines
      end

      def test_should_not_pad_when_a_segment_could_not_be_counted
        segments = book(front: 0, body: 99)
        result, lines = pad(segments, :perfect)

        assert_same segments, result
        assert_equal '🟡 [print pdf] 入稿用の本文のページ数を数えられなかったので、製本の方式に合わせたページのそろえを行いませんでした',
                     lines.first
      end

      def test_should_warn_a_thin_perfect_bound_book
        _, lines = pad(book(front: 2, body: 11), :perfect)

        assert_includes lines, '🟡 表紙込み 18 ページです。無線綴じは 20 ページ未満を受けない印刷所があります（ねこのしっぽ）'
      end

      private

      # 前付・本文・奥付（colophon: nil なら無し）の区間
      def book(front:, body:, colophon: nil)
        [segment(:front_matter, '_titlepage_legalpage.pdf', front), segment(:body, '_sections.pdf', body),
         (segment(:colophon, '_colophon.pdf', colophon) if colophon)].compact
      end

      def segment(role, path, pages) = Merger::Segment.new(role:, path:, range: '1-z', pages:)

      # 白紙の PDF は作らずに名前だけ返し、ログの行を集める
      def pad(segments, bookbinding)
        lines = []
        result = Common.with_emit_sink(lines) do
          Build::Utilities.stub(:ensure_blank_page_pdf, BLANK) { Merger.pad_for_bookbinding(segments, bookbinding) }
        end
        [result, lines]
      end

      # 奥付前の白紙の判定は、改丁が「面を問わない（any）」でないときに働く（page_layout_test.rb と同じ）
      def with_paged_colophon(&)
        Merger.stub(:chapter_pagebreak_any?, false) do
          Build::Utilities.stub(:ensure_blank_page_pdf, '_blank_before_colophon.pdf', &)
        end
      end
    end
  end
end
