# frozen_string_literal: true

# ================================================================
# Test: build/epub_webp_transcode_test.rb
# ================================================================
# テスト対象:
#   Build::Transforms::Kindle::TranscodeWebpImages の WebP→JPEG/PNG トランスコード
#   （epub-kindle-webp-transcode-spec.md §2・§6-1）
#
# 検証内容:
#   - <img src="*.webp"> を images/_epub_assets/<hash>.{jpg,png} へ差し替える
#   - 出力形式判定: 透過→PNG / 不透過写真→JPEG / 元が PNG→PNG
#   - 変換元優先: 同名の元 png/jpg があればそれを使う（拡張子で判定）
#   - &apos; / ' を含む src でも実ファイルを解決し差し替える（W14010 自動解消）
#   - 冪等性: 2 回実行で同一ハッシュ・出力が増えない
#
# magick 未導入時は skip（OS 非依存だが ImageMagick に依存）。
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'vivlio_starter/cli/common'
require 'vivlio_starter/cli/build/epub_flow'

module VivlioStarter
  module CLI
    class EpubWebpTranscodeTest < Minitest::Test
      LOG_METHODS = %i[log_info log_success log_warn log_error log_action].freeze

      def setup
        skip 'ImageMagick (magick) が必要です' unless system('which magick > /dev/null 2>&1')
        @saved_logs = LOG_METHODS.to_h { [it, Common.method(it)] }
        LOG_METHODS.each { |name| Common.define_singleton_method(name) { |*, **| } }
      end

      def teardown
        @saved_logs&.each { |name, m| Common.define_singleton_method(name, m) }
      end

      # 不透過写真の WebP は JPEG へ変換し、src を staging へ差し替える
      def test_should_transcode_opaque_webp_to_jpeg_and_rewrite_src
        in_temp_project do
          make_webp('images/10-intro/photo.webp', 'xc:red')
          write_html('chapter.html', 'images/10-intro/photo.webp')

          apply_transform(Build::Transforms::Kindle::TranscodeWebpImages, ['chapter.html'])
          updated = File.read('chapter.html')

          assert_match %r{images/_epub_assets/[0-9a-f]{16}\.jpg}, updated
          refute_includes updated, 'photo.webp'
          assert File.exist?(staged_src(updated)), 'staging の JPEG が生成されているべき'
        end
      end

      # 写真を横に並べる囲みの画像は、紙面での割合で縮めない。PDF では 3 枚並びで版面の 3 分の 1 弱だが、
      # Kindle では 1 行 2 枚で画面の半分を占めるので、割合で縮めると画素数が足りない。
      # 囲みの外の画像は、これまでどおり割合で縮める
      def test_should_keep_gallery_images_at_full_kindle_resolution
        in_temp_project do
          FileUtils.mkdir_p('images/23-figures')
          %w[cover photo].each do |name|
            system('magick', '-size', '700x1000', 'xc:red', "images/23-figures/#{name}.webp", out: File::NULL, err: File::NULL)
          end
          File.write('chapter.html', <<~HTML, encoding: 'utf-8')
            <html><body><div class="pictures"><figure><img src="images/23-figures/cover.webp" alt=""></figure></div>
            <p><img src="images/23-figures/photo.webp" alt=""></p></body></html>
          HTML

          Build::Epub::Images.stub(:target_edge_for, 320) { apply_transform(Build::Transforms::Kindle::TranscodeWebpImages, ['chapter.html']) }
          gallery, inline = File.read('chapter.html').scan(/src="([^"]+)"/).flatten

          assert_equal [700, 1000], Common.image_size(gallery).to_a, '素材の画素数のまま（上限より小さいので縮めない）'
          assert_equal 320, Common.image_size(inline).to_a.max
        end
      end

      # 透過のある WebP は PNG へ（透過保持・無劣化）
      def test_should_transcode_transparent_webp_to_png
        in_temp_project do
          make_webp('images/10-intro/icon.webp', 'xc:none')
          write_html('chapter.html', 'images/10-intro/icon.webp')

          apply_transform(Build::Transforms::Kindle::TranscodeWebpImages, ['chapter.html'])
          updated = File.read('chapter.html')

          assert_match %r{images/_epub_assets/[0-9a-f]{16}\.png}, updated
        end
      end

      # 同名の元 PNG が残っていれば、それを変換元に採用し PNG 出力（二重劣化回避）
      def test_should_prefer_original_png_source
        in_temp_project do
          make_webp('images/10-intro/diagram.webp', 'xc:blue')
          system('magick', '-size', '20x20', 'xc:blue', 'images/10-intro/diagram.png',
                 out: File::NULL, err: File::NULL)
          write_html('chapter.html', 'images/10-intro/diagram.webp')

          apply_transform(Build::Transforms::Kindle::TranscodeWebpImages, ['chapter.html'])
          updated = File.read('chapter.html')

          assert_match %r{images/_epub_assets/[0-9a-f]{16}\.png}, updated,
                       '元が PNG のため PNG 出力になるべき'
        end
      end

      # &apos; を含む src でも実ファイルを解決し、アポストロフィのない staging 名へ差し替える
      def test_should_resolve_apostrophe_entity_src
        in_temp_project do
          make_webp("images/94-sample/Einstein's_later_years.webp", 'xc:gray')
          write_html('chapter.html', 'images/94-sample/Einstein&apos;s_later_years.webp')

          apply_transform(Build::Transforms::Kindle::TranscodeWebpImages, ['chapter.html'])
          updated = File.read('chapter.html')

          refute_includes updated, '&apos;'
          refute_includes updated, "Einstein's"
          assert File.exist?(staged_src(updated))
        end
      end

      # cwd に実体が無く、ワークスペース html/images/data/ にある WebP を解決して変換する
      # （DataImageResolver が置いたデータ画像・spec §3.5）
      def test_should_fall_back_to_workspace_for_data_images
        in_temp_project do
          ws_webp = File.join(Common::BUILD_HTML_DIR, 'images', 'data', 'physics_books', 'relativity.webp')
          make_webp(ws_webp, 'xc:green')
          # HTML は消費者 dir 相対の images/data/… を参照する（cwd には実体が無い）
          write_html('chapter.html', 'images/data/physics_books/relativity.webp')
          refute File.exist?('images/data/physics_books/relativity.webp'), 'cwd には実体が無い前提'

          apply_transform(Build::Transforms::Kindle::TranscodeWebpImages, ['chapter.html'])
          updated = File.read('chapter.html')

          assert_match %r{images/_epub_assets/[0-9a-f]{16}\.(jpg|png)}, updated,
                       'ワークスペースの WebP から変換して差し替えるべき'
          refute_includes updated, 'relativity.webp'
          assert File.exist?(staged_src(updated))
        end
      end

      # 2 回実行しても同一ハッシュで、staging の出力が増えない（冪等）
      def test_should_be_idempotent
        in_temp_project do
          make_webp('images/10-intro/photo.webp', 'xc:red')
          write_html('chapter.html', 'images/10-intro/photo.webp')

          apply_transform(Build::Transforms::Kindle::TranscodeWebpImages, ['chapter.html'])
          first = File.read('chapter.html')
          count1 = Dir.glob('images/_epub_assets/*').size

          # 差し替え済みの HTML を再度走査しても WebP 参照は無いので変化しない。
          # 元 HTML を作り直してもう一度走査し、出力数が増えないことを確認する。
          write_html('chapter.html', 'images/10-intro/photo.webp')
          apply_transform(Build::Transforms::Kindle::TranscodeWebpImages, ['chapter.html'])
          second = File.read('chapter.html')
          count2 = Dir.glob('images/_epub_assets/*').size

          assert_equal staged_src(first), staged_src(second), '同一画像は同一ハッシュへ解決すべき'
          assert_equal count1, count2, '冪等: staging 出力が増えないべき'
        end
      end

      # --- クリーン EPUB 向け（Kindle とは逆向きに PNG / JPEG → WebP） ---

      # PNG は WebP へ変換され、src が staging へ差し替わる
      def test_should_transcode_png_to_webp_for_clean_epub
        in_temp_project do
          make_image('images/10-intro/diagram.png', 'xc:blue')
          write_html('chapter.html', 'images/10-intro/diagram.png')

          Build::Epub::Images.transcode_to_webp!(['chapter.html'])
          staged = staged_src(File.read('chapter.html'))

          assert_match(%r{\Aimages/_epub_assets/[0-9a-f]{16}\.webp\z}, staged)
          assert_path_exists staged
        end
      end

      # 差し替えた元ファイルはパッケージから落とす（未参照のまま太らせない）
      def test_should_drop_the_packaged_original_after_transcoding
        in_temp_project do
          make_image('images/10-intro/diagram.png', 'xc:blue')
          write_html('chapter.html', 'images/10-intro/diagram.png')

          Build::Epub::Images.transcode_to_webp!(['chapter.html'])

          refute_path_exists 'images/10-intro/diagram.png'
        end
      end

      # 動画のポスター画像（<video poster>）も、代わりの表示の <img> と同じ WebP へ向ける。元の画像は
      # パッケージから落ちるので、poster だけ元のままだと参照が切れる（EPUBCheck の RSC-007。video-spec.md §4.1）
      def test_should_point_video_poster_at_the_same_webp
        in_temp_project do
          make_image('images/12-video/count.jpg', 'xc:blue')
          File.write('chapter.html', <<~HTML)
            <html><body><figure class="vs-video">
            <video src="videos/12-video/count.mp4" poster="images/12-video/count.jpg" controls="">
            <p class="vs-video-fallback"><img src="images/12-video/count.jpg" alt="数"></p>
            </video></figure></body></html>
          HTML

          Build::Epub::Images.transcode_to_webp!(['chapter.html'])
          html = File.read('chapter.html')
          poster = html[/poster="([^"]*)"/, 1]

          assert_match(%r{\Aimages/_epub_assets/[0-9a-f]{16}\.webp\z}, poster)
          assert_equal poster, html[/<img src="([^"]*)"/, 1]
          assert_includes html, 'src="videos/12-video/count.mp4"', '動画の src は変えない'
        end
      end

      # 参照されていない画像は残す。Kindle と違い png/jpg の除去は最適化にすぎず、
      # 著者の CSS が参照していれば壊す側に回るため、丸ごと外す手は採らない
      def test_should_keep_images_that_are_not_referenced
        in_temp_project do
          make_image('images/10-intro/diagram.png', 'xc:blue')
          make_image('images/10-intro/unreferenced.png', 'xc:green')
          write_html('chapter.html', 'images/10-intro/diagram.png')

          Build::Epub::Images.transcode_to_webp!(['chapter.html'])

          assert_path_exists 'images/10-intro/unreferenced.png'
        end
      end

      # 素材が既に WebP なら何も起きない（本書がこれに当たる）
      def test_should_leave_webp_sources_untouched
        in_temp_project do
          make_webp('images/10-intro/photo.webp', 'xc:red')
          write_html('chapter.html', 'images/10-intro/photo.webp')
          before = File.read('chapter.html')

          Build::Epub::Images.transcode_to_webp!(['chapter.html'])

          assert_equal before, File.read('chapter.html')
        end
      end

      private

      def in_temp_project(&)
        Dir.mktmpdir('vs-webp-transcode') do |dir|
          Dir.chdir(dir, &)
        end
      end

      # magick で任意形式のフィクスチャを生成する
      def make_image(path, color)
        FileUtils.mkdir_p(File.dirname(path))
        system('magick', '-size', '20x20', color, path, out: File::NULL, err: File::NULL)
        assert File.exist?(path), "フィクスチャ生成に失敗: #{path}"
      end

      # magick で単色（または透過）の WebP フィクスチャを生成する
      def make_webp(path, color)
        FileUtils.mkdir_p(File.dirname(path))
        system('magick', '-size', '20x20', color, path, out: File::NULL, err: File::NULL)
        assert File.exist?(path), "フィクスチャ生成に失敗: #{path}"
      end

      def write_html(path, src)
        File.write(path, %(<html><body><img src="#{src}" alt="t"></body></html>), encoding: 'utf-8')
      end

      def staged_src(html)
        html[/src="([^"]+)"/, 1]
      end
    end
  end
end
