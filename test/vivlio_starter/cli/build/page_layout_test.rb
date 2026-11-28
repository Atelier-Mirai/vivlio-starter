# frozen_string_literal: true

# ================================================================
# Test: page_layout_test.rb
# ================================================================
# テスト対象:
#   - vivliostyle size 解決（Epub::Config.resolve_page_size）
#   - CSS break-before: recto による右ページ始まり
#   - 奥付の偶数ページ配置（空白ページ挿入）
#   - 画像オーバーフロー防止 CSS
#
# 設計方針:
#   - PDF を実際にビルドせずにロジックを検証
#   - CSS ファイルの内容チェックで break-before を確認
#   - insert_blank_page_before_colophon のロジックをユニットテスト
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'vivlio_starter/cli/common'
require 'vivlio_starter/cli/build'
require 'vivlio_starter/cli/pre_process/css_updater'
require 'vivlio_starter/cli/pre_process/book_settings_css'

module VivlioStarter
  module CLI
    # ================================================================
    # vivliostyle.config.js size プロパティのテスト
    # ================================================================
    class VivliostyleConfigSizeTest < Minitest::Test
      def test_resolve_page_size_returns_a5_for_a5_preset
        config = Common.wrap_config(page: { size: 'A5' })
        size = Build::Epub::Config.resolve_page_size(config)
        assert_equal 'A5', size
      end

      def test_resolve_page_size_returns_a5_when_page_nil
        size = Build::Epub::Config.resolve_page_size(Common.wrap_config(page: nil))
        assert_equal 'A5', size
      end

      def test_resolve_page_size_returns_dimensions_when_no_size_key
        config = Common.wrap_config(page: { width: '182mm', height: '257mm' })
        size = Build::Epub::Config.resolve_page_size(config)
        assert_equal '182mm 257mm', size
      end

      def test_resolve_page_size_returns_b5_for_b5_preset
        config = Common.wrap_config(page: { size: 'B5' })
        size = Build::Epub::Config.resolve_page_size(config)
        assert_equal 'B5', size
      end

      def test_resolve_page_size_normalizes_case
        config = Common.wrap_config(page: { size: 'a4' })
        size = Build::Epub::Config.resolve_page_size(config)
        assert_equal 'A4', size
      end

      # 小説の判型（novel-vertical-spec.md §4.1）は寸法で渡す。新書・四六は Vivliostyle が知らず、
      # Vivliostyle の B6 は ISO の 125×176mm で、vs の B6（JIS の 128×182mm）と違うため
      def test_should_pass_the_novel_sizes_by_dimensions
        resolve = ->(size) { Build::Epub::Config.resolve_page_size(Common.wrap_config(page: { size: })) }

        assert_equal '128mm 182mm', resolve.('B6')
        assert_equal '103mm 182mm', resolve.('SHINSHO')
        assert_equal '127mm 188mm', resolve.('SHIROKU')
        assert_equal '105mm 148mm', resolve.('BUNKO')
        assert_equal 'LETTER', resolve.('Letter'), 'vs の表に無い名前は今までどおりそのまま渡す'
      end

      # 注: ルート vivliostyle.config.js の size 検証は手動フロー撤去
      # （vivlioverso-manual-flow-removal-spec.md）に伴い削除。生成 config の
      # size は vivliostyle_config_writer_test.rb が検証する。
    end

    # ================================================================
    # CSS break-before: recto のテスト
    # ================================================================
    class CssBreakBeforeTest < Minitest::Test
      STYLESHEETS_DIR = 'stylesheets'

      def test_toc_css_has_break_before_recto
        css = read_css('pages/toc.css')
        assert_match(/break-before:\s*recto/, css,
                     'pages/toc.css に break-before: recto が含まれていること')
      end

      def test_heading_css_has_break_before_recto
        css = read_css('parts/heading.css')
        assert_match(/break-before:\s*recto/, css,
                     'parts/heading.css に break-before: recto が含まれていること')
      end

      def test_glossary_css_has_break_before_recto
        css = read_css('pages/glossary.css')
        assert_match(/break-before:\s*recto/, css,
                     'pages/glossary.css に break-before: recto が含まれていること')
      end

      def test_index_css_has_break_before_recto
        css = read_css('pages/index.css')
        assert_match(/break-before:\s*recto/, css,
                     'pages/index.css に break-before: recto が含まれていること')
      end

      def test_postface_css_has_break_before_recto
        css = read_css('pages/postface.css')
        assert_match(/break-before:\s*recto/, css,
                     'pages/postface.css に break-before: recto が含まれていること')
      end

      # 前付・奥付は本文スパインの末尾に相乗りするため、単独ドキュメントだった頃に
      # @page :nth(1) が消していた柱を、名前付きページ側で明示的に消す必要がある。
      # 消し忘れると直前の章のタイトルが string() に残ったまま出る。
      def test_front_and_back_matter_named_pages_suppress_running_head
        { 'pages/titlepage.css' => 'titlepage', 'pages/legalpage.css' => 'legalpage',
          'pages/colophon.css' => 'colophon' }.each do |file, page_name|
          block = named_page_block(read_css(file), page_name)

          assert_match(/@top-right\s*\{\s*content:\s*none;?\s*\}/m, block,
                       "#{file} の @page #{page_name} が柱を消していること")
        end
      end

      # ノド／小口は @page :left / :right が表裏で入れ替える。相乗りすると本文の
      # ページ数次第で表裏が変わるため、名前付きページ側で綴じ側を固定する。
      # 本扉＝右ページ（ノドが左）、権利ページと奥付＝左ページ（ノドが右）。
      def test_front_and_back_matter_named_pages_pin_the_gutter
        title = named_page_block(read_css('pages/titlepage.css'), 'titlepage')

        assert_match(/margin-left:\s*var\(--book-page-margin-inner\)/, title, '本扉のノドは左であること')
        assert_match(/margin-right:\s*var\(--book-page-margin-outer\)/, title, '本扉の小口は右であること')

        { 'pages/legalpage.css' => 'legalpage', 'pages/colophon.css' => 'colophon' }.each do |file, page_name|
          block = named_page_block(read_css(file), page_name)

          assert_match(/margin-left:\s*var\(--book-page-margin-outer\)/, block, "#{file} の小口は左であること")
          assert_match(/margin-right:\s*var\(--book-page-margin-inner\)/, block, "#{file} のノドは右であること")
        end
      end

      # 生成 CSS（book-settings.css）は page.chapter_pagebreak: verso のとき裸の body へ
      # break-before: verso を出す。打ち消さないと前付・奥付の前に白紙が挟まり、
      # 結合時の切り出し位置がずれる。book-settings.css は settings 層で読まれ、ページの CSS
      # （pages 層）の打ち消しには詳細度が高くても勝つので、打ち消しは生成 CSS の側に置く。
      def test_front_and_back_matter_cancel_the_generated_pagebreak
        css = PreProcessCommands::BookSettingsCss.chapter_pagebreak_rule({ chapter_pagebreak: 'verso' })

        %w[titlepage legalpage colophon].each do |klass|
          assert_match(/body\.#{klass}[^{]*\{[^}]*break-before:\s*auto/m, css,
                       "生成 CSS が body.#{klass} で break-before を打ち消していること")
        end
      end

      private

      def read_css(filename)
        File.read(File.join(STYLESHEETS_DIR, filename), encoding: 'utf-8')
      end

      # `@page <name> { ... }` の中身を取り出す。マージンボックスの入れ子があるため
      # 素朴な `[^}]*` では途中で切れる。深さを数えて閉じ括弧まで読む。
      def named_page_block(css, page_name)
        start = css.index(/@page\s+#{page_name}\s*\{/) or return ''

        depth = 0
        css[start..].each_char.with_index do |ch, i|
          depth += 1 if ch == '{'
          next unless ch == '}'

          depth -= 1
          return css[start, i + 1] if depth.zero?
        end
        ''
      end
    end

    # ================================================================
    # 画像オーバーフロー防止 CSS のテスト
    # ================================================================
    class CssImageOverflowTest < Minitest::Test
      def test_base_css_has_image_max_inline_size
        css = File.read('stylesheets/base/elements.css', encoding: 'utf-8')
        assert_match(/img\s*\{[^}]*max-inline-size:\s*100%/m, css,
                     'base/elements.css に img { max-inline-size: 100% } が含まれていること')
      end
    end

    # ================================================================
    # 囲みの分割（改善案 #162）
    # ================================================================
    # コラムは分けてよく、短い囲みは分けない。.split / .keep は囲みの既定と特異度が同じなので、
    # 既定に勝つ位置に置く。v2 では utilities 層（utilities/pagebreak.css）に置き、層の順で
    # parts 層（parts/box.css）の既定に勝たせる（1.x は chapter-common.css の中の順で勝たせていた）。
    class CssBoxBreakTest < Minitest::Test
      def setup
        @box = File.read('stylesheets/parts/box.css', encoding: 'utf-8')
        @utilities = File.read('stylesheets/utilities/pagebreak.css', encoding: 'utf-8')
      end

      def test_should_keep_short_boxes_but_let_columns_split
        avoid_group = @box[/\.tip,\s*\.memo,\s*\.note,\s*\.notice\s*\{\s*break-inside:\s*avoid;/]
        refute_nil avoid_group, '.tip・.memo・.note・.notice は break-inside: avoid のまま'
        refute_match(/\.column,\s*\.tip,[^}]*break-inside:\s*avoid/m, @box,
                     '.column を break-inside: avoid の組へ戻さない')
      end

      def test_should_place_split_and_keep_after_box_defaults
        assert_match(/^\.split\s*\{\s*break-inside:\s*auto;/, @utilities, '.split の規則があること')
        assert_match(/^\.keep\s*\{\s*break-inside:\s*avoid;/, @utilities, '.keep の規則があること')

        writer = VivlioStarter::CLI::Css::EntryWriter
        assert_operator writer::LAYERS.index('utilities'), :>, writer::LAYERS.index('parts'),
                        'utilities 層は parts 層より後ろ（.split・.keep が囲みの既定に勝つ）'
        assert_includes writer::BODY_UTILITIES, 'utilities/pagebreak.css'
        assert_includes writer::BODY_PARTS, 'parts/box.css'
      end

      def test_should_keep_column_title_with_first_line
        assert_match(/:is\(\.column, \.split\) > \.strong-heading:first-child\s*\{\s*break-after:\s*avoid;/,
                     @box, '分割する囲みの先頭の太字の題は、続く行と離さない')
      end
    end

    # ================================================================
    # 奥付偶数ページ配置ロジックのテスト
    # ================================================================
    class ColophonPageParityTest < Minitest::Test
      def setup
        @merger = VivlioStarter::CLI::Build::PdfMerger
      end

      # 検証したいのは parity 判定だけなので、改丁設定は「面を問わない（any）」以外に
      # 固定する。固定しないと config/book.yml の chapter_pagebreak 次第で
      # 早期 return に入り、判定を素通りしたまま緑になる。
      def with_paged_colophon(&) = @merger.stub(:chapter_pagebreak_any?, false, &)

      def segment(role, path, pages)
        VivlioStarter::CLI::Build::PdfMerger::Segment.new(role:, path:, range: '1-z', pages:)
      end

      def test_insert_blank_when_body_pages_even
        # カバー除外後の本文ページ数が偶数 → 空白ページ挿入が必要
        # covers/ は除外、前付=2, 本文=8 → total=10(偶数)
        segments = [
          segment(:cover_front,  'covers/front.pdf',           1),
          segment(:front_matter, '_titlepage_legalpage.pdf',   2),
          segment(:body,         '_sections.pdf',              8),
          segment(:colophon,     '_colophon.pdf',              1)
        ]

        with_paged_colophon do
          VivlioStarter::CLI::Build::Utilities.stub(:ensure_blank_page_pdf, '_blank_before_colophon.pdf') do
            result = @merger.send(:insert_blank_page_before_colophon, segments)
            roles = result.map(&:role)

            assert_includes roles, :blank, '偶数ページ数のとき空白ページが挿入されること'
            assert roles.index(:blank) < roles.index(:colophon), '空白ページは奥付の前に配置されること'
          end
        end
      end

      def test_no_blank_when_body_pages_odd
        # カバー除外後の本文ページ数が奇数 → 空白ページ不要
        # covers/ は除外、前付=2, 本文=9 → total=11(奇数)
        segments = [
          segment(:cover_front,  'covers/front.pdf',           1),
          segment(:front_matter, '_titlepage_legalpage.pdf',   2),
          segment(:body,         '_sections.pdf',              9),
          segment(:colophon,     '_colophon.pdf',              1)
        ]

        with_paged_colophon do
          result = @merger.send(:insert_blank_page_before_colophon, segments)

          refute_includes result.map(&:role), :blank, '奇数ページ数のとき空白ページは挿入されないこと'
        end
      end

      def test_cover_excluded_from_parity
        # カバー(1p)を含めると偶数(12)だが、除外すると奇数(11) → 挿入なし
        segments = [
          segment(:cover_front,  'covers/frontcover_rgb.pdf',  1),
          segment(:front_matter, '_titlepage_legalpage.pdf',   2),
          segment(:body,         '_sections.pdf',              9),
          segment(:colophon,     '_colophon.pdf',              1)
        ]

        with_paged_colophon do
          result = @merger.send(:insert_blank_page_before_colophon, segments)

          refute_includes result.map(&:role), :blank, 'カバーを除外した本文ページ数が奇数なら空白挿入なし'
        end
      end

      def test_no_colophon_in_files_returns_unchanged
        segments = [
          segment(:front_matter, '_titlepage_legalpage.pdf', 2),
          segment(:body,         '_sections.pdf',            9)
        ]

        with_paged_colophon do
          assert_equal segments, @merger.send(:insert_blank_page_before_colophon, segments),
                       '奥付がない場合は区間列が変更されないこと'
        end
      end

      def test_zero_page_count_returns_unchanged
        segments = [
          segment(:front_matter, '_titlepage_legalpage.pdf', 0),
          segment(:body,         '_sections.pdf',            0),
          segment(:colophon,     '_colophon.pdf',            0)
        ]

        with_paged_colophon do
          result = @merger.send(:insert_blank_page_before_colophon, segments)

          refute_includes result.map(&:role), :blank, 'ページ数 0 のとき空白ページは挿入されないこと'
        end
      end

      # 前付・奥付が本文 PDF に相乗りしていると 3 区間すべてが同じファイルを指す。
      # parity 判定がパスの綴りでなく role を見ていることを固定する。
      def test_parity_uses_role_not_path_when_matter_is_embedded
        sections = '_sections.pdf'
        segments = [
          segment(:front_matter, sections, 2),
          segment(:body,         sections, 8),
          segment(:colophon,     sections, 1)
        ]

        with_paged_colophon do
          VivlioStarter::CLI::Build::Utilities.stub(:ensure_blank_page_pdf, '_blank_before_colophon.pdf') do
            result = @merger.send(:insert_blank_page_before_colophon, segments)

            assert_includes result.map(&:role), :blank,
                            '同一ファイルの 3 区間でも前方 10 ページを数えて空白を挿入できること'
          end
        end
      end
    end

    # vivliostyle.config.js の size/title 同期テストは P3-4 で全文生成
    # （Build::VivliostyleConfigWriter）へ移行したため撤去した。
    # 生成の検証は test/vivlio_starter/cli/build/vivliostyle_config_writer_test.rb を参照。

    # ================================================================
    # calculate_align_max_width のテスト
    #
    # Vivliostyle が `min(26em, max-content)` を未対応なため、
    # CSS カスタムプロパティ `--align-max-width` として判型別に値を供給する。
    # 詳細は vivliostyle_warnings_spec.md 参照。
    # ================================================================
    class CalculateAlignMaxWidthTest < Minitest::Test
      CssUpdater = VivlioStarter::CLI::PreProcessCommands::CssUpdater

      def test_a5_returns_26em
        assert_equal '26em', CssUpdater.calculate_align_max_width('148mm')
      end

      def test_b5_jis_returns_36em
        assert_equal '36em', CssUpdater.calculate_align_max_width('182mm')
      end

      def test_b5_iso_returns_36em
        assert_equal '36em', CssUpdater.calculate_align_max_width('176mm')
      end

      def test_a4_returns_40em
        assert_equal '40em', CssUpdater.calculate_align_max_width('210mm')
      end

      def test_larger_than_a4_returns_40em
        assert_equal '40em', CssUpdater.calculate_align_max_width('257mm')
      end

      def test_invalid_value_falls_back_to_40em
        assert_equal '40em', CssUpdater.calculate_align_max_width('')
        assert_equal '40em', CssUpdater.calculate_align_max_width(nil)
      end

      def test_a5_boundary_155mm_returns_26em
        assert_equal '26em', CssUpdater.calculate_align_max_width('155mm')
      end

      def test_just_over_a5_boundary_returns_36em
        assert_equal '36em', CssUpdater.calculate_align_max_width('160mm')
      end
    end
  end
end
