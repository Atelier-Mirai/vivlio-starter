# frozen_string_literal: true

# ================================================================
# Test: video_transformer_test.rb
# ================================================================
# 検証内容（video-spec.md §2.1・§3・§6.1）:
#   - 動画の行を拾う（行の途中の動画・ほかの入れ物・URL の動画も拾い、コードの中は拾わない）
#   - 前処理の 🟡（代わりの文が無い・url= が無い・絵本だけの属性）
#   - 行にそれだけが書かれた .mp4 の動画を figure.vs-video にする（パス・ポスター画像の大きさ・
#     url= の代わりの表示・幅と配置・著者のクラス）
# ================================================================

require_relative '../../../test_helper'
require 'vivlio_starter/cli/pre_process/video_transformer'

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

  def test_should_warn_on_missing_alt_and_url_and_fixed_layout_attributes
    text = <<~MD
      ![](a.mp4){poster=a.jpg url=https://example.com/a}

      ![説明](b.mp4){poster=b.jpg align=top-right x=10%}

      文の途中の ![説明](c.mp4) は 🔴 なので、🟡 は出さない。
    MD
    found = VT.warnings(text)

    assert_equal [[1, '動画 a.mp4 の代わりの文がありません'],
                  [3, '動画 b.mp4 に url= がありません'],
                  [3, '動画 b.mp4 の x=・align=top-right は、絵本のページでだけ使えます（無視します）']],
                 found.map { [it[:line], it[:message]] }
    assert_equal '→ ![動画の中身を一文で](a.mp4) のように書いてください（再生できない読者と読み上げに使います）',
                 found.first[:detail]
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

    assert_equal content, VT.transform(content, chapter: '12-tutorial', image_size: ->(_) { flunk '呼ばない' })
  end

  def test_should_omit_size_url_link_and_style_when_unknown
    out = VT.transform("![操作](a.mp4){poster=a.jpg width=wide}\n", chapter: '12-tutorial', image_size: ->(_) { nil })

    assert_includes out, %(<figure class="vs-video">\n)
    refute_includes out, 'width='
    refute_includes out, 'data-vs-url'
    assert_includes out, %(alt="操作"></p>), 'url= が無ければ代わりの表示にリンクを書かない'
  end
end
