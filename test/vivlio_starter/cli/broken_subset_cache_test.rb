# frozen_string_literal: true

# ================================================================
# Test: broken_subset_cache_test.rb
# ================================================================
# 検証内容（改善案 #227）:
#   - 作り置きの図のうち、maxp の小さい字の組を抱いた SVG を見つける（技術書典の審査で否承認になった本の実物）
#   - maxp の足りている字の組を抱いた SVG・書体を抱かない SVG は見つけない
#   - ビルドの作業フォルダ（.cache/vs/build/）は見ない
#   - 消すときは、同じ名前の付属のファイル（PNG など）も消す
# ================================================================

require_relative '../../test_helper'
require 'fileutils'
require 'tmpdir'
require 'vivlio_starter/cli/broken_subset_cache'
require 'vivlio_starter/cli/pre_process/svg_font_embedder'

class BrokenSubsetCacheTest < Minitest::Test
  CACHE = VivlioStarter::CLI::BrokenSubsetCache
  STALE_SVG = File.expand_path('../fixtures/maxp/stale-math-6649a79a.svg', __dir__)
  BODY_FONT = File.expand_path('../../../stylesheets/fonts/Noto_Serif_JP/NotoSerifJP-Regular.ttf', __dir__)

  def test_should_find_the_stale_math_svg_that_carried_the_rejected_subset
    Dir.mktmpdir do |root|
      place(root, 'math/6649a79a47f2ded7.svg', File.read(STALE_SVG))
      place(root, 'math/plain.svg', '<svg xmlns="http://www.w3.org/2000/svg"><path d="M0 0"/></svg>')

      assert_equal [File.join(root, 'math/6649a79a47f2ded7.svg')], CACHE.scan(root)
    end
  end

  # 今の版で作った字の組（maxp を元の書体の値で書き直したもの）は見つけない
  def test_should_leave_an_svg_whose_subset_has_a_sound_maxp
    skip '本文書体の実体が無い' unless File.exist?(BODY_FONT)

    style = VivlioStarter::CLI::PreProcessCommands::SvgFontEmbedder.font_face_style(%w[高 さ], family: 'vs-math-cjk', font_path: BODY_FONT)
    Dir.mktmpdir do |root|
      place(root, 'math/fresh.svg', %(<svg xmlns="http://www.w3.org/2000/svg">#{style}<text>高さ</text></svg>))

      assert_empty CACHE.scan(root)
    end
  end

  def test_should_not_look_into_the_build_workspace
    Dir.mktmpdir do |root|
      place(root, 'build/html/images/math/ch/6649a79a47f2ded7.svg', File.read(STALE_SVG))

      assert_empty CACHE.scan(root)
    end
  end

  def test_should_remove_the_svg_with_its_companion_files
    Dir.mktmpdir do |root|
      place(root, 'mermaid/abc.svg', File.read(STALE_SVG))
      place(root, 'mermaid/abc.png', 'png')
      place(root, 'mermaid/abcd.png', 'other')

      assert_equal 1, CACHE.remove!(CACHE.scan(root))
      refute File.exist?(File.join(root, 'mermaid/abc.svg'))
      refute File.exist?(File.join(root, 'mermaid/abc.png')), '付属の PNG も消す'
      assert File.exist?(File.join(root, 'mermaid/abcd.png')), '名前の違うファイルは残す'
    end
  end

  private

  def place(root, relative, content)
    path = File.join(root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content, encoding: 'utf-8')
  end
end
