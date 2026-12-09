# frozen_string_literal: true

# ================================================================
# Test: guards/fixed_layout_catalog_check_test.rb
# ================================================================
# テスト対象:
#   Guards::FixedLayoutCatalogCheck（固定レイアウトの本の分冊と、CHAPTERS: 以外の区分の 🔴。
#   picture-book-spec.md §1.3・§2.1）
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'vivlio_starter/cli/common'
require 'vivlio_starter/cli/guards'

module VivlioStarter
  module CLI
    class FixedLayoutCatalogCheckTest < Minitest::Test
      def test_should_stop_a_fixed_layout_book_with_other_sections
        violations = check(<<~YAML, layout: 'fixed')
          PREFACE:
            - 00-preface
          CHAPTERS:
            - 01-mori
          APPENDICES:
          POSTFACE:
            - 99-postface
        YAML

        assert_equal %i[error error], violations.map(&:severity)
        assert_equal ['config/catalog.yml:1 - 固定レイアウト（絵本）の本では、PREFACE: の区分を使えません',
                      'config/catalog.yml:6 - 固定レイアウト（絵本）の本では、POSTFACE: の区分を使えません'],
                     violations.map(&:message), '中身の無い APPENDICES: は止めない'
        assert_equal ['→ 00-preface などを CHAPTERS: の並びへ移してください（ページは CHAPTERS: に書いた順につながります）'],
                     violations.first.detail
      end

      def test_should_stop_a_fixed_layout_book_with_volumes
        violations = check(<<~YAML, layout: 'fixed')
          VOLUMES:
            - name: 上巻
              id: upper
              CHAPTERS:
                - 01-mori
        YAML

        assert_equal ['config/catalog.yml:1 - 固定レイアウト（絵本）の本は、巻に分けられません'], violations.map(&:message)
        assert(violations.all?(&:error?))
      end

      def test_should_pass_a_fixed_layout_book_with_chapters_only
        assert_empty check("CHAPTERS:\n  - 01-mori\n  - 02-yoru\n", layout: 'fixed')
      end

      def test_should_say_nothing_about_a_reflowable_book
        assert_empty check("PREFACE:\n  - 00-preface\nCHAPTERS:\n  - 01-intro\n", layout: 'reflowable')
      end

      private

      def check(catalog, layout:)
        original = Common::CONFIG
        Dir.mktmpdir('vs-fixed-catalog') do |dir|
          Dir.chdir(dir) do
            FileUtils.mkdir_p('config')
            File.write('config/catalog.yml', catalog)
            Common.install_configuration!(Common.wrap_config({ page: { layout: } }))
            return Guards::FixedLayoutCatalogCheck.new.validate
          end
        end
      ensure
        Common.install_configuration!(original)
      end
    end
  end
end
