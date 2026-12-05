# frozen_string_literal: true

# ================================================================
# Test: cover/spine_test.rb
# ================================================================
# テスト対象:
#   CoverCommands::Spine（lib/vivlio_starter/cli/cover/spine.rb）
#
# 検証内容（cover-spread-spec.md §2・§4.7・§5 の S8b-1 の完了の条件）:
#   - §1.2 の表の 9 組（本文 50・100・200 ページ × 上質紙 70・90・110kg）を、ねこのしっぽの式で同じ値に出す
#   - 背幅の出どころの順（width → paper → 仮の上質 90kg と 70〜110kg の目安）と、結果の行の文面
#   - ページ数のずれ・仮の値の 🟡、背幅 3mm 未満の 💡 の文面
#   - 無線綴じ（偶数）・中綴じ（4 の倍数）にそろえるために足すページの数と、その 💡、20 ページ未満の 🟡
# ================================================================

require 'test_helper'
require 'vivlio_starter/cli/common'
require 'vivlio_starter/cli/cover'

module VivlioStarter
  module CLI
    class CoverSpineTest < Minitest::Test
      Spine = CoverCommands::Spine

      # ねこのしっぽの背幅の計算（表紙は PP 加工のホワイトポスト 0.23mm）で出した値。§1.2 の表
      NEKO_TABLE = {
        [50, '70kg'] => 2.9, [50, '90kg'] => 3.5, [50, '110kg'] => 4.3,
        [100, '70kg'] => 5.3, [100, '90kg'] => 6.6, [100, '110kg'] => 8.0,
        [200, '70kg'] => 10.0, [200, '90kg'] => 12.6, [200, '110kg'] => 15.5
      }.freeze

      def test_should_match_the_nine_widths_of_the_printers_calculator
        actual = NEKO_TABLE.keys.to_h do |pages, paper|
          [[pages, paper], Spine.width_mm(pages, paper: Spine::PAPERS.fetch(paper), cover_paper: 0.23)]
        end

        assert_equal NEKO_TABLE, actual
      end

      # 切り上げの前に丸めないと、ちょうど 0.1mm の倍数の値（0.46 ＋ 4.74 ＝ 5.2）が 5.3 へ上がる
      def test_should_not_round_up_an_exact_tenth
        assert_in_delta 5.2, Spine.width_mm(1, paper: 9.48, cover_paper: 0.23), 1e-9
      end

      # --- 出どころの順と結果の行 ---

      def test_should_use_the_width_from_book_yml_first
        result = Spine.resolve(100, settings(width: '5.3mm', paper: '0.121mm'))

        assert_equal [5.3, :book_yml], [result.width_mm, result.source]
        assert_equal ['背幅 5.3mm（book.yml の値）', '印刷所の背幅の計算には「表紙込み 104 ページ」と入れてください'],
                     Spine.summary_lines(result)
      end

      def test_should_calculate_from_the_paper_when_no_width_is_written
        result = Spine.resolve(100, settings(paper: '0.095mm'))

        assert_equal [5.3, :paper], [result.width_mm, result.source]
        assert_equal '背幅 5.3mm（本文 100 ページ・紙 0.095mm で計算）', Spine.summary_lines(result).first
        assert_empty Spine.warnings(result)
      end

      def test_should_add_the_cover_paper_written_in_book_yml
        result = Spine.resolve(100, settings(paper: '0.095mm', cover_paper: '0.3mm'))

        assert_in_delta 5.4, result.width_mm, 1e-9 # 4.75 ＋ 0.6 ＝ 5.35 → 5.4
      end

      # 何も書かない本は上質 90kg で仮に組み、70〜110kg の幅を目安として示す（§2.2 の表の 3 行目）
      def test_should_build_with_a_provisional_width_and_show_the_range
        result = Spine.resolve(100, settings)

        assert_equal [6.6, :provisional, [5.3, 8.0]], [result.width_mm, result.source, result.range]
        assert_equal ['背幅の目安 5.3〜8.0mm（本文 100 ページ・上質紙 70〜110kg）。表紙は仮に 6.6mm で組みました',
                      '印刷所の背幅の計算には「表紙込み 104 ページ」と入れてください'],
                     Spine.summary_lines(result)
      end

      def test_should_warn_that_the_provisional_width_is_temporary
        warnings = Spine.warnings(Spine.resolve(100, settings))

        assert_equal [['くるみ表紙の背幅は、紙を決める前の仮の値です',
                       "→ 印刷所と紙を決めたら、印刷所の背幅の計算の値を config/book.yml の output.print_pdf.spine に書いてください\n" \
                       '  spine: { width: <計算の値>, pages: 104 }']],
                     warnings
      end

      # --- ページ数のずれ（§2.3） ---

      def test_should_warn_when_the_pages_differ_from_the_calculation
        result = Spine.resolve(108, settings(width: '5.3mm', pages: 104))

        assert_predicate result, :drifted?
        assert_equal [['くるみ表紙の背幅 5.3mm は、104 ページ（表紙込み）で計算した値です。今は 112 ページです',
                       "→ 印刷所の背幅の計算に 112 ページを入れ直し、config/book.yml の output.print_pdf.spine を書き直してください\n" \
                       '  spine: { width: <新しい値>, pages: 112 }']],
                     Spine.warnings(result)
        assert_in_delta 5.3, result.width_mm, 1e-9, 'ずれていても、書いた背幅のまま組む'
      end

      def test_should_not_warn_when_the_pages_match_or_are_not_written
        assert_empty Spine.warnings(Spine.resolve(100, settings(width: '5.3mm', pages: 104)))
        assert_empty Spine.warnings(Spine.resolve(108, settings(width: '5.3mm'))), 'pages が無ければずれを測れない'
      end

      # --- 背の字（§2.4・§4.3） ---

      def test_should_leave_the_spine_blank_below_three_millimetres
        thin = Spine.resolve(40, settings(paper: '0.095mm')) # 1.9 ＋ 0.46 ＝ 2.36 → 2.4

        refute_predicate thin, :lettering?
        assert_equal '背幅が 3mm に満たないので、背に字を入れませんでした', Spine.lettering_notice(thin)
        assert_nil Spine.lettering_notice(Spine.resolve(50, settings(width: '3mm')))
      end

      # --- book.yml の読み取り ---

      def test_should_read_the_spine_settings_from_book_yml
        config = Common.wrap_config(output: { print_pdf: { spine: { width: '5.3mm', pages: '104', paper: 0.095,
                                                                     cover_paper: '0.23mm' } } })

        assert_equal Spine::Settings.new(width: 5.3, pages: 104, paper: 0.095, cover_paper: 0.23), Spine.settings(config)
      end

      def test_should_read_unreadable_values_as_unwritten
        config = Common.wrap_config(output: { print_pdf: { spine: { width: 'abc', pages: 0, paper: '95μ', cover_paper: nil } } })

        assert_equal Spine::Settings.new(width: nil, pages: nil, paper: nil, cover_paper: nil), Spine.settings(config)
        assert_in_delta 6.6, Spine.resolve(100, Spine.settings(config)).width_mm, 1e-9, '表紙の紙は既定の 0.23mm で計算する'
      end

      # --- ページ数のそろえ（§4.7） ---

      def test_should_count_blank_pages_for_each_bookbinding
        actual = [101, 102, 103, 104].to_h do |pages|
          [pages, [Spine.blank_pages_needed(pages, :perfect), Spine.blank_pages_needed(pages, :saddle),
                   Spine.blank_pages_needed(pages, nil)]]
        end

        assert_equal({ 101 => [1, 3, 0], 102 => [0, 2, 0], 103 => [1, 1, 0], 104 => [0, 0, 0] }, actual)
      end

      def test_should_tell_how_many_blank_pages_were_added
        assert_equal '中綴じは 4 の倍数のページで製本するので、白紙のページを 2 枚足しました（本文 32 ページ）',
                     Spine.padding_notice(2, 32, :saddle)
        assert_equal '無線綴じは偶数のページで製本するので、白紙のページを 1 枚足しました（本文 102 ページ）',
                     Spine.padding_notice(1, 102, :perfect)
      end

      def test_should_warn_a_perfect_bound_book_under_twenty_pages
        assert_equal ['表紙込み 18 ページです。無線綴じは 20 ページ未満を受けない印刷所があります（ねこのしっぽ）',
                      '→ 申し込む印刷所の、無線綴じの最少のページ数を確かめてください'],
                     Spine.too_few_pages_warning(14, :perfect)
        assert_nil Spine.too_few_pages_warning(16, :perfect)
        assert_nil Spine.too_few_pages_warning(8, :saddle), '中綴じは薄い本の綴じ方なので知らせない'
      end

      private

      def settings(width: nil, pages: nil, paper: nil, cover_paper: '0.23mm')
        Spine.settings(Common.wrap_config(output: { print_pdf: { spine: { width:, pages:, paper:, cover_paper: } } }))
      end
    end
  end
end
