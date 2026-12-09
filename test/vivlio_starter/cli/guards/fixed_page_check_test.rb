# frozen_string_literal: true

# ================================================================
# Test: guards/fixed_page_check_test.rb
# ================================================================
# テスト対象:
#   Guards::FixedPageCheck（固定レイアウトの原稿の 🔴。picture-book-spec.md §2.2・§4.3）
#   - 🔴 だけを返す（🟡 は build page spreads の段が出す。二度出さない）
#   - catalog.yml の CHAPTERS: の順でページを数える
#   - リフローの本では何もしない
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'vivlio_starter/cli/loader'

module VivlioStarter
  module CLI
    class FixedPageCheckTest < Minitest::Test
      def test_should_stop_only_on_errors_in_catalog_order
        # 名前の順なら、10-mori の 1 ページの後で見開きは 2 ページから始まる。catalog.yml の順では 1 ページから
        violations = check({ '10-mori.md' => "@page\n\nことば\n",
                             '20-yoru.md' => "@spread image=images/nai.jpg\n\n@page image=images/p01.jpg\n" },
                           catalog: "CHAPTERS:\n  - 20-yoru\n  - 10-mori\n", layout: 'fixed')

        assert(violations.all?(&:error?))
        assert_equal ['contents/20-yoru.md:1 - 見開き（@spread）が 1 ページ（奇数）から始まっています',
                      'contents/20-yoru.md:1 - 絵のファイルが見つかりません: images/nai.jpg'], violations.map(&:message),
                     'p01.jpg の alt が無いのは 🟡 なので返さない'
        assert_match(/@page blank を入れてください/, violations.first.detail.first)
      end

      def test_should_pass_a_book_without_errors
        assert_empty check({ '10-mori.md' => "@page image=images/p01.jpg alt=\"森\"\n\nことば\n" },
                           catalog: "CHAPTERS:\n  - 10-mori\n", layout: 'fixed')
      end

      def test_should_say_nothing_about_a_reflowable_book
        assert_empty check({ '10-mori.md' => "@spread\n" }, catalog: "CHAPTERS:\n  - 10-mori\n", layout: 'reflowable')
      end

      private

      def check(files, catalog:, layout:)
        original = Common::CONFIG
        Dir.mktmpdir('vs-fixed-page') do |dir|
          Dir.chdir(dir) do
            FileUtils.mkdir_p(%w[config contents images])
            File.write('config/catalog.yml', catalog)
            File.write('images/p01.jpg', '')
            files.each { |name, text| File.write(File.join('contents', name), text) }
            Common.install_configuration!(Common.wrap_config({ page: { layout: } }))
            return Common.stub(:image_size, nil) { Guards::FixedPageCheck.new.validate }
          end
        end
      ensure
        Common.install_configuration!(original)
      end
    end
  end
end
