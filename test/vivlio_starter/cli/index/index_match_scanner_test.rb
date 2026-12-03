# frozen_string_literal: true

require 'test_helper'
require 'vivlio_starter/cli/index/index_match_scanner'
require 'tmpdir'
require 'fileutils'

module VivlioStarter
  module CLI
    module IndexCommands
      class IndexMatchScannerTest < Minitest::Test
        # --- phase: setup ---

        def setup
          @original_dir = Dir.pwd
          @temp_dir = Dir.mktmpdir('match_scanner_test')
          Dir.chdir(@temp_dir)
          FileUtils.mkdir_p('contents')
          FileUtils.mkdir_p('config')
          @scanner = IndexMatchScanner.new
        end

        def teardown
          Dir.chdir(@original_dir)
          FileUtils.rm_rf(@temp_dir)
        end

        # 索引語（flags: i）の辞書を書き、それを読むスキャナを返す
        def build_scanner(terms)
          rows = terms.map { "  - term: #{it['term']}\n    yomi: #{it['yomi']}\n    flags: #{it['flags']}" }
          File.write('config/index_glossary_terms.yml', "terms:\n#{rows.join("\n")}\n")
          IndexMatchScanner.new
        end

        # 索引語かつ用語集語（flags: ig）を 1 語だけ持つ辞書を書く
        def write_glossary_term(term, yomi: 'よみ')
          File.write('config/index_glossary_terms.yml', <<~YAML)
            terms:
              - term: #{term}
                yomi: #{yomi}
                flags: ig
          YAML
        end

        # --- phase: 単位の表記（改善案 #99。§11-3 の「載せて警告」を改めた）---

        # 読みのない短い ASCII（表の見出しの「幅 [mm]」）は索引の記法として扱わず、本文に残す
        def test_should_leave_short_ascii_brackets_as_text
          scanner = build_scanner([])
          out = scanner.send(:process_content_with_code_block_exclusion, "幅 [mm] と解像度 [px] です。\n", '11-probe')

          assert_includes out, '幅 [mm] と解像度 [px] です。'
          refute_match(/index-term/, out)
        end

        # 区間の表記と、画像の説明文の中の角かっこは、本文の表記のまま残す
        def test_should_leave_intervals_and_image_alt_brackets_as_text
          scanner = build_scanner([])
          md = "閉区間 [0,1] と配列 [1, 2, 3]。\n![[CSS] で組んだ図](fig.svg)\n"
          out = scanner.send(:process_content_with_code_block_exclusion, md, '11-probe')

          assert_equal md, out
        end

        # 裸 URL の中の語には索引を当てない（当てると URL の途中にタグが入り、リンクも壊れる）。
        # URL は全角の記号の手前で終わり、その先の語には当てる
        def test_should_not_tag_terms_inside_bare_urls
          scanner = build_scanner([{ 'term' => 'Ruby', 'yomi' => 'るびー', 'flags' => 'i' }])
          line = "解説（https://ja.wikipedia.org/wiki/Ruby）はRubyの話。\n[^url1]: https://example.com/Ruby/docs\n"
          out = scanner.send(:process_content_with_code_block_exclusion, line, '11-probe')

          assert_includes out, '（https://ja.wikipedia.org/wiki/Ruby）'
          assert_includes out, '[^url1]: https://example.com/Ruby/docs'
          assert_equal 1, out.scan('index-term').size
        end

        # インラインコードの URL のうしろの、インラインコードの中の語には当てない（改善案 #176）。
        # URL が閉じのバッククォートまで取り、行のコードの対がずれて、コードの中の HackGen35 に
        # 索引の印の HTML が入り、字のまま紙面に出ていた（haruka_mirai の付録 A）
        def test_should_not_tag_terms_in_code_after_a_url_in_code
          scanner = build_scanner([{ 'term' => 'HackGen35', 'yomi' => 'HackGen35', 'flags' => 'i',
                                     'pattern' => '/\bHackGen35\b/' }])
          line = "**HackGen35**：配布元（`https://github.com/yuru7/HackGen`）の「Releases」から " \
                 "`HackGen_v2.10.0.zip` のような zip をダウンロードします。中の `HackGen35-Regular.ttf` と " \
                 "`HackGen35-Bold.ttf` を開きます。\n"
          out = scanner.send(:process_content_with_code_block_exclusion, line, '11-probe')

          assert_equal 1, out.scan('index-term').size, 'コードの外の 1 か所だけに当てる'
          assert_includes out, '`https://github.com/yuru7/HackGen`'
          assert_includes out, '`HackGen35-Regular.ttf`'
          assert_includes out, '`HackGen35-Bold.ttf`'
        end

        # 読みを添えてあるのは索引へ載せる意思表示。3 文字以上や日本語の語は従来どおり載る
        def test_should_tag_short_terms_with_reading_and_ordinary_terms
          scanner = build_scanner([])
          out = scanner.send(:process_content_with_code_block_exclusion,
                             "[OS|OS] と [CSS] と [基本情報技術者] です。\n", '11-probe')

          %w[OS CSS 基本情報技術者].each { assert_match(/class="index-term"[^>]*>#{it}</, out) }
        end

        # --- phase: 辞書の判断を原稿の記法で上書きしない（index-glossary-registration-spec.md §3.1.2）---

        # 用語集だけの語は、原稿の [px|px] の箇所も索引に入れず、用語集の語として扱う
        def test_should_treat_markup_of_glossary_only_term_as_glossary
          File.write('config/index_glossary_terms.yml',
                     { 'terms' => [{ 'term' => 'px', 'yomi' => 'px', 'flags' => 'g', 'definition' => '画素。', 'pattern' => '/\bpx\b/' }] }.to_yaml)
          scanner = IndexMatchScanner.new
          out = scanner.send(:process_content_with_code_block_exclusion, "幅は [px|px] です。\n", '11-probe')

          refute_match(/index-term/, out)
          assert_match(%r{px<a [^>]*class="glossary-link"}, out)
          assert_empty scanner.index_data
        end

        # 棄却した語は、原稿に [語] があっても索引に入れず、語だけを組む
        def test_should_not_index_markup_of_rejected_term
          File.write('config/index_glossary_terms.yml', "terms: []\n")
          File.write('config/index_glossary_rejected.yml', { 'rejected_terms' => [{ 'term' => 'セットアップ' }] }.to_yaml)
          scanner = IndexMatchScanner.new
          out = scanner.send(:process_content_with_code_block_exclusion, "[セットアップ]を済ませます。[Ruby]もあります。\n", '11-probe')

          assert_includes out, 'セットアップを済ませます。'
          assert_equal ['Ruby'], scanner.index_data.keys
        end

        # --- phase: 章に出てくる語だけを行に当てる（narrow_terms_to_chapter）---

        # 本文の不等号は、行をまたいでタグとみなさない。またぐと、間の行の語を章に無いと見て落とす
        def test_should_keep_terms_between_inequality_signs_on_different_lines
          scanner = build_scanner([{ 'term' => '字下げ', 'yomi' => 'じさげ', 'flags' => 'i' }])
          out = scanner.send(:process_content_with_code_block_exclusion,
                             "x < 3 のとき\n\n字下げをそろえる。\n\ny > 1 のとき\n", '11-probe')

          assert_match(/class="index-term"[^>]*>字下げ</, out)
        end

        # 棄却した語の印を外すと、前の字と続いて辞書の語になる。その語も当てる
        def test_should_tag_terms_formed_by_unwrapping_rejected_markup
          File.write('config/index_glossary_terms.yml',
                     { 'terms' => [{ 'term' => '仮想環境', 'yomi' => 'かそうかんきょう', 'flags' => 'i' }] }.to_yaml)
          File.write('config/index_glossary_rejected.yml', { 'rejected_terms' => [{ 'term' => '環境' }] }.to_yaml)
          scanner = IndexMatchScanner.new
          out = scanner.send(:process_content_with_code_block_exclusion, "仮想[環境]を作ります。\n", '11-probe')

          assert_match(/class="index-term"[^>]*>仮想環境</, out)
        end

        # 前の章でふるった語の並びを、次の章へ持ち越さない
        def test_should_narrow_terms_for_each_chapter
          scanner = build_scanner([{ 'term' => 'Ruby', 'yomi' => 'るびー', 'flags' => 'i' },
                                   { 'term' => 'Python', 'yomi' => 'ぱいそん', 'flags' => 'i' }])
          scanner.send(:process_content_with_code_block_exclusion, "Ruby の話。\n", '11-probe')
          out = scanner.send(:process_content_with_code_block_exclusion, "Python の話。\n", '12-probe')

          assert_match(/class="index-term"[^>]*>Python</, out)
        end

        # --- phase: scan_and_tag_file! tests ---

        def test_scan_detects_term_with_yomi
          File.write('01-test.md', <<~MD)
            # Test

            [Ruby|るびー]は素晴らしい言語です。
          MD

          @scanner.scan_and_tag_file!('01-test.md')

          assert_equal 1, @scanner.matches.size
          assert_equal 'Ruby', @scanner.matches[0]['term']
          assert_equal 'るびー', @scanner.matches[0]['yomi']
        end

        def test_scan_detects_term_without_yomi
          File.write('02-test.md', <<~MD)
            # Test

            [JavaScript]を学びましょう。
          MD

          @scanner.scan_and_tag_file!('02-test.md')

          assert_equal 1, @scanner.matches.size
          assert_equal 'JavaScript', @scanner.matches[0]['term']
        end

        def test_scan_excludes_markdown_links
          File.write('03-test.md', <<~MD)
            # Test

            [リンクテキスト](https://example.com)はスキップされる。
            [索引語]は検出される。
          MD

          @scanner.scan_and_tag_file!('03-test.md')

          assert_equal 1, @scanner.matches.size
          assert_equal '索引語', @scanner.matches[0]['term']
        end

        def test_scan_excludes_footnote_references
          File.write('04-test.md', <<~MD)
            # Test

            脚注参照[^1]はスキップされる。
            [有効な用語]は検出される。

            [^1]: 脚注の内容
          MD

          @scanner.scan_and_tag_file!('04-test.md')

          term_names = @scanner.matches.map { it['term'] }
          refute_includes term_names, '^1'
          assert_includes term_names, '有効な用語'
        end

        def test_scan_excludes_inline_footnote_bodies
          # `^` はブラケットの外側にあるため、参照脚注 [^1] を落とす条件では
          # 除外できない。脚注本文が索引語として登録されるのを防ぐ
          # （inline-footnote-index-collision-spec.md §3.2）
          File.write('06-test.md', <<~MD)
            # Test

            本文です^[この 49 ページというずれです]。
            [有効な用語]は検出される。
          MD

          @scanner.scan_and_tag_file!('06-test.md')

          term_names = @scanner.matches.map { it['term'] }
          refute_includes term_names, 'この 49 ページというずれです'
          assert_includes term_names, '有効な用語'
        end

        def test_scan_leaves_inline_footnote_markup_untouched
          File.write('07-test.md', "# Test\n\n本文です^[短い補足]。\n")

          @scanner.scan_and_tag_file!('07-test.md')

          assert_includes File.read('07-test.md'), '^[短い補足]',
                          'インライン脚注の記法がタグ付けで壊されてはならない'
        end

        def test_scan_tags_first_occurrence_with_dfn
          File.write('05-test.md', <<~MD)
            # Test

            [Ruby]は初出です。
            [Ruby]は2回目です。
          MD

          @scanner.scan_and_tag_file!('05-test.md')

          assert_equal 2, @scanner.matches.size
          assert_equal 'dfn', @scanner.matches[0]['tag_type']
          assert_equal 'span', @scanner.matches[1]['tag_type']
        end

        def test_scan_excludes_code_blocks
          File.write('06-test.md', <<~MD)
            # Test

            ```ruby
            [コードブロック内]は除外される
            ```

            [本文の用語]は検出される。
          MD

          @scanner.scan_and_tag_file!('06-test.md')

          term_names = @scanner.matches.map { it['term'] }
          refute_includes term_names, 'コードブロック内'
          assert_includes term_names, '本文の用語'
        end

        # インラインコード `[!]` 内の [...] は明示マーカー [用語] と誤認せずリテラル表示する。
        # コメント強調マーカー [!] を説明する地の文（`[!]` マーカー…）が索引語化される回帰を防ぐ。
        def test_scan_skips_index_marker_inside_inline_code
          File.write('14-inline.md', <<~MD)
            # Test

            コメントに `[!]` マーカーを書くと強調されます。
            バックティックの外の [本文用語] は検出される。
          MD

          @scanner.scan_and_tag_file!('14-inline.md')

          term_names = @scanner.matches.map { it['term'] }
          refute_includes term_names, '!', 'インラインコード内の [!] は索引語化しない'
          assert_includes term_names, '本文用語'

          tagged = File.read('14-inline.md')
          assert_includes tagged, '`[!]`', 'インラインコードの内容は保持される'
        end

        # 角かっこのキー（〘[〙・〘]〙）を一行に並べても、間の `[〙・〘]` を索引の語にしない（改善案 #133）。
        # 語にすると <dfn> に置き換わり、二つのキーの字が消える
        def test_scan_skips_brackets_inside_keycaps
          File.write('15-keycap.md', <<~MD)
            # Test

            〘⌘〙 + 〘[〙・〘]〙 で字下げを変える。[本文用語] は検出される。
          MD

          @scanner.scan_and_tag_file!('15-keycap.md')

          term_names = @scanner.matches.map { it['term'] }
          assert_equal ['本文用語'], term_names
          assert_includes File.read('15-keycap.md'), '〘⌘〙 + 〘[〙・〘]〙', 'キーの記法は残る'
        end

        # 実行結果の囲み（:::{.output}）の中の [arm64-darwin27] は印ではない（改善案 #136）。
        # 印にすると角かっこが消え、索引にも載る。囲みの外の印は今までどおり拾う
        def test_scan_skips_index_markup_inside_output_block
          File.write('16-output.md', <<~MD)
            # Test

            :::{.output}
            ruby 4.0.9 +PRISM [arm64-darwin27]
            :::

            [本文用語] は検出される。
          MD

          @scanner.scan_and_tag_file!('16-output.md')

          assert_equal ['本文用語'], @scanner.matches.map { it['term'] }
          assert_includes File.read('16-output.md'), '+PRISM [arm64-darwin27]', '角かっこは残る'
        end

        # ````（4連）で ``` を入れ子にしたコード例の中の [!] は索引語化しない。
        # フェンス長を見ないと内側 ``` で閉じたと誤判定し、コード本文を地の文として
        # 索引スキャンしてしまう（コメント強調 [!] が誤索引化される）回帰を防ぐ。
        def test_scan_excludes_nested_quadruple_backtick_fence
          File.write('15-fence.md', <<~MD)
            # Test

            ````markdown
            ```ruby
            puts "x"   # [!] この行が強調される
            ```
            ````

            フェンスの外の [本文用語] は検出される。
          MD

          @scanner.scan_and_tag_file!('15-fence.md')

          term_names = @scanner.matches.map { it['term'] }
          refute_includes term_names, '!', '4連フェンス内の [!] は索引語化しない'
          assert_includes term_names, '本文用語'

          tagged = File.read('15-fence.md')
          assert_includes tagged, '# [!] この行が強調される', 'コード例の内容は保持される'
        end

        # --- phase: N 連バッククォート対の保護（Masking 正典化・spec §4） ---

        # ``foo`bar`` のように N 連バッククォートで囲んだコードは、内側に単独の
        # バッククォートを持てる。独自パターン /`[^`]+`/ は単一対しか見ないため
        # 前半 `foo` だけを保護し、残った [用語] が索引語化されていた。
        # 解釈を Masking::INLINE_CODE_SPAN へ寄せた回帰検査（T1）。
        def test_scan_skips_index_marker_inside_nested_backtick_code
          File.write('16-nested-code.md', <<~MD)
            # Test

            説明: ``foo`bar[用語]`` と書きます。
            バックティックの外の [本文用語] は検出される。
          MD

          @scanner.scan_and_tag_file!('16-nested-code.md')

          term_names = @scanner.matches.map { it['term'] }
          refute_includes term_names, '用語', 'N 連バッククォート対の内側は索引語化しない'
          assert_includes term_names, '本文用語'

          tagged = File.read('16-nested-code.md')
          assert_includes tagged, '``foo`bar[用語]``', 'インラインコードの内容は逐語で保持される'
        end

        # T2: 単一バッククォート対（従来から通っていた形）の回帰防止。
        def test_scan_skips_index_marker_inside_single_backtick_code
          File.write('17-single-code.md', "# Test\n\n説明: `[用語]` です。\n")

          @scanner.scan_and_tag_file!('17-single-code.md')

          refute_includes @scanner.matches.map { it['term'] }, '用語'
        end

        # T3: 保護しすぎていないこと（地の文の [用語] は従来どおり拾う）。
        def test_scan_detects_index_marker_outside_code
          File.write('18-plain.md', "# Test\n\n説明: [用語] です。\n")

          @scanner.scan_and_tag_file!('18-plain.md')

          assert_includes @scanner.matches.map { it['term'] }, '用語'
        end

        # T4: 辞書由来の自動タグ付け経路（apply_auto_indexing →
        # protect_untouchable_regions!）も同じ弱いパターンを持っていた。
        # process_line だけを直しても落ちるので、2 箇所目の検証として要る。
        def test_auto_indexing_skips_term_inside_nested_backtick_code
          config_content = <<~YAML
            terms:
              - term: Markdown
                yomi: まーくだうん
                pattern: "/Markdown/"
                flags: i
          YAML
          File.write('config/index_glossary_terms.yml', config_content)

          scanner = IndexMatchScanner.new
          File.write('19-auto.md', "コード例 ``a`b Markdown`` と地の文の Markdown。\n")

          scanner.scan_and_tag_file!('19-auto.md')

          tagged = File.read('19-auto.md')
          assert_equal 1, tagged.scan(/class="index-term"/).size,
                       'コード内の Markdown にはタグを付けず、地の文の 1 件だけタグ付けする'
          assert_includes tagged, '``a`b Markdown``', 'インラインコードの内容は逐語で保持される'
        end

        # T5: 用語集のみ（flags: g）の †リンク経路も同じ保護を通る。
        def test_glossary_only_linking_skips_term_inside_nested_backtick_code
          config_content = <<~YAML
            terms:
              - term: WWW
                yomi: WWW
                flags: g
          YAML
          File.write('config/index_glossary_terms.yml', config_content)

          scanner = IndexMatchScanner.new
          File.write('20-gls.md', "コード例 ``a`b WWW`` は特別です。\n")

          scanner.scan_and_tag_file!('20-gls.md')

          tagged = File.read('20-gls.md')
          refute_match(/glossary-link/, tagged, 'コード内の用語集語には †リンクを付けない')
          assert_includes tagged, '``a`b WWW``', 'インラインコードの内容は逐語で保持される'
        end

        # URL に括弧を含むリンク（Wikimedia の `…_(2008).jpg`）も、リンクの文字に用語を当てない。
        # 当てると <a>†</a> がリンクの中に入れ子になり、紙面に `[…](…)` が漏れる
        def test_should_not_tag_term_inside_link_with_parentheses_in_url
          write_glossary_term('Wikimedia', yomi: 'うぃきめでぃあ')
          File.write('22-link.md', "肖像：[Wikimedia Commons](https://commons.wikimedia.org/wiki/File:K_(2008).jpg)。\n")

          IndexMatchScanner.new.scan_and_tag_file!('22-link.md')

          tagged = File.read('22-link.md')
          assert_includes tagged, '[Wikimedia Commons](https://commons.wikimedia.org/wiki/File:K_(2008).jpg)'
          refute_match(/index-term|glossary-link/, tagged)
        end

        # 章参照は前処理で <a class="cross-ref-link"> になってから索引付けに来る。その中の語に
        # †の <a> を付けると入れ子になり、外側のリンクが途中で閉じられて、ページ番号が
        # 章題の途中に出る。リンクの文字には当てず、† はリンクの外の次の出現へ回す
        def test_should_not_tag_term_inside_html_link_element
          write_glossary_term('Markdown', yomi: 'Markdown')
          File.write('92-ref.md', <<~MD)
            基本は<a href="21-markdown-tutorial.html#ch-markdown-tutorial" class="cross-ref-link pageref">第5章「Markdown 執筆チュートリアル」</a>で説明します。

            Markdown の書き方です。
          MD

          IndexMatchScanner.new.scan_and_tag_file!('92-ref.md')

          tagged = File.read('92-ref.md')
          assert_includes tagged, 'class="cross-ref-link pageref">第5章「Markdown 執筆チュートリアル」</a>',
                          'リンクの文字はそのまま残る'
          assert_match(%r{<dfn[^>]*>Markdown</dfn><a [^>]*class="glossary-link"[^>]*><sup>#{Common::GLOSSARY_GLUE}†</sup></a> の書き方}, tagged,
                       '†はリンクの外の出現に付く')
        end

        # 見出しの語には † を付けず、すぐ下の本文の出現へ回す。見出しに付けると、† の分だけ
        # 見出しが 2 行に折れることがある。索引タグは見出しにも付ける（索引のページ番号は残す）
        def test_should_move_glossary_link_from_heading_to_next_body_occurrence
          write_glossary_term('Kindle', yomi: 'Kindle')
          File.write('92-heading.md', <<~MD)
            # 章題

            ## Kindle での見え方

            Kindle では、数式をテキストにします。
          MD

          IndexMatchScanner.new.scan_and_tag_file!('92-heading.md')

          tagged = File.read('92-heading.md')
          heading = tagged.lines.find { it.start_with?('## ') }
          assert_match(/class="index-term"[^>]*>Kindle</, heading, '見出しの語も索引に載る')
          refute_match(/glossary-link/, heading, '見出しには † を付けない')
          assert_match(%r{>Kindle</span><a [^>]*class="glossary-link"[^>]*><sup>#{Common::GLOSSARY_GLUE}†</sup></a> では}, tagged,
                       '† は本文の最初の出現に付く')
          assert_equal 1, tagged.scan(/class="glossary-link"/).size
        end

        # 短い語が長い語の一部を先に食うと、長いほうは二度と一致しない
        # （実測: <dfn>マスター</dfn>画像 と組まれ、用語集の「マスター画像」に
        # 本文リンクが 1 件も付かなかった）。辞書は読み順に並ぶため順序では守れない
        def test_longer_term_wins_over_its_prefix
          File.write('config/index_glossary_terms.yml', <<~YAML)
            terms:
              - term: マスター
                yomi: ますたー
                flags: i
              - term: マスター画像
                yomi: ますたーがぞう
                flags: ig
          YAML
          File.write('21-longest.md', "マスター画像を配置します。\n")

          IndexMatchScanner.new.scan_and_tag_file!('21-longest.md')

          tagged = File.read('21-longest.md')
          assert_match(%r{<dfn[^>]*>マスター画像</dfn>}, tagged, '長いほうの用語がまるごとタグ付けされる')
          assert_equal 1, tagged.scan(/class="index-term"/).size, '前半だけを別の用語として二重に拾わない'
          assert_match(/glossary-link/, tagged, '用語集の語なので †リンクが付く')
        end

        # † は章ごとの初出だけに付ける（build-mode-parity-spec.md §4.1）。
        # 全出現に付けると技術書の慣習として過剰で、単章ビルドとの一致も妨げる。
        # 索引タグ（index-term）のほうは全出現に付き続ける——索引のページ番号は
        # 出現ごとに要るためで、† とは目的が違う
        def test_glossary_link_marks_only_first_occurrence_in_chapter
          write_glossary_term('Ruby')
          File.write('31-first.md', <<~MD)
            # 章題

            [Ruby]は楽しい言語です。

            [Ruby]の話をもう一度します。

            さらに [Ruby] について。
          MD

          IndexMatchScanner.new.scan_and_tag_file!('31-first.md')

          tagged = File.read('31-first.md')
          assert_equal 1, tagged.scan(/class="glossary-link"/).size, '†は章の初出だけに付く'
          assert_equal 3, tagged.scan(/class="index-term"/).size, '索引タグは全出現に付き続ける'
        end

        # 「書籍全体の初出」ではなく「章ごとの初出」であること。
        # 全体の初出にすると、単章ビルドではその章が第 1 章でなくても † が付いてしまい、
        # プレビューと本番が食い違う
        def test_glossary_link_reappears_in_the_next_chapter
          write_glossary_term('Ruby')
          File.write('31-first.md', "[Ruby]の話。\n")
          File.write('32-second.md', "別の章での [Ruby] の話。\n")

          scanner = IndexMatchScanner.new
          scanner.scan_and_tag_file!('31-first.md')
          scanner.scan_and_tag_file!('32-second.md')

          assert_equal 1, File.read('31-first.md').scan(/class="glossary-link"/).size
          assert_equal 1, File.read('32-second.md').scan(/class="glossary-link"/).size,
                       '章が変われば、その章の初出に †が付く'
        end

        # 長いほうを優先しても、その語が単独で出てくる箇所は従来どおり拾う
        def test_prefix_term_still_matches_on_its_own
          File.write('config/index_glossary_terms.yml', <<~YAML)
            terms:
              - term: マスター
                yomi: ますたー
                flags: i
              - term: マスター画像
                yomi: ますたーがぞう
                flags: i
          YAML
          File.write('22-both.md', "マスター画像とマスターは別物です。\n")

          IndexMatchScanner.new.scan_and_tag_file!('22-both.md')

          tagged = File.read('22-both.md')
          assert_match(%r{<dfn[^>]*>マスター画像</dfn>}, tagged)
          assert_match(%r{<dfn[^>]*>マスター</dfn>は}, tagged, '単独の「マスター」は従来どおり拾う')
        end

        def test_scan_handles_special_characters
          File.write('07-test.md', <<~MD)
            # Test

            [!]は否定演算子です。
            [&&]は論理積演算子です。
            [||]は論理和演算子です。
            [404]はエラーコードです。
          MD

          @scanner.scan_and_tag_file!('07-test.md')

          term_names = @scanner.matches.map { it['term'] }
          assert_includes term_names, '!'
          assert_includes term_names, '&&'
          assert_includes term_names, '||'
          assert_includes term_names, '404'
        end

        def test_scan_handles_html_like_terms
          File.write('08-test.md', <<~MD)
            # Test

            [<h1>]は見出しタグです。
            [</h1>]は閉じタグです。
            [!DOCTYPE]はHTML宣言です。
          MD

          @scanner.scan_and_tag_file!('08-test.md')

          term_names = @scanner.matches.map { it['term'] }
          assert_includes term_names, '<h1>'
          assert_includes term_names, '</h1>'
          assert_includes term_names, '!DOCTYPE'
        end

        # --- phase: 主要参照（index-main-reference-spec.md R1・R4） ---

        def write_dictionary(main:)
          entry = { 'term' => '用語集', 'yomi' => 'ようごしゅう', 'flags' => 'i', 'pattern' => '/用語集/' }
          entry['main'] = main if main
          File.write('config/index_glossary_terms.yml', { 'terms' => [entry] }.to_yaml)
        end

        # 主要参照＝辞書 main: が指す章での初出。章の頭に着地させたいので、
        # 章内で最初の 1 箇所だけを立てる。
        def test_main_reference_marks_first_occurrence_in_the_designated_chapter
          write_dictionary(main: '33-b')
          File.write('11-a.md', "先に触れる [用語集] です。\n")
          File.write('33-b.md', "ここで [用語集] を説明します。二度目の [用語集] もあります。\n")

          scanner = IndexMatchScanner.new
          scanner.scan_and_tag_file!('11-a.md')
          scanner.scan_and_tag_file!('33-b.md')

          assert_equal [false, true, false], scanner.matches.map { it['is_main'] }
        end

        def test_no_main_reference_when_unspecified
          write_dictionary(main: nil)
          File.write('33-b.md', "ここで [用語集] を説明します。\n")

          scanner = IndexMatchScanner.new
          scanner.scan_and_tag_file!('33-b.md')

          assert_equal [false], scanner.matches.map { it['is_main'] }
        end

        # 複数章を指定できる（腰を据えた説明が 2 箇所にある本のため）
        def test_main_reference_accepts_multiple_chapters
          write_dictionary(main: %w[11-a 33-b])
          File.write('11-a.md', "[用語集] の話。\n")
          File.write('33-b.md', "[用語集] の話。\n")

          scanner = IndexMatchScanner.new
          scanner.scan_and_tag_file!('11-a.md')
          scanner.scan_and_tag_file!('33-b.md')

          assert_equal [true, true], scanner.matches.map { it['is_main'] }
        end

        def test_main_reference_ignores_unrelated_chapters
          write_dictionary(main: '99-missing')
          File.write('33-b.md', "[用語集] の話。\n")

          scanner = IndexMatchScanner.new
          scanner.scan_and_tag_file!('33-b.md')

          assert_equal [false], scanner.matches.map { it['is_main'] }
        end

        # --- phase: 節へ降ろす（index-main-reference-section-spec.md R1） ---

        # 章題は「章の名前」であって、その語を腰を据えて説明している箇所ではない。
        # ここを指すと索引が章扉のページを太字にしてしまう。
        def test_chapter_title_is_never_the_main_reference
          write_dictionary(main: '33-b')
          File.write('33-b.md', <<~MD)
            # [用語集] 機能

            ## [用語集] とは

            本文で [用語集] に触れます。
          MD

          scanner = IndexMatchScanner.new
          scanner.scan_and_tag_file!('33-b.md')

          assert_equal [false, true, false], scanner.matches.map { it['is_main'] },
                       '節見出しが主要参照になる'
        end

        # 節見出しに語があれば、本文の初出より優先する
        def test_section_heading_wins_over_earlier_prose
          write_dictionary(main: '33-b')
          File.write('33-b.md', <<~MD)
            # ある章

            前置きで [用語集] に触れます。

            ### [用語集] の作り方

            詳しい説明。
          MD

          scanner = IndexMatchScanner.new
          scanner.scan_and_tag_file!('33-b.md')

          assert_equal [false, true], scanner.matches.map { it['is_main'] }
        end

        # 見出しに無ければ本文の初出。ただし章題は数えない
        def test_falls_back_to_first_prose_occurrence
          write_dictionary(main: '33-b')
          File.write('33-b.md', <<~MD)
            # [用語集] 機能

            ## 概要

            本文で [用語集] を説明します。二度目の [用語集]。
          MD

          scanner = IndexMatchScanner.new
          scanner.scan_and_tag_file!('33-b.md')

          assert_equal [false, true, false], scanner.matches.map { it['is_main'] }
        end

        # 章題にしか出ない語は、その章題を指すほかない
        def test_chapter_title_is_used_when_nothing_else_matches
          write_dictionary(main: '33-b')
          File.write('33-b.md', "# [用語集] 機能\n\n本文には出てきません。\n")

          scanner = IndexMatchScanner.new
          scanner.scan_and_tag_file!('33-b.md')

          assert_equal [true], scanner.matches.map { it['is_main'] }
        end

        # h4 以下も節見出しとして扱う（実測で h4 は 56 個ある）
        def test_deep_headings_count_as_sections
          write_dictionary(main: '33-b')
          File.write('33-b.md', <<~MD)
            # ある章

            前置きで [用語集] に触れます。

            #### [用語集] の詳細
          MD

          scanner = IndexMatchScanner.new
          scanner.scan_and_tag_file!('33-b.md')

          assert_equal [false, true], scanner.matches.map { it['is_main'] }
        end

        # --- phase: 節指定（index-main-reference-section-spec.md R2〜R4） ---

        SECTIONED = <<~MD
          # ある章

          前置きで [用語集] に触れます。

          ## [用語集] とは

          説明。

          ## 使い方

          ここでも [用語集] を使います。
        MD

        def scan_sectioned(main:)
          write_dictionary(main:)
          File.write('33-b.md', SECTIONED)
          scanner = IndexMatchScanner.new
          out, err = capture_io { scanner.scan_and_tag_file!('33-b.md') }
          [scanner.matches.map { it['is_main'] }, out + err]
        end

        # 節を名指しすれば、そこが主要参照になる
        def test_section_designation_lands_inside_the_named_section
          flags, = scan_sectioned(main: '33-b#使い方')

          assert_equal [false, false, true], flags, '「使い方」節の中の出現が立つ'
        end

        def test_section_designation_can_point_at_the_heading_itself
          flags, = scan_sectioned(main: '33-b#用語集 とは')

          assert_equal [false, true, false], flags
        end

        # 語を含まない見出しでも指せる（手動指定は文言の一致だけを見る）
        def test_section_designation_works_for_headings_without_the_term
          flags, = scan_sectioned(main: '33-b#使い方')

          assert_equal 1, flags.count(true)
        end

        # 見出しは推敲で変わる。壊れた指定を黙って無視しない
        def test_missing_section_warns_and_falls_back_to_the_chapter
          flags, output = scan_sectioned(main: '33-b#存在しない節')

          assert_match(/見出しが見つかりません/, output)
          assert_match(/33-b#存在しない節/, output)
          assert_match(/章だけの指定/, output, '直し方を添える')
          assert_equal 1, flags.count(true), '組版は止めず章単位へ落とす'
        end

        def test_missing_section_suggests_a_near_heading
          write_dictionary(main: '33-b#使いかた')
          File.write('33-b.md', SECTIONED)
          out, err = capture_io { IndexMatchScanner.new.scan_and_tag_file!('33-b.md') }

          assert_match(/近いもの: .*使い方/, out + err)
        end

        # 最初の 1 件を黙って採らない——意図と違えば索引が静かに間違った場所を指す
        def test_ambiguous_section_warns_with_candidates
          write_dictionary(main: '33-b#使い方')
          File.write('33-b.md', <<~MD)
            # ある章

            ## 第一部

            ### 使い方

            [用語集] の話。

            ## 第二部

            ### 使い方

            [用語集] の話。
          MD

          out, err = capture_io { IndexMatchScanner.new.scan_and_tag_file!('33-b.md') }

          assert_match(/2 箇所あります/, out + err)
          assert_match(/第一部#使い方/, out + err, '親を添えた形で候補を示す')
          assert_match(/第二部#使い方/, out + err)
        end

        # 章ごとに 1 箇所だけ。節見出しが 2 つあっても最初だけ立てる
        def test_only_one_main_reference_per_chapter
          write_dictionary(main: '33-b')
          File.write('33-b.md', <<~MD)
            ## [用語集] とは

            ## [用語集] の作り方
          MD

          scanner = IndexMatchScanner.new
          scanner.scan_and_tag_file!('33-b.md')

          assert_equal [true, false], scanner.matches.map { it['is_main'] }
        end

        # --- phase: read_only mode tests ---

        def test_scan_read_only_does_not_modify_file
          original_content = "[Ruby]は素晴らしい。\n"
          File.write('contents/09-test.md', original_content)

          @scanner.scan_and_tag_file!('contents/09-test.md', read_only: true)

          assert_equal original_content, File.read('contents/09-test.md')
          assert_equal 1, @scanner.matches.size
        end

        def test_scan_non_read_only_modifies_file
          File.write('10-test.md', "[Ruby]は素晴らしい。\n")

          @scanner.scan_and_tag_file!('10-test.md', read_only: false)

          content = File.read('10-test.md')
          assert_includes content, '<dfn'
          assert_includes content, 'class="index-term"'
        end

        # --- phase: scan_all_chapters! tests ---

        def test_scan_all_chapters_saves_matches
          # 前処理済み中間 .md はワークスペースの html/ に置かれる（P4 §3.4-1）
          FileUtils.mkdir_p(Common::BUILD_HTML_DIR)
          File.write(File.join(Common::BUILD_HTML_DIR, '11-a.md'), "[用語A]を説明。\n")
          File.write(File.join(Common::BUILD_HTML_DIR, '12-b.md'), "[用語B]を説明。\n")

          @scanner.scan_all_chapters!(%w[11-a 12-b])

          assert File.exist?(Common::INDEX_MATCHES_FILE)
          data = YAML.load_file(Common::INDEX_MATCHES_FILE)
          assert_equal 2, data['total_matches']
        end

        # --- phase: auto indexing with config tests ---

        def test_scan_applies_config_terms
          config_content = <<~YAML
            terms:
              - term: Ruby
                yomi: るびー
                pattern: "/Ruby/"
                flags: i
          YAML
          File.write('config/index_glossary_terms.yml', config_content)

          # 新しいスキャナを作成（configを読み込むため）
          scanner = IndexMatchScanner.new
          File.write('13-test.md', "Rubyは素晴らしい言語です。\n")

          scanner.scan_and_tag_file!('13-test.md')

          assert scanner.matches.any? { it['term'] == 'Ruby' }
        end

        # --- phase: manual markup + ig flags (no double tagging) ---

        def test_manual_markup_with_ig_flag_no_double_tagging
          # 天衣無縫 が flags: ig で登録されている場合
          config_content = <<~YAML
            terms:
              - term: 天衣無縫
                yomi: てんいむほう
                flags: ig
          YAML
          File.write('config/index_glossary_terms.yml', config_content)

          scanner = IndexMatchScanner.new
          File.write('01-life.md', "「[天衣無縫]」は素晴らしい。\n")

          scanner.scan_and_tag_file!('01-life.md')

          tagged = File.read('01-life.md')
          # HTML タグが属性内で二重展開されていないこと
          refute_match(/class="index-term".*class="index-term"/, tagged)
          # glossary-link のhref属性内にindex-termタグが混入していないこと
          refute_match(/href="[^"]*class="index-term"/, tagged)
          # 天衣無縫 の索引タグが1回だけ存在すること
          assert_equal 1, tagged.scan(/class="index-term"/).size
        end

        # --- phase: 保護トークンの入れ子復元（html_token 露出回帰） ---

        # 退避トークンが最終出力に残っていないことを検査する。
        # 旧実装の `[[HTML_TOKEN_n]]` 形式と現行の NUL 区切り形式の両方を見る
        # （形式が変わってもこの回帰検査が空振りしないように）。
        def refute_leftover_token(text, message)
          refute_match(/\[\[(?:HTML|IDX|RUBY|CODE|GLS_HTML|GLS_RUBY|GLS_CODE)_\d+\]\]/, text, message)
          refute_includes text, IndexMatchScanner::LineMask::SENTINEL, message
        end

        # インラインコード内に HTML タグ様の文字列（例: `vs build <章名>`）があると、
        # 保護トークンが入れ子（CODE が HTML を内包）になる。復元を挿入順（FIFO）で行うと
        # `[[HTML_TOKEN_n]]` が最終出力へ残留する（KNOWN_ISSUES の html_token 問題）。
        # 逆順（LIFO）復元で残留しないこと・コード内容が保持されることを検証する。
        def test_inline_code_with_html_like_tag_leaves_no_token
          config_content = <<~YAML
            terms:
              - term: ビルド
                yomi: びるど
                flags: i
          YAML
          File.write('config/index_glossary_terms.yml', config_content)

          scanner = IndexMatchScanner.new
          File.write('11-workflow.md', "| | `vs build <章名>` | 章単位で素早く確認 |\n")

          scanner.scan_and_tag_file!('11-workflow.md')

          tagged = File.read('11-workflow.md')
          refute_leftover_token(tagged, '保護トークンが最終出力に残留してはならない')
          assert_includes tagged, '`vs build <章名>`', 'インラインコードの内容が保持されること'
        end

        # 用語集のみ（flags: g）の経路も同じ入れ子復元バグを持つため回帰検証する。
        def test_glossary_only_inline_code_with_html_like_tag_leaves_no_token
          config_content = <<~YAML
            terms:
              - term: WWW
                yomi: WWW
                flags: g
          YAML
          File.write('config/index_glossary_terms.yml', config_content)

          scanner = IndexMatchScanner.new
          File.write('08-web.md', "WWW の例は `<a href=\"x\">` のように書く。\n")

          scanner.scan_and_tag_file!('08-web.md')

          tagged = File.read('08-web.md')
          refute_leftover_token(tagged, '用語集のみ経路でも保護トークンが残留してはならない')
          assert_includes tagged, '`<a href="x">`', 'インラインコードの内容が保持されること'
        end

        # --- phase: 退避内容の逐語復元（バックスラッシュ破損回帰） ---

        # 退避した内容を `gsub!(token, original)` で戻すと、置換文字列中の `\`` が
        # 「マッチ前の文字列」参照として解釈され、行頭が重複して混入する（実害あり・
        # 2026-07-26 に原稿 3 章で発生していた）。`\` を含むインラインコードでも
        # 原文が逐語で戻ることを検証する。
        def test_inline_code_containing_backslash_is_restored_verbatim
          config_content = <<~YAML
            terms:
              - term: エスケープ
                yomi: えすけーぷ
                flags: i
          YAML
          File.write('config/index_glossary_terms.yml', config_content)

          scanner = IndexMatchScanner.new
          line = "記号は `\\*` のように `\\` を前置してエスケープします。\n"
          File.write('21-markdown.md', line)

          scanner.scan_and_tag_file!('21-markdown.md')

          tagged = File.read('21-markdown.md')
          assert_includes tagged, '`\\*`', 'バックスラッシュを含むインラインコードが保持されること'
          assert_includes tagged, '`\\`', '単独のバックスラッシュのインラインコードが保持されること'
          assert_equal 1, tagged.scan('記号は').size, '行頭が重複して混入してはならない'
          assert_includes tagged, 'class="index-term"', '用語のタグ付け自体は行われること'
        end

        # --- phase: 生成タグの遮蔽（保護を 1 回化しても等価であること） ---

        # 生成した索引タグには class="index-term" のような英字が含まれるため、
        # 後続の用語（例: index）がタグの属性内へ食い込みうる。退避を用語ごとに
        # やり直す旧方式と、生成タグを即退避する現行方式は、この遮蔽において等価。
        def test_generated_tag_is_not_matched_by_later_terms
          config_content = <<~YAML
            terms:
              - term: Ruby
                yomi: るびー
                flags: i
              - term: index
                yomi: いんでっくす
                flags: i
          YAML
          File.write('config/index_glossary_terms.yml', config_content)

          scanner = IndexMatchScanner.new
          File.write('31-terms.md', "Ruby の index を作ります。\n")

          scanner.scan_and_tag_file!('31-terms.md')

          tagged = File.read('31-terms.md')
          # Ruby と index の 2 語ぶんだけタグが付く（生成タグの属性内に増殖しない）
          assert_equal 2, tagged.scan(/class="index-term"/).size
          refute_match(/class="<(?:span|dfn)/, tagged, '属性内にタグが入り込んではならない')
          refute_match(/data-yomi="[^"]*<(?:span|dfn)/, tagged, '属性内にタグが入り込んではならない')
        end

        # --- phase: contents/ protection ---

        def test_contents_files_are_never_written_to
          File.write('contents/01-test.md', "[Ruby]は素晴らしい。\n")
          original = File.read('contents/01-test.md')

          @scanner.scan_and_tag_file!('contents/01-test.md', read_only: false)

          # read_only: false でも contents/ 内のファイルは書き換えられない
          assert_equal original, File.read('contents/01-test.md')
        end

        # --- phase: glossary-only backlink ---

        def test_glossary_only_term_gets_backlink
          config_content = <<~YAML
            terms:
              - term: WWW
                yomi: WWW
                flags: g
          YAML
          File.write('config/index_glossary_terms.yml', config_content)

          scanner = IndexMatchScanner.new
          File.write('08-web.md', "WWWは世界中に広がっている。\n")

          scanner.scan_and_tag_file!('08-web.md')

          tagged = File.read('08-web.md')
          # 用語集リンク（†）が追加されていること
          assert_match(/glossary-link/, tagged)
          # 索引タグは追加されないこと（flags: g のみ）
          refute_match(/class="index-term"/, tagged)
        end

        # --- phase: 辞書は読み取り専用（R1）・バックリンクは中間 YAML へ（R2） ---

        # R1: スキャンは config/index_glossary_terms.yml を一切書き換えない
        def test_scan_all_chapters_does_not_modify_dictionary
          config_content = <<~YAML
            terms:
              - term: WWW
                yomi: WWW
                flags: g
          YAML
          File.write('config/index_glossary_terms.yml', config_content)

          scanner = IndexMatchScanner.new
          FileUtils.mkdir_p(Common::BUILD_HTML_DIR)
          File.write(File.join(Common::BUILD_HTML_DIR, '08-web.md'), "WWWは世界中に広がっている。\n")

          scanner.scan_all_chapters!(['08-web'])

          assert_equal config_content, File.read('config/index_glossary_terms.yml'),
                       'ビルドスキャンで辞書が汚れてはならない（git クリーン保証）'
        end

        # R2: 用語集バックリンクは辞書ではなく中間 YAML（_index_matches.yml）へ書かれる
        def test_scan_all_chapters_saves_glossary_backlinks_to_matches_file
          config_content = <<~YAML
            terms:
              - term: WWW
                yomi: WWW
                flags: g
          YAML
          File.write('config/index_glossary_terms.yml', config_content)

          scanner = IndexMatchScanner.new
          FileUtils.mkdir_p(Common::BUILD_HTML_DIR)
          File.write(File.join(Common::BUILD_HTML_DIR, '08-web.md'), "WWWは世界中に広がっている。\n")

          scanner.scan_all_chapters!(['08-web'])

          data = YAML.load_file(Common::INDEX_MATCHES_FILE)
          backlinks = data['glossary_backlinks']
          assert backlinks.key?('WWW'), 'バックリンクが中間 YAML に保存されること'
          assert_equal '08-web', backlinks['WWW'].first['chapter']
          assert backlinks['WWW'].first['anchor_id'].start_with?('gls-src-08-web-')
        end

        # --- phase: find_chapter_file tests ---

        def test_find_chapter_file_prefers_workspace_by_default
          # 前処理済み（ワークスペース html/）を優先する（P4 §3.4-1）
          workspace_md = File.join(Common::BUILD_HTML_DIR, 'chapter.md')
          FileUtils.mkdir_p(Common::BUILD_HTML_DIR)
          File.write(workspace_md, 'workspace content')
          File.write('contents/chapter.md', 'contents content')

          result = @scanner.find_chapter_file('chapter', prefer_contents: false)

          assert_equal workspace_md, result
        end

        def test_find_chapter_file_prefers_contents_when_specified
          FileUtils.mkdir_p(Common::BUILD_HTML_DIR)
          File.write(File.join(Common::BUILD_HTML_DIR, 'chapter.md'), 'workspace content')
          File.write('contents/chapter.md', 'contents content')

          result = @scanner.find_chapter_file('chapter', prefer_contents: true)

          assert_equal 'contents/chapter.md', result
        end

        def test_find_chapter_file_returns_nil_when_missing
          result = @scanner.find_chapter_file('nonexistent')

          assert_nil result
        end

        # --- phase: HTML 化されたインラインコードの保護 ---
        # （index-html-code-protection-spec.md）
        #
        # 索引スキャンは表やコンテナが生 HTML へ変換された**後**に走る。バッククォートは
        # 残っていないので、backtick 前提の保護だけでは <code> の中の記法見本が
        # 裸のマークアップに見える。実際、早見表のセルに書いた `[用語|読み]` が
        # 用語「用語」・読み「読み」として索引に載り、紙面の「その他」に現れていた。

        # HC-01: <code> の中の索引記法を手動登録の語として扱わない
        def test_scan_ignores_index_markup_inside_html_code
          File.write('hc01.md', <<~MD)
            # Test

            <td><code>[用語|読み]</code>（読みは省略可）</td>
          MD

          @scanner.scan_and_tag_file!('hc01.md')

          refute_includes @scanner.matches.map { it['term'] }, '用語'
        end

        # HC-02 / HC-03: <code> の中の辞書語は当てず、外の同じ語は従来どおり当てる
        def test_dictionary_terms_are_tagged_outside_html_code_only
          scanner = build_scanner([{ 'term' => 'ビルド', 'yomi' => 'びるど', 'flags' => 'i' }])
          File.write('hc02.md', <<~MD)
            # Test

            <p><code>ビルド</code> はここではリテラルです。ビルドの説明は地の文にあります。</p>
          MD

          scanner.scan_and_tag_file!('hc02.md')
          tagged = File.read('hc02.md')

          assert_equal 1, tagged.scan('id="idx-').size,
                       "地の文の 1 件だけがタグ付けされる:\n#{tagged}"
          assert_includes tagged, '<code>ビルド</code>', 'code の中は無傷'
        end

        # HC-04: **要**。非貪欲でないと、1 行に複数ある <code> の間の地の文まで
        # 保護され、索引が静かに減る。
        def test_protection_is_not_greedy_across_multiple_code_elements
          scanner = build_scanner([{ 'term' => 'ビルド', 'yomi' => 'びるど', 'flags' => 'i' }])
          File.write('hc04.md', <<~MD)
            # Test

            <td><code>vs new</code> でビルドし <code>vs open</code> で開く</td>
          MD

          scanner.scan_and_tag_file!('hc04.md')

          assert_includes File.read('hc04.md'), 'index-term', '<code> の間の地の文は保護しない'
        end

        # HC-05: 属性つきも保護する
        def test_protection_covers_code_with_attributes
          File.write('hc05.md', <<~MD)
            # Test

            <code class="language-ruby">[用語|読み]</code>
          MD

          @scanner.scan_and_tag_file!('hc05.md')

          refute_includes @scanner.matches.map { it['term'] }, '用語'
        end

        # HC-06: バッククォート形式の保護が従来どおり効く（回帰）
        def test_backtick_protection_still_works
          File.write('hc06.md', <<~MD)
            # Test

            記法は `[用語|読み]` と書きます。
          MD

          @scanner.scan_and_tag_file!('hc06.md')

          refute_includes @scanner.matches.map { it['term'] }, '用語'
        end

        # --- phase: 出現が属する節（index-sub-reference-selection-spec.md R1）---

        # 語ごとの [section, headed] を出現の順に返す
        def scan_sections(markdown, terms)
          scanner = build_scanner(terms.map { { 'term' => it, 'yomi' => 'よみ', 'flags' => 'i' } })
          scanner.send(:process_content_with_code_block_exclusion, markdown, '11-probe')
          terms.to_h { |term| [term, scanner.index_data[term].map { [it['section'], it['headed']] }] }
        end

        def test_should_mark_occurrences_in_a_section_whose_heading_names_the_term
          result = scan_sections(<<~MD, %w[イベント])
            # 章

            ## ほかの話

            イベントに触れます。

            ### イベントの情報を受け取る

            イベントを説明します。
          MD

          assert_equal [[3, false], [7, true], [7, true]], result['イベント'],
                       '見出しの行の出現はその見出しの節に属し、続く本文も候補になる'
        end

        # 「## イベントで操作に反応する」の下の「### addEventListener で処理を登録する」もイベントの節
        def test_should_mark_occurrences_under_a_parent_h2_that_names_the_term
          result = scan_sections(<<~MD, %w[イベント])
            ## イベントで操作に反応する

            ### 処理を登録する

            イベントを登録します。

            ## 次の話

            ### 細かな話

            イベントにまた触れます。
          MD

          assert_equal [[1, true], [3, true], [9, false]], result['イベント'],
                       '親の ## が語を掲げていれば候補・別の ## の下では候補にならない'
        end

        # 「## 課題33　素数」の下の「### 解説」は、課題 33 という一つのまとまりの続き（R2 改訂）。
        # 副次参照を ## ごとに 1 件にまとめられるよう、語を掲げた ## の行を残す
        def test_should_record_the_h2_line_only_when_the_h2_names_the_term
          scanner = build_scanner([{ 'term' => '素数', 'yomi' => 'そすう', 'flags' => 'i' }])
          scanner.send(:process_content_with_code_block_exclusion, <<~MD, '11-probe')
            ## 課題33　素数

            ### 解説

            素数を数えます。

            ## 次の課題

            ### 素数の表

            素数を並べます。
          MD

          assert_equal [[1, 1], [3, 1], [9, nil], [9, nil]],
                       scanner.index_data['素数'].map { [it['section'], it['h2']] },
                       '## が語を掲げていればその行・### だけが掲げた節では h2 を書かない'
        end

        # 索引のタグ付けは長い語を先に当てる。見出しの判定もそれにそろえる
        def test_should_not_count_a_shorter_term_inside_a_longer_one_in_the_heading
          result = scan_sections(<<~MD, %w[関数 即時関数])
            ### 即時関数を外す

            関数を呼びます。
          MD

          assert_equal [[1, false]], result['関数'], '本文の「関数」は、「即時関数」の見出しの節では候補にならない'
          assert_equal [[1, true]], result['即時関数']
        end

        # 章題に語があっても、章のすべての節が候補になるわけではない
        def test_should_not_count_the_chapter_title
          result = scan_sections(<<~MD, %w[Canvas])
            # Canvas で描く

            Canvas に触れます。

            ## 座標

            Canvas の座標。
          MD

          assert_equal [[0, false], [0, false], [5, false]], result['Canvas'],
                       '章題の行と章の冒頭は「章の冒頭」（0）で、候補にならない'
        end

        def test_should_reset_sections_for_each_chapter
          scanner = build_scanner([{ 'term' => 'URL', 'yomi' => 'ゆーあーるえる', 'flags' => 'i' }])
          scanner.send(:process_content_with_code_block_exclusion, "## URL とは\n\nURL です。\n", '11-a')
          scanner.send(:process_content_with_code_block_exclusion, "URL の話。\n", '12-b')

          assert_equal [[1, true], [1, true], [0, false]], scanner.index_data['URL'].map { [it['section'], it['headed']] }
        end

        # 原稿に `A\*探索` と書いた語にも印を付ける（改善案 #128）。語の名前（ID・用語集）は
        # 辞書と同じ `A*探索` で数え、印の中身は原稿の字面のまま `\` を残す。
        # 落とすと、Markdown が `*` を強調の記号と読む
        def test_auto_indexing_tags_a_term_written_with_an_escaped_symbol
          File.write('config/index_glossary_terms.yml', <<~YAML)
            terms:
              - term: A*探索
                yomi: A*たんさく
                pattern: "/A\\\\*探索/"
                flags: ig
          YAML
          File.write('22-escaped.md', "ここで登場するのがA\\*探索です。A\\*探索は速い。\n")

          IndexMatchScanner.new.scan_and_tag_file!('22-escaped.md')

          tagged = File.read('22-escaped.md')
          id = "idx-#{Digest::SHA1.hexdigest('A*探索')[0, 12]}"
          assert_includes tagged, %(<dfn id="#{id}-1" class="index-term" data-yomi="A*たんさく">A\\*探索</dfn>)
          assert_includes tagged, %(<span id="#{id}-2" class="index-term")
          assert_match(/glossary-link/, tagged, '用語集の語として †リンクが付く')
        end
      end
    end
  end
end
