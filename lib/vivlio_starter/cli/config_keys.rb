# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/config_keys.rb
# ================================================================
# 責務:
#   config/book.yml のキーを 1 箇所で宣言する。既定値・著者が埋めるキー・廃止キーの
#   3 状態をここだけで持ち、Common の既定値スキーマと各種案内はここから導出する。
#
# なぜ 1 表にするか:
#   かつては宣言が 4 箇所（default_config_schema / RETIRED_CONFIG_KEYS /
#   REQUIRED_BOOK_KEYS / 各ドメインの DEFAULT_* 定数）に分かれ、同じ既定値が
#   複数箇所にあった。結果として book.yml とコードで値が食い違い、著者がキーを
#   消した瞬間だけ誰も宣言していない値で動く、という状態が 6 件あった。
#   仕様: config-defaults-design-spec.md
#
# 値の書き方（3 状態のいずれか 1 つだけを与える）:
#   Spec[default: 500]        通常のキー。book.yml に無ければこの値で動く
#   Spec[authored: '著者名']   著者が埋めるキー。既定値は無く、空なら記入例つきで促す
#   Spec[retired: '…']        廃止キー。読まずに移行先を案内する
#   （廃止キーには moved_to: を添えられる。値を別のキーへ移したもので、vs upgrade は消さずに移す）
#
# book.yml との一致は config_keys_test.rb が検査する。scaffold の book.yml に
# 書かれた値と default: がずれたらテストが落ちる——これが無いと、宣言を 1 箇所に
# しても食い違いは再発する。
# ================================================================

