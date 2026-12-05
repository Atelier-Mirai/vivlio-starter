# frozen_string_literal: true

require_relative '../chapter_names'

module VivlioStarter
  module CLI
    module Import
      # Re:VIEW の原稿の名前を、Vivlio Starter の章の名前（2 桁の番号とスラッグ。ChapterNames::VALID_BASENAME）
      # にそろえる（改善案 #231）。
      #
      # Re:VIEW Starter は番号の無い名前（`intro.re`）も許すが、Vivlio Starter の章は番号で始まる。
      # 番号の無い原稿には、Re:VIEW の catalog.yml に書かれた順に番号を振る。区分ごとの始まりは
      # 前書き 00・本文 01・付録 90 で、目次で直前にある原稿の番号の次の空き番号を当てる（本文は 01 から続けて振る）。
      # 後書きは 99 から手前へ、空き番号を目次の順に当てる。番号の付いた原稿は番号を変えない。
      # 区分は catalog.yml の書き場所で決まるので、番号が別の区分の範囲に入っても、その区分として組まれる。
      #
      # 大文字と `_` は vs create と同じく整える（`Intro_Guide` → `01-intro-guide`）。整えられない名前（日本語・点を
      # 含む名前）は番号だけを足し、ビルドの前の検査（ChapterFileNameCheck）が直し方を示す。
      module ChapterNumbering
        module_function

        # Re:VIEW の区分と、番号を探し始める位置
        STARTS = { 'PREDEF' => 0, 'CHAPS' => 1, 'APPENDIX' => 90 }.freeze
        POSTFACE = 'POSTDEF'
        LAST_NUMBER = 99

        # @param sections [Hash{String => Array<String>}] Re:VIEW の区分 => 原稿の basename（目次の順）
        # @return [Hash{String => String}] 名前を変える原稿だけの、Re:VIEW の basename => Vivlio Starter の basename
        def assign(sections)
          used = sections.values.flatten.filter_map { number_of(it) }
          previous = -1
          renames = {}
          sections.each do |section, basenames|
            numbers = section == POSTFACE ? postface_numbers(basenames, used, previous) : nil
            basenames.each do |basename|
              next if odd_number?(basename)

              number = number_of(basename) || numbers&.shift ||
                       next_free([previous + 1, STARTS.fetch(section, 1)].max, used)
              next unless number

              used << number unless used.include?(number)
              previous = number
              renamed = rename(basename, number)
              renames[basename] = renamed if renamed != basename
            end
          end
          renames
        end

        # 番号の付いた名前の番号（「01-intro」「1_intro」→ 1）。番号の無い名前は nil
        def number_of(basename) = basename[/\A(\d{1,2})(?:[-_]|\z)/, 1]&.to_i

        # 数字で始まるが、2 桁までの番号として読めない名前（「100-intro」「01intro」）。番号を振らず、名前も変えない
        # （ビルドの前の検査が直し方を示す）
        def odd_number?(basename) = basename.match?(/\A\d/) && number_of(basename).nil?

        # 番号の無い後書きに当てる番号。99 から手前の空き番号を、目次の順に並べる（[98, 99]）
        def postface_numbers(basenames, used, previous)
          count = basenames.count { !it.match?(/\A\d/) }
          ((previous + 1)..LAST_NUMBER).reject { used.include?(it) }.last(count)
        end

        # from から後ろの空き番号。99 まで無ければ nil（その原稿は名前を変えない）
        def next_free(from, used) = (from..LAST_NUMBER).find { !used.include?(it) }

        # 番号を付け、vs create と同じく整えた名前。整えられなければ、番号を足しただけの名前
        def rename(basename, number)
          numbered = number_of(basename) ? basename : format('%<number>02d-%<name>s', number:, name: basename)
          ChapterNames.normalize(numbered) || numbered
        end
      end
    end
  end
end
