# frozen_string_literal: true

# ================================================================
# Test: volumes_test.rb
# ================================================================
# テスト対象（multivolume-spec.md）:
#   Build::Volumes と、分冊の目次を読む・書く各所
#   - 目次の見え方: 巻・合本・全巻（§3.4・§4.3・§6.1）
#   - 番号: 章番号は前の巻から続け、chapter_start で始め直す。付録は初めて出た巻で記号を振る（§5）
#   - 引数での巻の指定と、巻の書き方の検査（§3.3・改善案 #126）
#   - vs create / delete / rename が巻の中を書き換える（§7）
#   - 出力ファイル名に巻の id を入れる（§4.6）
#   - 巻に書いた book: の値（書名・ISBN・発行日・表紙）を book.yml に重ねる。ISBN の共有を 🟡（§3.2・§4.7）
#   - vs cover が巻ごとの値で表紙を作る（§4.8）
#   - 本文の章を二つ以上の巻に載せる: 巻ごとの位置の番号・合本には一度だけ（§3.6）
#   - 本全体の前書き・後書き: 合本・最初の巻・最後の巻・全巻目次・目次の書き換え（multivolume-book-matter-spec.md）
#
# 2 巻だけで確かめると「最初の巻でなければ最後の巻」という思い込みが隠れるので、上中下の 3 巻で確かめる（§2）。
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'vivlio_starter/cli/common'
require 'vivlio_starter/cli/loader'

