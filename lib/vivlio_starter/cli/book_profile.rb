# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/book_profile.rb
# ================================================================
# 責務:
#   本の種類（book.type）ごとの、設定の既定値の組（v2-architecture-spec.md §2.2）
#
# 種類は「軸と機能の既定値の組」であって、コードの分岐の材料ではない。種類を読んでよいのは
# Common.load_config（ここの表を重ねる）・vs new・著者向けの表示だけで（同 §2.3）、
# ほかのコードは軸（BookTraits）か機能のキーを読む。book_type_usage_test.rb が見張る。
# ================================================================

require_relative 'config_keys'

module VivlioStarter
  module CLI
    # 本の種類ごとの、設定の既定値の組
    module BookProfile
      # 小説の権利ページの「免責」の文。技術書の既定（教育目的の入門書…）は小説に合わない。
      # 商標の文は空にし、権利ページに節を載せない（CreateCommands#execute_legalpage。novel-vertical-spec.md §10.7）。
      # 絵文字のクレジットも空にする。テーマ novel は見出しの印（Twemoji から作る画像）を出さず、
      # 小説の本は Twemoji を使わない（2026-11-28 ユーザー判断）
      NOVEL_DISCLAIMER = "この物語はフィクションです。登場する人物・団体・名称などは、実在のものとは関係ありません。\n"

      # 種類ごとに、ConfigKeys の既定値と違うキーだけを書く。
      #
      # 載せるのは ConfigKeys::KEYS にあるキーだけ（book_profile_test.rb が検査する）。
      # テーマの名前（theme.name）は、そのテーマを同梱する段階で足す（小説の novel は S8-5 で足した。
      # 絵本の picture-book は S9-6 で足した。v2-architecture-spec.md §2.2）。
      # 絵本の判型は B5 の縦（picture-book-spec.md §4.1）で、ConfigKeys の既定（b5_standard）と同じなので書かない。
      # 絵本の文字（文字の箱と奥付）は丸ゴシックで組む。小説の見出しと同じく、書体は settings 層が書くので
      # テーマでなく種類の既定値で決める（picture-book-spec.md §11.7）。
      # 絵本の表紙は絵なので、著者が covers/ に置く画像（master）を既定にする（同 §5.4。雛形は covers/ に
      # 書名の入る SVG を置く）。置いていなければ、下敷きの場所と light への切り替えを示して止まる
      #
      # 小説の節は改ページしない。テーマの tokens: でなく種類の既定値で決めるので、著者が book.yml に
      # section_pagebreak: true と書けばそれが勝つ（novel-vertical-spec.md §4.3）。
      # 小説の見出しは本文と同じ明朝で組む。書体は book-settings.css（settings 層）が書き、テーマの tokens:
      # （tokens 層）に勝つので、テーマでなく種類の既定値で決める（同 §3.3）

      PROFILES = {
        techbook: {},
        novel: {
          %i[page use]                => 'bunko_standard',
          %i[page section_pagebreak]  => false,
          %i[page chapter_pagebreak]  => 'any',
          %i[page writing_mode]       => 'vertical',
          %i[page heading_numbering]  => 'none',
          %i[index_glossary enabled]  => false,
          %i[lint ruleset]            => 'novel',
          %i[metrics use]             => 'none',
          %i[notation web_novel]      => true,
          %i[theme name]              => 'novel',
          %i[typography heading font] => 'Noto Serif JP',
          %i[legal disclaimer]        => NOVEL_DISCLAIMER,
          %i[legal trademark]         => '',
          %i[legal twemoji]           => ''
        },
        picture_book: {
          %i[page layout]             => 'fixed',
          %i[page heading_numbering]  => 'none',
          %i[index_glossary enabled]  => false,
          %i[lint ruleset]            => 'minimal',
          %i[metrics use]             => 'none',
          %i[furigana repeat]         => 'all',
          %i[furigana katakana]       => true,
          %i[theme name]              => 'picture-book',
          %i[typography body font]    => 'Zen Maru Gothic',
          %i[typography heading font] => 'Zen Maru Gothic',
          %i[book cover]              => 'master'
        }
      }.freeze

      # book.type を書かなかった本（1.x の本）の種類
      DEFAULT_TYPE = ConfigKeys::KEYS.fetch(%i[book type]).default.to_sym

      module_function

      # 種類の名前の一覧（著者への案内と検査に使う）
      def types = PROFILES.keys

      # book.yml の生の値から、種類を決める。書かなければ techbook。
      #
      # 知らない名前も techbook として組み、名前の誤りは組み合わせの検査（vs build・vs preflight）が
      # 🔴 で示す。ここで止めないのは、設定の読み込みはモジュールの読み込みのときに走り、
      # 止めると vs doctor も vs upgrade も起動できなくなるためである
      #
      # @param raw [Hash] book.yml を読んだそのままのハッシュ（シンボルのキー）
      # @return [Symbol]
      def type_of(raw)
        name = written_type(raw)
        return DEFAULT_TYPE if name.empty?

        PROFILES.key?(name.to_sym) ? name.to_sym : DEFAULT_TYPE
      end

      # book.yml に書かれた book.type の字（書かなければ空）。名前の誤りを示すときにも使う
      #
      # @param raw [Hash] book.yml を読んだそのままのハッシュ
      # @return [String]
      def written_type(raw)
        book = raw.is_a?(Hash) ? raw[:book] : nil
        book.is_a?(Hash) ? book[:type].to_s.strip : ''
      end

      # 読み込んだ設定の book.type が知らない名前なら、その字を返す（正しければ nil）。
      # 組み合わせの検査（Guards::TraitCombinationCheck）が、名前の誤りを示すのに使う
      #
      # @param config [Data, nil] Common::CONFIG
      # @return [String, nil]
      def unknown_type(config)
        name = config&.book&.type.to_s.strip
        name unless name.empty? || PROFILES.key?(name.to_sym)
      end

      # 種類の既定値を、book.yml と同じ入れ子のハッシュにして返す

      #
      # @param type [Symbol]
      # @return [Hash]
      # その本（book.yml の生の値）の種類の既定値のうち、path の値。種類が決めていなければ nil
      # @param raw [Hash] book.yml を読んだそのままのハッシュ（シンボルのキー）
      # @param path [Array<Symbol>] ConfigKeys::KEYS のキー
      def default_for(raw, path) = PROFILES.fetch(type_of(raw))[path]

      def defaults_for(type)
        PROFILES.fetch(type).each_with_object({}) do |(path, value), tree|
          *parents, leaf = path
          parents.reduce(tree) { |node, key| node[key] ||= {} }[leaf] = value
        end
      end
    end
  end
end
