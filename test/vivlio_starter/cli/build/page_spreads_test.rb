# frozen_string_literal: true

# ================================================================
# Test: build/page_spreads_test.rb
# ================================================================
# テスト対象:
#   Build::PageSpreads（段 'build page spreads'。picture-book-spec.md §2.3・§6）
#   - 原稿の文字の箱を、前処理の短い並び → VFM → 後処理に通し、紙のページごとの契約 HTML を書く
#   - ルビ・強調・行内の属性・行末の改行がページの HTML に届き、使えない記法は届かない
#   - 単章のビルドは、そのファイルのページだけを書く（番号は本全体のまま）
#   - 出たクラスは HtmlContract の表にある
# VFM は外部コマンドのため、未導入の環境ではスキップする。
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'nokogiri'
require 'vivlio_starter/cli/loader'

module VivlioStarter
  module CLI
    module Build
      class PageSpreadsTest < Minitest::Test
        REPO_ROOT = File.expand_path('../../../..', __dir__)
        SOURCES = {
          '10-mori' => <<~MD,
            @page image=images/p01.jpg alt="森の入り口" title="森へ"

            むかし むかし、{森|もり}の **おくに**
            [まるくん]{.red}が すんでいました。

            ## 見出しは落とす
          MD
          '20-yoru' => <<~MD
            @spread image=images/spread.jpg alt="夜の森"

            :::{.text .right .top}
            よるに なりました。
            :::

            @page colophon
          MD
        }.freeze

        def setup
          return if system(Common::VFM_COMMAND, '--version', out: File::NULL, err: File::NULL)

          skip "#{Common::VFM_COMMAND} が未導入のためスキップ"
        end

        def test_should_write_one_contract_html_per_sheet
          in_book do |page_set|
            warnings = []
            written = Common.stub(:log_warn, ->(message, **) { warnings << message }) { PageSpreads.build!([], page_set:) }

            assert_equal ['contents/10-mori.md:6 - 絵本のページでは見出しを使えません（組まずに落とします）'], warnings
            assert_equal %w[page-001.html page-002.html page-003.html page-004.html], written.map { File.basename(it) }
            first = Nokogiri::HTML5(File.read(written[0]))
            text = first.at('div.vs-text')
            assert_equal '森', text.at('ruby').children.first.text
            assert_equal 'おくに', text.at('strong').text
            assert_equal 'まるくん', text.at('span.red').text
            assert text.at('br'), '行末の改行は改行として組む'
            refute_match(/見出し/, first.to_html, '使えない記法は届かない')
            assert_equal '../../../../.cache/vs/entry-fixed-page.css', first.at('link[rel=stylesheet]')['href']

            left, right, colophon = written[1..].map { Nokogiri::HTML5(File.read(it)) }
            assert_nil left.at('div.vs-text')
            assert_equal ['vs-text top'], right.css('div.vs-text').map { it['class'] }
            assert_equal '森の本', colophon.at('div.vs-colophon h1.book-title').text
            [first, left, right, colophon].each { assert_empty HtmlContract.unclassified_classes(it) }
          end
        end

        def test_should_write_only_the_pages_of_the_named_file_in_a_single_build
          in_book do |page_set|
            written = Common.stub(:log_warn, nil) { PageSpreads.build!(['20-yoru'], page_set:) }

            assert_equal %w[page-002.html page-003.html page-004.html], written.map { File.basename(it) }
          end
        end

        private

        def in_book
          original = Common::CONFIG
          Dir.mktmpdir('vs-page-spreads') do |dir|
            Dir.chdir(dir) do
              FileUtils.mkdir_p(%w[contents images])
              %w[p01 spread].each { File.write("images/#{it}.jpg", '') }
              SOURCES.each { |name, text| File.write("contents/#{name}.md", text) }
              # 設定はこのリポジトリの本のものを写し、レイアウトと書名だけを替える
              FileUtils.cp_r(File.join(REPO_ROOT, 'config'), '.')
              book = File.read('config/book.yml')
              book.sub!(/^  layout: reflowable /, '  layout: fixed      ')
              book.sub!(/^  main_title: .*$/, '  main_title: "森の本"')
              File.write('config/book.yml', book)
              Common.reload_configuration!(silent: true)
              page_set = FixedPages::PageSet.new(SOURCES.to_a, traits: Common.traits, page_mm: [182.0, 257.0],
                                                               image_size: ->(_) {})
              BuildPlan.install(BuildPlan.resolve) { yield page_set }
            end
          end
        ensure
          Common.install_configuration!(original)
        end
      end
    end
  end
end
