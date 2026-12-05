# frozen_string_literal: true

# ================================================================
# Test: guards/bookbinding_check_test.rb
# ================================================================
# テスト対象:
#   Guards::BookbindingCheck（lib/vivlio_starter/cli/guards/bookbinding_check.rb）
#
# 検証内容（cover-spread-spec.md §2.1・§2.2）:
#   - 何も書かない本・正しく書いた本は違反 0 件
#   - 知らない binding の値は 🔴 で、書ける値を示す
#   - spine.width が数でない・0 以下・45mm を超えるときは 🔴 で、書き方を示す
#   - spine.pages が正の整数でない・紙の厚さが mm として読めない（μ・単位を落とした 95）ときは 🔴
#   - spine.title・author に知らない組み方の記法（[x]{.foo}）があれば 🔴
# ================================================================

require 'test_helper'
require 'vivlio_starter/cli/common'
require 'vivlio_starter/cli/guards'

module VivlioStarter
  module CLI
    class GuardsBookbindingCheckTest < Minitest::Test
      def test_should_pass_a_book_without_bookbinding
        assert_empty validate(binding: nil, spine: { width: nil, pages: nil, paper: nil, cover_paper: '0.23mm' })
        assert_empty validate({})
      end

      def test_should_pass_well_written_values
        assert_empty validate(binding: 'perfect', spine: { width: '5.3mm', pages: 104, paper: '0.095mm', cover_paper: '0.23mm' })
        assert_empty validate(binding: 'saddle')
      end

      def test_should_stop_an_unknown_binding
        violations = validate(binding: 'musen')

        assert_equal 1, violations.size
        assert_predicate violations.first, :error?
        assert_equal 'config/book.yml の output.print_pdf.binding に、知らない値が書かれています: musen', violations.first.message
        assert_equal '書ける値: perfect（無線綴じ）・saddle（中綴じ）。書かなければ、表紙と裏表紙を別々に作ります',
                     violations.first.detail
      end

      def test_should_stop_an_unreadable_or_impossible_width
        messages = ['abc', '0mm', '50mm'].map { validate(spine: { width: it }).map(&:message) }

        assert_equal [['config/book.yml の output.print_pdf.spine.width が読めません: abc'],
                      ['config/book.yml の output.print_pdf.spine.width が読めません: 0mm'],
                      ['config/book.yml の output.print_pdf.spine.width の 50mm は、無線綴じで製本できる背幅（45mm まで）を超えています']],
                     messages
        assert_equal '→ 印刷所の背幅の計算で出した値を mm で書いてください（例: width: 5.3mm）',
                     validate(spine: { width: 'abc' }).first.detail
      end

      def test_should_stop_unreadable_pages
        violations = validate(spine: { width: '5.3mm', pages: '104ページ' })

        assert_equal ['config/book.yml の output.print_pdf.spine.pages が読めません: 104ページ'], violations.map(&:message)
        assert_equal '→ 印刷所の背幅の計算に入れたページ数（表紙込み）を、数だけで書いてください（例: pages: 104）',
                     violations.first.detail
      end

      # 印刷所の表の 95μ をそのまま、または単位を落として書くと、95mm の紙として計算してしまう
      def test_should_stop_a_paper_thickness_written_in_microns
        violations = validate(spine: { paper: '95μ', cover_paper: 230 })

        assert_equal ['config/book.yml の output.print_pdf.spine.paper が、紙の厚さとして読めません: 95μ',
                      'config/book.yml の output.print_pdf.spine.cover_paper が、紙の厚さとして読めません: 230'],
                     violations.map(&:message)
        assert_equal '→ 紙 1 枚の厚さを mm で書いてください（例: paper: 0.095mm。印刷所の表の 95μ は 0.095mm）',
                     violations.first.detail
      end

      def test_should_stop_a_spine_written_as_a_single_value
        violations = validate(spine: '5.3mm')

        assert_equal ['config/book.yml の output.print_pdf.spine は、width などのキーを並べる節です: 5.3mm'],
                     violations.map(&:message)
        assert_equal '→ spine: { width: 5.3mm, pages: <計算に入れたページ数> }', violations.first.detail
      end

      # 背の書名・著者名の記法は 3 つだけ。知らない組み方は、括弧ごと背に刷られるので止める
      def test_should_stop_an_unknown_spine_notation
        assert_empty validate(spine: { title: '[Rust]{.upright}言語入門', author: '[AI]{.tcy} 研究会' })

        violations = validate(spine: { title: '[Rust]{.uprite}言語入門' })

        assert_equal ['config/book.yml の output.print_pdf.spine.title に、知らない組み方が書かれています: .uprite'],
                     violations.map(&:message)
        assert_equal '→ 書ける組み方: [10]{.tcy}（縦中横）・[Rust]{.upright}（1 字ずつ立てる）・[ChatGPT]{.sideways}（横に倒す）',
                     violations.first.detail
      end

      private

      def validate(print_pdf)
        Guards::BookbindingCheck.new(config: Common.wrap_config(output: { print_pdf: })).validate
      end
    end
  end
end
