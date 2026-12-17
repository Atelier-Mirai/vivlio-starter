# frozen_string_literal: true

require_relative '../../test_helper'
require 'vivlio_starter/cli/import'
require 'tmpdir'
require 'fileutils'
require 'stringio'

module VivlioStarter
  module CLI
    # 章をまたぐ処理（ラベルの一意化・catalog の読み取り）
    class ImportCommandsTest < Minitest::Test
      def setup
        @report = Import::ReReport.new
      end

      def chapter(basename, markdown, labels, dropped_labels: [])
        ImportCommands::Chapter.new(basename:, markdown:, labels:, dropped_labels:, lines: markdown.lines.size)
      end

      # ================================================================
      # 取り込みの前の確認（既存の contents/ などを消すので省けない）
      # ================================================================
      def with_review_project(input)
        Dir.mktmpdir do |dir|
          FileUtils.mkdir_p(["#{dir}/review/contents", "#{dir}/book/contents"])
          File.write("#{dir}/review/catalog.yml", "CHAPS:\n  - a.re\n")
          File.write("#{dir}/review/contents/a.re", "= 題\n")
          File.write("#{dir}/book/contents/11-mine.md", "# 著者の原稿\n")
          original = $stdin
          $stdin = input
          Dir.chdir("#{dir}/book") { yield "#{dir}/review" }
        ensure
          $stdin = original
        end
      end

      def test_import_stops_when_it_cannot_ask
        with_review_project(StringIO.new("y\n")) do |review|
          status = nil
          out, err = capture_io { status = ImportCommands.execute_import(review) }

          assert_equal 1, status
          assert_includes out + err, '端末から vs import を実行してください'
          assert_path_exists 'contents/11-mine.md'
        end
      end

      def test_import_keeps_the_manuscript_when_the_answer_is_no
        terminal = StringIO.new("n\n")
        terminal.define_singleton_method(:tty?) { true }

        with_review_project(terminal) do |review|
          status = nil
          capture_io { status = ImportCommands.execute_import(review) }

          assert_equal 1, status
          assert_path_exists 'contents/11-mine.md'
        end
      end

      # contents/ は取り込み元にもあるので、どちらを削除するのかを確認の前に示す
      def test_import_shows_which_contents_is_deleted_before_asking
        terminal = StringIO.new("n\n")
        terminal.define_singleton_method(:tty?) { true }

        with_review_project(terminal) do |review|
          out, err = capture_io { ImportCommands.execute_import(review) }

          assert_includes out + err, "移行先（#{Dir.pwd}）の次のディレクトリを削除して作り直します"
          assert_includes out + err, "取り込み元（#{review}）は読み取るだけで、変更しません"
        end
      end

      # 取り込み元の中で実行すると、作り直す contents/ が取り込み元の原稿そのものになる
      def test_import_refuses_to_run_inside_the_source_project
        terminal = StringIO.new("y\n")
        terminal.define_singleton_method(:tty?) { true }

        with_review_project(terminal) do |review|
          Dir.chdir(review) do
            status = nil
            out, err = capture_io { status = ImportCommands.execute_import('.') }

            assert_equal 1, status
            assert_includes out + err, '移行先と重なっています'
            assert_path_exists 'contents/a.re'
          end
        end
      end

      # 取り込み元が移行先の contents/ の下にあっても、作り直すと一緒に失われる
      def test_import_refuses_a_source_under_the_directories_it_recreates
        terminal = StringIO.new("y\n")
        terminal.define_singleton_method(:tty?) { true }

        with_review_project(terminal) do |review|
          FileUtils.mv(review, 'contents/review')
          status = nil
          out, err = capture_io { status = ImportCommands.execute_import('contents/review') }

          assert_equal 1, status
          assert_includes out + err, '移行先と重なっています'
          assert_path_exists 'contents/review/contents/a.re'
        end
      end

      # ================================================================
      # コードブロックの言語名の推定（code-language-detection-spec.md §8.10）
      # ================================================================
      # 推定器（Guesslang）は差し替えて Node なしで走らせる
      class FakeGuesser
        def initialize(confidence) = @confidence = confidence
        def available? = true

        def guess(requests)
          requests.to_h { [it.id, Lint::CodeLanguageGuesser::Guess.new(language: 'c', confidence: @confidence)] }
        end
      end

      # 確かなものは書き込み、取り込みのブロックの閉じ ``` は新しいフェンスと読まない
      def test_should_write_estimated_languages_after_all_chapters_are_rendered
        markdown = "```include:star1/greeting.c\n```\n\n```\n#include <math.h>\nprintf(\"%f\", M_PI);\n```\n"
        chapters = [chapter('11-exercises', markdown, [])]

        result = Lint::CodeLanguageGuesser.stub(:new, FakeGuesser.new(0.9)) do
          ImportCommands.infer_code_languages(chapters, @report)
        end

        assert_includes result.first.markdown, "```c\n#include <math.h>"
        assert_includes result.first.markdown, "```include:star1/greeting.c\n```"
        assert_equal 1, @report.counted(:code_language)
      end

      # 確かめきれないものは言語名なしで残す（あとで vs lint が「〜らしい」と提案できるように）
      def test_should_leave_unconfirmed_code_without_language
        markdown = "```include:star1/greeting.c\n```\n\n```\nint y; // 年\nint m; // 月\n```\n"
        chapters = [chapter('11-exercises', markdown, [])]

        result = Lint::CodeLanguageGuesser.stub(:new, FakeGuesser.new(0.05)) do
          ImportCommands.infer_code_languages(chapters, @report)
        end

        assert_equal markdown, result.first.markdown
        assert_equal 0, @report.counted(:code_language)
      end

      # ================================================================
      # ラベルの一意化（re-direct-import-spec.md §3.6）
      # ================================================================
      # Re:VIEW は章内で一意ならよいが、Vivlio は本全体で一意でなければならない
      def test_should_rename_labels_duplicated_across_chapters
        chapters = [
          chapter('01-intro', "** 表 @tbl1 **\n\n@tbl1 を参照。\n", ['tbl1']),
          chapter('02-basic', "** 表 @tbl1 **\n\n@tbl1 を参照。\n", ['tbl1'])
        ]

        result = ImportCommands.unify_labels(chapters, @report)

        assert_includes result[0].markdown, '@01-intro-tbl1'
        assert_includes result[1].markdown, '@02-basic-tbl1'
        assert_equal 2, @report.counted(:relabel)
      end

      # 報告は記法ごとに畳まれ、文言は最初の 1 件のものが出る。ラベルごとに分けて、
      # 文言のラベル名がまとめた全箇所に当てはまるようにする（場所は章のファイル名だけ）
      def test_should_report_each_renamed_label_separately
        chapters = [
          chapter('01-intro', "** 表 @tbl1 **\n\n** 図 @fig1 **\n", %w[tbl1 fig1]),
          chapter('02-basic', "** 表 @tbl1 **\n\n** 図 @fig1 **\n", %w[tbl1 fig1])
        ]

        ImportCommands.unify_labels(chapters, @report)
        output, = capture_io { @report.emit! }

        assert_includes output, '01-intro.re、02-basic.re: 章をまたいで重複したラベル tbl1 を'
        assert_includes output, '01-intro.re、02-basic.re: 章をまたいで重複したラベル fig1 を'
      end

      # ================================================================
      # キャプションが空で落としたラベル
      # ================================================================
      # 参照の無いラベルは落としても紙面が変わらないので知らせない。参照があれば、
      # 別の章からの参照でも知らせる
      def test_should_report_only_dropped_labels_that_are_referenced
        chapters = [
          chapter('01-intro', "![](a.webp)\n\n![](b.webp)\n", [],
                  dropped_labels: [{ id: 'fig-a', line: 3 }, { id: 'fig-b', line: 5 }]),
          chapter('02-basic', "@fig-a のとおり。\n", [])
        ]

        ImportCommands.report_referenced_dropped_labels(chapters, @report)

        assert_pattern do
          @report.findings => [{ level: :degraded, kind: 'dropped-label:fig-a', file: '01-intro.re', line: 3 }]
        end
      end

      # 重複しなかった ID は、著者が覚えている名前のまま残す
      def test_should_keep_unique_labels_untouched
        chapters = [
          chapter('01-intro', "** 図 @fig-a **\n", ['fig-a']),
          chapter('02-basic', "** 図 @fig-b **\n", ['fig-b'])
        ]

        result = ImportCommands.unify_labels(chapters, @report)

        assert_equal '@fig-a', result[0].markdown[/@fig-a/]
        assert_equal 0, @report.counted(:relabel)
      end

      # 似た名前のラベルを巻き込まない（@fig1 の置換が @fig10 に及ばない）
      def test_should_not_touch_labels_with_longer_names
        chapters = [
          chapter('01-intro', "@fig1 と @fig10\n", %w[fig1 fig10]),
          chapter('02-basic', "@fig1\n", ['fig1'])
        ]

        result = ImportCommands.unify_labels(chapters, @report)

        assert_includes result[0].markdown, '@01-intro-fig1 と @fig10'
      end

      # ================================================================
      # catalog の読み取り（同 §6.1）
      # ================================================================
      # catalog に載っていない .re は原稿ではない（書きかけ・没の章が残っている）
      def test_should_read_chapters_from_catalog_in_order
        Dir.mktmpdir('import_test') do |dir|
          File.write(File.join(dir, 'catalog.yml'), <<~YAML, encoding: 'utf-8')
            PREDEF:
              - 00-preface.re
            CHAPS:
              - 導入篇:
                - 01-intro.re
                # - draft.re
            APPENDIX:
              - 91-books.re
            POSTDEF:
              - 99-postface.re
          YAML
          ImportCommands.instance_variable_set(:@starter_dir, dir)

          assert_equal %w[00-preface 01-intro 91-books 99-postface], ImportCommands.catalog_chapters
        end
      end

      # ================================================================
      # 番号の無い原稿の名前（改善案 #231）
      # ================================================================
      # 雛形の見本（原稿・画像・動画・コード）を片付け、空の入れ物を用意する
      def test_should_clear_the_scaffold_samples_including_videos
        Dir.mktmpdir('import_test') do |dir|
          Dir.chdir(dir) do
            FileUtils.mkdir_p(%w[contents images/23-figures videos/23-figures codes])
            File.write('contents/23-figures.md', "# 画像と図版\n")
            File.write('images/23-figures/haruka-mirai.jpg', 'jpg')
            File.write('videos/23-figures/haruka-mirai.mp4', 'mp4')

            ImportCommands.cleanup_existing_directories!

            %w[contents images videos codes].each { assert_empty Dir.children(it), "#{it}/ は空にする" }
          end
        end
      end

      # ================================================================
      # 原稿・catalog.yml・画像のフォルダを、番号を付けた同じ名前にそろえる
      def test_should_number_chapters_in_contents_catalog_and_images
        Dir.mktmpdir('import_test') do |dir|
          review = File.join(dir, 'review')
          FileUtils.mkdir_p(["#{review}/contents", "#{dir}/book/contents", "#{dir}/book/images/intro"])
          File.write("#{review}/catalog.yml", "PREDEF:\n  - preface.re\n\nCHAPS:\n  - 入門:\n    - intro.re\n  # - draft.re\n\nAPPENDIX:\n\nPOSTDEF:\n")
          File.write("#{dir}/book/images/intro/fig.webp", 'webp')
          ImportCommands.instance_variable_set(:@starter_dir, review)

          Dir.chdir("#{dir}/book") do
            out, = capture_io do
              ImportCommands.number_chapters!
              ImportCommands.write_chapters!([chapter('preface', "# はじめに\n", []), chapter('intro', "# 入門\n", [])])
              ImportCommands.rename_image_dirs!
              Import::YamlProcessor.convert_catalog!(review, renames: ImportCommands.renames)
            end

            assert_includes out, '💡 章の名前 2 件に、catalog.yml の順で番号を付けました（preface → 00-preface、intro → 01-intro）'
            assert_equal %w[00-preface.md 01-intro.md], Dir.children('contents').sort
            assert_path_exists 'images/01-intro/fig.webp'
            refute_path_exists 'images/intro'
            assert_equal "PREFACE:\n  - 00-preface\n\nCHAPTERS:\n  - 入門:\n    - 01-intro\n  # - draft\n\nAPPENDICES:\n\nPOSTFACE:\n",
                         File.read('config/catalog.yml')
          end
        ensure
          ImportCommands.instance_variable_set(:@renames, nil)
        end
      end

      # ================================================================
      # all という名前の章（改善案 #230）
      # ================================================================
      # 取り込んだ原稿はそのまま残し、vs build all と重なる名前の章に、改名のコマンドを添えて知らせる
      def test_should_suggest_renaming_an_imported_chapter_named_all
        Dir.mktmpdir('import_test') do |dir|
          Dir.chdir(dir) do
            FileUtils.mkdir_p(%w[config contents])
            File.write('config/catalog.yml', "CHAPTERS:\n  - 01-intro\n  - 03-all\n")
            %w[01-intro 03-all].each { File.write("contents/#{it}.md", "# #{it}\n") }

            out, err = capture_io { ImportCommands.warn_reserved_chapter_names }

            assert_includes out + err, '🟡 all という名前の章は、vs build all（本全体、分冊の本では全巻を組む指定）と重なります'
            assert_includes out + err, '- contents/03-all.md'
            assert_includes out + err, '→ vs rename 03-all 03-all-chapters'
            assert_path_exists 'contents/03-all.md'
          end
        end
      end

      def test_should_say_nothing_without_a_chapter_named_all
        Dir.mktmpdir('import_test') do |dir|
          Dir.chdir(dir) do
            FileUtils.mkdir_p(%w[config contents])
            File.write('config/catalog.yml', "CHAPTERS:\n  - 01-intro\n  - 02-all-in-one\n")
            %w[01-intro 02-all-in-one].each { File.write("contents/#{it}.md", "# #{it}\n") }

            out, err = capture_io { ImportCommands.warn_reserved_chapter_names }

            assert_empty out + err
          end
        end
      end
    end
  end
end
