# frozen_string_literal: true

require 'minitest/autorun'
require 'tempfile'
require_relative '../../../../lib/vivlio_starter/cli/post_process'

module VivlioStarter
  module CLI
    module PostProcessCommands
      # mark_url_links! は、文字が URL そのもののリンクにだけ .vs-url を付ける（改善案.md #192）。
      # parts/layout.css が狭い列の中の a.vs-url に URL の途中での改行を許す。
      class MarkUrlLinksTest < Minitest::Test
        def mark(body)
          Tempfile.create(['vs_mark_url_links_test_', '.html']) do |f|
            f.write(%(<html><body>#{body}</body></html>))
            f.flush
            PostProcessCommands.mark_url_links!(f.path)
            return Nokogiri::HTML(File.read(f.path, encoding: 'utf-8'))
          end
        end

        def test_should_mark_autolink_whose_text_is_the_url
          doc = mark('<p>サイト（<a href="https://joyful-janken.netlify.app/simple-index.html">' \
                     'https://joyful-janken.netlify.app/simple-index.html</a>）</p>')

          assert_equal %w[vs-url], doc.at_css('a')['class'].split
        end

        # 語のリンクに途中の改行を許すと、行の終わりで「Vivlio」「style」と割れる
        def test_should_not_mark_link_with_word_text
          doc = mark('<p><a href="https://vivliostyle.org/">Vivliostyle</a> の公式サイト</p>' \
                     '<p><a href="#sec-intro">はじめに</a></p>')

          assert_equal [nil, nil], doc.css('a').map { it['class'] }
        end

        # 既に付いているクラスは残す
        def test_should_keep_existing_classes
          doc = mark('<p><a class="external" href="http://example.com/a/b">http://example.com/a/b</a></p>')

          assert_equal %w[external vs-url], doc.at_css('a')['class'].split
        end
      end
    end
  end
end
