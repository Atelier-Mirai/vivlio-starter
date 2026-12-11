# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/furigana/apply.rb
# ================================================================
# 責務:
#   vs furigana:apply の本体。レビューのファイルの印と右側を読み、原稿へ振り仮名を書き込み、
#   著者の辞書を更新し、レビューのファイルを消す。
#
# 安全の決まり（furigana-spec.md §3）:
#   - 書き換える行を全部見せてから確認し、いいえなら原稿も辞書も 1 バイトも変えない。
#   - 書き込む前に、変える原稿と辞書を .vs-backup/furigana/<日時>/ へ写す。
#   - 書き込む場所はレビューの「場所」ではなく「語」で、今の原稿に対して auto と同じ決め方で
#     決め直す（Auto.plan_for）。レビューの後に原稿が変わっても壊れない。
#
# なぜ MeCab が要るのか（2026-12-06 ユーザーの決定。§8.3）:
#   字の並びで探すと、別の語の中にも当たる（「込ん」を振ると「申し込ん」の中にも書き込む）。
#   auto と同じ語の区切りで場所を決めれば、auto が数えた「N か所」と書く数が合う。
#
# 仕様: furigana-spec.md §3
# ================================================================

require 'fileutils'
require_relative 'auto'
require_relative 'dictionary_writer'

