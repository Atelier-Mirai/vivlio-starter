# frozen_string_literal: true

# ================================================================
# Test: video_transformer_test.rb
# ================================================================
# 検証内容（video-spec.md §2.1・§3・§6.1）:
#   - 動画の行を拾う（行の途中の動画・ほかの入れ物・URL の動画も拾い、コードの中は拾わない）
#   - 前処理の 🟡（url= が無い・読めない align=・絵本だけの属性）と、代替テキストを求めないこと
#   - url= の https:// の補完・align= の縦横 1 語ずつの読み方（リフローの本は横の語だけ）
#   - 行にそれだけが書かれた .mp4 の動画を figure.vs-video にする（パス・ポスター画像の大きさ・
#     url= の代わりの表示・幅と配置・著者のクラス）
#   - ffmpeg があれば、ポスター画像を最初のこまから切り出し、.mp4 でない動画と H.264 でない動画を変換する（S10-4）
#   - ポスター画像と動画の縦横比の 🟡・vs doctor が見る ffmpeg の要り方（S10-4）
# ================================================================

require_relative '../../../test_helper'
require 'vivlio_starter/cli/pre_process/video_transformer'
require 'tmpdir'
require_relative '../../support/fake_video_tools'

class VideoTransformerTest < Minitest::Test
  VT = VivlioStarter::CLI::PreProcessCommands::VideoTransformer
  Common = VivlioStarter::CLI::Common

  def test_should_scan_videos_with_their_attributes_and_lines
    text = <<~MD
      本文

      ![章を作る操作](create.mp4){poster=create.jpg url="https://example.com/v?a=1&b=2" width=80% align=center .wide}

      文の途中の ![小さな動画](tiny.mp4) は段落にならない。

      ![古い形](clip.mov) と ![Web](https://example.com/a.mp4)

      ```markdown
      ![コードの中](code.mp4)
      ```
    MD
    videos = VT.scan(text)

    assert_equal %w[create.mp4 tiny.mp4 clip.mov https://example.com/a.mp4], videos.map(&:src)
    assert_equal [3, 5, 7, 7], videos.map(&:line)
    assert_equal [true, false, false, false], videos.map(&:standalone)
    first = videos.first
    assert_equal ['章を作る操作', 'create.jpg', 'https://example.com/v?a=1&b=2', '80%', 'center', ['wide']],
                 [first.alt, first.poster, first.url, first.width, first.align, first.classes]
    assert_equal [true, true, false, true], videos.map(&:mp4?)
    assert_predicate videos.last, :remote?
  end

  def test_should_resolve_paths_under_the_chapter_or_from_the_book_root
    video = VT.scan("![a](clip.mp4){poster=clip.jpg}\n").first
    other = VT.scan("![a](videos/11-workflow/clip.mp4){poster=images/11-workflow/clip.jpg}\n").first

    assert_equal %w[videos/12-tutorial/clip.mp4 images/12-tutorial/clip.jpg],
                 [video.video_path('12-tutorial'), video.poster_path('12-tutorial')]
    assert_equal %w[videos/11-workflow/clip.mp4 images/11-workflow/clip.jpg],
                 [other.video_path('12-tutorial'), other.poster_path('12-tutorial')]
  end

  def test_should_warn_on_missing_url_unreadable_align_and_fixed_layout_attributes
    text = <<~MD
      ![](a.mp4){poster=a.jpg url=https://example.com/a align=top-right}

      ![説明](b.mp4){poster=b.jpg align=middle x=10%}

      文の途中の ![説明](c.mp4) は 🔴 なので、🟡 は出さない。
    MD
    found = VT.warnings(text)

    assert_equal [[3, '動画 b.mp4 には url= がないので、PDF と Kindle ではポスター画像だけになります'],
                  [3, '動画 b.mp4 の align=middle は読めません（無視します）'],
                  [3, '動画 b.mp4 の x= は、絵本のページでだけ使えます（無視します）']],
                 found.map { [it[:line], it[:message]] }, '代替テキストが空でも、align=top-right でも知らせない'
    assert_equal '→ url=https://example.com/videos/b のように、Web 上の同じ動画の場所を書いてください', found.first[:detail]
  end

  def test_should_not_ask_for_url_when_only_the_clean_epub_is_built
    found = VT.warnings("![説明](b.mp4){poster=b.jpg}\n", url_used: false)

    assert_empty found, 'クリーン EPUB は動画が再生できるので url= は要らない'
  end

  def test_should_complete_https_only_for_a_value_starting_with_a_domain
    urls = VT.scan(<<~MD).map(&:url)
      ![a](a.mp4){url=example.com/videos/a}

      ![b](b.mp4){url=www.example.co.jp}

      ![c](c.mp4){url=http://example.com/c}

      ![d](d.mp4){url=clip}

      ![e](e.mp4){url=clip.mp4}
    MD

    assert_equal ['https://example.com/videos/a', 'https://www.example.co.jp', 'http://example.com/c', 'clip', 'clip.mp4'], urls
  end

  def test_should_read_align_as_one_vertical_and_one_horizontal_word_in_either_order
    assert_equal %w[top right], VT.parse_align('top-right')
    assert_equal %w[top right], VT.parse_align('right-top')
    assert_equal %w[top center], VT.parse_align('top')
    assert_equal %w[top center], VT.parse_align('top-center')
    assert_equal %w[top center], VT.parse_align('center-top')
    assert_equal %w[center left], VT.parse_align('left')
    assert_equal %w[center center], VT.parse_align('center')
    assert_nil VT.parse_align('top-bottom')
    assert_nil VT.parse_align('left-right')
    assert_nil VT.parse_align('middle')
    assert_nil VT.parse_align('top-right-left')
  end

  def test_should_use_only_the_horizontal_word_of_align_in_a_reflow_book
    classes = %w[top-right bottom left-top].map do
      VT.transform("![a](a.mp4){poster=a.jpg align=#{it}}\n", chapter: '12-tutorial', image_size: ->(_) { nil })[/<figure class="([^"]+)"/, 1]
    end

    assert_equal ['vs-video align-right', 'vs-video align-center', 'vs-video align-left'], classes
  end

  def test_should_omit_aria_label_when_alt_is_empty
    out = VT.transform("![](a.mp4){poster=a.jpg}\n", chapter: '12-tutorial', image_size: ->(_) { nil })

    refute_includes out, 'aria-label'
    assert_includes out, %(alt=""></p>), '代わりの表示の画像は alt を空にする（飾りの画像の書き方）'
  end

  def test_should_turn_a_standalone_video_into_the_contract_figure
    content = "前の段落\n\n![章を作る \"操作\"](create.mp4){poster=create.jpg url=https://example.com/v?a=1&b=2 width=80% align=center .wide}\n\n後の段落\n"
    sizes = []
    out = VT.transform(content, chapter: '12-tutorial', image_size: ->(path) { sizes << path; [1280, 720] })
    prefix = Common.asset_prefix

    assert_equal ['images/12-tutorial/create.jpg'], sizes, 'ポスター画像の大きさは本のルートからのパスで読む'
    assert_includes out, %(<figure class="vs-video align-center wide" style="width: 80%">\n)
    assert_includes out, %(<video src="#{prefix}videos/12-tutorial/create.mp4" poster="#{prefix}images/12-tutorial/create.jpg" ) +
                         %(width="1280" height="720" controls data-vs-url="https://example.com/v?a=1&amp;b=2" ) +
                         %(aria-label="章を作る &quot;操作&quot;">)
    assert_includes out, %(<p class="vs-video-fallback"><img src="#{prefix}images/12-tutorial/create.jpg" alt="章を作る &quot;操作&quot;"> ) +
                         %(<a href="https://example.com/v?a=1&amp;b=2">動画を見る</a></p>)
    assert out.start_with?("前の段落\n\n<figure"), '前後の段落はそのまま'
    assert out.end_with?("</figure>\n\n後の段落\n")
  end

  def test_should_leave_videos_the_guard_stops_and_code_untouched
    content = <<~MD
      ![ポスターなし](a.mp4)

      ![古い形](b.mov){poster=b.jpg}

      文の途中の ![小さな動画](c.mp4){poster=c.jpg}

      ```markdown
      ![コード](d.mp4){poster=d.jpg}
      ```
    MD

    assert_equal content, VT.transform(content, chapter: '12-tutorial', image_size: ->(_) { flunk '呼ばない' },
                                                tools: FakeVideoTools.new(available: false))
  end

  def test_should_omit_size_url_link_and_style_when_unknown
    out = VT.transform("![操作](a.mp4){poster=a.jpg width=wide}\n", chapter: '12-tutorial', image_size: ->(_) { nil })

    assert_includes out, %(<figure class="vs-video">\n)
    refute_includes out, 'width='
    refute_includes out, 'data-vs-url'
    assert_includes out, %(alt="操作"></p>), 'url= が無ければ代わりの表示にリンクを書かない'
  end

  def test_should_extract_the_first_frame_and_convert_with_ffmpeg
    tools = FakeVideoTools.new(probes: { 'videos/12-tutorial/hevc.mp4' => FakeVideoTools.probe('hevc', 1920, 1080) })
    in_book do
      %w[videos/12-tutorial/a.mp4 videos/12-tutorial/b.mov videos/12-tutorial/hevc.mp4
         images/12-tutorial/b.jpg images/12-tutorial/hevc.jpg].each { File.write(it, it) }
      sizes = []
      first_infos = []
      markdown = <<~MD
        ![ポスターなし](a.mp4)

        ![古い形](b.mov){poster=b.jpg}

        ![HEVC](hevc.mp4){poster=hevc.jpg}
      MD
      out = Common.stub(:log_info, ->(message) { first_infos << message }) do
        VT.transform(markdown, chapter: '12-tutorial', image_size: ->(path) { sizes << path; [1920, 1080] }, tools:)
      end
      posters = out.scan(/poster="([^"]+)"/).flatten
      srcs = out.scan(/<video src="([^"]+)"/).flatten

      assert_match %r{\Aimages/12-tutorial/a-\h{16}\.jpg\z}, posters[0], '切り出したポスター画像は html/ からの相対'
      assert_equal %w[../../../../images/12-tutorial/b.jpg ../../../../images/12-tutorial/hevc.jpg], posters[1, 2]
      assert_equal '../../../../videos/12-tutorial/a.mp4', srcs[0], 'H.264 の .mp4 はそのまま'
      assert_match %r{\Avideos/12-tutorial/b-\h{16}\.mp4\z}, srcs[1]
      assert_match %r{\Avideos/12-tutorial/hevc-\h{16}\.mp4\z}, srcs[2]
      assert_path_exists File.join(Common::BUILD_HTML_DIR, posters[0])
      assert_path_exists File.join(Common::BUILD_HTML_DIR, srcs[1])
      assert_equal File.join(Common::BUILD_HTML_DIR, posters[0]), sizes[0], '大きさは切り出したポスター画像で測る'
      assert_equal %w[videos/12-tutorial/a.mp4], tools.extracted
      assert_equal %w[videos/12-tutorial/b.mov videos/12-tutorial/hevc.mp4], tools.converted
      assert_equal ['[video] videos/12-tutorial/a.mp4 のポスター画像は最初のこまです（ほかの絵にするなら poster= を書いてください）',
                    '[video] videos/12-tutorial/b.mov を H.264 の .mp4 に変換しています…',
                    '[video] videos/12-tutorial/hevc.mp4 を H.264 の .mp4 に変換しています…'],
                   first_infos.grep(/\A\[video\]/), '変換するビルドでは「変換しています…」の 1 行だけ'

      FileUtils.rm_rf(Common::BUILD_HTML_DIR)
      infos = []
      Common.stub(:log_info, ->(message) { infos << message }) do
        VT.transform("![ポスターなし](a.mp4)\n\n![古い形](b.mov){poster=b.jpg}\n", chapter: '12-tutorial',
                     image_size: ->(_) { nil }, tools:)
      end

      assert_equal 1, tools.extracted.size, 'キャッシュにあれば、組み直しても切り出さない'
      assert_equal 2, tools.converted.size, 'キャッシュにあれば、組み直しても変換しない'
      assert_path_exists File.join(Common::BUILD_HTML_DIR, posters[0]), 'キャッシュからワークスペースへ写す'
      assert_equal ['[video] videos/12-tutorial/a.mp4 のポスター画像は最初のこまです（ほかの絵にするなら poster= を書いてください）',
                    '[video] videos/12-tutorial/b.mov は、前に変換した .mp4 を本に入れます'],
                   infos.grep(/\A\[video\]/), '変換しないビルドでは、動画 1 本につき 1 行'
    end
  end

  def test_should_raise_when_ffmpeg_fails
    in_book do
      File.write('videos/12-tutorial/a.mp4', 'a')

      error = assert_raises(VivlioStarter::CLI::PreProcessCommands::VideoAssets::Error) do
        VT.transform("![a](a.mp4)\n", chapter: '12-tutorial', image_size: ->(_) { nil },
                                      tools: FakeVideoTools.new(succeed: false))
      end
      assert_equal 'ffmpeg で videos/12-tutorial/a.mp4 の最初のこまを切り出せませんでした', error.message
    end
  end

  def test_should_warn_when_the_poster_and_the_video_differ_in_aspect_ratio
    in_book do
      %w[videos/12-tutorial/a.mp4 images/12-tutorial/a.jpg images/12-tutorial/b.jpg].each { File.write(it, '') }
      File.write('videos/12-tutorial/b.mp4', '')
      sizes = { 'images/12-tutorial/a.jpg' => [1200, 900], 'images/12-tutorial/b.jpg' => [1910, 1080] }
      text = "![a](a.mp4){poster=a.jpg url=x.com/a}\n\n![b](b.mp4){poster=b.jpg url=x.com/b}\n\n![c](c.mp4){poster=c.jpg url=x.com/c}\n"
      found = VT.warnings(text, chapter: '12-tutorial', tools: FakeVideoTools.new, image_size: ->(path) { sizes[path] })

      assert_equal [{ line: 1, message: '動画 a.mp4 とポスター画像 a.jpg の縦横比が違います（動画 1920×1080px・ポスター画像 1200×900px）',
                      detail: '→ ポスター画像を動画と同じ縦横比（16:9）にしてください。違うと、再生を始めたときに枠の大きさが変わります' }],
                   found, '2% 以内（b）とファイルの無いもの（c）は知らせない'
      assert_empty VT.warnings(text, chapter: '12-tutorial', tools: FakeVideoTools.new(available: false),
                                     image_size: ->(path) { sizes[path] }), 'ffprobe が無ければ見ない'
      assert_empty VT.warnings(text, tools: FakeVideoTools.new, image_size: ->(path) { sizes[path] }), '章を渡さなければ見ない'
    end
  end

  def test_should_name_the_aspect_ratio_or_fall_back_to_pixels
    assert_equal '16:9', VT.ratio_label(1920, 1080)
    assert_equal '9:16', VT.ratio_label(1080, 1920)
    assert_equal '4:3', VT.ratio_label(640, 480)
    assert_equal '1366×768', VT.ratio_label(1366, 768)
  end

  def test_should_tell_whether_a_book_needs_ffmpeg_to_build
    refute VT.ffmpeg_required?(["本文だけ\n", "![絵](a.png)\n![Web](https://example.com/a.mp4)\n"]), '動画が無い'
    refute VT.ffmpeg_required?(["![a](a.mp4){poster=a.jpg}\n", "@page video=b.mp4 poster=b.jpg alt=\"b\"\n"]),
           'どれも poster= のある .mp4'
    assert VT.ffmpeg_required?(["![a](a.mp4)\n"]), 'ポスター画像を書いていない'
    assert VT.ffmpeg_required?(["![a](a.mov){poster=a.jpg}\n"]), '.mp4 でない'
    assert VT.ffmpeg_required?(["@page video=b.mp4 alt=\"b\"\n"]), '絵本のページいっぱいの動画'
  end

  private

  def in_book
    Dir.mktmpdir('vs-video-transformer') do |dir|
      Dir.chdir(dir) do
        FileUtils.mkdir_p(%w[videos/12-tutorial images/12-tutorial])
        yield
      end
    end
  end
end