module VivlioStarter
  module CLI
    module Build
      class VolumesTest < Minitest::Test
        CATALOG = <<~YAML
          VOLUMES:
            - name: 上巻
              id: upper
              PREFACE:
                - 00-preface
              CHAPTERS:
                - 入門:
                    - 01-intro
                    - 02-basics
              APPENDICES:
                - 90-how-to-ask

            - name: 中巻
              id: middle
              PREFACE:
                - 10-vol2-intro
              CHAPTERS:
                - 11-apply
                - 12-more
                - 13-deep
              APPENDICES:
                - 90-how-to-ask
                - 91-tools

            - name: 下巻
              id: lower
              chapter_start: 1
              appendix_start: A
              PREFACE:
                - 20-vol3-intro
              CHAPTERS:
                - 21-final
              APPENDICES:
                - 92-links
                - 90-how-to-ask
              POSTFACE:
                - 99-postface
        YAML

        BASENAMES = %w[00-preface 01-intro 02-basics 90-how-to-ask 10-vol2-intro 11-apply 12-more 13-deep
                       91-tools 20-vol3-intro 21-final 92-links 99-postface].freeze

        def teardown
          Volumes.select!(nil)
        end

        # --- 目次の見え方 ---

        def test_should_show_only_the_selected_volume
          with_project do
            Volumes.select!(Volumes.find('middle'))

            assert_equal %w[10-vol2-intro 11-apply 12-more 13-deep 90-how-to-ask 91-tools],
                         CatalogLoader.load_all_basenames
          end
        end

        def test_should_combine_first_preface_all_chapters_and_last_postface
          with_project do
            Volumes.select!(:combined)
            catalog = CatalogLoader.load_catalog

            assert_equal ['00-preface'], catalog['PREFACE'], '2 巻目以降の前書きは合本に載せない'
            assert_equal ['99-postface'], catalog['POSTFACE']
            assert_equal %w[01-intro 02-basics 11-apply 12-more 13-deep 21-final],
                         CatalogLoader.flatten_section(catalog['CHAPTERS'])
            assert_equal %w[90-how-to-ask 91-tools 92-links], catalog['APPENDICES'], '共通の付録は一つにまとめる'
          end
        end

        def test_should_see_every_manuscript_by_default
          with_project do
            kinds = TokenResolver::Resolver.new.resolve.to_h { [it.basename, it.kind] }

            assert_equal BASENAMES.sort, kinds.keys.sort, '既定では全巻の原稿を見る'
            assert_equal :preface, kinds['10-vol2-intro']
            assert_equal :preface, kinds['20-vol3-intro']
          end
        end

        # --- 本全体の前書き・後書き（multivolume-book-matter-spec.md） ---

        BOOK_MATTER_CATALOG = <<~YAML
          PREFACE:
            - 00-about
            - 08-series
          POSTFACE:
            - 99-postface

          VOLUMES:
            - name: 上巻
              id: upper
              PREFACE:
                - 08-series
                - 02-upper
              CHAPTERS:
                - 11-apply
              POSTFACE:
                - 19-to-middle
            - name: 中巻
              id: middle
              PREFACE:
                - 03-middle
              CHAPTERS:
                - 12-more
            - name: 下巻
              id: lower
              PREFACE:
                - 04-lower
              CHAPTERS:
                - 13-deep
              POSTFACE:
                - 29-lower-end
        YAML

        BOOK_MATTER_BASENAMES = %w[00-about 08-series 99-postface 02-upper 11-apply 19-to-middle 03-middle 12-more
                                   04-lower 13-deep 29-lower-end].freeze

        def test_should_put_only_book_matter_into_combined_edition
          with_project(catalog: BOOK_MATTER_CATALOG, basenames: BOOK_MATTER_BASENAMES) do
            assert_empty Guards::VolumeDefinitionCheck.new.validate, '一番上の PREFACE・POSTFACE は止めない'
            Volumes.select!(:combined)
            catalog = CatalogLoader.load_catalog

            assert_equal %w[00-about 08-series], catalog['PREFACE'], '巻の前書きは合本に載せない'
            assert_equal ['99-postface'], catalog['POSTFACE'], '巻の後書きは合本に載せない'
            assert_equal %w[11-apply 12-more 13-deep], catalog['CHAPTERS']
          end
        end

        def test_should_fall_back_to_last_volume_postface_when_only_book_preface_is_written
          catalog = BOOK_MATTER_CATALOG.sub("POSTFACE:\n  - 99-postface\n", '')
          with_project(catalog:, basenames: BOOK_MATTER_BASENAMES) do
            Volumes.select!(:combined)
            combined = CatalogLoader.load_catalog

            assert_equal %w[00-about 08-series], combined['PREFACE']
            assert_equal ['29-lower-end'], combined['POSTFACE'], '前書きと後書きは別々に決める'
          end
        end

        def test_should_put_book_matter_into_first_and_last_volumes
          with_project(catalog: BOOK_MATTER_CATALOG, basenames: BOOK_MATTER_BASENAMES) do
            sections = ->(id) { Volumes.select!(Volumes.find(id)) && CatalogLoader.load_catalog }

            upper = sections.('upper')
            assert_equal %w[00-about 08-series 02-upper], upper['PREFACE'],
                         '本全体の前書き → 巻の前書き。両方に書いた原稿は本全体の側に一度だけ'
            assert_equal ['19-to-middle'], upper['POSTFACE']

            middle = sections.('middle')
            assert_equal ['03-middle'], middle['PREFACE'], '途中の巻には載せない'
            assert_nil middle['POSTFACE']

            lower = sections.('lower')
            assert_equal ['04-lower'], lower['PREFACE']
            assert_equal %w[29-lower-end 99-postface], lower['POSTFACE'], '巻の後書き → 本全体の後書き'
          end
        end

        def test_should_put_book_matter_into_only_volume
          catalog = <<~YAML
            PREFACE:
              - 00-about
            POSTFACE:
              - 99-postface
            VOLUMES:
              - name: 第1分冊
                id: vol1
                PREFACE:
                  - 02-upper
                CHAPTERS:
                  - 11-apply
                POSTFACE:
                  - 19-to-middle
          YAML
          with_project(catalog:, basenames: BOOK_MATTER_BASENAMES) do
            Volumes.select!(Volumes.find('vol1'))
            sections = CatalogLoader.load_catalog

            assert_equal %w[00-about 02-upper], sections['PREFACE']
            assert_equal %w[19-to-middle 99-postface], sections['POSTFACE'], '巻が一つなら、最初の巻でも最後の巻でもある'
          end
        end

        def test_should_build_book_matter_with_first_or_last_volume_and_check_it_with_all
          with_project(catalog: BOOK_MATTER_CATALOG, basenames: BOOK_MATTER_BASENAMES) do
            assert_equal 'upper', Volumes.containing('00-about').id, '本全体の前書きは最初の巻で組む'
            assert_equal 'upper', Volumes.containing('08-series').id
            assert_equal 'lower', Volumes.containing('99-postface').id, '本全体の後書きは最後の巻で組む'

            kinds = TokenResolver::Resolver.new.resolve.to_h { [it.basename, it.kind] }
            assert_equal BOOK_MATTER_BASENAMES.sort, kinds.keys.sort, '原稿の検査は本全体の前書き・後書きも見る'
            assert_equal :preface, kinds['00-about']
            assert_equal :postface, kinds['99-postface']
          end
        end

        # 共通の付録は最初の巻にも載るので、一緒に探す章の巻が選ばれる。巻にまたがれば選ばない（改善案 #126）
        def test_should_find_the_volume_holding_all_basenames
          with_project do
            assert_equal 'middle', Volumes.containing_all(%w[90-how-to-ask 11-apply]).id
            assert_equal 'upper', Volumes.containing_all(%w[90-how-to-ask]).id
            assert_nil Volumes.containing_all(%w[01-intro 11-apply])
            assert_nil Volumes.containing_all([]), '章が無ければ巻を選ばない'
          end
        end

        def test_should_list_book_matter_at_ends_of_whole_toc
          with_project(catalog: BOOK_MATTER_CATALOG, basenames: BOOK_MATTER_BASENAMES) do
            Volumes.select!(Volumes.find('middle'))
            upper, middle, lower = WholeTocGenerator.markdown.split('<section').drop(1)

            assert_match(/whole-toc-preface">00-about.*whole-toc-preface">08-series.*whole-toc-preface">02-upper/m, upper,
                         '本全体の前書きを書いた順に、その後に巻の前書き（組版と同じ）')
            refute_includes middle, '00-about'
            assert_match(/whole-toc-postface">29-lower-end.*whole-toc-postface">99-postface/m, lower)
            assert_equal 1, WholeTocGenerator.markdown.scan('>08-series<').size, '両方に書いた原稿は一度だけ'
          end
        end

        def test_should_rename_and_remove_book_matter_written_at_top
          with_project(catalog: BOOK_MATTER_CATALOG, basenames: BOOK_MATTER_BASENAMES) do
            CatalogUpdater.rename_chapter('08-series', '08-the-series')
            text = File.read('config/catalog.yml')
            assert_includes text, "PREFACE:\n  - 00-about\n  - 08-the-series\n", '一番上の行も書き換える'
            assert_includes text, "    PREFACE:\n      - 08-the-series\n", '巻の行も'

            CatalogUpdater.remove_chapter('99-postface')
            refute_includes File.read('config/catalog.yml'), '99-postface'
          end
        end

        # --- 番号 ---

        def test_should_continue_chapter_numbers_and_restart_with_chapter_start
          with_project do
            assert_equal({ 'upper' => 1, 'middle' => 3, 'lower' => 1 }, Volumes.chapter_starts)

            Volumes.select!(Volumes.find('middle'))
            assert_equal 2, Volumes.chapter_offset
            assert_equal '第3章', PreProcessCommands::CrossReferenceProcessor.chapter_number_text_for('11-apply'),
                         '中巻は上巻の 2 章の続きから数える'
            assert_equal '第5章', PreProcessCommands::CrossReferenceProcessor.chapter_number_text_for('13-deep')
          end
        end

        # --- 本文の章を二つ以上の巻に載せる（§3.6） ---

        SHARED_CATALOG = <<~YAML
          VOLUMES:
            - name: 上巻
              id: upper
              CHAPTERS:
                - 01-intro
                - 02-basics
            - name: 中巻
              id: middle
              CHAPTERS:
                - 11-apply
            - name: 下巻
              id: lower
              CHAPTERS:
                - 応用編:
                    - 01-intro
                    - 21-final
                - 共通だけの部:
                    - 02-basics
        YAML

        def test_should_number_shared_chapter_by_its_place_in_each_volume
          with_project(catalog: SHARED_CATALOG) do
            assert_empty Guards::VolumeDefinitionCheck.new.validate, '本文の章を二つの巻に書いても止めない'
            assert_equal({ 'upper' => 1, 'middle' => 3, 'lower' => 4 }, Volumes.chapter_starts,
                         '共通の章も、載った巻ごとに数える')

            number = ->(basename) { PreProcessCommands::CrossReferenceProcessor.chapter_number_text_for(basename) }
            Volumes.select!(Volumes.find('upper'))
            assert_equal %w[第1章 第2章], [number.('01-intro'), number.('02-basics')]
            Volumes.select!(Volumes.find('lower'))
            # 巻の中の本文の章は catalog.yml に書いた順に数える（組版・目次と同じ。catalog-written-order-spec.md R1）。
            # 番号の順では、部「応用編」の 21-final より、後ろの部の 02-basics が先に数えられていた
            assert_equal %w[第4章 第5章 第6章], [number.('01-intro'), number.('21-final'), number.('02-basics')],
                         '下巻では下巻の位置の番号'
          end
        end

        def test_should_put_shared_chapter_once_into_combined_edition
          with_project(catalog: SHARED_CATALOG) do
            Volumes.select!(:combined)

            chapters = CatalogLoader.load_catalog['CHAPTERS']
            assert_equal ['01-intro', '02-basics', '11-apply', { '応用編' => ['21-final'] }], chapters,
                         '共通の章は最初の所に一度だけ。中身の無くなった部は載せない'
            assert_equal %w[01-intro 02-basics 11-apply 01-intro 21-final 02-basics],
                         Volumes.reading_order.select { it.match?(/\A(0[12]|11|21)-/) },
                         '「前の章」の検査の並びには、載った巻ごとに現れる'
          end
        end

        def test_should_letter_appendices_by_first_appearance_across_volumes
          with_project do
            Volumes.select!(Volumes.find('middle'))
            assert_equal 'a', Common.appendix_number_to_letter(90), '上巻で初めて出た付録は、中巻でも同じ記号'
            assert_equal 'b', Common.appendix_number_to_letter(91), '中巻で初めて出た付録は次の記号'

            Volumes.select!(Volumes.find('upper'))
            assert_equal 'a', Common.appendix_number_to_letter(90)
          end
        end

        def test_should_restart_appendix_letters_with_appendix_start
          with_project do
            Volumes.select!(Volumes.find('lower'))

            assert_equal 'a', Common.appendix_number_to_letter(92), '下巻の付録だけを、書いた順に A から振る'
            assert_equal 'b', Common.appendix_number_to_letter(90)
          end
        end

        # 目次の「第 N 章」「付録 A」は CSS のカウンタなので、章扉と同じ番号になるよう始まりを与える
        def test_should_start_toc_counters_from_volume_numbers
          with_project do
            FileUtils.mkdir_p('html')
            Volumes.select!(Volumes.find('middle'))
            PostProcessCommands::HeadingProcessor.chapter_number_offset = 2
            entry_map = %w[11-apply 91-tools].to_h do |bn|
              path = File.expand_path("html/#{bn}.html")
              File.write(path, %(<html><body><h1 id="h-#{bn}">#{bn}</h1></body></html>))
              [path, TokenResolver::Resolver.new.resolve_file(bn)]
            end

            toc = TocCommands::TocDocumentBuilder.new(entry_map, base_dir: 'html', depth: 1).build

            assert_includes toc, '<ul style="counter-reset: toc-list-counter 2 toc-list-appendix-counter 0">',
                            '中巻の最初の章は第3章（カウンタは 2 から増える）'
            assert_includes toc, '<li class="toc-chapter-appendix" style="counter-reset: toc-list-appendix-counter 1">',
                            '中巻で初めて出た付録 91 は付録 B'
          ensure
            PostProcessCommands::HeadingProcessor.chapter_number_offset = 0
          end
        end

        # 巻を選んで組む目次は「中巻 目次」とし、前に置く全巻目次と見分ける（巻の名前と「目次」の間は空ける）。合本は「目次」のまま
        def test_should_name_toc_after_selected_volume
          with_project do
            Volumes.select!(Volumes.find('middle'))
            assert_includes TocCommands::TocDocumentBuilder.front_matter, "# 中巻 目次\n"

            Volumes.select!(:combined)
            assert_includes TocCommands::TocDocumentBuilder.front_matter, "# 目次\n"
          end
        end

        # 前書きはノンブルがローマ数字なので、目次でページ番号をローマ数字にする印を付ける（toc.css）
        def test_should_mark_volume_preface_in_toc_for_roman_page_number
          with_project do
            FileUtils.mkdir_p('html')
            Volumes.select!(Volumes.find('lower'))
            entry_map = %w[20-vol3-intro 21-final 99-postface].to_h do |bn|
              path = File.expand_path("html/#{bn}.html")
              File.write(path, %(<html><body><h1 id="h-#{bn}">#{bn}</h1></body></html>))
              [path, TokenResolver::Resolver.new.resolve_file(bn)]
            end

            toc = TocCommands::TocDocumentBuilder.new(entry_map, base_dir: 'html', depth: 1).build

            assert_includes toc, %(<li class="toc-chapter-no-number toc-preface"><a href="20-vol3-intro.html#h-20-vol3-intro")
            assert_includes toc, %(<li class="toc-chapter-no-number"><a href="99-postface.html#h-99-postface"),
                            '後書きのノンブルは算用数字なので印を付けない'
          end
        end

        # PDF のしおりは、前書きに番号の範囲から「第 N 章」を付けない
        def test_should_not_number_volume_preface_in_outline
          with_project do
            assert_equal '', OutlineExtractor.resolve_chapter_number_display('10-vol2-intro', { number_display: '' })
          end
        end

        # --- 巻をまたぐ参照（§8） ---

        # 別の巻のラベルは、巻の名前を添えた文字にし、リンクにしない。@pageref も章なら章番号と章題
        def test_should_render_reference_to_other_volume_without_link
          label = PreProcessCommands::CrossReferenceProcessor::Label
          labels = {
            'ch-dom' => label.new('ch-dom', :chap, '8', '第8章', 'ページを操作する', '08-dom.md', 1, true),
            'fig-tree' => label.new('fig-tree', :fig, '8', '8-2', 'DOM の木', '08-dom.md', 20, false)
          }
          content = "@chapref:ch-dom と @fig-tree、@pageref:ch-dom を見ます。\n"

          result = PreProcessCommands::CrossReferenceProcessor.replace_references(
            content, labels, nil, other_volumes: { '08-dom.md' => '上巻' }
          )[:content]

          assert_includes result, '<span class="cross-ref-other-volume">上巻 第8章「ページを操作する」</span>と'
          assert_includes result, '<span class="cross-ref-other-volume">上巻 図 8-2</span>'
          assert_equal 2, result.scan('上巻 第8章').size, '@pageref:ch-dom も章番号と章題になる'
          refute_includes result, '<a ', '別の巻へはリンクしない'
        end

        # 別の巻への章の参照も、同じ巻と同じく和文と接する側の空白を出さない（改善案 #178）。
        # 図表の参照と、英数字と接する側の空白は書いたとおりに残す
        def test_should_drop_spaces_next_to_japanese_around_reference_to_other_volume
          label = PreProcessCommands::CrossReferenceProcessor::Label
          labels = {
            'ch-dom' => label.new('ch-dom', :chap, '8', '第8章', 'ページを操作する', '08-dom.md', 1, true),
            'fig-tree' => label.new('fig-tree', :fig, '8', '8-2', 'DOM の木', '08-dom.md', 20, false)
          }
          content = <<~MD
            これは @chapref:ch-dom で学んだ。

            木は @fig-tree を見ます。

            節は @pageref:ch-dom を見ます。

            Read @chapref:ch-dom first.
          MD

          result = PreProcessCommands::CrossReferenceProcessor.replace_references(
            content, labels, nil, other_volumes: { '08-dom.md' => '上巻' }
          )[:content]

          chapter = '<span class="cross-ref-other-volume">上巻 第8章「ページを操作する」</span>'
          assert_includes result, "これは#{chapter}で学んだ"
          assert_includes result, '木は <span class="cross-ref-other-volume">上巻 図 8-2</span> を見ます', '図表の参照は空白を残す'
          assert_includes result, "節は#{chapter}を見ます", '@pageref: も章を指せば同じ'
          assert_includes result, "Read #{chapter} first", '英数字と接する側の空白は残す'
        end

        # 別の巻のラベルは、その巻の振り方で数える（組んでいる巻の並びでは数えられない）
        def test_should_number_other_volume_chapters_by_their_volume
          with_project do
            Volumes.select!(Volumes.find('lower'))
            middle = Volumes.find('middle')

            number = Volumes.with_selection(middle) do
              PreProcessCommands::CrossReferenceProcessor.catalog_chapter_number_for('12-more.md')
            end
            text = Volumes.with_selection(middle) do
              PreProcessCommands::CrossReferenceProcessor.chapter_number_text_for('12-more.md')
            end

            assert_equal ['4', '第4章'], [number, text]
            assert_equal({ '12-more.md' => 'middle', '02-basics.md' => 'upper' },
                         PreProcessCommands.other_volume_files(%w[contents/12-more.md contents/02-basics.md
                                                                 contents/21-final.md contents/90-how-to-ask.md])
                                           .transform_values(&:id),
                         '下巻にも載る共通の付録 90 は、下巻の原稿として扱う')
          end
        end

        # --- 全巻の目次（§9） ---

        def test_should_list_every_volume_to_chapters_with_their_numbers
          with_project do
            Volumes.select!(Volumes.find('middle'))

            markdown = WholeTocGenerator.markdown

            assert_includes markdown, '<section class="whole-toc-volume vs-current-volume">' \
                                      "\n<p class=\"whole-toc-volume-name\">中巻</p>", '今の巻だけを目立たせる'
            assert_equal 2, markdown.scan('<section class="whole-toc-volume">').size
            assert_includes markdown, '<li class="whole-toc-part">入門</li>', '部の題名'
            assert_includes markdown, '<li class="whole-toc-chapter"><span class="whole-toc-number">第3章</span>11-apply</li>'
            assert_includes markdown, '<li class="whole-toc-chapter"><span class="whole-toc-number">第1章</span>21-final</li>',
                            '下巻は chapter_start: 1 で始め直す'
            assert_includes markdown, '<li class="whole-toc-preface">10-vol2-intro</li>', '前書きは番号なし'
            assert_includes markdown, '<span class="whole-toc-number">付録 A</span>92-links',
                            '下巻は appendix_start: A で、下巻の付録だけを書いた順に振り直す（92 が A・90 が B）'
            refute_includes markdown, 'href', 'リンクにしない'
          end
        end

        # 節（##）は詳しい目次と同じ決まりで載せる: page.toc_depth が 2 以上のとき、本文の章と付録だけ、
        # 章扉の節と同じ番号（13-2・A-1）で。ほかの巻は組まないので原稿から取り、コードの中の ## は拾わない
        def test_should_list_sections_of_every_volume_when_toc_depth_allows
          with_project do
            File.write('contents/11-apply.md', <<~MD)
              # 11-apply

              ## 準備する {.no-break}

              ```markdown
              ## コードの中の見出し
              ```

              ## 組む @sec-build
            MD
            File.write('contents/92-links.md', "# 92-links\n\n## 公式サイト\n")
            File.write('contents/10-vol2-intro.md', "# 10-vol2-intro\n\n## 前書きの節\n")
            Volumes.select!(Volumes.find('upper'))

            markdown = TocCommands::HeadingExtractor.stub(:configured_depth, 2) { WholeTocGenerator.markdown }

            assert_includes markdown, '<span class="whole-toc-number">第3章</span>11-apply' \
                                      "\n<ul class=\"whole-toc-sections\">\n" \
                                      '<li class="whole-toc-section"><span class="whole-toc-number">3-1</span>準備する</li>' \
                                      "\n" \
                                      '<li class="whole-toc-section"><span class="whole-toc-number">3-2</span>組む</li>'
            refute_includes markdown, 'コードの中の見出し'
            assert_includes markdown, '<span class="whole-toc-number">A-1</span>公式サイト', '付録の節は付録の記号で'
            refute_includes markdown, '前書きの節', '前書きの節は載せない（詳しい目次と同じ）'

            chapters_only = TocCommands::HeadingExtractor.stub(:configured_depth, 1) { WholeTocGenerator.markdown }
            refute_includes chapters_only, 'whole-toc-sections', 'toc_depth: 1 なら章まで'
          end
        end

        # 全巻目次も page.heading_numbering に従う（heading-numbering-spec.md R5）。
        # chapter は節の番号だけを、none は章・付録・節の番号をすべて出さない
        def test_should_follow_heading_numbering_in_whole_toc
          with_project do
            File.write('contents/11-apply.md', "# 11-apply\n\n## 準備する\n")
            File.write('contents/92-links.md', "# 92-links\n\n## 公式サイト\n")
            Volumes.select!(Volumes.find('upper'))

            markdown_for = lambda do |value|
              PostProcessCommands::HeadingProcessor.heading_numbering = value
              TocCommands::HeadingExtractor.stub(:configured_depth, 2) { WholeTocGenerator.markdown }
            ensure
              PostProcessCommands::HeadingProcessor.heading_numbering = nil
            end

            chapter = markdown_for.call('chapter')
            assert_includes chapter, '<span class="whole-toc-number">第3章</span>11-apply'
            assert_includes chapter, '<li class="whole-toc-section">準備する</li>', '節の番号は出さない'
            assert_includes chapter, '<li class="whole-toc-section">公式サイト</li>'

            none = markdown_for.call('none')
            refute_includes none, 'whole-toc-number', '章・付録・節とも番号を出さない'
            assert_includes none, '<li class="whole-toc-chapter">11-apply'
            assert_includes none, '<li class="whole-toc-appendix">92-links'
          end
        end

        def test_should_include_whole_toc_only_for_volume_asking_for_it
          with_project(catalog: CATALOG.sub("    id: middle\n", "    id: middle\n    whole_toc: true\n")) do
            Volumes.select!(Volumes.find('middle'))
            assert WholeTocGenerator.needed?

            Volumes.select!(Volumes.find('upper'))
            refute WholeTocGenerator.needed?

            Volumes.select!(:combined)
            refute WholeTocGenerator.needed?, '合本には載せない'
          end
        end

        # --- 引数での巻の指定（改善案 #126） ---

        def test_should_read_a_single_volume_id_or_all_as_a_volume
          with_project do
            assert_equal 'upper', Volumes.token_in(%w[upper])
            assert_equal 'lower', Volumes.token_in(%w[LOWER]), '大文字と小文字は区別しない'
            assert_equal 'all', Volumes.token_in(%w[all])
            assert_nil Volumes.token_in(%w[21]), '章の番号は巻ではない'
            assert_nil Volumes.token_in(%w[nosuch])
            assert_nil Volumes.token_in(%w[upper 21]), '巻は 1 語で指定する'
            assert_nil Volumes.token_in([])
          end
        end

        def test_should_show_how_to_write_a_volume_for_an_unknown_target
          with_project do
            violation = Guards::ChapterTargetCheck.new(%w[upper 21-final]).validate.first

            assert_includes violation.message, 'upper'
            assert(violation.detail.any? { it.include?('upper、middle、lower、all（全巻）') }, '書かれている巻を添える')
          end
        end

        def test_should_not_read_a_volume_in_a_book_without_volumes
          with_project(catalog: "CHAPTERS:\n  - 01-intro\n") do
            assert_nil Volumes.token_in(%w[all]), '巻の無い本の all は巻の指定ではない'
            assert Volumes.all_token?(%w[ALL]), 'vs build は巻の無い本の all を本全体として読む（改善案 #230）'
            refute Volumes.all_token?(%w[11 all]), 'ほかの引数と並べた all は章の指定'
          end
        end

        def test_should_select_a_volume_for_lint_and_metrics_by_the_argument
          with_project do
            seen = []
            record = ->(targets, _) { seen << [targets, Volumes.current&.id] && 0 }
            Guards.stub(:precheck, nil) do
              LintCommands.stub(:execute_lint, record) do
                SamovarCommands::LintCommand.new(%w[upper]).call
                SamovarCommands::LintCommand.new(%w[21]).call
              end
              MetricsCommands.stub(:execute_metrics, record) do
                SamovarCommands::MetricsCommand.new(%w[lower]).call
                SamovarCommands::MetricsCommand.new(%w[all]).call
              end
            end

            assert_equal [[[], 'upper'], [%w[21], nil], [[], 'lower'], [[], nil]], seen
          end
        end

        def test_should_find_volume_by_id_only_and_explain_unknown_one
          with_project do
            assert_equal 'lower', Volumes.find!('Lower').id
            assert_nil Volumes.find('下巻'), '巻の呼び名では選ばない'
            error = assert_raises(Volumes::SelectionError) { Volumes.find!('vol9') }
            assert_includes error.detail, 'upper（上巻）、middle（中巻）、lower（下巻）'
          end
        end

        def test_should_explain_how_to_write_volumes_when_catalog_has_none
          with_project(catalog: "CHAPTERS:\n  - 01-intro\n") do
            error = assert_raises(Volumes::SelectionError) { Volumes.find!('upper') }
            assert_includes error.message, 'VOLUMES'
            assert_includes error.detail, 'VOLUMES:'
          end
        end

        # --- 巻の書き方の検査 ---

        def test_should_accept_well_formed_volumes
          with_project { assert_empty Guards::VolumeDefinitionCheck.new.validate }
        end

        def test_should_stop_on_mixed_sections_and_bad_ids
          catalog = <<~YAML
            CHAPTERS:
              - 05-stray
            APPENDICES:
              - 95-stray
            VOLUMES:
              - name: 上巻
                id: vol_1
                CHAPTERS:
                  - 01-intro
              - name: 上巻
                id: all
                CHAPTERS:
                  - 01-intro
                colour: red
          YAML
          with_project(catalog:) do
            violations = Guards::VolumeDefinitionCheck.new.validate
            messages = violations.map(&:message)

            assert(messages.any? { it.include?('一番上の CHAPTERS・APPENDICES') }, '一番上の本文の章・付録と VOLUMES の併記')
            assert(messages.any? { it.include?('半角英字で始め') }, 'id の形')
            assert(messages.any? { it.include?('all は使えません') }, 'id の all')
            assert(messages.any? { it.include?('name が 上巻 で同じ') }, 'name の重なり')
            assert(violations.any? { it.warn? && it.message.include?('colour') }, '知らない設定キーは 🟡')
          end
        end

        # --- 書誌情報の上書き（段階 5） ---

        BOOK_YML = <<~YAML
          book:
            main_title: "全巻の書名"
            author: "著者"
            release: "令和八年十月一日"
            isbn: "978-4-0000-0000-0"
            cover: master
        YAML

        def test_should_override_only_book_values_written_in_volume
          catalog = CATALOG.sub("  - name: 上巻\n    id: upper\n",
                                "  - name: 上巻\n    id: upper\n    main_title: 上巻の書名\n    isbn: \"978-4-0000-0000-1\"\n")
                           .sub("  - name: 下巻\n    id: lower\n",
                                "  - name: 下巻\n    id: lower\n    release: 令和九年一月十日\n    isbn: \"\"\n    cover: lower\n")
          with_project(catalog:, book_yml: BOOK_YML) do
            original = Common::CONFIG

            Volumes.apply_config!(Volumes.find('upper'))
            book = Common::CONFIG.book
            assert_equal ['上巻の書名', '978-4-0000-0000-1', '令和八年十月一日', 'master', '著者'],
                         [book.main_title, book.isbn, book.release, book.cover, book.author], '書かないキーは book.yml の値'

            Volumes.apply_config!(Volumes.find('lower'))
            book = Common::CONFIG.book
            assert_equal ['全巻の書名', '', '令和九年一月十日', 'lower'], [book.main_title, book.isbn, book.release, book.cover],
                         'isbn: "" は「この巻には ISBN がない」として上書きする'
          ensure
            Common.install_configuration!(original)
          end
        end

        # 巻の設定の名前と book: のキーが重なると、巻の中でどちらの値か区別できない（§3.2）
        def test_should_keep_book_keys_apart_from_volume_settings
          assert_empty Volumes::BOOK_KEYS & Volumes::VOLUME_KEYS
          assert(Volumes::BOOK_KEYS.none? { it.match?(/[A-Z]/) }, '大文字のキーは目次の区分')
          assert_includes Volumes::BOOK_KEYS, 'cover', 'cover は book: の下へ移した（§3.5）'
        end

        # --- 章扉・節絵の上書き（改善案 #186） ---

        THEME_BOOK_YML = <<~YAML
          theme:
            color: green
            frontispiece:
              image: sakura
              edge_inset: 5mm
            ornament: sakura
        YAML

        # 巻に画像名だけを書いても book.yml の寸法は残り、book.yml が短縮形でも巻の画像に替わる
        def test_should_override_frontispiece_and_ornament_written_in_volume
          catalog = CATALOG.sub("  - name: 上巻\n    id: upper\n",
                                "  - name: 上巻\n    id: upper\n    theme:\n      frontispiece: koubou_upper\n" \
                                "      ornament:\n        image: koubou_upper\n")
          with_project(catalog:, book_yml: THEME_BOOK_YML) do
            original = Common::CONFIG

            Volumes.apply_config!(Volumes.find('upper'))
            theme = Common::CONFIG.theme
            assert_equal %w[koubou_upper 5mm koubou_upper green],
                         [theme.frontispiece.image, theme.frontispiece.edge_inset, theme.ornament.image, theme.color]
            assert_empty Volumes.find('lower').theme_overrides, '書かなかった巻は book.yml の値で組む'
          ensure
            Common.install_configuration!(original)
          end
        end

        def test_should_warn_theme_keys_that_volume_cannot_override
          catalog = CATALOG.sub("    id: middle\n",
                                "    id: middle\n    theme:\n      color: red\n      frontispiece:\n" \
                                "        image: nothing_here\n      ornament: koubou_lower\n")
          with_project(catalog:) do
            FileUtils.mkdir_p('stylesheets/images')
            File.write('stylesheets/images/koubou_lower.webp', '')
            messages = Guards::VolumeDefinitionCheck.new.validate.select(&:warn?).map(&:message)

            assert(messages.any? { it.include?('theme の color は、巻ごとには変えられません') }, messages.join("\n"))
            assert(messages.any? { it.include?("frontispiece の画像 'nothing_here' が見つかりません") }, messages.join("\n"))
            assert(messages.none? { it.include?('koubou_lower') }, 'stylesheets/images/ に置いた画像は見つかる')
            assert(messages.none? { it.include?('巻に書けるキーではありません') }, 'theme は巻に書けるキー')
          end
        end

        # --- くるみ表紙の背の上書き（cover-spread-spec.md §4.6） ---

        SPINE_BOOK_YML = <<~YAML
          output:
            print_pdf:
              binding: perfect
              spine:
                width: 5.3mm
                pages: 104
                cover_paper: 0.25mm
        YAML

        # 背幅はページ数で決まり、ページ数は巻で違う。巻に書いた背の値で組み、書かないキーは book.yml の値を使う。
        # 文面は値を書く場所として、その巻の spine を示す
        def test_should_override_spine_written_in_volume
          catalog = CATALOG.sub("    id: upper\n",
                                "    id: upper\n    spine:\n      width: 4.1mm\n      pages: 80\n      title: 上の背\n")
          with_project(catalog:, book_yml: SPINE_BOOK_YML) do
            original = Common::CONFIG
            spine = CoverCommands::Spine

            Volumes.select!(Volumes.find('upper'))
            Volumes.apply_config!(Volumes.current)
            settings = spine.settings
            assert_equal [4.1, 80, 0.25], [settings.width, settings.pages, settings.cover_paper], 'cover_paper は book.yml の値'
            assert_equal '上の背', Common::CONFIG.dig(:output, :print_pdf, :spine, :title)
            assert_equal '背幅 4.1mm（catalog.yml の巻 upper の値）', spine.summary_lines(spine.resolve(76, settings)).first
            assert_includes spine.warnings(spine.resolve(84, settings)).first.last,
                            '→ 印刷所の背幅の計算に 88 ページを入れ直し、config/catalog.yml の巻 upper の spine を書き直してください'

            # spine を書かない巻は book.yml の値で組み、書き直す場所はその巻の spine と示す（ページ数が巻で違うため）
            Common.install_configuration!(Common.wrap_config(Common.load_config).freeze) # 巻の値を重ねない book.yml の値
            Volumes.select!(Volumes.find('lower'))
            Volumes.apply_config!(Volumes.current)
            settings = spine.settings
            assert_equal [5.3, 104], [settings.width, settings.pages]
            assert_equal '背幅 5.3mm（book.yml の値）', spine.summary_lines(spine.resolve(100, settings)).first
            assert_includes spine.warnings(spine.resolve(60, settings)).first.last, 'config/catalog.yml の巻 lower の spine'
          ensure
            Volumes.select!(nil)
            Common.install_configuration!(original)
          end
        end

        def test_should_check_spine_written_in_volume
          catalog = CATALOG.sub("    id: upper\n", "    id: upper\n    spine:\n      width: 4.1mm\n      colour: red\n")
                           .sub("    id: lower\n", "    id: lower\n    spine:\n      paper: 95\n")
                           .sub("    id: middle\n", "    id: middle\n    spine: 5mm\n")
          with_project(catalog:) do
            warnings = Guards::VolumeDefinitionCheck.new.validate
            assert_equal ['1 番目の巻の spine の colour は、spine に書けるキーではありません（使われません）'], warnings.map(&:message)
            assert_equal '巻の spine: に書けるのは width・pages・paper・cover_paper・title・author です。', warnings.first.detail

            errors = Guards::BookbindingCheck.new.validate.map(&:message)
            assert_equal ['config/catalog.yml の巻 middle の spine は、width などのキーを並べる節です: 5mm',
                          'config/catalog.yml の巻 lower の spine.paper が、紙の厚さとして読めません: 95'], errors
          end
        end

        def test_should_accept_book_keys_written_in_volume
          catalog = CATALOG.sub("    id: middle\n", "    id: middle\n    release: 令和九年\n    cover: middle\n    isbn: \"\"\n")
          with_project(catalog:) { assert_empty Guards::VolumeDefinitionCheck.new.validate }
        end

        def test_should_warn_when_volumes_share_isbn_of_book_yml
          catalog = CATALOG.sub("    id: middle\n", "    id: middle\n    isbn: \"978-4-0000-0000-2\"\n")
          with_project(catalog:, book_yml: BOOK_YML) do
            warnings = Guards::VolumeDefinitionCheck.new.validate

            assert_equal 1, warnings.size
            assert warnings.first.warn?
            assert_includes warnings.first.message, '上巻・下巻が、book.yml の ISBN（978-4-0000-0000-0）を共有しています'
            assert_includes Array(warnings.first.detail).first, 'config/catalog.yml:2 上巻'
          end

          # 上書きしない巻が一つだけなら、book.yml の ISBN をその巻のものとみなす
          catalog = catalog.sub("    id: lower\n", "    id: lower\n    isbn: \"\"\n")
          with_project(catalog:, book_yml: BOOK_YML) { assert_empty Guards::VolumeDefinitionCheck.new.validate }
        end

        # vs cover は vs build と同じく、巻の id で巻・all で全巻・何も付けなければ合本の表紙を作る（§4.8）
        def test_should_make_covers_with_values_of_each_volume
          catalog = CATALOG.sub("    id: upper\n", "    id: upper\n    cover: upper\n")
                           .sub("    id: lower\n", "    id: lower\n    cover: lower\n")
          with_project(catalog:, book_yml: BOOK_YML) do
            original = Common::CONFIG
            book_cover = Common.cover_theme
            made = []
            record = -> { made << [Volumes.current&.id, Common.cover_theme, Common.generate_cover_output_filename('front')] }

            CoverCommands.stub(:execute_generate, ->(_ = nil) { record.call }) do
              Common.stub(:log_action, nil) do
                run_cover('all')
                run_cover('middle')
                run_cover
              end
            end

            assert_equal [['upper', 'upper'], ['middle', book_cover], ['lower', 'lower'], ['middle', book_cover], [nil, book_cover]],
                         made.map { it.first(2) }, '巻の cover、書かない巻と合本は book.yml の cover'
            assert_match(/_lower_frontcover/, made[2].last)
            refute_match(/_(upper|middle|lower)_/, made.last.last, '合本の表紙の名前に巻の id は入らない')
            assert_nil Volumes.current, '作り終えたら巻の選択を戻す'
          ensure
            Common.install_configuration!(original)
          end
        end

        def test_should_stop_cover_for_unknown_volume
          with_project do
            out, err = capture_io { assert_equal 1, run_cover('fourth') }
            assert_includes out + err, '巻 fourth が config/catalog.yml の VOLUMES に見つかりません'
          end
        end

        # --- 章の管理コマンド ---

        def test_should_add_new_chapter_to_volume_of_previous_number
          with_project do
            CatalogUpdater.add_chapter('14-extra')
            Volumes.select!(Volumes.find('middle'))

            assert_includes CatalogLoader.load_all_basenames, '14-extra', '13 を載せた中巻に足すこと'
            assert_includes File.read('config/catalog.yml'), "      - 13-deep\n      - 14-extra\n", '巻の中の字下げにそろえる'
          end
        end

        def test_should_choose_the_volume_of_a_new_chapter_by_its_number
          catalog = <<~YAML
            VOLUMES:
              - name: 上巻
                id: upper
                CHAPTERS:
                  - 11-one
              - name: 下巻
                id: lower
                CHAPTERS:
                  - 21-two
          YAML
          with_project(catalog:, basenames: %w[11-one 21-two]) do
            %w[05-early 20-border 22-next].each { CatalogUpdater.add_chapter(it) }
            upper = Volumes.basenames_of(Volumes.find('upper'))
            lower = Volumes.basenames_of(Volumes.find('lower'))
        
            assert_includes upper, '05-early', '一つ前の章が無ければ最初の巻'
            assert_includes upper, '20-border', '巻の境目の番号は前の巻'
            assert_includes lower, '22-next'
          end
        end
        
        def test_should_add_to_chosen_volume_and_part
          with_project do
            CatalogUpdater.add_chapter('03-extra', volume: Volumes.find('upper'))

            assert_includes File.read('config/catalog.yml'), "          - 02-basics\n          - 03-extra\n",
                            '部の中の字下げにそろえる'
          end
        end

        def test_should_remove_and_rename_in_every_volume
          with_project do
            CatalogUpdater.rename_chapter('90-how-to-ask', '90-asking')
            text = File.read('config/catalog.yml')
            assert_equal 3, text.scan('- 90-asking').size, '共通の付録は、載っているすべての巻で書き換える'

            CatalogUpdater.remove_chapter('90-asking')
            refute_includes File.read('config/catalog.yml'), '90-asking'
          end
        end

        # 共通の付録を本文の番号へ移すと、載っていたそれぞれの巻の CHAPTERS へ移る。
        # 以前は最初の巻にだけ足し、ほかの巻からは黙って消えていた
        def test_should_move_shared_chapter_to_new_section_in_every_volume
          with_project do
            CatalogUpdater.rename_chapter('90-how-to-ask', '80-how-to-ask')
            volumes = Volumes.list

            assert_equal 3, File.read('config/catalog.yml').scan('- 80-how-to-ask').size
            volumes.each do |volume|
              assert_includes CatalogLoader.flatten_section(volume.sections['CHAPTERS']), '80-how-to-ask', volume.name
              refute_includes CatalogLoader.flatten_section(volume.sections['APPENDICES']), '90-how-to-ask', volume.name
            end
          end
        end

        # --- 出力ファイル名 ---

        def test_should_put_volume_id_into_output_names
          with_project do
            config = Common::CONFIG
            Volumes.select!(Volumes.find('lower'))

            assert_match(/\A#{Regexp.escape(config.project.name)}_lower(_v.+)?\.pdf\z/,
                         Common.generate_output_filename('pdf'))
            assert_match(/_lower_frontcover/, Common.generate_cover_output_filename('front'))
          end
        end

        def test_should_clear_workspace_when_switching_volumes
          with_project do
            Volumes.select!(Volumes.find('upper'))
            Volumes.prepare_workspace!
            FileUtils.mkdir_p(Common::BUILD_HTML_DIR)
            File.write(File.join(Common::BUILD_HTML_DIR, '01-intro.html'), '')

            Volumes.select!(Volumes.find('lower'))
            Common.stub(:log_action, nil) { Volumes.prepare_workspace! }

            refute File.exist?(File.join(Common::BUILD_HTML_DIR, '01-intro.html')), '前の巻の HTML を残さない'
            assert_equal 'lower', File.read(Volumes.workspace_marker)
          end
        end

        private

        def run_cover(*argv)
          Guards.stub(:precheck, nil) { SamovarCommands::CoverCommand.new(argv).call }
        end

        def with_project(catalog: CATALOG, book_yml: nil, basenames: BASENAMES)
          Dir.mktmpdir('vs-volumes') do |dir|
            Dir.chdir(dir) do
              FileUtils.mkdir_p(%w[config contents])
              File.write('config/catalog.yml', catalog)
              File.write('config/book.yml', book_yml) if book_yml
              basenames.each { File.write("contents/#{it}.md", "# #{it}\n") }
              Common.stub(:log_info, nil) { yield }
            end
          end
        end
      end
    end
  end
end