module VivlioStarter
  module CLI
    module Furigana
      # vs furigana:apply
      module Apply
        module_function

        PREVIEW_PATH = '_furigana_apply_preview.md'
        BACKUP_ROOT = File.join('.vs-backup', 'furigana')

        # 書き換える行がこれを超えたら、端末には章ごとの数と最初の LIST_HEAD 行だけを出し、
        # 全部は PREVIEW_PATH に書く
        LIST_LIMIT = 40
        LIST_HEAD = 10

        INDENT = Common::DETAIL_INDENT

        # 書き換える 1 行
        LineEdit = Data.define(:path, :number, :before, :after)

        # 印と右側を読み分けた結果。forms は 書き込む語 => 書き込む形、readings・skip は辞書に足すもの、
        # unread・mismatched・vanished は書き込まない語（Review::Entry）
        Sorted = Data.define(:forms, :readings, :skip, :unread, :mismatched, :vanished)

        # @param dry_run [Boolean] 書き換える行を見せるだけで終えるか
        # @param analyzer [Analyzer] MeCab の窓口（テストでは差し替える）
        # @param web_novel [Boolean] 投稿サイトの記法で書き込む本か（notation.web_novel）
        # @param input [IO] 確認の答えの読み取り先（テストでは差し替える）
        # @param katakana [Object] 要約値の行が無いときの furigana.katakana の値
        # @return [Integer] 終了コード
        def run(dry_run: false, analyzer: Analyzer.new, web_novel: Common.web_novel?, input: $stdin,
                katakana: Auto.katakana_setting)
          # --- レビューのファイルと道具の確かめ ---
          return report_missing_review unless File.exist?(Review::PATH)

          review = Review.parse(File.read(Review::PATH))
          # 基準と範囲は、auto が書いた要約値の行を優先する（auto と同じ決め方で場所を決め直すため）
          level = review.level || Common::CONFIG&.dig(:furigana, :level)
          repeat = review.repeat || Common::CONFIG&.dig(:furigana, :repeat).to_s
          return Auto.report_missing_level if level.to_s.strip.empty?
          return Auto.report_unknown(level) unless Target.valid?(level)
          return Auto.report_unknown_repeat(repeat) unless Plan::REPEATS.include?(repeat)

          # 要約値の行が残っていれば、片仮名に振ったかもそこから読む（行が消されていれば book.yml）
          katakana = review.katakana.nil? ? katakana : review.katakana
          return Auto.report_unknown_katakana(katakana) unless [true, false, nil].include?(katakana)

          katakana = katakana == true
          return Auto.report_missing_mecab('vs furigana:apply') unless analyzer.available?

          dictionary = Dictionary.load

          # --- 印と右側を読み、今の原稿で書き込む出現を決め直す ---
          paths = Auto.chapter_paths(review.chapters || [])
          plan = Auto.plan_for(paths, level:, repeat:, katakana:, dictionary:, analyzer:)
          sorted = sort_entries(review.entries, plan)
          edits = line_edits(plan, sorted.forms, paths, web_novel)

          # --- 書き換える行と、書き込まない語を全部見せる ---
          report_problems(review.malformed, sorted)
          show(edits)
          registering = sorted.readings.size + sorted.skip.size
          return report_nothing(sorted) if edits.empty? && registering.zero?
          return report_dry_run if dry_run
          return report_declined unless Common.confirm?(question(edits, registering), input:)

          # --- 退避してから書き込む ---
          changing = edits.map(&:path).uniq
          changing << DICTIONARY_PATH if registering.positive? && File.exist?(DICTIONARY_PATH)
          backup_dir = backup!(changing)
          write!(edits)
          DictionaryWriter.register!(readings: sorted.readings, skip: sorted.skip) if registering.positive?
          # レビューのファイルを残すと、次の auto の守り（直したファイルを上書きしない）に掛かる
          FileUtils.rm_f([Review::PATH, PREVIEW_PATH])
          report_done(edits, sorted, backup_dir)
          0
        rescue DictionaryError => e
          Common.log_error(e.message, detail: ['YAML の書き方を直してから、もう一度 vs furigana:apply を実行してください'])
          1
        end

        # 印と右側を読み分ける。辞書に足すのは、2 節で読みを書いた語と、1 節で右側を直した語（§2.3）
        # @return [Sorted]
        def sort_entries(entries, plan)
          planned = plan.words.to_h { [it.surface, it] }
          sorted = Sorted.new(forms: {}, readings: {}, skip: [], unread: [], mismatched: [], vanished: [])
          entries.each do |entry|
            case entry.mark
            in :hold then next
            in :never then sorted.skip << entry.surface
            in :write
              segments = Aligner.parse(entry.form)
              next sorted.mismatched << entry unless segments && segments.map(&:base).join == entry.surface
              next sorted.unread << entry if segments.any? { it.reading.to_s.match?(/[？?]/) }

              sorted.forms[entry.surface] = segments
              word = planned[entry.surface]
              sorted.vanished << entry unless word
              edited = word && Aligner.render(word.segments) != Aligner.render(segments)
              sorted.readings[entry.surface] = dictionary_value(entry.surface, segments) if entry.section == 2 || edited
            end
          end
          sorted
        end

        # 辞書の値。読みだけで割り付けが同じに決まるなら読みを、決まらなければ書き込む形を書く（§4.4）
        def dictionary_value(surface, segments)
          form = Aligner.render(segments)
          reading = Aligner.reading_of(segments)
          aligned = Aligner.align(surface, reading)
          aligned && Aligner.render(aligned) == form ? reading : form
        end

        # 書き込む出現ごとに、原稿の行を書き換える。行の中は後ろから書き換え、前の字の位置を保つ
        # @return [Array<LineEdit>] 章の順・行の順
        def line_edits(plan, forms, paths, web_novel)
          by_name = paths.to_h { [File.basename(it), it] }
          texts = Hash.new { |cache, path| cache[path] = File.read(path).lines }
          writes = plan.words.flat_map do |word|
            segments = forms[word.surface] or next []
            word.writes.map { [it, Aligner.render(segments, web_novel:)] }
          end

          writes.group_by { |occurrence, _| [occurrence.chapter, occurrence.line] }
                .sort_by { |(chapter, line), _| [paths.index(by_name[chapter]), line] }
                .filter_map do |(chapter, number), list|
                  path = by_name.fetch(chapter)
                  before = texts[path][number - 1].chomp
                  after = list.sort_by { |occurrence, _| -occurrence.column }
                              .each_with_object(before.dup) do |(occurrence, form), text|
                                range = (occurrence.column...occurrence.column + occurrence.surface.length)
                                text[range] = form if text[range] == occurrence.surface
                              end
                  LineEdit.new(path:, number:, before:, after:) unless after == before
                end
        end

        def question(edits, registering)
          parts = []
          parts << "#{edits.size} 行を書き換え" unless edits.empty?
          parts << "#{DICTIONARY_PATH} に #{registering} 語を登録し" if registering.positive?
          "#{parts.join('、')}ます。よろしいですか？"
        end

        # 変える原稿と辞書を、本の中の位置のまま写す
        # @return [String, nil] 退避の先（写すものが無ければ nil）
        def backup!(files)
          return nil if files.empty?

          stamp = Time.now.strftime('%Y%m%d-%H%M%S')
          dir = File.join(BACKUP_ROOT, stamp)
          # 同じ秒に 2 回書き込んだとき、1 回目の退避（元の原稿）を潰さない
          suffix = 1
          while Dir.exist?(dir)
            suffix += 1
            dir = File.join(BACKUP_ROOT, "#{stamp}-#{suffix}")
          end
          files.each do |file|
            destination = File.join(dir, file)
            FileUtils.mkdir_p(File.dirname(destination))
            FileUtils.cp(file, destination)
          end
          dir
        end

        def write!(edits)
          edits.group_by(&:path).each do |path, list|
            lines = File.read(path).lines
            list.each do |edit|
              ending = lines[edit.number - 1][/\r?\n\z/].to_s
              lines[edit.number - 1] = "#{edit.after}#{ending}"
            end
            File.write(path, lines.join)
          end
        end

        # --- 出力 ---

        def show(edits)
          return if edits.empty?

          listing = edits.group_by(&:path).map do |path, list|
            ["#{path}（#{list.size} 行）", *list.flat_map { [format('%5d: %s', it.number, it.before), "     → #{it.after}"] }]
          end
          return listing.flatten.each { Common.log_always(it) } if edits.size <= LIST_LIMIT

          File.write(PREVIEW_PATH, preview(listing, edits.size))
          listing.each { Common.log_always(it.first) }
          Common.log_always("最初の #{LIST_HEAD} 行:")
          edits.first(LIST_HEAD).each do
            Common.log_always("  #{it.path}:#{it.number}: #{it.before}")
            Common.log_always("     → #{it.after}")
          end
          Common.log_always("💡 書き換える #{edits.size} 行の全部は #{PREVIEW_PATH} にあります")
        end

        def preview(listing, count)
          chapters = listing.map { |(title, *rows)| "## #{title}\n\n```text\n#{rows.join("\n")}\n```\n" }
          "# 振り仮名の書き換えの一覧（vs furigana:apply）\n\n" \
            "書き換える行: #{count} 行。確かめたら、vs furigana:apply の確認に y で答えてください。\n\n" \
            "#{chapters.join("\n")}"
        end

        def report_problems(malformed, sorted)
          unless malformed.empty?
            Common.log_warn('形の崩れた行があります（その語は書き込みません）', detail: [
              *malformed.map { |number, line| "#{Review::PATH}:#{number}  #{line}" },
              '行の形: - [f] **語** → {語|よみ}'
            ])
          end
          unless sorted.mismatched.empty?
            Common.log_warn('右側の親文字が語と合わない行があります（書き込みません）', detail: [
              *sorted.mismatched.map { "#{Review::PATH}:#{it.line_number}  #{it.surface} → #{it.form}" },
              '親文字をつなげると左の語になるように直してください（例: **躊躇う** → {躊躇|ためら}う）'
            ])
          end
          unless sorted.unread.empty?
            Common.log_warn("読みが書かれていない語が #{sorted.unread.size} 語あります（書き込みません）",
                            detail: sorted.unread.map { "#{Review::PATH}:#{it.line_number}  #{it.surface}" })
          end
          return if sorted.vanished.empty?

          Common.log_always("💡 今の原稿に書き込む場所が無い語が #{sorted.vanished.size} 語あります" \
                            "（原稿が変わったか、既にルビがあります）: #{sorted.vanished.map(&:surface).join('・')}")
        end

        def report_nothing(sorted)
          if sorted.forms.empty?
            Common.log_always("💡 印が [f] か [n] の語がありません。#{Review::PATH} の印を直してから、" \
                              'もう一度 vs furigana:apply を実行してください')
          else
            Common.log_result('原稿に書き込む箇所はありませんでした', status: :success)
          end
          0
        end

        def report_dry_run
          Common.log_always("💡 --dry-run なので、原稿と #{DICTIONARY_PATH} は変えていません")
          0
        end

        def report_declined
          Common.log_always("原稿と #{DICTIONARY_PATH} は変えていません")
          0
        end

        def report_done(edits, sorted, backup_dir)
          saved = backup_dir ? "（元のファイル: #{backup_dir}/）" : ''
          registered = "#{DICTIONARY_PATH} に #{sorted.readings.size + sorted.skip.size} 語を登録しました" \
                       "（readings: #{sorted.readings.size} 語・skip: #{sorted.skip.size} 語）"
          if edits.empty?
            Common.log_result("#{registered}#{saved}", status: :success)
            return
          end

          Common.log_result("#{edits.size} 行を書き換えました#{saved}", status: :success)
          Common.log_always("#{INDENT}#{registered}") unless sorted.readings.empty? && sorted.skip.empty?
        end

        def report_missing_review
          Common.log_error("#{Review::PATH} がありません", detail: ['先に振る語を調べてください: vs furigana:auto'])
          1
        end
      end
    end
  end
end
