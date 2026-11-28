# frozen_string_literal: true

# ================================================================
# Test: build/epub_kindle_layout_test.rb
# ================================================================
# テスト対象:
#   Build::Transforms::Kindle の Kindle レイアウト是正（epub-kindle-layout-spec.md §6-1）
#   - Transforms::Kindle::MarkBody        : body へ vs-kindle クラス付与
#   - Transforms::Kindle::ConvertMathUnits : inline/display 数式の ex→em 変換
#   - Transforms::Shared::ConvertCodeBlocks : Prism 行番号 pre → 行ブロック化（F 案・両フレーバ共通）
#   - Transforms::Kindle::InjectCodeLineNumbers : 行番号の実テキスト注入（Kindle 限定）
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'nokogiri'
require 'vivlio_starter/cli/common'
require 'vivlio_starter/cli/build/epub_flow'

module VivlioStarter
  module CLI
    class EpubKindleLayoutTest < Minitest::Test
      LOG_METHODS = %i[log_info log_success log_warn log_error log_action].freeze

      def setup
        @saved_logs = LOG_METHODS.to_h { [it, Common.method(it)] }
        LOG_METHODS.each { |name| Common.define_singleton_method(name) { |*, **| } }
      end

      def teardown
        @saved_logs&.each { |name, m| Common.define_singleton_method(name, m) }
        @compose_dirs&.each { FileUtils.rm_rf(it) }
      end

      # body に vs-kindle クラスが付与される
      def test_should_mark_body_with_vs_epub
        doc = process('<html><body class="chapter"><p>本文</p></body></html>') do |files|
          apply_transform(Build::Transforms::Kindle::MarkBody, files)
        end
        assert_includes doc.at_css('body')['class'].split, 'vs-kindle'
        assert_includes doc.at_css('body')['class'].split, 'chapter', '既存クラスは保持される'
      end

      # inline 数式の ex 寸法が em（×0.5）へ変換される
      def test_should_convert_inline_math_ex_to_em
        html = '<html><body><p>単位は' \
               '<img class="vs-math vs-math-inline" src="images/math/x.svg" ' \
               'style="vertical-align: -0.566ex; width: 1.2ex; height: 2.262ex;" alt="A"></p></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::ConvertMathUnits, files) }

        style = doc.at_css('img.vs-math-inline')['style']
        refute_includes style, 'ex', 'ex 単位が残ってはいけない'
        assert_includes style, 'height: 1.131em'
        assert_includes style, 'width: 0.6em'
        assert_includes style, 'vertical-align: -0.283em'
      end

      # 表セル内の inline 数式は最低 1em の高さを確保し、等比拡大される（単位記号の可読性）
      def test_should_enlarge_inline_math_inside_table_cell
        html = '<html><body><table><tbody><tr><td>' \
               '<img class="vs-math vs-math-inline" src="images/math/a.svg" ' \
               'style="vertical-align: -0.2ex; width: 1.4ex; height: 1.4ex;" alt="A"></td></tr></tbody></table></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::ConvertMathUnits, files) }

        style = doc.at_css('td img.vs-math-inline')['style']
        # height 1.4ex は ×0.5 で 0.7em（<1.0em）なので factor=1.0/1.4 で等比拡大され height=1.0em
        assert_includes style, 'height: 1.0em'
        assert_includes style, 'width: 1.0em', '幅も同じ係数で拡大される（縦横比維持）'
        refute_includes style, 'ex'
      end

      # 数式の画像だけのセルにゼロ幅の空白を添える（KFX が画像を列の幅まで引き伸ばさないよう）
      def test_should_glue_zero_width_space_to_math_only_cell
        html = '<html><body><table><tbody><tr>' \
               '<td><img class="vs-math vs-math-inline" src="a.png" alt="A"></td>' \
               '<td><img class="vs-math vs-math-inline" src="b.png" alt="B"> 倍</td>' \
               '</tr></tbody></table></body></html>'
        doc = process(html) do |files|
          apply_transform(Build::Transforms::Kindle::KeepCellMathInline, files)
          apply_transform(Build::Transforms::Kindle::KeepCellMathInline, files) # 2 回通しても増えない
        end

        cells = doc.css('td').map(&:text)
        assert_equal [0x200B].pack('U'), cells[0], '数式だけのセルに 1 つだけ添える'
        assert_equal ' 倍', cells[1], '文字が並ぶセルには足さない'
      end

      # 奥付は <title> が無いが、目次にはファイル名でなく「奥付」と出す
      def test_should_title_colophon_entry_in_japanese
        Dir.mktmpdir('vs-kindle-entries') do |dir|
          path = File.join(dir, '_colophon.html')
          File.write(path, '<html><body><h1 class="book-title">本</h1></body></html>')
          Build::Epub::Config.write_epub_entries(dir, [path])

          assert_includes File.read(File.join(dir, Build::Epub::Config::EPUB_ENTRIES_FILE)), '"title": "奥付"'
        end
      end

      # 読書アプリの目次に、章の番号（第1章・付録 A）を章題の前に添える。番号の無い文書はそのまま
      def test_should_prefix_chapter_number_to_entry_titles
        Dir.mktmpdir('vs-epub-entries') do |dir|
          pages = {
            '11-workflow.html' => '<h1 data-chapter-number-display="第1章">執筆</h1>',
            '90-cheatsheet.html' => '<h1 data-chapter-number-display="付録 A">早見表</h1>',
            '00-preface.html' => '<h1>はじめに</h1>'
          }
          paths = pages.map do |name, h1|
            path = File.join(dir, name)
            File.write(path, "<html><head><title>#{h1[/>([^<]+)</, 1]}</title></head><body>#{h1}</body></html>")
            path
          end
          Build::Epub::Config.write_epub_entries(dir, paths)

          entries = File.read(File.join(dir, Build::Epub::Config::EPUB_ENTRIES_FILE))
          assert_includes entries, '"title": "第1章 執筆"'
          assert_includes entries, '"title": "付録 A 早見表"'
          assert_includes entries, '"title": "はじめに"'
        end
      end

      # 索引の語を横に並ぶ形へ組み替える（表にするとリンクをたどるのに拡大が要る）
      def test_should_layout_index_items_without_table
        html = <<~HTML
          <html><body><section class="index"><h1>索引</h1>
          <div class="index-section" data-initial="A"><h2>A</h2><dl class="index-list">
          <dt>AI</dt><dd><a href="07.html#a" class="main-ref">序章</a>, <a href="33.html#a">第7部</a></dd>
          <dt>API</dt><dd><a href="07.html#b">序章</a></dd>
          </dl></div>
          <div class="index-section" data-initial="B"><h2>B</h2><dl class="index-list">
          <dt>BFS</dt><dd><a href="33.html#d">第7部</a></dd>
          </dl></div>
          </section></body></html>
        HTML
        doc = Dir.mktmpdir('vs-kindle-index') do |dir|
          path = File.join(dir, '_indexpage.html')
          File.write(path, html, encoding: 'utf-8')
          apply_transform(Build::Transforms::Kindle::LayoutIndexColumns, [path])
          Nokogiri::HTML5(File.read(path, encoding: 'utf-8'))
        end

        assert_empty doc.css('table, dl'), '表にも定義リストにもしない'
        assert_equal %w[A B], doc.css('.index-section h2').map(&:text), '節の見出しは残す'
        assert_equal ['AI 序章, 第7部', 'API 序章', 'BFS 第7部'], doc.css('.vs-index-item').map(&:text)
        assert_equal 'main-ref', doc.at_css('.vs-index-item a')['class'], '主要参照の印は残す'
      end

      # 章の題から、索引へ並べる短い名前を取り出す
      def test_should_shorten_chapter_title_to_label
        assert_equal '第7部', Build::Transforms::Shared::PostProcessIndexGlossary.chapter_label('第7部　通信・システム編')
        assert_equal '序章', Build::Transforms::Shared::PostProcessIndexGlossary.chapter_label('序章　螺旋階段を昇るように')
        assert_equal '第14章', Build::Transforms::Shared::PostProcessIndexGlossary.chapter_label('第14章 ビルド')
        assert_equal 'はじめに', Build::Transforms::Shared::PostProcessIndexGlossary.chapter_label('はじめに')
        assert_equal 'Vivlio S…', Build::Transforms::Shared::PostProcessIndexGlossary.chapter_label('Vivlio Starter 入門')
        assert_nil Build::Transforms::Shared::PostProcessIndexGlossary.chapter_label('')
      end


      # 表の外の inline 数式は ×0.5 のまま（拡大しない）
      def test_should_not_enlarge_inline_math_outside_table
        html = '<html><body><p>' \
               '<img class="vs-math vs-math-inline" src="images/math/a.svg" ' \
               'style="height: 1.4ex; width: 1.4ex;" alt="A"></p></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::ConvertMathUnits, files) }
        assert_includes doc.at_css('img.vs-math-inline')['style'], 'height: 0.7em'
      end

      # book-card 画像に inline で幅・float が付与される（Kindle は外部 CSS の画像サイズを無視）
      def test_should_constrain_book_card_image_inline
        html = '<html><body><div class="book-card"><img src="images/_epub_assets/x.jpg" alt="">' \
               '<div class="book-info"><p>説明</p></div></div></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::ConstrainLayoutImages, files) }

        style = doc.at_css('.book-card img')['style']
        assert_includes style, 'width: 40%'
        assert_includes style, 'float: left'
      end

      # .pictures は KFX が flex を解さず 1 枚ずつ全幅になるので、1 行 2 枚ずつ 1 枚の画像に合成する。
      # 3 枚なら 2 行。どの行も同じ幅のキャンバスに焼き、本文の幅いっぱいに表示する。
      # 1 行の写真は同じ大きさ（高さはいちばん高い写真に合わせて切り抜く）
      def test_should_compose_pictures_into_one_image_per_row
        skip 'ImageMagick (magick) が必要です' unless system('which magick > /dev/null 2>&1')

        sizes = { 'a' => '300x420', 'b' => '296x433', 'c' => '700x1000' }
        figures = sizes.keys.map { %(<figure><img src="images/_epub_assets/#{it}.jpg" alt="#{it.upcase}"></figure>) }.join("\n")
        doc, dir = compose(%(<div class="pictures" style="--pictures-columns: 3">\n#{figures}\n</div>), sizes)

        imgs = doc.css('.pictures img')
        assert_equal 2, imgs.size, '3 枚は 2 枚と 1 枚の 2 行'
        assert_equal %w[A・B C], imgs.map { it['alt'] }
        assert(imgs.all? { it['style'].include?('width: 100%') && it['src'].include?('pictures-') })
        first, second = imgs.map { Common.image_size(File.join(dir, it['src'])) }
        assert_equal 1024, first[0]
        assert_equal 1024, second[0], '1 枚だけの行も同じ幅のキャンバス（写真は中央に同じ幅で置く）'
        assert_equal (502 * 433 / 296.0).round, first[1], '行の高さはいちばん高い写真に合わせる'
      end

      # .image-group は {width=40%} から作った比（--image-group-col1/2）の幅で 1 枚に合成する
      def test_should_compose_image_group_by_its_column_ratio
        skip 'ImageMagick (magick) が必要です' unless system('which magick > /dev/null 2>&1')

        sizes = { 'meter' => '400x300', 'kilogram' => '600x400' }
        html = '<div class="image-group" style="--image-group-col1: 0.4fr; --image-group-col2: 0.6fr">' +
               sizes.keys.map { %(<figure><img src="images/_epub_assets/#{it}.jpg" alt=""></figure>) }.join + '</div>'
        doc, = compose(html, sizes)

        assert_equal 1, doc.css('.image-group img').size
        layout = Build::Transforms::Kindle::ComposePictures.picture_row_layout(%w[meter kilogram].map { "#{@compose_dir}/images/_epub_assets/#{it}.jpg" },
                                            ratio: [0.4, 0.6])
        assert_equal [401, 602], layout[:cells].map { it[:width] }
        assert_equal (602 * 400 / 600.0).round, layout[:height], '上をそろえ、高さは高いほう'
      end

      # side-by-side は EPUB・Kindle で上下に積むので、中の図を PDF の片側の幅（半分）に抑えて中央に置く。
      # 書かれた幅（{width=60%}）はその半分、幅の無い mermaid は 50%。ディスプレイ数式は触らない
      def test_should_shrink_side_by_side_figures_to_one_column
        html = '<html><body><div class="side-by-side"><div class="output">' \
               '<figure style="width: 60%"><img src="images/a.jpg" alt=""></figure>' \
               '<figure class="vs-mermaid"><img src="images/m.png" alt=""></figure>' \
               '<figure class="vs-math vs-math-display"><img src="images/x.png" style="width: 8em" alt=""></figure>' \
               '</div></div><figure style="width: 60%"><img src="images/b.jpg" alt=""></figure></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Shared::ShrinkSideBySideFigures, files) }

        written, mermaid, math = doc.css('.side-by-side figure').map { it['style'].to_s }
        assert_equal 'width: 30.0%; max-width: 30.0%; margin-left: auto; margin-right: auto;', written
        assert_includes mermaid, 'width: 50.0%'
        assert_empty math, 'ディスプレイ数式は触らない'
        assert_equal 'width: 60%', doc.css('body > figure').first['style'], '囲みの外の図は触らない'
      end

      # 画像が見つからない囲みは、そのまま残す（写真が欠けるよりよい）
      def test_should_leave_pictures_untouched_when_an_image_is_missing
        doc = process('<html><body><div class="pictures"><figure><img src="images/x.jpg" alt=""></figure>' \
                      '<figure><img src="images/y.jpg" alt=""></figure></div></body></html>') do |files|
          apply_transform(Build::Transforms::Kindle::ComposePictures, files)
        end

        assert_equal %w[images/x.jpg images/y.jpg], doc.css('.pictures img').map { it['src'] }
      end

      # sideimage（figure 子）は figure に幅・float、内側 img に width:100% を付与
      def test_should_constrain_sideimage_figure_inline
        html = '<html><body><div class="sideimage-right"><figure><img src="images/a.jpg" alt=""></figure>' \
               '<div class="sideimage-body"><p>本文</p></div></div></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::ConstrainLayoutImages, files) }

        fig_style = doc.at_css('.sideimage-right figure')['style']
        assert_includes fig_style, 'width: 25%', 'sideimage は text3:image1（画像 1/4 = 25%）'
        assert_includes fig_style, 'float: right'
        assert_includes doc.at_css('.sideimage-right figure img')['style'], 'width: 100%'
      end

      # float は後ろの本文にしか回り込まないので、本文 → 画像の順の原稿は画像を先頭へ動かす
      def test_should_move_image_before_text_so_float_wraps
        html = '<html><body><div class="sideimage-right"><div class="sideimage-body"><p>本文</p></div>' \
               '<figure><img src="images/a.jpg" alt=""></figure></div></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::ConstrainLayoutImages, files) }

        assert_equal 'figure', doc.at_css('.sideimage-right').element_children.first.name
      end

      # KFX は枠を float まで伸ばさないので、枠の中の横並びは 1 行の表で組む（左に画像）
      def test_should_lay_out_boxed_image_in_table
        html = '<html><body><div class="output"><div class="book-card"><img src="images/a.jpg" alt="">' \
               '<div class="book-info"><p>説明</p></div></div></div></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::ConstrainLayoutImages, files) }

        cells = doc.css('.book-card > table td')
        assert_equal 2, cells.size
        assert_equal 'img', cells[0].element_children.first.name
        assert_includes cells[0]['style'], 'width: 40%'
        assert_equal '説明', cells[1].text.strip
        assert_includes doc.at_css('img')['style'], 'float: none'
        assert_includes doc.at_css('img')['style'], 'min-width: 100%', 'KFX がページの残りの高さまで縮めないよう止める'
        assert_equal ['table'], doc.at_css('.book-card').element_children.map(&:name), '本文も表の中へ移す'
      end

      # 右に寄せる横並びは、本文 → 画像の順のセルになる。figure の内側の画像も列の幅に合わせる
      def test_should_put_image_cell_last_for_right_layout
        html = '<html><body><div class="note"><div class="sideimage-right"><figure><img src="images/a.jpg" alt=""></figure>' \
               '<div class="sideimage-body"><p>本文</p></div></div></div></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::ConstrainLayoutImages, files) }

        cells = doc.css('.sideimage-right > table td')
        assert_equal '本文', cells[0].text.strip
        assert_equal 'figure', cells[1].element_children.first.name
        assert_includes doc.at_css('figure img')['style'], 'min-width: 100%'
      end

      # 枠の外は float のまま本文を回り込ませる
      def test_should_keep_float_outside_framed_box
        html = '<html><body><div class="book-card"><img src="images/a.jpg" alt="">' \
               '<div class="book-info"><p>説明</p></div></div></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::ConstrainLayoutImages, files) }

        assert_nil doc.at_css('table')
        assert_includes doc.at_css('img')['style'], 'float: left'
      end

      # KFX は等幅の字が - や . で始まるセルを左へずらすので、コードで始まるセルに字を添える
      def test_should_glue_zero_width_space_before_leading_code_in_cell
        html = '<html><body><table><tbody><tr><td> <code>--cover</code></td>' \
               '<td><code>--purge</code> / <code>-P</code></td><td>説明の <code>.aki</code></td>' \
               '</tr></tbody></table></body></html>'
        doc = process(html) do |files|
          apply_transform(Build::Transforms::Kindle::AlignCodeCells, files)
          apply_transform(Build::Transforms::Kindle::AlignCodeCells, files) # 2 回通しても増えない
        end

        glue = [0x200B].pack('U')
        cells = doc.css('td').map { it.text.strip }
        assert_equal "#{glue}--cover", cells[0]
        assert_equal "#{glue}--purge / -P", cells[1]
        assert_equal '説明の .aki', cells[2], '文字で始まるセルには足さない'
      end

      # KFX は :is() を含む規則を丸ごと捨て、var() の宣言も落とす。並べ方の CSS（1.x の layout-utils.css）の 7 規則が
      # これで効いておらず、画像が枠の下へはみ出していた（kindle-css-compatibility-notes.md §2）。
      # 2.0 の S3-3 から、targets/ の Kindle の規則は var()・:is() を使ってよい。Kindle 用の CSS を作るときに
      # Css::LiteralResolver が値と並べた選択子に解く。ただし解けない形（要素の上で定義した変数・単位の混ざった
      # calc()・:has()）は宣言ごと落ち、Kindle では黙って効かない。targets/ の規則が全部解けることを確かめる
      def test_should_resolve_every_kindle_rule_in_targets
        root = File.expand_path('../../../..', __dir__)
        offenders = Dir.mktmpdir('vs-kindle-targets') do |tmp|
          Dir.chdir(root) do
            Css::EntryWriter::IMPORTS.keys.flat_map do |kind|
              pieces = Css::Bundle.flat_pieces(kind, target: :kindle, dest: File.join(tmp, 'styles', "#{kind}.css"),
                                                     package_root: tmp, embed_fonts: false)
              result = Css::LiteralResolver.resolve(pieces, scope: Css::Bundle.kindle_scope([]))
              result.dropped.select { it.source.include?('/stylesheets/targets/') }
                    .map { "#{kind}: #{it.selector} { #{it.declaration} }（#{it.reason}）" }
            end
          end
        end

        assert_empty offenders.uniq
      end

      # 本文と表を並べる :::{.text-table}・:::{.table-text} は、EPUB（画面幅が分からない）と
      # Kindle（flex を解さない）で上下に積む（text-table-spec.md §4・§13）
      def test_should_stack_text_table_for_epub_and_kindle
        css = File.read(File.expand_path('../../../../stylesheets/targets/epub.css', __dir__), encoding: 'utf-8')

        selectors = %w[text-table table-text].flat_map { |klass| %w[epub kindle].map { "body\\.vs-#{it} \\.#{klass}" } }
        assert_match(/#{selectors.join(',\s*')} \{\s*display: block;/, css)
      end

      # Previewer 4 は ::before の content を本文へ差し込むので、実体マーカーと二重にならないよう止める
      def test_should_suppress_generated_list_markers_for_kindle
        css = File.read(File.expand_path('../../../../stylesheets/targets/kindle.css', __dir__), encoding: 'utf-8')

        assert_match(/body\.vs-kindle ol\.vs-fancy-list > li::before,\s*body\.vs-kindle \.outline-list ol > li::before \{\s*content: none;/, css)
      end

      # Techbook が空にした h3 の印を文字へ戻す。印が残っている本（Techbook でない）は触らない
      def test_should_restore_h3_marker_only_when_empty
        html = '<html><body><h3><span class="subsection-marker"></span>空</h3>' \
               '<h3><span class="subsection-marker">★</span>残る</h3></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::RestoreH3Markers, files) }

        marker = Common::CONFIG.theme.markers.h3 || '♣'
        assert_equal [marker, '★'], doc.css('span.subsection-marker').map(&:text)
      end

      # 数式画像に px の width/height 属性が付与される（Kindle が em を無視しても本文相当に固定）
      def test_should_add_px_attributes_to_math_for_kindle
        html = '<html><body><p>' \
               '<img class="vs-math vs-math-inline" src="images/math/a.svg" ' \
               'style="height: 1.4ex; width: 2.0ex;" alt="A"></p></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::ConvertMathUnits, files) }

        img = doc.at_css('img.vs-math-inline')
        # 表外は ×0.5 → height 0.7em / width 1.0em。px は em×16（端数四捨五入）
        assert_equal '11', img['height'], 'height 0.7em ×16 ≒ 11px'
        assert_equal '16', img['width'], 'width 1.0em ×16 = 16px'
      end

      # 表セル内の数式は floor 後の em（=1.0em）から px を算出し本文相当（16px）になる
      def test_should_size_table_math_px_to_body
        html = '<html><body><table><tbody><tr><td>' \
               '<img class="vs-math vs-math-inline" src="images/math/m.svg" ' \
               'style="height: 1.4ex; width: 1.4ex;" alt="m"></td></tr></tbody></table></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::ConvertMathUnits, files) }

        img = doc.at_css('td img.vs-math-inline')
        assert_equal '16', img['height'], '表内 floor 1.0em ×16 = 16px（本文相当）'
        assert_equal '16', img['width']
      end

      # tip / memo / column / notice / note にラベル要素が先頭注入される（Kindle で ::before ラベルが消える対策）
      def test_should_inject_admonition_label
        html = '<html><body class="vs-kindle">' \
               '<div class="tip"><p>ヒント本文</p></div>' \
               '<div class="memo"><p>メモ本文</p></div>' \
               '<div class="notice"><p>注意本文</p></div>' \
               '<div class="note"><p>補足本文</p></div>' \
               '<div class="output"><p>出力本文</p></div>' \
               '<div class="terminal"><pre>$ vs build</pre></div>' \
               '<div class="column"><h5>コラム見出し</h5><p>本文</p></div></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::DecorateAdmonitions, files) }

        labels = %w[tip memo notice note output terminal column].to_h do |klass|
          [klass, doc.at_css(".#{klass} > .vs-adm-head > p.vs-adm-label")&.text]
        end
        assert_equal({ 'tip' => '【TIP】', 'memo' => '【MEMO】', 'notice' => '【NOTICE】', 'note' => '【NOTE】',
                       'output' => '【OUTPUT】', 'terminal' => '【TERMINAL】', 'column' => '【COLUMN】' }, labels)
        assert_equal '$ vs build', doc.at_css('.terminal > .vs-adm-head > .vs-adm-body > pre')&.text,
                     'ラベルは <pre> の外に置く（<pre> の内側には置けない）'
      end

      # Kindle の囲みは、ラベルと最初の中身を割らない包みにまとめ、残りを別の箱へ移す
      # （ラベルだけが前のページに残らないように。左右の余白は枠でなく中身の箱が持つ）
      def test_should_frame_admonition_with_head_and_body
        html = '<html><body class="vs-kindle">' \
               '<div class="column"><h5>コラム見出し</h5><p>本文1</p><p>本文2</p></div>' \
               '<div class="tip"><p>一つだけ</p></div></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::DecorateAdmonitions, files) }

        column = doc.at_css('.column')
        assert_equal %w[vs-adm-head vs-adm-body], column.element_children.map { it['class'] }
        assert_equal ['【COLUMN】', 'コラム見出し'],
                     doc.css('.column > .vs-adm-head > p.vs-adm-label, .column > .vs-adm-head > .vs-adm-body > *').map(&:text)
        assert_equal %w[本文1 本文2], doc.css('.column > .vs-adm-body > p').map(&:text)
        assert_equal %w[vs-adm-head], doc.at_css('.tip').element_children.map { it['class'] }, '中身が一つなら残りの箱は作らない'
      end

      # 既に注入済みのラベルは二重に追加されない
      def test_should_not_double_inject_admonition_label
        html = '<html><body class="vs-kindle">' \
               '<div class="tip"><p class="vs-adm-label">【TIP】</p><p>本文</p></div></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::DecorateAdmonitions, files) }
        assert_equal 1, doc.css('.tip .vs-adm-label').size
      end

      # Kindle は position: absolute の ::before/::after を行内に差し込み、吹き出しの 1 行目が
      # 字下げされたように見えた。見出しと最初の中身の囲みは割らない
      def test_should_suppress_balloon_tail_and_keep_label_with_content_for_kindle
        # v2 では Kindle の規則は targets/kindle.css に集まっている（1.x の layout-utils.css・chapter-common.css）
        layout = File.read(File.expand_path('../../../../stylesheets/targets/kindle.css', __dir__), encoding: 'utf-8')
        chapter = layout

        pseudo = %w[before after].flat_map { |pe| %w[right left center].map { "body\.vs-kindle \.spot-#{it} > p:first-child::#{pe}" } }
        assert_match(/#{pseudo.join(',\s*')} \{\s*content: none;/, layout)
        assert_match(/body\.vs-kindle \.vs-adm-head \{\s*page-break-inside: avoid;/, chapter)
      end

      # 中央の小さな挿絵（改善案 #168）は、KFX が margin-inline: auto を 0 に解くので、
      # 左右の margin を別に auto で書いて中央に置く。回り込みを解く :is() の規則は KFX が捨てるので、
      # clear も自前で持つ（無いと前の端の絵の横の残りの幅の中央に寄った）。吹き出しと絵は割らない
      def test_should_center_spot_center_with_physical_margins_for_kindle
        # v2 では Kindle の規則は targets/kindle.css（1.x の layout-utils.css）
        layout = File.read(File.expand_path('../../../../stylesheets/targets/kindle.css', __dir__), encoding: 'utf-8')
        rule = layout[/^body\.vs-kindle \.spot-center \{([^}]*)\}/, 1]

        refute_nil rule
        assert_includes rule, 'margin-left: auto;'
        assert_includes rule, 'margin-right: auto;'
        refute_includes rule, 'margin-inline'
        assert_includes rule, 'clear: both;'
        assert_includes rule, 'page-break-inside: avoid;'
        refute_includes rule, 'float'
        assert_match(/^body\.vs-kindle \.spot-center > p:first-child \{\s*text-align: center;/, layout)
      end

      # 囲みの style 属性に書いた吹き出しの色は、Kindle 用に吹き出しの段落へ色で書き込む。
      # var() は囲みと祖先の style 属性から引き、色に直せない値は書かずに知らせる
      def test_should_literalize_spot_balloon_colors_for_kindle
        # 1.x の名前（--spot-balloon-*）は前処理が --book-spot-balloon-* へ読み替えてから届く
        html = '<html><body class="vs-kindle"><section style="--gold: #c9a24a">' \
               '<div class="spot-right" style="width: 22%; --book-spot-balloon-border: var(--gold); --book-spot-balloon-bg: #fefbf9">' \
               '<p>できた！</p><figure><img src="a.png" alt=""></figure></div></section>' \
               '<div class="spot-left"><p>本の色のまま</p></div>' \
               '<div class="spot-left" style="--book-spot-balloon-border: calc(1px)"><p>直せない</p></div>' \
               '<div class="spot-center" style="--book-spot-balloon-bg: #fff8e1"><p>中央</p></div></body></html>'
        warnings = []
        Common.define_singleton_method(:log_warn) { |msg, **| warnings << msg }
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::LiteralizeSpotBalloons, files) }

        balloons = doc.css('.spot-right > p, .spot-left > p, .spot-center > p')
        assert_equal 'border-color: #c9a24a; background: #fefbf9;', balloons[0]['style']
        assert_nil balloons[1]['style'], '色を書いていない吹き出しは、LiteralResolver が本の色に解いた規則に任せる'
        assert_nil balloons[2]['style'], '色に直せない値は書き込まない'
        assert_equal 'background: #fff8e1;', balloons[3]['style'], '中央の絵の吹き出しにも書き込む（改善案 #168）'
        assert_equal 1, warnings.size
        assert_includes warnings.first, '--book-spot-balloon-border（calc(1px)）'
      end

      # 蛍光ペンの塗る色（style 属性の --_mark-color）は、KFX が変数を読まないので背の色に書き換える。
      # 字の色（color:）と mark の外の style はそのまま（inline-color-mark-spec.md §5.2）
      def test_should_literalize_mark_colors_for_kindle
        html = '<html><body class="vs-kindle"><p><mark class="vs-color" style="color: red; --_mark-color: #fff3a0">字</mark>' \
               '<mark class="green">緑</mark><span style="--_mark-color: x">外</span></p></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::LiteralizeMarkColors, files) }

        marks = doc.css('mark')
        assert_equal 'color: red; background-color: #fff3a0', marks[0]['style']
        assert_nil marks[1]['style']
        assert_equal '--_mark-color: x', doc.at_css('span')['style']
      end

      # chat の会話文は Kindle で inline 形式（名前＋区切り＋発話の 1 段落）へ組み替わる
      def test_should_flatten_chat_talk_to_inline_for_kindle
        html = '<html><body class="vs-kindle">' \
               '<div class="talk talk-style-chat" data-talk-sep="：">' \
               '<div class="talk-item talk-left talk-c-sensei">' \
               '<div class="talk-speaker">' \
               '<img class="talk-icon" src="images/characters/sensei.webp" alt="" />' \
               '<span class="talk-name">山田先生</span></div>' \
               '<div class="talk-body"><p>やあ。</p></div>' \
               '</div></div></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::DecorateTalk, files) }

        assert_nil doc.at_css('img.talk-icon'), '丸アイコンは除去される'
        assert_nil doc.at_css('.talk-speaker'), '空になった話者列は除去される'
        assert_includes doc.at_css('div.talk')['class'].split, 'talk-style-inline'
        refute_includes doc.at_css('div.talk')['class'].split, 'talk-style-chat'
        assert_nil doc.at_css('div.talk')['data-talk-sep'], '使用後の属性は残さない'

        item = doc.at_css('.talk-item')
        refute_includes item['class'].split, 'talk-left', '左右振り分けクラスは外れる'
        assert_equal '<p><span class="talk-name">山田先生</span><span class="talk-sep">：</span>やあ。</p>',
                     item.at_css('p').to_html
      end

      # name=off でも Kindle では話者名を見せる（隠しクラスを外す）
      def test_should_reveal_hidden_talk_name_for_kindle
        html = '<html><body class="vs-kindle">' \
               '<div class="talk talk-style-chat" data-talk-sep="：">' \
               '<div class="talk-item talk-left talk-c-sensei">' \
               '<div class="talk-speaker talk-speaker-empty">' \
               '<span class="talk-name talk-name-off">山田先生</span></div>' \
               '<div class="talk-body"><p>やあ。</p></div>' \
               '</div></div></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::DecorateTalk, files) }

        name = doc.at_css('.talk-name')
        refute_nil name
        refute_includes name['class'].to_s.split, 'talk-name-off', '隠しクラスは外れる'
        assert_equal '山田先生', name.text
      end

      # 会話文のアバターは Kindle で <img> ごと除去されるため、パッケージへも同梱しない
      def test_should_exclude_talk_avatars_from_kindle_package
        %w[characters/haruka.webp characters/haruka.png
           talk-avatars/abc.webp talk-avatars/abc.png].each do |rel|
          refute Build::Epub::Workspace.send(:localized_image?, rel, :kindle), "#{rel} は Kindle へ同梱しない"
          assert Build::Epub::Workspace.send(:localized_image?, rel, :epub), "#{rel} はクリーン EPUB では同梱する"
        end
        assert Build::Epub::Workspace.send(:localized_image?, '10-intro/photo.png', :kindle), '通常の本文画像は同梱する'
      end

      # twemoji 直下の絵文字マスターは形式を問わず同梱しない（プレーン絵文字へ復元済みで未参照）
      def test_should_exclude_twemoji_masters_regardless_of_format
        %w[twemoji/1f600.webp twemoji/1f600.svg].each do |rel|
          refute Build::Epub::Workspace.send(:localized_stylesheet?, rel, :epub), "#{rel} は未参照なので同梱しない"
          refute Build::Epub::Workspace.send(:localized_stylesheet?, rel, :kindle)
        end
        # vs-techbook/ の囲み数字は実際に参照されるので残す
        %w[twemoji/vs-techbook/circled-1.webp twemoji/vs-techbook/circled-1.svg].each do |rel|
          assert Build::Epub::Workspace.send(:localized_stylesheet?, rel, :epub), "#{rel} は参照されるので同梱する"
        end
      end

      # Kindle 向け画像は長辺 1024px へ抑える（クリーン EPUB の 1600px には影響しない）
      def test_should_cap_kindle_image_edge
        assert_equal 1024, Build::Epub::Workspace::KINDLE_IMAGE_MAX_EDGE
      end

      # 元から inline の原稿は名前を二重に動かさない（隠しクラスの除去のみ）
      def test_should_keep_native_inline_talk_intact_for_kindle
        html = '<html><body class="vs-kindle">' \
               '<div class="talk talk-style-inline" data-talk-sep="：">' \
               '<div class="talk-item talk-c-mirai">' \
               '<p><span class="talk-name">未來</span><span class="talk-sep">：</span>やあ。</p>' \
               '</div></div></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::DecorateTalk, files) }

        assert_equal '<p><span class="talk-name">未來</span><span class="talk-sep">：</span>やあ。</p>',
                     doc.at_css('.talk-item p').to_html
        assert_equal 1, doc.css('.talk-name').size, '名前が二重に入らない'
      end

      # 空のコード行は nbsp で高さを保つ（行高の不揃い防止）
      def test_should_keep_blank_code_line_height_with_nbsp
        html = <<~HTML
          <html><body>
          <pre class="language-ruby line-numbers"><code class="language-ruby line-numbers">x = 1

          y = 2<span class="line-numbers-rows"><span></span><span></span><span></span></span></code></pre>
          </body></html>
        HTML
        doc = process(html) { |files| apply_transform(Build::Transforms::Shared::ConvertCodeBlocks, files) }
        rows = doc.css('div.vs-code-epub > div.vs-code-line')
        assert_equal 3, rows.size
        assert_equal "\u00A0", rows[1].at_css('code').text, %q{空行は nbsp で埋める}
      end

      # display 数式画像の ex 寸法も変換される
      def test_should_convert_display_math_ex_to_em
        html = '<html><body><figure class="vs-math vs-math-display">' \
               '<img src="images/math/d.svg" style="width: 10ex; height: 4ex;" alt="eq"></figure></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::ConvertMathUnits, files) }

        style = doc.at_css('figure.vs-math-display img')['style']
        assert_includes style, 'width: 5.0em'
        assert_includes style, 'height: 2.0em'
      end

      # Prism 行番号付きコードが行ブロック（1 論理行 = 1 div）へ変換される（F 案・トークン span 保持・ガター除去）
      def test_should_convert_code_block_to_line_blocks
        html = <<~HTML
          <html><body>
          <pre class="language-ruby line-numbers"><code class="language-ruby line-numbers">def f
            <span class="token keyword">puts</span> 1
          end<span class="line-numbers-rows" aria-hidden="true"><span></span><span></span><span></span></span></code></pre>
          </body></html>
        HTML
        doc = process(html) { |files| apply_transform(Build::Transforms::Shared::ConvertCodeBlocks, files) }

        container = doc.at_css('div.vs-code-epub')
        refute_nil container, 'pre.line-numbers は div.vs-code-epub へ変換されるべき'
        assert_includes container['class'].split, 'language-ruby', '容器に language-* クラスが付くべき'
        assert_nil doc.at_css('.line-numbers-rows'), '絶対配置ガターは除去されるべき'
        assert_nil doc.at_css('pre.line-numbers'), '元の pre は残らないべき'
        assert_nil container['data-start'], 'data-start なしの pre では容器にも付かない（1 始まり）'

        rows = container.css('> div.vs-code-line')
        assert_equal 3, rows.size, '論理行数ぶんの行ブロックができるべき'
        rows.each do |row|
          assert_includes row.at_css('code')['class'].split, 'language-ruby', '各行 code に language-* が付くべき'
        end
        assert_includes rows[1].inner_html, '<span class="token keyword">puts</span>',
                        'トークン span は保持されるべき'
      end

      # 範囲 include の data-start は容器へ引き継がれ、クリーン EPUB 用カウンタ開始値になる
      def test_should_carry_data_start_to_container
        html = <<~HTML
          <html><body>
          <pre class="language-ruby line-numbers" data-start="22" style="counter-reset: linenumber 21"><code class="language-ruby line-numbers">a = 1
          b = 2</code></pre>
          </body></html>
        HTML
        doc = process(html) { |files| apply_transform(Build::Transforms::Shared::ConvertCodeBlocks, files) }

        container = doc.at_css('div.vs-code-epub')
        assert_equal '22', container['data-start'], 'data-start は容器へ引き継がれるべき'
        assert_equal 'counter-reset: vs-code-ln 21', container['style'],
                     'クリーン EPUB のカウンタ開始値（N-1）が style に載るべき'
      end

      # .terminal の <pre> は <code> を持たない（前処理でリテラル化し後処理で code を畳むため）。
      # PrismLines が全 <pre> へ line-numbers クラスを付けるので pre.line-numbers に一致するが、
      # 行番号テーブル化の対象にしてはならない（端末の逐語転写に行番号は付かない）。
      def test_should_not_tableize_terminal_pre_without_code
        html = '<html><body><div class="terminal"><pre class="line-numbers">$ vs build</pre></div></body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Shared::ConvertCodeBlocks, files) }

        assert_empty doc.css('div.vs-code-epub')
        assert_equal '$ vs build', doc.at_css('div.terminal > pre').text
      end

      # 複数行に跨るトークン（ブロックコメント等）は行ごとに span を開き直す
      def test_should_reopen_token_span_across_newlines
        html = <<~HTML
          <html><body>
          <pre class="language-ruby line-numbers"><code class="language-ruby line-numbers"><span class="token comment">=begin
          multi
          =end</span><span class="line-numbers-rows"><span></span><span></span><span></span></span></code></pre>
          </body></html>
        HTML
        doc = process(html) { |files| apply_transform(Build::Transforms::Shared::ConvertCodeBlocks, files) }

        rows = doc.css('div.vs-code-epub > div.vs-code-line')
        assert_equal 3, rows.size
        rows.each_with_index do |line, i|
          assert_equal 1, line.css('span.token.comment').size,
                       "#{i + 1} 行目もコメント span で包まれているべき（行跨ぎトークンの復元）"
        end
      end

      # Kindle 行番号注入: nbsp で 3 桁固定へ右詰め＋末尾区切り空白。
      # 桁数をブロックごとの最大値にすると、番号欄の実幅がブロックごとに変わり、
      # CSS の padding-left（2.4em）と食い違って折返し行のぶら下げ位置がずれる。
      def test_should_inject_right_padded_line_numbers_for_kindle
        lines = (1..10).map { "line#{it}" }.join("\n")
        html = <<~HTML
          <html><body class="vs-kindle">
          <pre class="language-ruby line-numbers"><code class="language-ruby line-numbers">#{lines}</code></pre>
          </body></html>
        HTML
        doc = process(html) do |files|
          apply_transform(Build::Transforms::Shared::ConvertCodeBlocks, files)
          apply_transform(Build::Transforms::Kindle::InjectCodeLineNumbers, files)
        end

        spans = doc.css('div.vs-code-epub > div.vs-code-line > span.vs-code-ln')
        assert_equal 10, spans.size, '各行の先頭に番号 span が注入されるべき'
        assert_equal "\u00A0\u00A09 ", spans[8].text, '1 桁の番号は nbsp で 3 桁へ右詰めされる'
        assert_equal "\u00A010 ", spans[9].text, '2 桁の番号も 3 桁へ右詰めされる'
        assert_equal spans[0], doc.at_css('div.vs-code-line').element_children.first,
                     '番号 span は行ブロックの先頭子要素'
      end

      # Kindle 行番号注入: data-start があれば採番の開始値になる
      def test_should_inject_line_numbers_from_data_start
        html = <<~HTML
          <html><body class="vs-kindle">
          <pre class="language-ruby line-numbers" data-start="22"><code class="language-ruby line-numbers">a = 1
          b = 2</code></pre>
          </body></html>
        HTML
        doc = process(html) do |files|
          apply_transform(Build::Transforms::Shared::ConvertCodeBlocks, files)
          apply_transform(Build::Transforms::Kindle::InjectCodeLineNumbers, files)
        end

        assert_equal ["\u00A022 ", "\u00A023 "], doc.css('span.vs-code-ln').map(&:text),
                     'data-start=22 なら 22 始まりで採番される'
      end

      # Kindle 行番号注入は冪等（再実行しても二重注入されない）
      def test_should_not_double_inject_line_numbers
        html = <<~HTML
          <html><body class="vs-kindle">
          <pre class="language-ruby line-numbers"><code class="language-ruby line-numbers">a = 1</code></pre>
          </body></html>
        HTML
        doc = process(html) do |files|
          apply_transform(Build::Transforms::Shared::ConvertCodeBlocks, files)
          apply_transform(Build::Transforms::Kindle::InjectCodeLineNumbers, files)
          apply_transform(Build::Transforms::Kindle::InjectCodeLineNumbers, files)
        end

        assert_equal 1, doc.css('span.vs-code-ln').size
      end

      # =================================================================
      # Transforms::Kindle::DecorateListMarkers（fancy list / outline-list の実体マーカー注入・
      # nested-list-notation-spec.md §6.1）
      # =================================================================

      # fancy 各様式のマーカー文字列が li 先頭へ実体注入される（KFX は ::before を描けない）
      def test_should_inject_fancy_list_markers_for_kindle
        html = <<~HTML
          <html><body class="vs-kindle">
          <ol class="vs-fancy-list vs-list-lower-alpha" type="a"><li>甲</li><li>乙</li></ol>
          <ol class="vs-fancy-list vs-list-upper-roman-paren" type="I"><li>壱</li><li>弐</li></ol>
          <ol class="vs-fancy-list vs-list-decimal-paren2" style="counter-reset: vs-fancy 0"><li>一</li></ol>
          </body></html>
        HTML
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::DecorateListMarkers, files) }

        alpha = doc.css('ol.vs-list-lower-alpha > li > span.vs-li-marker').map(&:text)
        assert_equal ['a. ', 'b. '], alpha, 'ピリオド様式は「a. 」形式'
        roman = doc.css('ol.vs-list-upper-roman-paren > li > span.vs-li-marker').map(&:text)
        assert_equal ['I) ', 'II) '], roman, '片括弧様式は「I) 」形式'
        decimal = doc.css('ol.vs-list-decimal-paren2 > li > span.vs-li-marker').map(&:text)
        assert_equal ['(1) '], decimal, '両括弧様式は「(1) 」形式'
      end

      # タスクリストのチェックボックスは実体の文字へ落とす。
      # KFX は appearance も ::before も解さないので、CSS で描いた枠が消えて
      # 「印の無い箇条書き」になる（markdown-notation-collision-spec.md §4）。
      def test_should_textify_task_list_checkboxes_for_kindle
        html = <<~HTML
          <html><body class="vs-kindle">
          <ul class="contains-task-list">
          <li class="task-list-item"><input type="checkbox" checked="checked" disabled="disabled"> 済んだ</li>
          <li class="task-list-item"><input type="checkbox" disabled="disabled"> これから</li>
          </ul>
          </body></html>
        HTML
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::DecorateListMarkers, files) }

        assert_empty doc.css('li.task-list-item input'), 'フォーム部品は残さない'
        assert_equal %w[■ □], doc.css('span.vs-task-mark').map(&:text),
                     '済みは ■、未了は □（☑ ☐ は本文書体に無く Type 3 の経路になる）'
      end

      # start 属性から開始値を復元して採番する
      def test_should_inject_fancy_markers_from_start_attribute
        html = <<~HTML
          <html><body class="vs-kindle">
          <ol class="vs-fancy-list vs-list-lower-roman-paren2" type="i" start="4"
              style="counter-reset: vs-fancy 3"><li>四</li><li>五</li></ol>
          </body></html>
        HTML
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::DecorateListMarkers, files) }

        assert_equal ['(iv) ', '(v) '], doc.css('span.vs-li-marker').map(&:text),
                     'start="4" のローマ数字は iv 始まり'
      end

      # outline-list はネスト位置から複合番号を計算して注入する（ul は素通し）
      def test_should_inject_outline_list_compound_numbers
        html = <<~HTML
          <html><body class="vs-kindle">
          <div class="outline-list">
          <ol><li>概要<ol><li>この機能について</li><li>インストール方法</li></ol></li>
          <li>使い方<ol><li>基本</li></ol><ul><li>補足の箇条書き</li></ul></li></ol>
          </div>
          </body></html>
        HTML
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::DecorateListMarkers, files) }

        markers = doc.css('.outline-list span.vs-li-marker').map(&:text)
        assert_equal ['1. ', '1.1. ', '1.2. ', '2. ', '2.1. '], markers,
                     '複合番号は CSS counters(vs-outline, ".") と同じ「1.1. 」表記'
        assert_empty doc.css('.outline-list ul span.vs-li-marker'), 'ul には注入されない'
      end

      # ルーズ形式（li 直下が <p>）は最初の <p> の内側へ注入され、独立行にならない
      def test_should_inject_marker_inside_first_paragraph_of_loose_item
        html = <<~HTML
          <html><body class="vs-kindle">
          <ol class="vs-fancy-list vs-list-lower-alpha" type="a"><li><p>ルーズ項目</p></li></ol>
          </body></html>
        HTML
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::DecorateListMarkers, files) }

        refute_nil doc.at_css('li > p > span.vs-li-marker'), 'マーカーは p の内側の先頭に入る'
        assert_equal 'a. ルーズ項目', doc.at_css('li > p').text
      end

      # リストマーカー注入は冪等（再実行しても二重注入されない）
      def test_should_not_double_inject_list_markers
        html = <<~HTML
          <html><body class="vs-kindle">
          <ol class="vs-fancy-list vs-list-lower-alpha" type="a"><li>甲</li></ol>
          <div class="outline-list"><ol><li>概要</li></ol></div>
          </body></html>
        HTML
        doc = process(html) do |files|
          apply_transform(Build::Transforms::Kindle::DecorateListMarkers, files)
          apply_transform(Build::Transforms::Kindle::DecorateListMarkers, files)
        end

        assert_equal 2, doc.css('span.vs-li-marker').size, '2 回適用しても注入は各 li に 1 つ'
      end

      # Kindle: 単純式は span.vs-math-text へ、複雑式は img.vs-math-inline のまま残る
      def test_should_textify_simple_inline_math_for_kindle
        html = '<html><body>' \
               '<p><img class="vs-math vs-math-inline" src="a.svg" alt="$E=mc^2$" style="height: 1.2ex"></p>' \
               '<p><img class="vs-math vs-math-inline" src="b.svg" alt="$x^{y^z}$" style="height: 2ex"></p>' \
               '</body></html>'
        doc = process(html) { |files| apply_transform(Build::Transforms::Kindle::TextifySimpleMath, files) }

        assert_equal 1, doc.css('span.vs-math-text').size, '単純式はテキスト span になる'
        assert_equal '<i>E</i>=<i>mc</i><sup>2</sup>', doc.at_css('span.vs-math-text').inner_html
        # `\sqrt` は 2026-08-20 からテキスト化される（インライン画像は潰れて読めないため）。
        # img で残るのは上下付きの 2 段入れ子のように、テキストで表しようがない式だけ。
        assert_equal 1, doc.css('img.vs-math-inline').size, 'テキストで表せない式は img のまま残る'
      end

      private

      # 写真の並びを合成する。画像は sizes の寸法で images/_epub_assets/ に作る。
      # 一時ディレクトリは teardown で消す（@compose_dirs）。
      # @return [Array(Nokogiri::HTML5::Document, String)] 結果の DOM と HTML のディレクトリ
      def compose(container_html, sizes)
        dir = Dir.mktmpdir('vs-kindle-pictures')
        (@compose_dirs ||= []) << dir
        @compose_dir = dir
        FileUtils.mkdir_p(File.join(dir, 'images/_epub_assets'))
        sizes.each { |name, size| system('magick', '-size', size, 'xc:gray', File.join(dir, "images/_epub_assets/#{name}.jpg")) }
        path = File.join(dir, 'chapter.html')
        File.write(path, "<html><body>#{container_html}</body></html>", encoding: 'utf-8')
        apply_transform(Build::Transforms::Kindle::ComposePictures, [path])
        [Nokogiri::HTML5(File.read(path, encoding: 'utf-8')), dir]
      end

      # 一時ファイルに html を書き、ブロックで変換を適用し、保存結果を Nokogiri で返す
      def process(html)
        Dir.mktmpdir('vs-kindle-layout') do |dir|
          path = File.join(dir, 'chapter.html')
          File.write(path, html, encoding: 'utf-8')
          yield([path])
          return Nokogiri::HTML5(File.read(path, encoding: 'utf-8'))
        end
      end
    end
  end
end