module VivlioStarter
  module CLI
    # book.yml のキー宣言。Common から参照する。
    module ConfigKeys
      # キー 1 件の宣言。ハッシュリテラルではなく Data を使うのは、打ち間違いを
      # 即座に落とすため（Spec[defualt: 500] は ArgumentError だが
      # { defualt: 500 } は静かに通り、既定値を持たないキーとして振る舞う）。
      Spec = Data.define(:default, :retired, :authored, :moved_to) do
        def initialize(default: nil, retired: nil, authored: nil, moved_to: nil) = super

        # 廃止キーか（値は移行先の案内文）
        def retired? = !retired.nil?

        # 値を別のキーへ移した廃止キーか（値は移した先のパス）。vs upgrade は消さずに移す
        def moved? = !moved_to.nil?

        # 著者が埋めるキーか（値は未設定時に見せる記入例）
        def authored? = !authored.nil?
      end

      # ================================================================
      # 現役キー — scaffold の config/book.yml と 1 対 1 に対応する
      # ================================================================
      KEYS = {
      # ------- book -------
      %i[book main_title]                             => Spec[authored: "本のタイトル"],
      %i[book subtitle]                               => Spec[default: ""],
      %i[book subtitle_style]                         => Spec[default: "wave"],
      %i[book series]                                 => Spec[default: ""],
      %i[book release]                                => Spec[default: ""],
      %i[book publisher]                              => Spec[default: ""],
      %i[book contact]                                => Spec[default: ""],
      %i[book author]                                 => Spec[authored: "著者名"],
      %i[book language]                               => Spec[default: "ja"],
      %i[book isbn]                                   => Spec[default: ""],
      %i[book cover]                                  => Spec[default: "light"],
      # 本の種類。ほかの軸と機能の既定値の組を選ぶ（BookProfile・v2-architecture-spec.md §2.2）。
      # 本全体で一つなので、分冊の巻では上書きできない（WHOLE_BOOK_KEYS）
      %i[book type]                                   => Spec[default: "techbook"],

      # ------- project -------
      %i[project name]                                => Spec[authored: "mybook"],
      %i[project version]                             => Spec[default: "0.1.0"],
      %i[project include_version]                     => Spec[default: true],

      # ------- theme -------
      # テーマの名前。本の themes/<名前>/ を読む（theme-contract-spec.md §7.1）
      %i[theme name]                                  => Spec[default: "standard"],
      # theme.name のほかのキー（color・style・frontispiece.* など）は、選ばれたテーマの theme.yml の
      # options: と組み込みの機能の宣言が持つ（theme-contract-spec.md §3.3・§3.4）。Common.load_config が
      # ここに重ねる（keys_with・v2-architecture-spec.md §5.2）

      # ------- page -------
      %i[page use]                                    => Spec[default: "b5_standard"],
      %i[page section_pagebreak]                      => Spec[default: true],
      %i[page chapter_pagebreak]                      => Spec[default: "recto"],
      %i[page toc_depth]                              => Spec[default: 3],
      %i[page heading_numbering]                      => Spec[default: "chapter_and_section"],
      # 組方向とレイアウト（v2-architecture-spec.md §2.1）。コードは BookTraits から読む
      %i[page writing_mode]                           => Spec[default: "horizontal"],
      %i[page layout]                                 => Spec[default: "reflowable"],

      # ------- typography -------
      %i[typography body font]                        => Spec[default: "Noto Serif JP"],
      %i[typography heading font]                     => Spec[default: "Noto Sans JP"],
      %i[typography column font]                      => Spec[default: "Zen Maru Gothic"],
      %i[typography code font]                        => Spec[default: "HackGen35 Console NF"],
      %i[typography folio font]                       => Spec[default: "Noto Sans JP"],
      %i[typography folio placement]                  => Spec[default: "sides"],

      # ------- output -------
      %i[output targets]                              => Spec[default: "pdf"],
      %i[output pdf_preview close_existing_windows]   => Spec[default: true],
      %i[output pdf_preview window_bounds]            => Spec[default: "{0, 0, 1280, 960}"],
      %i[output pdf combined]                         => Spec[default: true],
      %i[output pdf compress]                         => Spec[default: false],
      %i[output pdf techbook]                         => Spec[default: true],
      %i[output print_pdf bleed]                      => Spec[default: "3mm"],
      %i[output print_pdf crop_marks]                 => Spec[default: true],
      %i[output print_pdf full_bleed]                 => Spec[default: false],
      %i[output print_pdf cover_bleed]                => Spec[default: "scale"],
      %i[output print_pdf icc_profile]                => Spec[default: nil],
      # 製本の方式と背幅（cover-spread-spec.md §2.1）。書かなければ今のまま（そろえず、表と裏を別々に）
      %i[output print_pdf binding]                    => Spec[default: nil],
      %i[output print_pdf spine width]                => Spec[default: nil],
      %i[output print_pdf spine pages]                => Spec[default: nil],
      %i[output print_pdf spine paper]                => Spec[default: nil],
      %i[output print_pdf spine cover_paper]          => Spec[default: "0.23mm"],
      %i[output print_pdf spine title]                => Spec[default: nil],
      %i[output print_pdf spine author]               => Spec[default: nil],
      %i[output epub embed]                           => Spec[default: true],
      %i[output kindle embed]                         => Spec[default: false],

      # ------- verify -------
      %i[verify external_links]                       => Spec[default: false],
      %i[verify timeout]                              => Spec[default: 10],
      %i[verify max_concurrency]                      => Spec[default: 5],

      # ------- legal -------
      %i[legal disclaimer]                            => Spec[default: "本書は教育目的で作成された入門書であり、情報の提供のみを目的としています。内容の正確性には万全を期しておりますが、技術的な詳細については、専門的な文献もあわせてご参照ください。\n本書の内容を参考にした結果生じた損害や、本書の内容を実行・運用・適用したことによって発生した問題について、著者・発行者および関係者は一切の責任を負いかねます。\n"],
      %i[legal trademark]                             => Spec[default: "本書に登場するシステム名や製品名は、関係各社の商標または登録商標です。\n本書では ™、®、© などのマークは省略しています。\n"],
      %i[legal twemoji]                               => Spec[default: "本書で使用している絵文字画像は Twemoji (https://twemoji.twitter.com) を利用しています。\nCopyright © Twitter, Inc and other contributors. Licensed under CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/).\n"],

      # ------- notation -------
      # 小説投稿サイトの記法を読むか（v2-architecture-spec.md §7.1。読む段は S8 で足す）
      %i[notation web_novel]                          => Spec[default: false],

      # ------- furigana -------
      # vs furigana の基準の水準と振る範囲（furigana-spec.md §1.4）。基準は著者が決めるので既定値を置かない
      %i[furigana level]                              => Spec[default: nil],
      %i[furigana repeat]                             => Spec[default: "chapter"],
      # 片仮名だけの語にも振るか（furigana-spec.md §9。絵本の種類の既定値は true）
      %i[furigana katakana]                           => Spec[default: false],

      # ------- index_glossary -------
      %i[index_glossary enabled]                      => Spec[default: true],
      %i[index_glossary use_mecab]                    => Spec[default: true],
      %i[index_glossary timezone]                     => Spec[default: "Asia/Tokyo"],
      %i[index_glossary context_width]                => Spec[default: 40],
      %i[index_glossary exclude_chapters]             => Spec[default: []],

      # ------- index -------
      %i[index auto_discovery]                        => Spec[default: true],
      %i[index title]                                 => Spec[default: "索引"],
      %i[index target_terms]                          => Spec[default: "light"],
      %i[index candidate_pool]                        => Spec[default: 3.0],
      %i[index auto_approve]                          => Spec[default: false],
      %i[index common_term_ratio]                     => Spec[default: 0.5],
      %i[index reference_style]                       => Spec[default: "main_and_sub"],
      %i[index page_range_min]                        => Spec[default: 3],

      # ------- glossary -------
      %i[glossary title]                              => Spec[default: "用語集"],
      %i[glossary require_definition]                 => Spec[default: false],
      %i[glossary max_definition_length]              => Spec[default: 500],

      # ------- metrics -------
      %i[metrics use]                                 => Spec[default: "standard"],
      %i[metrics compact chapter min]                 => Spec[default: 800],
      %i[metrics compact chapter ideal]               => Spec[default: [1100, 3400]],
      %i[metrics compact chapter max]                 => Spec[default: 4200],
      %i[metrics compact section min]                 => Spec[default: 400],
      %i[metrics compact section ideal]               => Spec[default: [1000, 2800]],
      %i[metrics compact section max]                 => Spec[default: 4000],
      %i[metrics handy chapter min]                   => Spec[default: 2900],
      %i[metrics handy chapter ideal]                 => Spec[default: [3400, 5700]],
      %i[metrics handy chapter max]                   => Spec[default: 6800],
      %i[metrics handy section min]                   => Spec[default: 400],
      %i[metrics handy section ideal]                 => Spec[default: [1000, 2800]],
      %i[metrics handy section max]                   => Spec[default: 4000],
      %i[metrics standard chapter min]                => Spec[default: 4200],
      %i[metrics standard chapter ideal]              => Spec[default: [4800, 8500]],
      %i[metrics standard chapter max]                => Spec[default: 9700],
      %i[metrics standard section min]                => Spec[default: 400],
      %i[metrics standard section ideal]              => Spec[default: [1000, 2800]],
      %i[metrics standard section max]                => Spec[default: 4000],
      %i[metrics commercial chapter min]              => Spec[default: 6400],
      %i[metrics commercial chapter ideal]            => Spec[default: [7800, 14600]],
      %i[metrics commercial chapter max]              => Spec[default: 17800],
      %i[metrics commercial section min]              => Spec[default: 400],
      %i[metrics commercial section ideal]            => Spec[default: [1000, 2800]],
      %i[metrics commercial section max]              => Spec[default: 4000],
      %i[metrics heavy chapter min]                   => Spec[default: 9200],
      %i[metrics heavy chapter ideal]                 => Spec[default: [11000, 16000]],
      %i[metrics heavy chapter max]                   => Spec[default: 19600],
      %i[metrics heavy section min]                   => Spec[default: 400],
      %i[metrics heavy section ideal]                 => Spec[default: [1000, 2800]],
      %i[metrics heavy section max]                   => Spec[default: 4000],
      %i[metrics author_custom chapter min]           => Spec[default: 6400],
      %i[metrics author_custom chapter ideal]         => Spec[default: [7800, 14600]],
      %i[metrics author_custom chapter max]           => Spec[default: 17800],
      %i[metrics author_custom section min]           => Spec[default: 400],
      %i[metrics author_custom section ideal]         => Spec[default: [1000, 2800]],
      %i[metrics author_custom section max]           => Spec[default: 4000],
      %i[metrics exclude_chapters]                    => Spec[default: [0, "90-98", 99]],
      %i[metrics kanji_ratio min]                     => Spec[default: 20],
      %i[metrics kanji_ratio ideal]                   => Spec[default: [25, 35]],
      %i[metrics kanji_ratio max]                     => Spec[default: 45],
      %i[metrics word_length min]                     => Spec[default: 1.5],
      %i[metrics word_length ideal]                   => Spec[default: [2.0, 2.5]],
      %i[metrics word_length max]                     => Spec[default: 3.0],
      %i[metrics readability standard]                => Spec[default: 40],
      %i[metrics readability easy]                    => Spec[default: 60],
      %i[metrics labels too_short]                    => Spec[default: "加筆検討"],
      %i[metrics labels just_right]                   => Spec[default: "ちょうどよい"],
      %i[metrics labels too_long]                     => Spec[default: "やや長い"],
      %i[metrics labels monotonous]                   => Spec[default: "表現が単調"],
      %i[metrics labels too_complex]                  => Spec[default: "やや難解"],

      # ------- lint -------
      # 規則の組の名前（v2-architecture-spec.md §6。組の中身は S5-5 で Lint::RULESETS に置く）
      %i[lint ruleset]                                => Spec[default: "technical"],
      %i[lint disabled_rules]                         => Spec[default: ["arabic-kanji-numbers"]],
      %i[lint sentence_length_max]                    => Spec[default: 100],
      %i[lint parenthetical_length_max]               => Spec[default: 60],
      %i[lint trim_long_vowel]                        => Spec[default: true],
      %i[lint allow_space_around_code]                => Spec[default: true],
      %i[lint allow_space_between_ja_en]              => Spec[default: true],
      %i[lint line_links]                             => Spec[default: "compact"],

      # ------- spellcheck -------
      %i[spellcheck extra_dictionaries]               => Spec[default: nil],
      %i[spellcheck check_code_blocks]                => Spec[default: false],

      # ------- pdf_read -------
      %i[pdf_read text_area top_margin]               => Spec[default: nil],
      %i[pdf_read text_area bottom_margin]            => Spec[default: nil],
      %i[pdf_read text_area inner_margin]             => Spec[default: nil],
      %i[pdf_read text_area outer_margin]             => Spec[default: nil],
      %i[pdf_read page_separator]                     => Spec[default: false],
      %i[pdf_read ocr mode]                           => Spec[default: "auto"],
      %i[pdf_read ocr languages]                      => Spec[default: ["japanese", "english"]],
      %i[pdf_read ocr dpi]                            => Spec[default: 300],
      %i[pdf_read ocr psm]                            => Spec[default: 3],
      %i[pdf_read ocr inline_image_text]              => Spec[default: "include"],
      }.freeze

      # ================================================================
      # 廃止キー — 読まずに移行先を案内する
      # ================================================================
      # 値は「代わりにどうするか」。著者が読んで行動できる文言にすること
      # （警告は具体的な修正案とセットにする、が本プロジェクトの流儀）。
      # 表示は書かれていたキーの分だけなので、1 件だけ出ても読めるように書く（「同上」と書かない）。
      # 廃止した経緯や実装の事情は、著者の行動に関わらないので書かない。
      # 廃止したら book.yml と scaffold からもキーを消し、ここへ 1 行足す。
      RETIRED = {
      %i[verify images]                          => Spec[retired: "画像の実在は常に確かめます。警告が出たら画像のパスかファイル名を直してください"],
      %i[verify bare_urls]                       => Spec[retired: "URL はそのまま書いて構いません（警告しなくなりました）"],
      %i[index auto_approve_threshold]           => Spec[retired: "索引の語数は index.target_terms で指定します（目安は vs index:plan で確認できます）"],
      %i[index review_threshold]                 => Spec[retired: "候補に挙げる語の数は index.candidate_pool で指定します"],
      %i[index high_candidates_ratio]            => Spec[retired: "推奨する語の数は index.target_terms で指定します"],
      %i[metrics mattr_window]                   => Spec[retired: "語彙多様度を測る窓幅は固定になりました"],
      %i[spellcheck extra_words]                 => Spec[retired: "指摘したくない語は config/spellcheck_user_dictionary.yml に書きます（vs lint --register で一括登録もできます）"],
      %i[spellcheck ignore_words]                => Spec[retired: "指摘したくない語は config/spellcheck_user_dictionary.yml に書きます"],
      %i[index_glossary library]                 => Spec[retired: "書き出し先と取り込み元は vs index:export mybook.yml のように引数で指定します（既定は index_library.yml）"],
      %i[index_glossary smart_context_cutting]   => Spec[retired: "文脈の切り出し方は固定になりました"],
      %i[preflight allowed_classes]              => Spec[retired: "使うクラスの CSS を stylesheets/ に書けば、警告は出なくなります"],
      %i[typography column font_size]            => Spec[retired: "コラムの文字の大きさは stylesheets/custom.css に .column { font-size: 9pt; } のように書きます"],
      %i[vfm hard_line_breaks]                   => Spec[retired: "原稿の改行は常に改行として組みます。章ごとに変えるときは、その章のフロントマターに vfm: { hardLineBreaks: false } と書きます"],
      %i[lint config]                            => Spec[retired: "校正のルールは config/.textlintrc.yml に書きます"],
      %i[lint disabled_terms]                    => Spec[retired: "指摘したくない語句は config/textlint_allowlist.yml に書きます"],
      %i[index backlink_dedup]                   => Spec[retired: "索引のバックリンクの重複は常に取り除きます"],
      %i[glossary backlink_dedup]                => Spec[retired: "用語集のバックリンクの重複は常に取り除きます"],
      %i[directories]                            => Spec[retired: "contents/ や stylesheets/ の名前は変更できません"],
      %i[cache]                                  => Spec[retired: "キャッシュは常に .cache/vs に置きます"],
      %i[commands]                               => Spec[retired: "vfm コマンドの名前は変更できません"],
      %i[vivliostyle]                            => Spec[retired: "Vivliostyle の実行の設定は固定になりました"],
      %i[book title]                             => Spec[retired: "書名は book.main_title に書きます"],
      %i[metrics clause_length]                  => Spec[retired: "使われていなかった設定です。消しても結果は変わりません"],
      %i[index max_sub_references]               => Spec[retired: "副次参照の最大値は 8 で固定になりました"],
      %i[output cover]                           => Spec[retired:"巻ごとに表紙を変えられるよう、書名と同じ book: の下に置きます", moved_to: %i[book cover]],
      %i[output include_version]                 => Spec[retired: "ファイル名を決める name・version と同じ project: の下に置きます", moved_to: %i[project include_version]],
      %i[output epub layout]                     => Spec[retired: "レイアウトは本全体で一つです。page.layout に書いてください"],
      %i[output kindle layout]                   => Spec[retired: "レイアウトは本全体で一つです。page.layout に書いてください"],
      }.freeze

      # 現役キーと廃止キーを合わせた全宣言
      ALL = KEYS.merge(RETIRED).freeze

      # book: の下にあるが本全体で一つで、分冊の巻ごとには変えないキー（v2-architecture-spec.md §5.4）。
      # 巻ごとに種類が違う本は、別の本として作る
      WHOLE_BOOK_KEYS = %i[type].freeze

      module_function

      # 現役キーに、選ばれたテーマのオプションと機能の宣言（Theme::Resolved#config_specs）を重ねた表。
      # 設定を読む仕組みは、どれもこの入口を通る（v2-architecture-spec.md §5.2）
      # @param theme_specs [Hash{Array<Symbol> => Spec}]
      def keys_with(theme_specs = {}) = KEYS.merge(theme_specs)

      # 既定値スキーマ（Common.default_config_schema の実体）。
      # 葉キーの宣言から入れ子ハッシュを組み立て直す。default: を持たないキー
      # （authored:）は nil——著者が埋めるまで値は無い。
      # @param theme_specs [Hash{Array<Symbol> => Spec}] テーマの宣言（keys_with）
      def default_schema(theme_specs = {})
        keys_with(theme_specs).each_with_object({}) do |(path, spec), tree|
          *parents, leaf = path
          node = parents.reduce(tree) { |h, key| h[key] ||= {} }
          node[leaf] = spec.default
        end
      end

      # 著者が埋めるキーと、未設定時に見せる記入例。
      # @return [Hash{Array<Symbol> => String}]
      def authored_examples
        KEYS.select { |_, spec| spec.authored? }.transform_values(&:authored)
      end

      # 廃止キーと移行先の案内。
      # @return [Hash{Array<Symbol> => String}]
      def retirement_notices
        RETIRED.transform_values(&:retired)
      end

      # 値を別のキーへ移した廃止キーと、移した先（multivolume-spec.md §3.5）。
      # @return [Hash{Array<Symbol> => Array<Symbol>}]
      def moves
        RETIRED.select { |_, spec| spec.moved? }.transform_values(&:moved_to)
      end

      # 分冊の巻で上書きできる book.yml のキー（multivolume-spec.md §3.2）。巻には book: の一段を
      # 省いて平らに書くので、book: の下の現役キーの名前がそのまま巻のキーになる。
      # 本全体で一つのキー（WHOLE_BOOK_KEYS）は除く。
      # @return [Array<String>]
      def book_keys
        KEYS.keys.filter_map do |section, key, *rest|
          key.to_s if section == :book && rest.empty? && !WHOLE_BOOK_KEYS.include?(key)
        end
      end
    end
  end
end
