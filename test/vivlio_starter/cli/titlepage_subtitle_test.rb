# frozen_string_literal: true

# ================================================================
# Test: titlepage_subtitle_test.rb
# ================================================================
# テスト対象:
#   TitlepageSubtitle（lib/vivlio_starter/cli/titlepage_subtitle.rb）
#
# 検証内容（改善案 #216）:
#   - 副題の字幅を --subtitle-em として書く（字の大きさは titlepage.css が決める）
#   - 本文の大きさでも一行に収まらない副題を、真ん中に近い区切りで二行に分ける
#   - 著者の <br> はそこで二行に分ける
#
# テスト環境:
#   - 一時ディレクトリの book.yml（A4・余白 26mm と 22mm・本文 10.5pt。副題に使う幅は版面 162mm の 99% で 160.4mm）
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'yaml'
require 'vivlio_starter/cli/common'
require 'vivlio_starter/cli/titlepage_subtitle'

module VivlioStarter
  module CLI
    class TitlepageSubtitleTest < Minitest::Test
      # 短い副題は一行のまま。飾りは CSS の疑似要素が付けるので、字は書かない
      def test_should_keep_short_subtitle_on_one_line
        with_a4_book do
          html = TitlepageSubtitle.html('Vivlio Starter 実践ガイド', 'wave')

          assert_equal '<p class="subtitle subtitle--wave" style="--subtitle-em: 15.86">Vivlio Starter 実践ガイド</p>', html
        end
      end

      # 本文の大きさなら一行に収まる副題は、分けずに字幅だけを渡す（CSS が一行に収まる大きさにする）
      def test_should_keep_subtitle_that_fits_at_body_size_on_one_line
        with_a4_book do
          html = TitlepageSubtitle.html('データ・AIと問題解決編 ── 統計・機械学習・動的計画法', 'wave')

          refute_includes html, 'subtitle--two-lines'
          assert_includes html, '--subtitle-em: 30.37'
        end
      end

      # 副題には扉の左右の余白も使い、版面の 99% の幅で一行に収まるかを見る（改善案 #217）。
      # 39 字＋飾り 2 字は、本文の大きさで 157.9mm。扉の余白の内側（145.8mm）には入らないが一行のまま
      def test_should_measure_one_line_against_most_of_the_text_area
        with_a4_book do
          html = TitlepageSubtitle.html('あ' * 39, 'wave')

          refute_includes html, 'subtitle--two-lines'
        end
      end

      # 本文の大きさでも収まらない副題は、真ん中に近い区切りの後ろで二行に分け、一行目の頭と
      # 二行目の末尾に飾りの字を書く。区切りの記号は一行目に残す
      def test_should_split_long_subtitle_into_two_lines_near_the_middle
        with_a4_book do
          subtitle = 'データ・AIと問題解決編 ── 統計・機械学習・動的計画法とその応用に関する総合的な演習と実践の手引き'
          html = TitlepageSubtitle.html(subtitle, 'wave')

          assert_equal '<p class="subtitle subtitle--two-lines" style="--subtitle-em: 29.12">' \
                       '<span class="subtitle-line">～データ・AIと問題解決編 ── 統計・機械学習・</span>' \
                       '<span class="subtitle-line">動的計画法とその応用に関する総合的な演習と実践の手引き～</span></p>', html
        end
      end

      # 区切りの無い副題は、真ん中の字の後ろで分ける
      def test_should_split_at_the_middle_without_any_separator
        with_a4_book do
          html = TitlepageSubtitle.html('あ' * 60, 'none')

          assert_includes html, %(<span class="subtitle-line">#{'あ' * 30}</span><span class="subtitle-line">#{'あ' * 30}</span>)
        end
      end

      # 著者が <br> を書いたら、短くてもそこで分ける
      def test_should_split_where_the_author_wrote_br
        with_a4_book do
          html = TitlepageSubtitle.html('一行目を書く<br>二行目を書く', 'bar')

          assert_includes html, '<span class="subtitle-line">−一行目を書く</span><span class="subtitle-line">二行目を書く−</span>'
        end
      end

      # タグを含む長い副題は、タグの中で切らないよう、分けずに一行で渡す
      def test_should_not_split_long_subtitle_with_tags
        with_a4_book do
          html = TitlepageSubtitle.html("<span style='--x: 1'>#{'あ' * 60}</span>", 'wave')

          refute_includes html, 'subtitle--two-lines'
        end
      end

# 縦書きの本は、行の長さを用紙の高さから天と地の余白を引いて測る（v2-master-merge-spec.md §8.17）。
# 50 字＋飾り 2 字は本文の大きさで 200.4mm。横組みの版面（160.4mm）には入らないが、
# 縦書きの版面（297 − 20 − 20 = 257mm の 99%）には一行で入る
def test_should_measure_vertical_subtitle_against_the_page_height
  subtitle = 'あ' * 50

  with_a4_book { assert_includes TitlepageSubtitle.html(subtitle, 'wave'), 'subtitle--two-lines' }
  with_a4_book('writing_mode' => 'vertical', 'margin_top' => '20mm', 'margin_bottom' => '20mm') do
    refute_includes TitlepageSubtitle.html(subtitle, 'wave'), 'subtitle--two-lines'
  end
end

      private

      def with_a4_book(page = {})
        original_dir = Dir.pwd
        Dir.mktmpdir do |dir|
          Dir.chdir(dir) do
            FileUtils.mkdir_p('config')
            File.write('config/book.yml', {
              'page' => { 'size' => 'A4', 'margin_inner' => '26mm', 'margin_outer' => '22mm', 'base_font_size' => '10.5pt' }.merge(page)
            }.to_yaml)
            File.write('config/catalog.yml', "CHAPTERS:\n  - 01-intro\n")
            File.write('config/page_presets.yml', "default:\n  base_font_size: 10pt\n")
            Common.reload_configuration!(silent: true)
            yield
          end
        end
      ensure
        Dir.chdir(original_dir) unless Dir.pwd == original_dir
        Common.reload_configuration!(silent: true)
      end
    end
  end
end
