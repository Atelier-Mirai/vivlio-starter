# frozen_string_literal: true

require 'test_helper'
require 'vivlio_starter/cli/pre_process/markdown_preprocessor'
require 'vivlio_starter/cli/token_resolver'
require 'tmpdir'
require 'fileutils'

module VivlioStarter
  module CLI
    module PreProcessCommands
      # 索引記法の展開（strip_index_markup!）のテスト。
      # inline-footnote-index-collision-spec.md §3.1 / §5 に対応する。
      class MarkdownPreprocessorTest < Minitest::Test
        def setup
          @temp_dir = Dir.mktmpdir('markdown_preprocessor_test')
          @md_path = File.join(@temp_dir, '50-sample.md')
          File.write(@md_path, "# 見出し\n")
          @entry = CLI::TokenResolver::Entry.new(
            number: '50', slug: 'sample', kind: :chapter, label: 'サンプル',
            path: @md_path, exists: true, in_catalog: true, valid: true
          )
        end

        def teardown = FileUtils.rm_rf(@temp_dir)

        # 索引記法の展開だけを通した結果を返す。
        # 索引・用語集が**無効**なときの経路（＝素のテキストへ落とす代替）を見る。
        # 有効なときは索引スキャナがタグを付けるので、ここは何もしない（下の
        # test_should_keep_index_markup_when_index_enabled が担当）。
        #
        # 有効・無効は段の表（STEPS）の条件が決めるので、その条件を通して呼ぶ。
        def strip(markdown, index_enabled: false)
          plan = BuildPlan.resolve
          plan = plan.with(features: plan.features.with(index: index_enabled))
          pre = MarkdownPreprocessor.new(@md_path, @entry, plan:)
          pre.context.content = markdown
          _method, _kind, condition = MarkdownPreprocessor::STEPS.assoc(:strip_index_markup!)
          pre.send(:strip_index_markup!) if condition.call(pre.plan)
          pre.context.content
        end

        # --- phase: 段の表（v2-architecture-spec.md §3.4） ---

        # 表に書いた名前が実在しないと、その段が走らないことにテストの外で気づけない
        def test_steps_should_name_each_private_method_once
          names = MarkdownPreprocessor::STEPS.map(&:first)

          assert_equal names.uniq, names, "同じ段を二度書いている"
          missing = names.reject { MarkdownPreprocessor.private_method_defined?(it) }
          assert_empty missing, "MarkdownPreprocessor に無いメソッド"
          assert_equal :write_output!, names.last, "書き出しは最後"
        end

        def test_steps_should_declare_a_known_kind_and_a_callable_condition
          MarkdownPreprocessor::STEPS.each do |method, kind, condition|
            assert_includes %i[check transform output], kind, method.to_s
            assert(condition.nil? || condition.respond_to?(:call), method.to_s)
          end
        end

        # 固定レイアウト（絵本）の本は、STEPS から行内の記法に関わる段だけを、同じ順と条件で走らせる
        # （picture-book-spec.md §2.3・§10 の 6）。リフローの本は STEPS のまま
        def test_should_run_only_the_inline_steps_in_a_fixed_layout_book
          plan = BuildPlan.resolve
          fixed = plan.with(traits: BookTraits.new(writing_mode: :horizontal, layout: :fixed))

          assert_equal MarkdownPreprocessor::STEPS, MarkdownPreprocessor.new(@md_path, @entry, plan:).steps
          steps = MarkdownPreprocessor.new(@md_path, @entry, plan: fixed).steps
          assert_equal MarkdownPreprocessor::FIXED_LAYOUT_STEPS, steps.map(&:first), 'STEPS の順を保ち、どの名前も STEPS にある'
          assert_operator steps.size, :<=, 10, '10 段を超えるなら、STEPS に印を足す形を考え直す'
          checks = steps.filter_map { |method, kind, _| method if kind == :check }
          assert_equal %i[warn_missing_glyphs!], checks, '原稿の行で指摘する検査は載せない（書体の検査は原稿を読み直して行を探す）'
        end

        # --- phase: 索引が有効なら記法を温存する（スキャナがタグを付ける） ---

        # 前処理（Step 3）は索引スキャン（Step 4）より先に走る。ここで括弧を外すと
        # スキャナが記法を見る前に消えてしまい、**著者が明示した索引語が 1 つも
        # 登録されない**（index-markup-plain-fallback-spec.md §2.1）。
        def test_should_keep_index_markup_when_index_enabled
          source = '[Ruby]は言語です。[標準入出力|ひょうじゅん]もあります。'

          assert_equal source, strip(source, index_enabled: true)
        end

        # --- phase: 索引が無効ならプレーンテキストへ展開する ---

        def test_should_expand_index_markup_to_plain_text
          assert_equal 'Rubyは言語です。', strip('[Ruby]は言語です。')
          assert_equal '標準入出力について。', strip('[標準入出力|ひょうじゅん]について。')
        end

        # 実行結果の囲みの中の角かっこは印ではないので、索引が無効でも外さない（改善案 #136）
        def test_should_keep_brackets_inside_output_block
          source = "[Ruby]は言語です。\n\n:::{.output}\nruby 4.0.9 +PRISM [arm64-darwin27]\n:::\n"

          assert_equal "Rubyは言語です。\n\n:::{.output}\nruby 4.0.9 +PRISM [arm64-darwin27]\n:::\n", strip(source)
        end

        # タグの形をした語を素通しすると生 HTML として VFM に渡り、本物の見出しになる
        def test_should_escape_tag_shaped_term_when_expanding
          assert_equal '&lt;h1&gt;は、見出しタグです。', strip('[<h1>]は、見出しタグです。')
        end

        # --- phase: 他の記法のブラケットには触らない ---

        # 表の見出しの「幅 [mm]」は単位の表記。索引を切っていても角かっこごと残す（改善案 #99）
        def test_should_keep_short_alphanumeric_brackets_intact
          assert_equal '幅 [mm] と解像度 [px]。', strip('幅 [mm] と解像度 [px]。')
          assert_equal 'OS の話。', strip('[OS|OS] の話。')
        end

        def test_should_keep_inline_footnote_intact
          # ブラケットだけ剥がすと脚注本体が本文へ流れ込み、脚注末尾の「。」と
          # 本文の「。」が重なる（`安全です。。`）のが元の症状（spec §1）
          source = '…356 枚目にあたります^[この 49 ページというずれです。]。'

          assert_equal source, strip(source)
        end

        def test_should_keep_consecutive_inline_footnotes_intact
          source = 'A^[補足1]とB^[補足2]。'

          assert_equal source, strip(source)
        end

        def test_should_keep_footnote_reference_and_definition_intact
          assert_equal '本文です[^ref1]。', strip('本文です[^ref1]。')
          assert_equal '[^ref1]: 参照の定義', strip('[^ref1]: 参照の定義')
        end

        def test_should_keep_links_and_images_intact
          source = '[公式](https://example.com)と ![図](img.png)'

          assert_equal source, strip(source)
        end

        # --- phase: コード内の記法解説は壊さない ---

        def test_should_not_expand_index_markup_inside_code
          source = "`[Ruby]` と書きます。\n\n```markdown\n[Ruby]は言語です。\n```\n"

          assert_equal source, strip(source)
        end

        # --- phase: 脚注本体の中の索引記法は従来どおり展開する ---

        def test_should_expand_index_markup_nested_in_footnote_body
          assert_equal '本文^[これはRubyの話]。', strip('本文^[これは[Ruby]の話]。')
        end

        # --- phase: 数式の中のブラケットは印ではない（改善案 #115） ---

        # 数式の SVG 化が使えない環境では数式が素のまま残る。単位の [\Omega] を剥がすと式が変わる
        def test_should_keep_brackets_inside_math_when_expanding
          source = "$$R = 5\\,[\\Omega]$$ と $[\\text{W}]$ と [電力]。\n"

          assert_equal "$$R = 5\\,[\\Omega]$$ と $[\\text{W}]$ と 電力。\n", strip(source)
        end

        # --- phase: 数式の SVG 化を飛ばす警告（mathjax-full が見つからないとき） ---

        # 数式のある章に当たったとき 1 度だけ、入れるべきものと入れ方を添えて知らせる。
        # 数式の無い章では出さない（以前は全章で「mathematical gem が無い」と並んでいた）
        def test_should_warn_once_about_missing_mathjax_only_for_chapters_with_math
          MarkdownPreprocessor.math_renderer_warned = nil
          out, = capture_io do
            MathTransformer.stub(:available?, false) do
              ["数式の無い章です。\n", "式 $a^2$ があります。\n", "式 $$b$$ もあります。\n"].each do |markdown|
                pre = MarkdownPreprocessor.new(@md_path, @entry)
                pre.context.content = markdown
                pre.send(:transform_math!)
              end
            end
          end

          assert_equal 1, out.scan('数式を組むための mathjax-full が見つかりません').size
          assert_includes out, 'vs doctor --fix で入れてください'
          refute_includes out, 'mathematical gem'
        ensure
          MarkdownPreprocessor.math_renderer_warned = nil
        end

        # --- phase: MathJax が組めなかった式（warn_math_errors） ---

        # 動画の url= が無いことは、url= が紙面に出る出力先（PDF・入稿用 PDF・Kindle）を作るときだけ知らせる
        # （video-spec.md §6.1）。クリーン EPUB だけなら動画が再生できる
        def test_should_ask_for_video_url_only_when_building_a_target_that_shows_it
          File.write(@md_path, "# 見出し\n\n![手順](clip.mp4){poster=clip.jpg}\n")
          plan = BuildPlan.resolve
          outputs = [[false, false, true, false], [true, false, false, false], [false, true, false, false],
                     [false, false, false, true]].map do |pdf, print_pdf, epub, kindle|
            targets = Build::Targets.new(pdf:, print_pdf:, epub:, kindle:)
            pre = MarkdownPreprocessor.new(@md_path, @entry, plan: plan.with(targets:))
            capture_io { pre.send(:validate_videos!) }.first
          end

          assert_equal [false, true, true, true], outputs.map { it.include?('50-sample.md:3 - 動画 clip.mp4 には url= がない') }
        end

        # 原稿の行番号を添え、同じ式が何か所にもあれば行ごとに知らせる。直し方は MathJax の英語でなく日本語で
        def test_should_warn_math_errors_with_source_lines_and_advice
          File.write(@md_path, "# 見出し\n\n式 $x^a^b$ です。\n\nもう一度 $x^a^b$。\n")
          pre = MarkdownPreprocessor.new(@md_path, @entry)
          out, = capture_io do
            pre.send(:warn_math_errors, [{ original: '$x^a^b$', reason: 'Double exponent: use braces to clarify' },
                                         { original: '$x^a^b$', reason: 'Double exponent: use braces to clarify' }])
          end

          assert_includes out, '50-sample.md:3 - 数式が組めていません: $x^a^b$'
          assert_includes out, '50-sample.md:5 - 数式が組めていません: $x^a^b$'
          assert_includes out, '上付きが重なっています。{ } でまとめてください'
          assert_equal 2, out.scan('数式が組めていません').size
        end

        # 本の書体に無い字を、原稿の行と直し方を添えて知らせ、Type 3 の確かめのために覚えておく
        def test_should_warn_missing_glyphs_with_source_line
          glyphs = GlyphCoverageCheck
          finding = glyphs::Finding.new(line: 3, chars: %w[≒], where: '図 curve.svg')
          pre = MarkdownPreprocessor.new(@md_path, @entry)
          out, = capture_io { glyphs.stub(:scan, [finding]) { pre.send(:warn_missing_glyphs!) } }

          assert_includes out, '50-sample.md:3 - 本の書体にない字があります（図 curve.svg）: ≒'
          assert_includes out, '≒ → ≈ に置き換える'
          assert_includes glyphs.reported, '≒'
        ensure
          GlyphCoverageCheck.reset!
          IssueRegistry.reset!
        end

        # 直し方を用意していない知らせは、MathJax の言葉をそのまま添える
        def test_should_show_mathjax_reason_for_unknown_math_error
          pre = MarkdownPreprocessor.new(@md_path, @entry)

          assert_equal '\foo は使えない命令です。綴りを確かめてください',
                       pre.send(:math_error_advice, 'Undefined control sequence \foo')
          assert_equal '式の書き方を直してください（MathJax: Misplaced &）', pre.send(:math_error_advice, 'Misplaced &')
        end
      end
    end
  end
end
