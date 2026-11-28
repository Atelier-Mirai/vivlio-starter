# frozen_string_literal: true

# ================================================================
# Test: cover_test.rb
# ================================================================
# テスト対象:
#   CoverCommands モジュール（lib/vivlio_starter/cli/cover.rb）
#
# 検証内容:
#   - マスターファイル存在チェック
#   - カバー画像生成（RGB/CMYK 変換）
#   - 出力形式ごとのカバー設定
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'yaml'
require 'samovar'
# PDF 検査は MIT の pdf-reader を使う（AGPL の HexaPDF には依存しない）。
require 'pdf/reader'
require 'vivlio_starter/cli/common'
require 'vivlio_starter/cli/cover'
require 'vivlio_starter/cli/create'
require 'vivlio_starter/cli/samovar/cover_command'

module VivlioStarter
  module CLI
    # 3 つのテストクラスが共有する画像の用意。ImageMagick があれば指定の寸法の白い PNG を、
    # 無ければ 1×1 の最小の PNG を書く。
    module CoverTestImages
      def create_dummy_png(path, width: 100, height: 100)
        if (convert_cmd = imagemagick_convert_command)
          system(*convert_cmd, '-size', "#{width}x#{height}", 'xc:white', path, out: File::NULL, err: File::NULL)
        else
          File.binwrite(path, "\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x02\x00\x00\x00" \
                              "\x90wS\xde\x00\x00\x00\nIDATx\x9cc\xf8\x00\x00\x00\x01\x00\x01\x00\x00\x00\x00IEND\xaeB`\x82")
        end
      end

      def imagemagick_available? = !imagemagick_convert_command.nil?

      # magick（ImageMagick 7+）を優先する。PATH を直接探すのは、外部コマンドを起動して
      # 確かめるとハングする環境があったため。
      def imagemagick_convert_command
        return ['magick'] if command_in_path?('magick')
        return ['convert'] if command_in_path?('convert')

        nil
      end

      def command_in_path?(command)
        ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).any? do |dir|
          path = File.join(dir, command)
          File.executable?(path) && !File.directory?(path)
        end
      end
    end

    # CoverCommands のユニットテスト
    class CoverCommandsTest < Minitest::Test
      include CoverTestImages

      # setup_config が temp book.yml で CONFIG を上書きするため、テスト後に
      # プロジェクトルートの canonical な book.yml で復旧する（後続テストファイルへの
      # CONFIG 汚染＝metadata / spellcheck キー欠落の波及を防ぐ。CoverConfigTest と同方針）。
      def teardown
        Common.reload_configuration!(silent: true) if File.file?('config/book.yml')
      end

      # 縦横比の 🟡 は「同じ画像につき 1 回」で、その覚えはプロセスに残る。別のテストが同じ名前の画像
      # （covers/frontcover_master.png）で先に知らせると、後のテストで 🟡 が出ないので、テストごとに消す
      def setup
        CoverCommands.instance_variable_set(:@warned_aspect, nil)
        CoverCommands::SvgCover.instance_variable_set(:@warned_aspect, nil)
      end

      # マスターファイルが存在しない場合、false を返すことを確認
      def test_check_master_files_returns_false_when_missing
        within_temp_dir do
          setup_config
          covers_dir = 'covers'
          FileUtils.mkdir_p(covers_dir)

          result = CoverCommands.check_master_files(covers_dir)
          refute result, 'マスターファイルが存在しない場合はfalseを返すべきです'
        end
      end

      # マスターファイルが存在する場合、trueを返すことを確認
      def test_check_master_files_returns_true_when_present
        within_temp_dir do
          setup_config
          covers_dir = 'covers'
          FileUtils.mkdir_p(covers_dir)
          create_dummy_master_files(covers_dir)

          result = CoverCommands.check_master_files(covers_dir)
          assert result, 'マスターファイルが存在する場合はtrueを返すべきです'
        end
      end

      # 表紙マスターのみが存在する場合、trueを返すことを確認
      def test_check_master_files_with_front_only
        within_temp_dir do
          setup_config
          covers_dir = 'covers'
          FileUtils.mkdir_p(covers_dir)
          create_dummy_master_files(covers_dir, back: false)

          result = CoverCommands.check_master_files(covers_dir)
          assert result, '表紙マスターのみでもtrueを返すべきです'
        end
      end

      # 表紙の寸法は、本文と同じ判型の表（Common::PAGE_SIZES）から引く（cover-size-independence-spec.md §2.1）。
      # 名前は生成物のファイル名に出るので、今の a4・b5・a5 から変えない（JIS-B5 も b5）
      def test_should_take_the_trim_size_from_the_page_size_table
        assert_pattern { CoverCommands.trim_size(size: 'A4') => { width_mm: 210, height_mm: 297, name: 'a4', label: 'A4' } }
        assert_pattern { CoverCommands.trim_size(size: 'A5') => { width_mm: 148, height_mm: 210, name: 'a5', label: 'A5' } }
        assert_pattern { CoverCommands.trim_size(size: 'B5') => { width_mm: 182, height_mm: 257, name: 'b5', label: 'B5' } }
        assert_pattern { CoverCommands.trim_size(size: 'JIS-B5') => { width_mm: 182, height_mm: 257, name: 'b5', label: 'B5' } }
      end

      # page.width・page.height を直接書いて判型と違う本は「幅x高さ」の名前（§2.2）
      def test_should_name_a_custom_trim_size_by_its_dimensions
        trim = CoverCommands.trim_size(size: 'B5', width: '120mm', height: '180.4mm')

        assert_pattern { trim => { width_mm: 120, height_mm: 180.4, name: '120x180', width: 1654, height: 2486 } }
      end

      # 判型の表に無い size: は、今までのように黙って B5 で組まず、寸法が決まらないとする（§2.3）。
      # size: を書いていない本は、本文と同じく B5（page: の無い book.yml。S8-3 の前の表紙も B5 だった）
      def test_should_not_fall_back_to_b5_for_an_unknown_size
        assert_nil CoverCommands.trim_size(size: 'B4')
        assert_pattern { CoverCommands.trim_size({}) => { width_mm: 182, height_mm: 257, name: 'b5' } }
        assert_equal Common.resolve_page_size({}).map { Units.length_to_mm(it) }, CoverCommands.trim_size({}).mm
      end

      # 寸法が決まらない本では表紙を作らず、🔴 で page.use を確かめるよう案内する
      def test_should_not_make_covers_when_the_trim_size_is_unknown
        within_temp_dir do
          setup_config
          File.write('config/page_presets.yml', { 'b5_standard' => { 'size' => 'B4' } }.to_yaml)
          Common.reload_configuration!(silent: true)

          made = nil
          out, err = capture_io { made = CoverCommands.generate!(targets: ['pdf']) }

          refute made
          assert_match(/表紙の寸法が決まりません。config\/book.yml の page.use を確かめてください/, out + err)
        end
      end

      # RGB PDF生成のテスト（ImageMagickが必要）
      def test_generate_rgb_pdf_single
        skip 'ImageMagickが必要です' unless imagemagick_available?

        within_temp_dir do
          setup_config
          covers_dir = 'covers'
          FileUtils.mkdir_p(covers_dir)
          input_png = File.join(covers_dir, 'frontcover_master.png')
          output_pdf = File.join(covers_dir, 'frontcover_rgb.pdf')

          create_dummy_png(input_png, width: 2894, height: 4092)

          size = CoverCommands.trim_size(size: 'A4')
          CoverCommands.generate_rgb_pdf_single(input_png, output_pdf, size)

          assert File.exist?(output_pdf), 'RGB PDFが生成されるべきです'
          assert File.size(output_pdf).positive?, 'PDF にデータが書き込まれているべきです'
        end
      end

      # EPUB用JPEG生成のテスト（ImageMagickが必要）
      def test_generate_epub_cover
        skip 'ImageMagickが必要です' unless imagemagick_available?

        within_temp_dir do
          setup_config
          covers_dir = 'covers'
          FileUtils.mkdir_p(covers_dir)
          input_png = File.join(covers_dir, 'frontcover_master.png')

          create_dummy_png(input_png, width: 2894, height: 4092)

          CoverCommands.generate!(targets: ['epub'])

          # 生成物は生成キャッシュに出る（generated-assets 移設仕様 §2）
          output_jpg = File.join(Common.cover_cache_dir, 'cover_master.jpg')
          assert File.exist?(output_jpg), 'EPUB用JPEGが生成されるべきです'
          assert File.size(output_jpg).positive?, 'JPEGにデータが書き込まれているべきです'
        end
      end

      # vs cover は引数を取らず、book.yml の判型（b5_standard）と targets に従って作る
      def test_execute_generates_covers_for_the_book_page_size_and_targets
        skip 'ImageMagickが必要です' unless imagemagick_available?

        within_temp_dir do
          setup_config(targets: 'pdf, epub')
          covers_dir = 'covers'
          FileUtils.mkdir_p(covers_dir)
          create_dummy_master_files(covers_dir)

          status = nil
          out, = capture_io { status = SamovarCommands::CoverCommand.new([]).call }

          assert_equal 0, status
          # 生成物は生成キャッシュに出る（generated-assets 移設仕様 §2）
          %w[frontcover_master_b5_rgb.pdf backcover_master_b5_rgb.pdf cover_master.jpg].each do |name|
            assert File.exist?(File.join(Common.cover_cache_dir, name)), "#{name} が生成されるべきです"
          end
          # 閲覧用は成果品の行（📚）が出ないので、既定のログでも作ったものを 1 行で報告する
          assert_match(/✅ 表紙を生成しました: 閲覧用 PDF（B5・RGB）、電子書籍用 JPEG/, out)
        end
      end

      # JPEG・WebP の画像からも、PNG と同じく閲覧用・入稿用・電子書籍用の表紙を作る
      def test_should_make_covers_from_jpeg_and_webp_images
        skip 'ImageMagickが必要です' unless imagemagick_available?

        within_temp_dir do
          setup_config(theme: 'photo', targets: 'pdf, print_pdf, epub')
          FileUtils.mkdir_p('covers')
          create_dummy_png('covers/frontcover_photo.jpg', width: 2508, height: 3541)
          create_dummy_png('covers/backcover_photo.webp', width: 2508, height: 3541)

          status = nil
          capture_io { status = SamovarCommands::CoverCommand.new([]).call }

          assert_equal 0, status
          %w[frontcover_photo_b5_rgb.pdf backcover_photo_b5_rgb.pdf frontcover_photo_b5_cmyk.pdf
             backcover_photo_b5_cmyk.pdf cover_photo.jpg].each do |name|
            assert File.exist?(File.join(Common.cover_cache_dir, name)), "#{name} が生成されるべきです"
          end
        end
      end

      # 独自のテーマの画像が無いときは、vs build と同じく 🔴 で報告し、同梱のデザインで代わりに作らない
      def test_should_report_missing_custom_theme_images_without_using_the_bundled_template
        within_temp_dir do
          setup_config(theme: "floral")
          FileUtils.mkdir_p("covers/bundled")
          File.write("covers/bundled/frontcover.svg", %(<svg xmlns="http://www.w3.org/2000/svg"/>))

          status = nil
          out, = capture_io { status = SamovarCommands::CoverCommand.new([]).call }

          assert_equal 1, status
          assert_match(/🔴 カスタム画像 .floral. の画像ファイル（PNG・JPEG・WebP・SVG）が見つかりません/, out)
          refute Dir.exist?(Common.cover_cache_dir) && !Dir.empty?(Common.cover_cache_dir), "表紙を作らない"
        end
      end

      # 巻の無い本で巻を指定したら、巻の書き方を行ごとに案内して止める（detail が行の配列でも表示できる）
      def test_should_guide_how_to_write_volumes_when_the_book_has_none
        within_temp_dir do
          setup_config

          status = nil
          out, = capture_io { status = SamovarCommands::CoverCommand.new(["upper"]).call }

          assert_equal 1, status
          assert_match(/🔴 config\/catalog\.yml に巻（VOLUMES）が書かれていないので、巻 upper を選べません/, out)
          assert_match(/^\s+VOLUMES:$/, out)
          refute_match(/NoMethodError/, out)
        end
      end

      # --- 電子書籍用の表紙の JPEG（ebook-cover-jpeg-spec.md）---

      # KDP の理想の寸法・品質 95 で書き、KDP へ上げる成果品としてプロジェクトの直下へも写す。
      def test_should_write_the_ebook_cover_in_kdp_size_and_publish_it_at_the_root
        skip 'ImageMagickが必要です' unless imagemagick_available?

        within_temp_dir do
          setup_config
          FileUtils.mkdir_p(Common.cover_cache_dir)
          create_dummy_png('front.png', width: 2894, height: 4092) # A4（左右を切り落とす比）
          output = File.join(Common.cover_cache_dir, 'cover_master.jpg')

          assert CoverCommands.write_ebook_cover!('front.png', output)

          assert_equal '1600x2560 95', jpeg_facts(output, '%wx%h %Q')
          published = Common.generate_cover_output_filename('front', ext: 'jpg')
          assert_equal Common.generate_cover_output_filename('front').sub(/\.pdf\z/, '.jpg'), published,
                       '入稿用の表紙の PDF と同じ名前で、拡張子だけ違う'
          assert_equal File.binread(output), File.binread(published), 'キャッシュ側（EPUB へ入れる元）と同じもの'
        end
      end

      # Display P3 などの色の情報は sRGB に直す。
      def test_should_convert_the_ebook_cover_to_srgb
        skip 'ImageMagickが必要です' unless imagemagick_available?
        skip 'sRGB の色の情報が無い環境では確かめられない' unless CoverCommands.srgb_profile_path
        display_p3 = '/System/Library/ColorSync/Profiles/Display P3.icc'
        skip 'Display P3 の色の情報が無い環境では確かめられない' unless File.file?(display_p3)

        within_temp_dir do
          setup_config
          FileUtils.mkdir_p(Common.cover_cache_dir)
          system(*CoverCommands.imagemagick_convert_command, '-size', '320x512', 'xc:rgb(200,100,50)', '-profile', display_p3, 'p3.png')
          output = File.join(Common.cover_cache_dir, 'cover_master.jpg')

          CoverCommands.write_ebook_cover!('p3.png', output)

          assert_match(/sRGB/, jpeg_facts(output, '%[profile:icc]'))
        end
      end

      # 電子書籍のターゲットがあるときだけ作る。Kindle だけのビルドでも作り、PDF だけなら作らない。
      def test_should_make_the_ebook_cover_only_for_ebook_targets
        skip 'ImageMagickが必要です' unless imagemagick_available?

        { 'kindle' => true, 'epub' => true, 'pdf' => false }.each do |targets, expected|
          within_temp_dir do
            setup_config(targets:)
            create_dummy_master_files('covers')

            CoverCommands.ensure_cover_files_for_build!

            assert_equal expected, File.exist?(File.join(Common.cover_cache_dir, 'cover_master.jpg')), "targets: #{targets}"
            assert_equal expected, File.exist?(Common.generate_cover_output_filename('front', ext: 'jpg')), "targets: #{targets}"
          end
        end
      end

      # 表と裏はそれぞれ元の画像を決める。表が SVG・裏が PNG でも、裏の入稿用は PNG の経路
      # （塗り足し・トンボ）で作る。以前は SVG の処理が PNG を素の PDF に変えるだけで、
      # 塗り足しもトンボも無い PDF を入稿用として直下へ複製していた。
      def test_should_make_the_png_side_print_ready_when_the_other_side_is_svg
        skip 'ImageMagick と rsvg-convert が必要です' unless imagemagick_available? && command_in_path?('rsvg-convert')

        within_temp_dir do
          setup_config(targets: 'print_pdf', theme: 'mix')
          FileUtils.mkdir_p('covers')
          File.write('covers/frontcover_mix.svg', <<~SVG)
            <svg xmlns="http://www.w3.org/2000/svg" width="182mm" height="257mm" viewBox="0 0 182 257">
              <rect width="182" height="257" fill="#336699"/>
            </svg>
          SVG
          create_dummy_png('covers/backcover_mix.png', width: 2508, height: 3541)

          CoverCommands.generate!

          back = ::PDF::Reader.new(File.join(Common.cover_cache_dir, 'backcover_mix_b5_cmyk.pdf')).pages.first
          margin_pt = (3 + CoverCommands::CROP_MARK_OFFSET_MM) * Units::PT_PER_MM
          assert_in_delta margin_pt, back.attributes[:TrimBox][0].to_f, 0.5, '裏表紙にも塗り足しとトンボ代があるべきです'
          assert_match(%r{/Fx\d+ Do}, back.raw_content, '裏表紙にもトンボが重ねられているべきです')
        end
      end

      # SVG の表紙（light・dark・著者の SVG）も、PNG の表紙と同じ寸法・品質になる。
      # 以前は判型の寸法を 150dpi で焼いていて、A4 で 1,240 × 1,754 px だった。
      def test_should_write_the_same_ebook_cover_from_an_svg
        skip 'ImageMagickが必要です' unless imagemagick_available?

        within_temp_dir do
          setup_config
          FileUtils.mkdir_p(Common.cover_cache_dir)
          File.write('front.svg', <<~SVG)
            <svg xmlns="http://www.w3.org/2000/svg" width="210mm" height="297mm" viewBox="0 0 210 297">
              <rect width="210" height="297" fill="#336699"/>
            </svg>
          SVG
          output = File.join(Common.cover_cache_dir, 'cover_light.jpg')

          assert CoverCommands::SvgCover.write_ebook_cover('front.svg', output, CoverCommands.trim_size(size: 'A4'))

          assert_equal '1600x2560 95', jpeg_facts(output, '%wx%h %Q')
          assert File.exist?(Common.generate_cover_output_filename('front', ext: 'jpg'))
        end
      end

      # 比の違う著者の画像（正方形の絵を B5 の本に）は、引き伸ばさずに中央で切り、🟡 で切った量と
      # 切らずに使える画素数を示す（cover-size-independence-spec.md §3.1）。左端の緑の帯は、
      # 引き伸ばせば残り、左右を切れば落ちる
      def test_should_crop_an_image_of_another_aspect_instead_of_stretching_it
        skip 'ImageMagick と pdftoppm が必要です' unless imagemagick_available? && command_in_path?('pdftoppm')

        within_temp_dir do
          setup_config(targets: 'pdf')
          FileUtils.mkdir_p('covers')
          system(*imagemagick_convert_command, '-size', '1000x1000', 'xc:red', '-fill', 'green',
                 '-draw', 'rectangle 0,0 99,999', 'covers/frontcover_master.png')

          out, err = capture_io { CoverCommands.generate!(targets: ['pdf']) }

          pdf = File.join(Common.cover_cache_dir, 'frontcover_master_b5_rgb.pdf')
          system('pdftoppm', '-r', '20', '-png', '-singlefile', pdf, 'page')
          left_edge_green = IO.popen([*imagemagick_convert_command, 'page.png', '-format', '%[fx:int(255*p{1,70}.g)]', 'info:'], &:read)
          assert_operator left_edge_green.to_i, :<, 30, '左端の緑の帯が切り落とされているべきです'
          assert_match(%r{covers/frontcover_master.png の縦横比が、判型（B5・182 × 257 mm）と違います}, out + err)
          assert_match(/左右を 37.5mm ずつ切り落として使いました/, out + err)
          assert_match(/→ 2508 × 3541 px の画像に差し替えると、切らずに使えます（B5 を 350dpi で刷る寸法）/, out + err)
        end
      end

      # 比の差が 1% 以内（A 列の絵を B 列の本に）なら、今までどおり判型へ合わせ、何も言わない
      def test_should_fit_an_image_of_nearly_the_same_aspect_silently
        skip 'ImageMagickが必要です' unless imagemagick_available?

        within_temp_dir do
          setup_config(targets: 'pdf')
          FileUtils.mkdir_p('covers')
          create_dummy_png('covers/frontcover_master.png', width: 2894, height: 4093)

          out, err = capture_io { CoverCommands.generate!(targets: ['pdf']) }

          refute_match(/縦横比/, out + err)
        end
      end

      # 塗り足し込みの画像（*_bleed）は「仕上がり＋塗り足し」の比と比べる（§3.1）。
      # B5 の仕上がり＋3mm の比の画像は、仕上がりの比とは 1% 近く違っても切らない
      def test_should_compare_a_bleed_image_with_the_bleed_box
        skip 'ImageMagickが必要です' unless imagemagick_available?

        within_temp_dir do
          setup_config(targets: 'print_pdf')
          FileUtils.mkdir_p('covers')
          create_dummy_png('covers/frontcover_master.png', width: 2508, height: 3541)
          create_dummy_png('covers/frontcover_master_bleed.png', width: 2591, height: 3624)
          create_dummy_png('covers/backcover_master.png', width: 2508, height: 3541)
          create_dummy_png('covers/backcover_master_bleed.png', width: 1000, height: 1000)

          out, err = capture_io { CoverCommands.generate!(targets: ['print_pdf']) }

          refute_match(/frontcover_master_bleed.png の縦横比/, out + err)
          assert_match(/backcover_master_bleed.png の縦横比が、判型（B5・182 × 257 mm）に塗り足しを足した寸法（188 × 263 mm）と違います/,
                       out + err)
          assert_match(/→ 2591 × 3624 px の画像に差し替えると、切らずに使えます（塗り足しを含めてB5 を 350dpi で刷る寸法）/, out + err)
        end
      end

      # 比の違う著者の SVG は、引き伸ばさずに preserveAspectRatio（既定は切らずに収める）で置き、
      # 🟡 で判型の比の viewBox を示す（§3.2）。正方形の絵の上下には地が残る
      def test_should_place_an_svg_of_another_aspect_by_its_preserve_aspect_ratio
        skip 'ImageMagick と rsvg-convert が必要です' unless imagemagick_available? && command_in_path?('rsvg-convert')

        within_temp_dir do
          setup_config(targets: 'epub', theme: 'floral')
          FileUtils.mkdir_p('covers')
          File.write('covers/frontcover_floral.svg', <<~SVG)
            <svg xmlns="http://www.w3.org/2000/svg" width="100mm" height="100mm" viewBox="0 0 100 100">
              <rect width="100" height="100" fill="#ff0000"/>
            </svg>
          SVG

          out, err = capture_io { CoverCommands.generate!(targets: ['epub']) }

          jpg = File.join(Common.cover_cache_dir, 'cover_floral.jpg')
          top = IO.popen([*imagemagick_convert_command, jpg, '-format', '%[fx:int(255*p{800,40}.g)]', 'info:'], &:read)
          middle = IO.popen([*imagemagick_convert_command, jpg, '-format', '%[fx:int(255*p{800,1280}.g)]', 'info:'], &:read)
          # 透明な所は紙と同じ白で塗る（JPEG は透明を持てない）。赤で塗られていれば緑が 0、黒なら 0
          assert_operator top.to_i, :>, 225, '上の端は紙の白のまま（赤や黒で塗られていない）であるべきです'
          assert_operator middle.to_i, :<, 30, '中央は SVG の赤であるべきです'
          assert_match(%r{covers/frontcover_floral.svg の縦横比が、判型（B5・182 × 257 mm）と違います}, out + err)
          assert_match(/→ viewBox を判型と同じ比（例: viewBox="0 0 182 257"）にすると、判型いっぱいに使えます/, out + err)
        end
      end

      # 横長の判型の電子書籍の表紙は、判型の比のまま横 2,560 px にする（§3.3）
      def test_should_make_a_landscape_ebook_cover_2560_wide
        skip 'ImageMagickが必要です' unless imagemagick_available?

        within_temp_dir do
          setup_config
          FileUtils.mkdir_p(Common.cover_cache_dir)
          create_dummy_png('landscape.png', width: 3541, height: 2508)
          output = File.join(Common.cover_cache_dir, 'cover_master.jpg')
          trim = CoverCommands.trim_size(width: '257mm', height: '182mm')

          assert CoverCommands.write_ebook_cover!('landscape.png', output, trim:)

          assert_equal '2560x1813', jpeg_facts(output, '%wx%h')
        end
      end

      private

      def jpeg_facts(path, format)
        identify = CoverCommands.imagemagick_convert_command == ['magick'] ? %w[magick identify] : %w[identify]
        IO.popen([*identify, '-format', format, path], &:read)
      end

      # 一時ディレクトリ配下でテストを実行する
      # テスト実行後に自動的にクリーンアップされる安全な環境を提供
      def within_temp_dir
        Dir.mktmpdir do |dir|
          Dir.chdir(dir) { yield dir }
        end
      end

      # テスト用の設定ファイルを生成
      # カバー設定、ページプリセット、置換リストなどの必要な設定を作成
      def setup_config(targets: 'pdf', theme: 'master')
        FileUtils.mkdir_p('config')
        config = {
          'directories' => {
            'covers' => 'covers'
          },
          'book' => { 'cover' => theme },
          'output' => {
            'targets' => targets
          },
          'page' => {
            'use' => 'b5_standard'
          }
        }
        File.write('config/book.yml', config.to_yaml)
        File.write('config/page_presets.yml', DUMMY_PAGE_PRESETS.to_yaml)
        # reload_configuration! の ensure_required_yaml_files! が要求する必須ファイルを揃える
        File.write('config/catalog.yml',
                   { 'PREFACE' => [], 'CHAPTERS' => [], 'APPENDICES' => [], 'POSTFACE' => [] }.to_yaml)

        # 書き込んだ temp book.yml を CONFIG へ反映する。これを怠ると Samovar コマンド
        # 経路（execute_for_size 等）が起動時ロードの実プロジェクト CONFIG を参照し、
        # theme が実プロジェクト側の値になって cover:master 前提のテストが崩れる。
        Common.reload_configuration!(silent: true)
      end

      # テスト用のマスター画像を配置
      def create_dummy_master_files(covers_dir, front: true, back: true)
        copy_fixture_master_files(covers_dir, front: front, back: back)
      end

      # フィクスチャのマスター画像をコピーまたはスタブを作成
      # 実際のフィクスチャが存在しない場合はダミーPNGを生成
      def copy_fixture_master_files(covers_dir, front: true, back: true)
        FileUtils.mkdir_p(covers_dir)

        if front
          copy_or_stub_fixture(FRONT_MASTER_FIXTURE, File.join(covers_dir, 'frontcover_master.png'))
        end

        if back
          copy_or_stub_fixture(BACK_MASTER_FIXTURE, File.join(covers_dir, 'backcover_master.png'))
        end
      end

      # フィクスチャファイルをコピーまたはスタブを作成
      # ソースファイルが存在する場合はコピー、存在しない場合はダミーを生成
      def copy_or_stub_fixture(source, destination)
        if File.exist?(source)
          FileUtils.cp(source, destination)
        else
          create_dummy_png(destination, width: 2894, height: 4092)
        end
      end

      DUMMY_PAGE_PRESETS = {
        'b5_standard' => {
          'size' => 'B5',
          'base_font_size' => '10.5pt',
          'base_line_height' => '17pt',
          'margin_top' => '20mm',
          'margin_bottom' => '20mm',
          'margin_inner' => '20mm',
          'margin_outer' => '20mm'
        }
      }.freeze

      PROJECT_ROOT = File.expand_path('../../../../..', __dir__)
      FIXTURE_COVERS_DIR = File.join(PROJECT_ROOT, 'covers')
      FRONT_MASTER_FIXTURE = File.join(FIXTURE_COVERS_DIR, 'frontcover_guide.png')
      BACK_MASTER_FIXTURE = File.join(FIXTURE_COVERS_DIR, 'backcover_guide.png')
    end

    # Common::Config カバー設定機能のテスト
    class CoverConfigTest < Minitest::Test
      include CoverTestImages

      def setup
        @temp_dir = Dir.mktmpdir
        @original_dir = Dir.pwd
        Dir.chdir(@temp_dir)
        setup_test_environment
      end

      def teardown
        Dir.chdir(@original_dir)
        FileUtils.rm_rf(@temp_dir)
        # 本テストは Common.reload_configuration! を最小 book.yml で呼ぶため
        # CONFIG 定数が汚染される。プロジェクトルート配下の canonical な
        # book.yml で復旧しないと、後続の他テスト（LintCommandsTest 等）に
        # spellcheck / metadata キー欠落が波及する。
        Common.reload_configuration!(silent: true) if File.file?('config/book.yml')
      end

      # SVG の表紙の <text> には文字しか入れられない。書名の <br> は外し、& は文字参照にする
      # （そのまま入ると SVG が壊れる。改善案.md #116）
      def test_svg_cover_puts_plain_titles_into_text
        config = YAML.load_file("config/book.yml")
        config["book"] = config.fetch("book", {}).merge("main_title" => "Tom & Jerry",
                                                        "subtitle" => "グリッドと<br>やさしい基本")
        File.write("config/book.yml", config.to_yaml)
        Common.reload_configuration!(silent: true)

        svg = CoverCommands::SvgCover.apply_text_replacements("<text>{{title}}</text><text>{{subtitle}}</text>")

        assert_equal "<text>Tom &amp; Jerry</text><text>グリッドとやさしい基本</text>", svg
      end

      # 長い題名は 1 行のまま欄に収まるよう縮める。短い題名はそのままの大きさで組む
      def test_should_scale_down_long_titles_to_fit_the_field
        svg_cover = CoverCommands::SvgCover
        style = svg_cover::TITLE_STYLE

        assert_equal 1, svg_cover.fit_scale('新しい本', **style)
        assert_equal 1, svg_cover.fit_scale('', **style)
        assert_in_delta 495.0 / (19 * 40), svg_cover.fit_scale('関数型プログラミングの基礎から応用まで', **style), 0.001
      end

      # 著者が空の本（vs new --yes など）で「[著]」だけが残らないようにする
      def test_should_show_author_mark_only_when_author_is_present
        template = '<tspan>{{author-mark}}</tspan><tspan>{{author}}</tspan>'
        write_book('author' => '')
        assert_equal '<tspan></tspan><tspan></tspan>', CoverCommands::SvgCover.apply_text_replacements(template)

        write_book('author' => '山田太郎')
        assert_equal '<tspan>[著]</tspan><tspan>山田太郎</tspan>', CoverCommands::SvgCover.apply_text_replacements(template)
      end

      # 空白の字は rsvg-convert の PDF で Type 3 になるので、語を tspan の dx で離す
      def test_should_replace_spaces_between_words_with_gaps
        svg = CoverCommands::SvgCover.replace_spaces_with_gaps(<<~SVG)
          <rect x="1" y="2"/>
          <text x="1" y="2">Vivlio Starter 実践</text>
          <text x="3"><tspan>山田　太郎</tspan></text>
        SVG

        assert_includes svg, '<rect x="1" y="2"/>', 'text の外には触れない'
        assert_includes svg, '<text x="1" y="2">Vivlio<tspan dx="0.3em">Starter</tspan><tspan dx="0.3em">実践</tspan></text>'
        assert_includes svg, '<tspan>山田<tspan dx="1.0em">太郎</tspan></tspan>', '全角の空白は 1 字分あける'
      end

      # 説明のコメントに書名が入ると、`--` を含む書名で XML が壊れて表紙を作れない
      def test_should_not_put_titles_into_svg_comments
        write_book('main_title' => 'C--とRuby')
        File.write('source.svg', '<svg><!-- 書名は {{title}} --><text>{{title}}</text></svg>')

        output = CoverCommands::SvgCover.render_svg('source.svg', 'front', 'floral', bundled: false)

        assert_equal '<svg><text>C--とRuby</text></svg>', File.read(output, encoding: 'utf-8')
      end

      # 同梱の SVG を写して直した著者の SVG でも、残った色の印に light の色を当てる。
      # 著者が値を書き換えた CSS 変数には触れない（改善案 #151）
      def test_should_fill_color_placeholders_left_in_an_author_svg
        write_book('main_title' => '本の題')
        File.write('source.svg', <<~SVG)
          <svg><style>:root { --vs-text-main: #aa0000; }</style>
          <stop stop-color="{{bg-from}}"/><stop stop-color="{{bg-to}}"/><text>{{title}}</text></svg>
        SVG

        output = File.read(CoverCommands::SvgCover.render_svg('source.svg', 'front', 'floral', bundled: false), encoding: 'utf-8')

        assert_includes output, '<stop stop-color="#f8f6f2"/><stop stop-color="#f0ece4"/>', 'light の背景の色'
        assert_includes output, '#aa0000', '著者の書いた CSS 変数の値は残す'
        refute_includes output, '{{'
      end

      # 雛形の画像は判型の仕上がりの画素数で配る（scripts/make_cover_templates.rb の写しのずれに気づく）
      def test_should_provide_cover_templates_for_each_page_size
        templates = File.expand_path('../../../covers/templates', __dir__)

        # 判型の表（Common::PAGE_SIZES）の全部の判型。判型を足すと、下敷きの作り直しを促す
        Common::PAGE_SIZES.keys.map { CoverCommands.trim_size(size: it) }.uniq(&:name).each do |trim|
          %w[front back].each do |side|
            name = "#{side}cover_#{trim.name}.png"
            width, height = File.binread(File.join(templates, name), 24).unpack('@16NN')
            assert_equal [trim.width, trim.height], [width, height], name
          end
        end
      end

      # lightテーマ設定が正しく読み込めることを確認
      def test_should_read_light_theme_setting
        config_content = {
          'book' => { 'cover' => 'light' },
          'output' => {
            'pdf' => { 'combined' => true },
            'epub' => { 'embed' => true }
          }
        }
        setup_config_file(config_content)
        
        # 設定を再読み込み
        Common.reload_configuration!
        
        assert_equal 'light', Common.cover_theme
        assert Common.pdf_combined?
        assert Common.epub_embed?
      end

      # darkテーマ設定が正しく読み込めることを確認
      def test_should_read_dark_theme_setting
        config_content = {
          'book' => { 'cover' => 'dark' },
          'output' => {
            'pdf' => { 'combined' => false },
            'epub' => { 'embed' => false }
          }
        }
        setup_config_file(config_content)
        
        Common.reload_configuration!
        
        assert_equal 'dark', Common.cover_theme
        refute Common.pdf_combined?
        refute Common.epub_embed?
      end

      # カスタムテーマ設定が正しく読み込めることを確認
      def test_should_read_custom_theme_setting
        config_content = {
          'book' => { 'cover' => 'my_custom_theme' },
          'output' => {
            'pdf' => { 'combined' => true },
            'epub' => { 'embed' => true }
          }
        }
        setup_config_file(config_content)
        
        Common.reload_configuration!
        
        assert_equal 'my_custom_theme', Common.cover_theme
        assert Common.pdf_combined?
        assert Common.epub_embed?
      end

      # カバー設定バリデーション：lightテーマが有効であることを確認
      def test_should_validate_light_theme_successfully
        setup_basic_config('light')
        Common.reload_configuration!
        
        result = Common.validate_cover_settings
        assert result, 'lightテーマは有効であるべきです'
      end

      # カバー設定バリデーション：darkテーマが有効であることを確認
      def test_should_validate_dark_theme_successfully
        setup_basic_config('dark')
        Common.reload_configuration!
        
        result = Common.validate_cover_settings
        assert result, 'darkテーマは有効であるべきです'
      end

      # カバー設定バリデーション：カスタムテーマ（PNGファイルあり）が有効であることを確認
      def test_should_validate_custom_theme_with_png_files
        setup_basic_config('my_custom')
        create_custom_theme_files('my_custom')
        Common.reload_configuration!
        
        result = Common.validate_cover_settings
        assert result, 'PNGファイルが存在するカスタムテーマは有効であるべきです'
      end

      # カバー設定バリデーション：カスタムテーマは SVG だけでも有効（改善案.md #65）
      def test_should_validate_custom_theme_with_svg_files
        setup_basic_config('floral')
        File.write('covers/frontcover_floral.svg', '<svg xmlns="http://www.w3.org/2000/svg"/>')
        File.write('covers/backcover_floral.svg', '<svg xmlns="http://www.w3.org/2000/svg"/>')
        Common.reload_configuration!

        assert Common.validate_cover_settings, 'SVG を置いたカスタムテーマは有効であるべきです'
      end

      # 表紙の元は面ごとに PNG → 著者の SVG → 同梱テンプレート（light / dark）の順で決まる。master は PNG だけ（改善案.md #65）
      def test_should_resolve_each_side_png_then_svg_then_bundled
        setup_basic_config('floral')
        File.write('covers/frontcover_floral.svg', '<svg xmlns="http://www.w3.org/2000/svg"/>')
        FileUtils.mkdir_p('covers/bundled')
        File.write('covers/bundled/backcover.svg', '<svg xmlns="http://www.w3.org/2000/svg"/>')

        assert_pattern { CoverCommands.resolve_source('front', 'floral') => { type: :svg, bundled: false } }
        # 同梱のテンプレートを使うのは light / dark だけ。独自のテーマの足りない面は作らない
        back = Common.stub(:log_error, nil) { CoverCommands.resolve_source('back', 'floral') }
        assert_equal({ type: :missing }, back)
        assert_pattern { CoverCommands.resolve_source('back', 'dark') => { type: :svg, bundled: true } }
        assert_equal({ type: :missing }, CoverCommands.resolve_source('front', 'master'))

        create_custom_theme_files('floral')
        assert_equal :raster, CoverCommands.resolve_source('front', 'floral')[:type],
                     '画像があれば画像の処理（PDF/X-1a・塗り足し）へ回す'
      end

      # 表紙の元の画像は PNG のほかに JPEG・WebP も使える。master も同じ
      def test_should_accept_jpeg_and_webp_cover_images
        setup_basic_config('photo')
        Common.reload_configuration!
        create_dummy_png('covers/frontcover_photo.jpg')
        create_dummy_png('covers/backcover_photo.webp')

        assert Common.validate_cover_settings, 'JPEG・WebP を置いた独自のテーマは有効であるべきです'
        assert_equal({ type: :raster, path: 'covers/frontcover_photo.jpg' }, CoverCommands.resolve_source('front', 'photo'))
        assert_equal({ type: :raster, path: 'covers/backcover_photo.webp' }, CoverCommands.resolve_source('back', 'photo'))

        setup_basic_config('master')
        Common.reload_configuration!
        create_dummy_png('covers/frontcover_master.jpeg')
        assert Common.validate_cover_settings, 'master も JPEG で通るべきです'
      end

      # master もほかのテーマ名と同じく SVG を使える。片面だけでも通す
      def test_should_accept_svg_for_master_theme
        setup_basic_config('master')
        Common.reload_configuration!
        File.write('covers/frontcover_master.svg', %(<svg xmlns="http://www.w3.org/2000/svg"/>))

        assert Common.validate_cover_settings, 'SVG の master は有効であるべきです'
        assert_pattern { CoverCommands.resolve_source('front', 'master') => { type: :svg, bundled: false } }
        out, = capture_io { assert CoverCommands.check_master_files('covers'), '表紙が SVG なら true' }
        assert_match(/🟡 裏表紙マスターが見つかりません/, out)
        refute_match(/🟡 表紙マスターが見つかりません/, out)
      end

      # 塗り足し込みの画像は、元の画像と形式が違ってもよい（frontcover_master.png と frontcover_master_bleed.jpg）
      def test_should_find_bleed_image_in_any_raster_format
        create_dummy_png('covers/frontcover_master.png')
        create_dummy_png('covers/frontcover_master_bleed.jpg')

        assert_equal ['covers/frontcover_master_bleed.jpg', :bleed],
                     CoverCommands.resolve_print_cover_input('covers/frontcover_master.png', 'keep')
        assert_equal ['covers/backcover_master.webp', :trim],
                     CoverCommands.resolve_print_cover_input('covers/backcover_master.webp', 'keep')
      end

      # カバー設定バリデーション：カスタムテーマ（PNGファイルなし）が無効であることを確認
      def test_should_fail_validation_for_custom_theme_without_png_files
        setup_basic_config('my_custom')
        Common.reload_configuration!
        
        result = Common.validate_cover_settings
        refute result, 'PNGファイルが存在しないカスタムテーマは無効であるべきです'
      end

      # カバー設定バリデーション：不正なテーマ名が無効であることを確認
      def test_should_fail_validation_for_invalid_theme_names
        invalid_names = ['My-Theme', 'my theme', 'MyTheme', '123_theme']
        
        invalid_names.each do |invalid_name|
          setup_basic_config(invalid_name)
          Common.reload_configuration!
          
          result = Common.validate_cover_settings
          refute result, "不正なテーマ名 '#{invalid_name}' は無効であるべきです"
        end
      end

      # テーマ名にはハイフンも使える。使えない文字のときは、使える文字と例を示す
      def test_should_accept_hyphen_in_theme_names_and_guide_invalid_ones
        setup_basic_config('my-floral')
        Common.reload_configuration!
        create_custom_theme_files('my-floral')
        assert Common.validate_cover_settings, 'ハイフンを含むテーマ名は有効であるべきです'

        setup_basic_config('My Floral')
        Common.reload_configuration!
        result = nil
        out, err = capture_io { result = Common.validate_cover_settings }
        refute result
        assert_match(/テーマ名 .My Floral. に使えない文字があります/, out + err)
        assert_match(/半角の英小文字・数字・_・- で書いてください（例: my-floral）/, out + err)
      end

      # カバー設定バリデーション：設定未指定なら既定の light で通ることを確認
      def test_should_use_light_theme_when_cover_setting_missing
        config_content = {
          'output' => {
            'pdf' => { 'combined' => true }
          }
        }
        setup_config_file(config_content)
        Common.reload_configuration!

        # book.cover を書かなくても既定の light が使われる（未設定という状態は無い）
        assert_equal 'light', Common.cover_theme
        assert Common.validate_cover_settings
      end

      # 片面しか無い本（裏表紙の無い Re:VIEW Starter の本を取り込んだときなど）でも、ある面は組む
      def test_should_accept_master_theme_with_one_side
        setup_basic_config('master')
        Common.reload_configuration!
        create_dummy_png('covers/frontcover_master.png')

        assert Common.validate_cover_settings, '片面でもあれば有効であるべきです'
      end

      # master の画像が無いときは、雛形の場所と light へ戻す手を案内する
      def test_should_guide_to_templates_when_master_images_are_missing
        setup_basic_config('master')
        Common.reload_configuration!

        result = nil
        out, err = capture_io { result = Common.validate_cover_settings }

        refute result, 'master 画像が無い場合は無効であるべきです'
        assert_match(%r{covers/templates/}, out + err)
        assert_match(/book\.cover を light に/, out + err)
      end

      private

      # book.yml の book: を書き換えて読み直す
      def write_book(values)
        config = YAML.load_file('config/book.yml')
        config['book'] = config.fetch('book', {}).merge(values)
        File.write('config/book.yml', config.to_yaml)
        Common.reload_configuration!(silent: true)
      end

      # テスト実行前に必要なディレクトリと設定ファイルを作成
      def setup_test_environment
        FileUtils.mkdir_p('config')
        %w[book catalog page_presets].each do |file|
          File.write("config/#{file}.yml", '{}')
        end
        FileUtils.mkdir_p('covers')
      end

      # 指定された内容でbook.ymlを設定
      def setup_config_file(content)
        File.write('config/book.yml', content.to_yaml)
      end

      # 基本的なカバー設定を作成（テーマ名を指定）
      def setup_basic_config(theme)
        config_content = {
          'book' => { 'cover' => theme },
          'output' => {
            'pdf' => { 'combined' => true },
            'epub' => { 'embed' => true }
          }
        }
        setup_config_file(config_content)
      end

      # カスタムテーマ用のPNGファイルを作成
      # 表紙と裏表紙のPNGファイルを指定されたテーマ名で生成
      def create_custom_theme_files(theme)
        create_dummy_png("covers/frontcover_#{theme}.png", width: 2894, height: 4092)
        create_dummy_png("covers/backcover_#{theme}.png", width: 2894, height: 4092)
      end

    end

    # ================================================================
    # CoverCropMarksTest: 表紙トンボ付与の検証テスト
    # ================================================================
    # 仕様書 cover_crop_marks_bugfix_spec.md の
    # P1・P2・P3 に対応する自動テスト。
    #
    # P1: print_pdf ターゲット時のページサイズ検証
    #     期待値 = 仕上がり + 2 × (bleed_mm + CROP_MARK_OFFSET_MM)
    # P2: pdf ターゲット時のページサイズ検証
    #     期待値 = 仕上がり + 2 × bleed_mm
    # P3: print_pdf ターゲット後のファイル存在確認
    # ================================================================
    class CoverCropMarksTest < Minitest::Test
      include CoverTestImages

      # B5 仕上がりサイズ（mm）
      TRIM_W_MM = 182.0
      TRIM_H_MM = 257.0
      BLEED_MM  = 3.0
      OFFSET_MM = VivlioStarter::CLI::CoverCommands::CROP_MARK_OFFSET_MM

      # P1: トンボ付き PDF のページサイズが正しいことを確認する
      # 期待ページサイズ = 仕上がり + 2 × (bleed + offset)
      def test_should_generate_cmyk_pdf_with_correct_page_size_for_print_pdf
        skip 'ImageMagickが必要です' unless imagemagick_available?

        within_temp_dir do
          setup_config_with_print_pdf
          covers_dir = 'covers'
          FileUtils.mkdir_p(covers_dir)
          input_png = File.join(covers_dir, 'frontcover_master.png')
          output_pdf = File.join(covers_dir, 'frontcover_master_b5_cmyk.pdf')
          create_dummy_png(input_png)

          base_size = CoverCommands.trim_size(size: 'B5')
          CoverCommands.generate_pdfx_single(
            input_png, output_pdf, base_size,
            bleed_mm: BLEED_MM, crop_marks: true
          )

          assert File.exist?(output_pdf), 'トンボ付き CMYK PDF が生成されるべきです'

          # ページサイズ検証
          expected_w_mm = TRIM_W_MM + 2 * (BLEED_MM + OFFSET_MM)
          expected_h_mm = TRIM_H_MM + 2 * (BLEED_MM + OFFSET_MM)

          actual_w_mm, actual_h_mm = pdf_page_size_mm(output_pdf)

          assert_in_delta expected_w_mm, actual_w_mm, 1.0,
            "幅: 期待 #{expected_w_mm}mm、実際 #{actual_w_mm.round(2)}mm"
          assert_in_delta expected_h_mm, actual_h_mm, 1.0,
            "高さ: 期待 #{expected_h_mm}mm、実際 #{actual_h_mm.round(2)}mm"
        end
      end

      # P2: トンボなし PDF のページサイズが塗り足し込みサイズと一致することを確認する
      # 期待ページサイズ = 仕上がり + 2 × bleed
      def test_should_generate_cmyk_pdf_with_bleed_size_for_pdf_target
        skip 'ImageMagickが必要です' unless imagemagick_available?

        within_temp_dir do
          setup_config_with_print_pdf
          covers_dir = 'covers'
          FileUtils.mkdir_p(covers_dir)
          input_png = File.join(covers_dir, 'frontcover_master.png')
          output_pdf = File.join(covers_dir, 'frontcover_master_b5_rgb.pdf')
          create_dummy_png(input_png)

          base_size = CoverCommands.trim_size(size: 'B5')
          CoverCommands.generate_pdfx_single(
            input_png, output_pdf, base_size,
            bleed_mm: BLEED_MM, crop_marks: false
          )

          assert File.exist?(output_pdf), 'トンボなし CMYK PDF が生成されるべきです'

          # ページサイズ検証（塗り足し込みサイズ）
          expected_w_mm = TRIM_W_MM + 2 * BLEED_MM
          expected_h_mm = TRIM_H_MM + 2 * BLEED_MM

          actual_w_mm, actual_h_mm = pdf_page_size_mm(output_pdf)

          assert_in_delta expected_w_mm, actual_w_mm, 1.0,
            "幅: 期待 #{expected_w_mm}mm、実際 #{actual_w_mm.round(2)}mm"
          assert_in_delta expected_h_mm, actual_h_mm, 1.0,
            "高さ: 期待 #{expected_h_mm}mm、実際 #{actual_h_mm.round(2)}mm"
        end
      end

      # P3: print_pdf ターゲット時に表紙・裏表紙 CMYK PDF が生成されることを確認する
      def test_should_generate_both_cover_cmyk_pdfs_for_print_pdf_target
        skip 'ImageMagickが必要です' unless imagemagick_available?

        within_temp_dir do
          setup_config_with_print_pdf
          covers_dir = 'covers'
          FileUtils.mkdir_p(covers_dir)
          create_dummy_master_files(covers_dir)

          # Common::CONFIG はルートの book.yml のままなので、テーマだけを固定する
          Common.stub(:cover_theme, 'master') { CoverCommands.generate!(targets: ['print_pdf'], trim: CoverCommands.trim_size(size: 'B5')) }

          # 生成は生成キャッシュ・入稿用の成果品はルート直下へ複製（移設仕様 §2/§3.4）
          assert File.exist?(File.join(Common.cover_cache_dir, 'frontcover_master_b5_cmyk.pdf')),
            '表紙 CMYK PDF が生成されるべきです'
          assert File.exist?(File.join(Common.cover_cache_dir, 'backcover_master_b5_cmyk.pdf')),
            '裏表紙 CMYK PDF が生成されるべきです'
          assert File.exist?(Common.generate_cover_output_filename('front')),
            '表紙 CMYK PDF がルート直下へ成果品として複製されるべきです'
          assert File.exist?(Common.generate_cover_output_filename('back')),
            '裏表紙 CMYK PDF がルート直下へ成果品として複製されるべきです'
        end
      end

      # 判型ごとの画素数は、仕上がりの mm を 350dpi にした値（四捨五入）と一致する。
      # 値は窓口を作る前の表（CoverCommands::SIZES）のもので、1px でも違うと今の本の表紙が変わる
      # （cover-size-independence-spec.md §2.1）。A4 の高さが 4091 px（正しくは 4093 px）で、
      # A4 の表紙が本文より 0.18mm 低かったこともある
      def test_should_match_sizes_to_trim_at_350dpi
        { 'A4' => [2894, 4093], 'B5' => [2508, 3541], 'A5' => [2039, 2894] }.each do |size, pixels|
          trim = CoverCommands.trim_size(size:)
          assert_equal pixels, [trim.width, trim.height], "#{size} の画素数"
        end
      end

      # 入稿用の表紙は仕上がりサイズ（trim_size）を generate_pdfx_single へ渡すことを確認する
      # crop_marks: true 時は generate_pdfx_single 内でサイズ拡張が行われる
      def test_should_pass_trim_size_not_bleed_size_to_generate_pdfx_single
        base_size = CoverCommands.trim_size(size: 'B5')
        assert_equal 2508, base_size.width,  'B5 仕上がり幅は 2508px であるべきです'
        assert_equal 3541, base_size.height, 'B5 仕上がり高さは 3541px であるべきです'
        assert_equal [182, 257], base_size.mm, 'B5 仕上がりサイズは 182×257mm であるべきです'
      end

      # CROP_MARK_OFFSET_MM 定数が cover.rb に定義されていることを確認する
      def test_should_have_crop_mark_offset_constant_in_cover_commands
        assert_equal 13.0, CoverCommands::CROP_MARK_OFFSET_MM,
          'CROP_MARK_OFFSET_MM は 13.0mm であるべきです'
      end

      private

      # print_pdf ターゲットを含む設定ファイルを生成する
      def setup_config_with_print_pdf
        FileUtils.mkdir_p('config')
        config = {
          'directories' => { 'covers' => 'covers' },
          'book' => { 'cover' => 'master' },
          'output' => {
            'targets' => 'print_pdf',
            'print_pdf' => { 'bleed' => '3mm', 'crop_marks' => true }
          },
          'page' => { 'use' => 'b5_standard' }
        }
        File.write('config/book.yml', config.to_yaml)
        File.write('config/page_presets.yml', CoverCommandsTest::DUMMY_PAGE_PRESETS.to_yaml)
      end

      # マスター PNG を一時ディレクトリに生成する
      def create_dummy_master_files(covers_dir)
        create_dummy_png(File.join(covers_dir, 'frontcover_master.png'))
        create_dummy_png(File.join(covers_dir, 'backcover_master.png'))
      end

      # PDF 先頭ページの仕上がり寸法（mm）を返す（pdf-reader・MIT）
      def pdf_page_size_mm(pdf_path)
        box = ::PDF::Reader.new(pdf_path).pages.first.attributes[:MediaBox]
        w_pt = box[2].to_f - box[0].to_f
        h_pt = box[3].to_f - box[1].to_f
        [w_pt / 72.0 * 25.4, h_pt / 72.0 * 25.4]
      end

      # 一時ディレクトリ内でテストを実行する
      def within_temp_dir
        Dir.mktmpdir do |dir|
          Dir.chdir(dir) { yield dir }
        end
      end
    end
  end
end
