# frozen_string_literal: true

# ================================================================
# Test: chapter_numbering_test.rb
# ================================================================
# テスト対象:
#   Import::ChapterNumbering（lib/vivlio_starter/cli/import/chapter_numbering.rb）
#
# 検証内容（改善案 #231）:
#   - 番号の無い原稿に、Re:VIEW の catalog.yml の順で番号を振る（前書き 00・本文 01・付録 90・後書き 99）
#   - 番号の付いた原稿は番号を変えず、番号の無い原稿には直前の原稿の次の空き番号を当てる
#   - 二つ目以降の前書きは 00 の後ろ、後書きは 99 の手前の空き番号
#   - 大文字と `_` は vs create と同じく整える
# ================================================================

require_relative '../../../test_helper'
require 'vivlio_starter/cli/common'
require 'vivlio_starter/cli/import/chapter_numbering'

module VivlioStarter
  module CLI
    module Import
      class ChapterNumberingTest < Minitest::Test
        def sections(preface: [], chapters: [], appendices: [], postface: [])
          { 'PREDEF' => preface, 'CHAPS' => chapters, 'APPENDIX' => appendices, 'POSTDEF' => postface }
        end

        def test_should_number_each_section_in_catalog_order
          renames = ChapterNumbering.assign(sections(preface: %w[preface], chapters: %w[intro tutorial],
                                                     appendices: %w[faq], postface: %w[postface]))

          assert_equal({ 'preface' => '00-preface', 'intro' => '01-intro', 'tutorial' => '02-tutorial',
                         'faq' => '90-faq', 'postface' => '99-postface' }, renames)
        end

        # Re:VIEW Starter の雛形の形（番号付き）は名前を変えない。混ざった番号の無い原稿は、直前の原稿の次の空き番号
        def test_should_keep_numbers_and_fill_the_next_free_number
          renames = ChapterNumbering.assign(sections(preface: %w[00-preface], chapters: %w[01-install intro 03-syntax tips],
                                                     appendices: %w[92-filelist books], postface: %w[99-postface]))

          assert_equal({ 'intro' => '02-intro', 'tips' => '04-tips', 'books' => '93-books' }, renames)
        end

        def test_should_number_extra_prefaces_after_00_and_extra_postfaces_before_99
          renames = ChapterNumbering.assign(sections(preface: %w[preface thanks], chapters: %w[intro],
                                                     postface: %w[afterword colophon]))

          assert_equal({ 'preface' => '00-preface', 'thanks' => '01-thanks', 'intro' => '02-intro',
                         'afterword' => '98-afterword', 'colophon' => '99-colophon' }, renames)
        end

        def test_should_normalize_capitals_and_underscores
          renames = ChapterNumbering.assign(sections(chapters: %w[Intro_Guide 2_Next]))

          assert_equal({ 'Intro_Guide' => '01-intro-guide', '2_Next' => '02-next' }, renames)
        end

        # 番号として読めない名前は触らない。整えられない名前は番号だけを足す（どちらもビルドの前の検査が直し方を示す）
        def test_should_leave_odd_names_to_the_build_check
          renames = ChapterNumbering.assign(sections(chapters: %w[100-x intro はじめに]))

          assert_equal({ 'intro' => '01-intro', 'はじめに' => '02-はじめに' }, renames)
        end
      end
    end
  end
end
