# frozen_string_literal: true

require 'fileutils'
require 'cgi/escape'
require 'json'
require 'yaml'
require_relative 'config_keys'
require_relative 'book_profile'
require_relative 'book_traits'
require_relative 'theme'
require_relative 'units'
require_relative 'spinner'
require_relative 'source_aliases'
require_relative 'build/volumes'

# Common::CONFIG — book.yml の再帰的 Data ラッパー
# 正規記法（The One Way）は config-access-unification-spec.md §2 を参照。
# * 静的キーはドット記法:   Common::CONFIG.book.main_title
# * 動的キーはシンボル:     Common::CONFIG[section] / CONFIG.dig(:a, :b)（Symbol のみ。String は不可）
# * パターンマッチ対応:     case Common::CONFIG in { page: { size: } } ...
# * 安全な設定変更:         著者が book.yml を編集した後は reload_configuration! で最新化
# * 不変性の保証:           .freeze により、ビルド実行中の誤った書き換えを防止
# * 存在保証:               default_config_schema が全セクション・既知キーを保証（未設定は nil）

module VivlioStarter
  module CLI
    module Common
      module_function

      # --- 定数定義 ---
      # 定義リストの字下げした継続行の印（WORD JOINER）。前処理が置いて後処理が読むので、値を 1 つにする
      DEFINITION_CONTINUATION_MARK = "\u2060"
      # \u7528\u8a9e\u96c6\u306e\u5370 \u2020 \u306e\u524d\u306b\u7f6e\u304d\u3001\u524d\u306e\u8a9e\u3068\u5206\u304b\u308c\u306a\u3044\u3088\u3046\u306b\u3059\u308b\u5b57\uff08WORD JOINER\uff09\u3002\u548c\u6587\u306e\u5b57\u3068 \u2020 \u306e
      # \u3042\u3044\u3060\u306f\u6298\u308c\u76ee\u306b\u306a\u308a\u3001\u300c\u7d22\u5f15\uff0f\u2020\u300d\u3068\u5370\u3060\u3051\u304c\u6b21\u306e\u884c\u306e\u982d\u3078\u9001\u3089\u308c\u3066\u3044\u305f\uff08\u6539\u5584\u6848 #224\uff09\u3002
      # \u7528\u8a9e\u96c6\u306e\u30ea\u30f3\u30af\u3092\u4f5c\u308b\u524d\u51e6\u7406\u3068\u3001\u884c\u306e\u6298\u308c\u65b9\u3092\u898b\u7a4d\u3082\u308b LeadLayout\u30fbPDF \u3068\u7167\u3089\u3059 ChapterLeadCheck \u304c
      # \u540c\u3058\u5b57\u3092\u4f7f\u3046\u306e\u3067\u3001\u5024\u3092 1 \u3064\u306b\u3059\u308b\u3002\u5b9a\u7fa9\u30ea\u30b9\u30c8\u306e\u5370\u3068\u540c\u3058\u5b57\u3060\u304c\u3001\u3042\u3061\u3089\u306f\u884c\u306e\u982d\u3067\u3060\u3051\u8aad\u3080
      GLOSSARY_GLUE = "\u2060"
      # 著者名の後ろに添える役割の印。表紙（{{author-mark}}）と本扉で同じ文字・同じ並び（名前［著］）にするので、値を 1 つにする（改善案 #215）
      AUTHOR_MARK = '[著]'

      REQUIRED_YAML_FILES = %w[
        config/book.yml config/catalog.yml config/page_presets.yml
      ].freeze

      CONFIG_FILE = 'config/book.yml'
      PAGE_PRESETS_FILE = 'config/page_presets.yml'
      FONT_SIZE_KEYS = %i[base_font_size folio_font_size].freeze
      PAGE_PRESET_EXCLUDE_KEYS = %i[preset use preset_name].freeze
      # 直接ビルド（book.yml を持たない単一 Markdown）の版面。配布資料は A4 が一般的なので A4。
      # 行送りは本書と同じ a4_custom（1.6）——A4 は 1 行が約 44 字と長く、標準の 1.5 では窮屈に見える。
      # 直接ビルドは gem 同梱の page_presets.yml を読むので、著者が自分の本の a4_custom を変えても影響しない
      DIRECT_PAGE_PRESET = 'a4_custom'
      LEVELS = { 'error' => 0, 'warn' => 1, 'info' => 2, 'success' => 2, 'action' => 2, 'debug' => 3 }.freeze
      # --log 未指定時のレベル（🟡 警告と 🔴 エラーだけを出す）
      DEFAULT_LOG_LEVEL = LEVELS['warn']
      # 利用者に案内するログレベル名（success / action は内部の分類なので出さない）
      LOG_LEVEL_NAMES = %w[error warn info debug].freeze

      CONFIG_DIR = 'config'
      CONTENTS_DIR = 'contents'
      STYLESHEETS_DIR = 'stylesheets'
      IMAGES_DIR = 'images'
      # 動画の置き場（章ごとの videos/<章>/。video-spec.md §2.2）。vs create は作らない
      VIDEOS_DIR = 'videos'
      DATA_DIR = 'data'
      CODES_DIR = 'codes'
      TEMPLATES_DIR = 'templates'
      COVERS_DIR = 'covers'
      # 表紙の元にできる画像の拡張子（この順に探す）。どれも ImageMagick がそのまま読む
      COVER_RASTER_EXTENSIONS = %w[png jpg jpeg webp].freeze
      VFM_COMMAND = 'vfm'
      CACHE_DIR = '.cache/vs'
      # ------------------------------------------------------------
      # ビルドワークスペース（P4: 中間生成物の分離場所）
      # ------------------------------------------------------------
      # 中間 md/HTML/中間 PDF/EPUB 作業物はルートではなくこの配下に閉じる。
      # 4 消費者 dir は同一深度（ルートから 4 階層）にすることが仕様の要:
      # 資産への相対プレフィックスが全消費者で共通になり、html/ から
      # 消費者 dir へのコピーが無加工（バイト同一）で成立する（P4 §3.1）。
      BUILD_DIR        = "#{CACHE_DIR}/build"
      BUILD_HTML_DIR   = "#{BUILD_DIR}/html"
      BUILD_PDF_DIR    = "#{BUILD_DIR}/pdf"
      BUILD_EPUB_DIR   = "#{BUILD_DIR}/epub"
      BUILD_KINDLE_DIR = "#{BUILD_DIR}/kindle"

      # vivliostyle の作業ディレクトリ（生成 config の workspaceDir）。
      # 中身はエントリ HTML の写しと publication.json で、publication.json は各ビルドが
      # 自分のエントリ一覧で上書きする。PDF 枝は素材（画像・CSS・フォント）を写さない
      # （VivliostyleConfigWriter::SKIPPED_ASSET_EXTENSIONS。以前は 15,600 ファイル写していた）。1 つを共有した
      # まま 2 つの vivliostyle が同時に走れば確実に踏み合うため、PDF 枝と EPUB 枝で
      # 分ける（build-target-parallelization-spec.md §3.1）。
      # **消費者 dir と同じ 4 階層に置くこと**——`.vivliostyle/pdf` のように 1 段
      # 深くすると資産への相対プレフィックス（ASSET_PREFIX）が合わなくなる。
      BUILD_VIVLIOSTYLE_PDF_DIR  = "#{BUILD_DIR}/.vivliostyle-pdf"
      BUILD_VIVLIOSTYLE_EPUB_DIR = "#{BUILD_DIR}/.vivliostyle-epub"

      # 索引スキャン結果の中間 YAML（書き手 IndexMatchScanner・読み手 UnifiedPageBuilder）。
      # ルートではなくワークスペース直下へ置き、ルート無汚染を保つ（P4b §2.5）。
      INDEX_MATCHES_FILE = "#{BUILD_DIR}/_index_matches.yml"

      # 中間 HTML/md から著者資産（stylesheets/ images/ 等）への相対プレフィックス。
      # 生成時に正しいプレフィックスで書く（コピー時 gsub はしない）が P4 §3.3 の方針。
      # 資産参照を生成する choke point（FrontmatterGenerator / ImagePathNormalizer /
      # MathTransformer / Techbook::Processor / TocGenerator / UnifiedPageBuilder）は
      # 必ずこの値を参照すること。
      # ワークスペース（ルートから 4 階層）からルート資産への上方参照。
      ASSET_PREFIX = '../../../../'

      # ================================================================
      # Recursive Data Wrapper (Ruby 4.0 Style)
      # ================================================================

      # Data の既存メソッドと衝突すると [] やドット記法が member を返せなくなるため、
      # ロード時に警告する（dig は wrap_config が後付けするメソッド）
      RESERVED_CONFIG_KEYS = (Data.instance_methods | %i[dig]).freeze

      # Hashを再帰的にDataオブジェクトに変換するヘルパー
      # ドット記法と [] アクセスの両方を提供します
      # 正規記法は config-access-unification-spec.md §2 を参照
      def wrap_config(input)
        case input
        in Hash
          # キーを動的にDataの属性として定義
          keys = input.keys
          warn_reserved_config_keys(keys)
          cls = Data.define(*keys) do
            # 動的キー用の [] アクセス（Symbol 限定・member 限定）。
            # respond_to? ベースだと to_h 等のメソッド戻り値が漏れるため member 限定とし、
            # String キーは記法混在の再発を防ぐため即座にエラーにする（The One Way）。
            def [](key)
              raise ArgumentError, "CONFIG のキーは Symbol で指定してください（String は不可）: #{key.inspect}" if key.is_a?(String)

              members.include?(key) ? public_send(key) : nil
            end

            # パターンマッチング(deconstruct_keys)への対応。
            # keys が nil のとき全体を返すのは Ruby の規約（`in { **rest }` で全キーを束縛可能にする）
            def deconstruct_keys(keys) = keys.nil? ? to_h : to_h.slice(*keys)

            # 動的な多段アクセス用の dig（Symbol キーのみ。配列添字の Integer は可）
            def dig(*keys)
              keys.reduce(self) do |obj, key|
                return nil unless obj.respond_to?(:[])

                obj[key]
              end
            end
          end
          cls.new(**input.transform_values { wrap_config(it) })
        in Array
          input.map { wrap_config(it) }
        else
          input
        end
      end

      # book.yml のキーが Data の予約メソッド名と衝突していないかを検査する。
      # 衝突すると member 定義がメソッドを上書き（またはその逆）して静かに誤動作するため、
      # ロード時に著者へ改名を促す。
      def warn_reserved_config_keys(keys)
        reserved = keys.map { it.respond_to?(:to_sym) ? it.to_sym : it } & RESERVED_CONFIG_KEYS
        return if reserved.empty?

        log_warn("book.yml のキー名 #{reserved.join(', ')} は予約名のため正しく参照できません。別名への変更を推奨します（例: hash → hash_value）")
      end

      # ================================================================
      # Validation & Loading
      # ================================================================

      def ensure_required_yaml_files!
        REQUIRED_YAML_FILES.each do |path|
          abort_with_error("必須設定ファイルが見つかりません: #{path}") unless File.file?(path)

          case YAML.safe_load(File.read(path, encoding: 'utf-8'), aliases: true, symbolize_names: true)
          in Hash | Array
            # Valid
          in String | Integer => value if path == Build::CatalogLoader::CATALOG_FILE
            # 目次に `00-02` とだけ書いた場合など。ファイルの作り直し（doctor --fix）ではなく、区分の書き方を示す
            abort_with_error(Build::CatalogLoader.unsectioned_catalog_message(value))
          else
            abort_with_error("必須設定ファイルの内容が空、または形式が不正です: #{path}\n        修復するには vs doctor --fix を実行してください（破損ファイルはバックアップを取得します）")
          end
        rescue StandardError => e
          abort_with_error("必須設定ファイルの解析に失敗しました (#{path}): #{e.message}\n        修復するには vs doctor --fix を実行してください（破損ファイルはバックアップを取得します）")
        end
      end

      # 必須 YAML がすべて存在し、かつ解析可能かを abort せずに判定する。
      # モジュール初期ロードで使用（破損時に起動ごと止めてしまうと、修復手段で
      # ある vs doctor --fix 自体が実行できなくなるため）
      def required_yaml_files_loadable?
        REQUIRED_YAML_FILES.all? do |path|
          File.file?(path) &&
            (YAML.safe_load(File.read(path, encoding: 'utf-8'), aliases: true, symbolize_names: true) in Hash | Array)
        rescue StandardError
          false
        end
      end

      # book.yml を読み込み、既定値を重ねて返す。
      #
      # 後のものが前のものを上書きする（v2-architecture-spec.md §5.3）。
      #   1. ConfigKeys の既定値
      #   2. 本の種類の既定値（BookProfile。book.type を先に読んで決める）
      #   4. 判型のプリセット（page.use）
      #   5. book.yml に書いた値
      # （3 のテーマのオプションの既定値は S6 で足す。6 の巻ごとの上書きは Build::Volumes が、
      # ここの結果に重ねる）
      def load_config
        YAML.load_file(CONFIG_FILE, aliases: true, symbolize_names: true) => raw_config
        # 既定値をマージすると未知キーが落ちるので、著者の記述はここで記録する
        @authored_keys = collect_key_paths(raw_config)
        profile = BookProfile.defaults_for(BookProfile.type_of(raw_config))
        # テーマのオプションの既定値（v2-architecture-spec.md §5.3 の 3）。theme.name を生の YAML から先に取り出す。
        # 書いていなければ本の種類の既定のテーマ（小説は novel）の宣言を使う
        written_theme = raw_config[:theme].is_a?(Hash) ? raw_config[:theme][:name] : nil
        @theme_specs = theme_specs_for(blank?(written_theme) ? profile.dig(:theme, :name) : written_theme)
        cfg = apply_page_preset(raw_config, fallback_use: profile.dig(:page, :use))
        merge_hardcoded_defaults(cfg, profile)
      end

      # 既定値スキーマ（と本の種類の既定値）の上に、book.yml の値を重ねる。
      # book.yml に記述がなくても全セクション・既知キーが常に存在し、
      # CONFIG.lint.config のようなドット記法が安全になる（値未設定なら nil）。
      # 仕様: config-access-unification-spec.md §2.2
      #
      # @param cfg [Hash] book.yml の値（判型のプリセットを当てた後）
      # @param profile [Hash] 本の種類の既定値（BookProfile.defaults_for。book.yml と同じ入れ子）
      def merge_hardcoded_defaults(cfg, profile = {})
        defaults = deep_merge_config(default_config_schema, profile)
        defaults.merge(cfg) { |_key, default_val, user_val| deep_merge_config(default_val, user_val) }
      end

      # 既定値と book.yml の値を再帰的にマージする。
      # 著者が「キーだけ書いて値を空欄」にした場合（nil）は既定値を採用する。
      # false は明示的な設定として尊重する（nil のみ既定値扱い）。
      def deep_merge_config(default, user)
        case [default, user]
        in [Hash => d, Hash => u] then d.merge(u) { |_k, dv, uv| deep_merge_config(dv, uv) }
        in [_, nil] then default
        else user
        end
      end

      # ================================================================
      # 廃止した設定キー
      # ================================================================
      # キーを廃止したら**ここへ 1 行足すだけ**でよい。検出も案内もこの表が担い、
      # 各コマンドは何も書かない。
      #
      # なぜ CONFIG では判定できないか:
      #   CONFIG は既定値スキーマとマージした「実効値」の view であって、著者が
      #   何を書いたかを答えるものではない。スキーマ外のキーは自由拡張のために
      #   素通しするので、今は CONFIG の形からでも記述の有無を言い当てられる。
      #   だがそれは「そのキーがスキーマに無い」ことに寄りかかった判定で、同名の
      #   キーが既定値付きで復活した途端、誰も書いていないのに警告が出るようになる。
      #   ここで問うているのは記述の有無なので、マージ前の生の記述を見る。
      #
      # 値は「代わりにどうするか」。著者が読んで行動できる文言にすること
      # （警告は具体的な修正案とセットにする、が本プロジェクトの流儀）。
      RETIRED_CONFIG_KEYS = ConfigKeys.retirement_notices.freeze

      # 著者が book.yml に実際に書いたキーの集合（既定値のマージ前）。
      # load_config が記録する。CONFIG が「実効値」を答えるのに対し、
      # こちらは「何が書かれていたか」を答える。
      #
      # **廃止キー検出の内部実装であり、汎用 API ではない**（private_class_method）。
      # book.yml には現役キーを全部載せる方針なので、現役キーに対する authored_key? は
      # 全プロジェクトで常に真になり情報量がゼロである。意味を持つのは book.yml から
      # 消してある廃止キーに対してだけ。詳細は config-retirement-guidelines.md §3。
      def authored_keys = @authored_keys ||= Set[]

      # 著者がそのキーを book.yml に書いたか。
      # @param path [Array<Symbol>] 例: authored_key?(:metrics, :mattr_window)
      def authored_key?(*path) = authored_keys.include?(path)

      # 廃止キーが書かれていたら、まとめて 1 回だけ案内する。
      # 黙って無視すると「設定したのに効かない」という最悪の形になる。
      def warn_retired_config_keys
        return if @retired_keys_reported

        @retired_keys_reported = true
        found = RETIRED_CONFIG_KEYS.select { |path, _| authored_key?(*path) }
        return if found.empty?

        moved, removed = found.partition { |path, _| ConfigKeys.moves.key?(path) }
        moved.each { |path, guidance| warn_moved_config_key(path, guidance) }
        return if removed.empty?

        removed.each do |path, guidance|
          log_warn("config/book.yml の #{path.join('.')} は廃止されました", detail: guidance)
        end
        log_warn('上記のキーは読み込まれません。vs upgrade で book.yml から消せます（手で削除しても構いません）')
      end

      # 値を別のキーへ移した廃止キーの案内（multivolume-spec.md §3.5）。消すのではなく移すので、
      # 書いてあった値を添えて、移した先の書き方を示す。
      def warn_moved_config_key(path, guidance)
        target = ConfigKeys.moves.fetch(path)
        value = CONFIG&.dig(*path)
        line = "#{target.last}: #{value.nil? ? '…' : value}"
        log_warn("config/book.yml の #{path.join('.')} は #{target.join('.')} へ移りました",
                 detail: "#{guidance}\n" \
                         "→ vs upgrade で移せます（手で移すなら、#{target[0...-1].join('.')}: の下に #{line} と書き、" \
                         "#{path[0...-1].join('.')}: の下の行を消します）")
      end

      # ネストしたハッシュのキーパスを集合にする（authored_keys の作成用）
      def collect_key_paths(node, prefix = [], into = Set[])
        return into unless node.is_a?(Hash)

        node.each do |key, value|
          path = prefix + [key]
          into << path
          collect_key_paths(value, path, into)
        end
        into
      end

      # book.yml の全セクションの既定値スキーマ。
      # コードが参照する既知キーを列挙し、未設定時のドット記法アクセスを保証する。
      # nil は「既定値なし（未設定）」を表し、実際の既定値は従来どおり参照側が決める。
      # book.yml の全セクションの既定値スキーマ。
      # 宣言は ConfigKeys::KEYS が持つ（config-defaults-design-spec.md）。
      # ここは葉キーの宣言から入れ子ハッシュを組み立て直すだけで、値は持たない。
      def default_config_schema = ConfigKeys.default_schema(theme_specs)

      # 選ばれたテーマのオプションと機能の宣言（ConfigKeys の形）。load_config が book.yml の theme.name から
      # 決める。book.yml を読む前（直接ビルド・プロジェクトの外）は既定のテーマの宣言
      def theme_specs = @theme_specs ||= theme_specs_for(nil)

      # @param name [String, nil] theme.name
      def theme_specs_for(name) = Theme.for_settings(name)&.config_specs || {}

      # --- Hardcoded Defaults (Data objects for immutability) ---
      #
      # @param cfg [Hash] book.yml の値
      # @param fallback_use [String, nil] book.yml に page.use が無いときに選ぶプリセット（本の種類の既定値）
      def apply_page_preset(cfg, fallback_use: nil)
        cfg = cfg.merge(page: {}) if fallback_use && !cfg[:page].is_a?(Hash)
        case cfg
        in { page: { **page_cfg } }
          preset_name = page_preset_name(page_cfg, fallback_use)
          return cfg if blank?(preset_name)

          presets = load_page_presets
          case presets[preset_name.to_sym]
          in Hash => selected
            # プリセット既定 < 著者インライン値（page_cfg）。page_cfg は use 等の選択子キーも
            # 含むが、選択子は既に消費済みで害はない（仕様 §3.6）。
            cfg.merge(page: normalize_page_units(selected.merge(page_cfg)))
          else
            cfg
          end
        else
          cfg
        end
      end

      # 選ばれた判型のプリセットの名前。book.yml の page.use（旧名 preset・preset_name）、無ければ本の種類の既定値
      def page_preset_name(page_cfg, fallback_use)
        page_cfg.values_at(*PAGE_PRESET_EXCLUDE_KEYS).find { it } || fallback_use
      end

      # page_presets.yml に無いプリセットが選ばれていれば、その名前と、どこで選ばれたか。
      # 知らない名前のままだと apply_page_preset は何も当てず、本文の版面は既定（B5）で組まれ、
      # 表紙だけが別の判型を探して止まる。本を読むコマンドの入口（RootCommand）が、この結果を見て止める。
      # 状態を持たないよう、book.yml をその場で読み直す（load_config を呼ぶテストの値を持ち越さない）
      # @return [Hash, nil] { name:, source: :book_yml | :book_type, type: }
      def find_unknown_page_preset(raw_config = load_raw_book_config)
        return nil unless raw_config.is_a?(Hash) && File.file?(PAGE_PRESETS_FILE)

        type = BookProfile.type_of(raw_config)
        page_cfg = raw_config[:page].is_a?(Hash) ? raw_config[:page] : {}
        name = page_preset_name(page_cfg, BookProfile.defaults_for(type).dig(:page, :use)).to_s.strip
        return nil if name.empty? || load_page_presets.key?(name.to_sym)

        { name:, source: page_cfg.values_at(*PAGE_PRESET_EXCLUDE_KEYS).any? ? :book_yml : :book_type, type: }
      end

      def load_raw_book_config
        return unless File.file?(CONFIG_FILE)

        # 発行日（date: 2026-11-20）が Date で読まれるので許す（doctor の book_theme_name と同じ）
        YAML.safe_load_file(CONFIG_FILE, permitted_classes: [Date, Time], aliases: true, symbolize_names: true)
      rescue StandardError
        nil
      end

      # 知らない判型のプリセットを選んだ本の 🔴 の文面（無ければ nil）。
      # gem の雛形にその名前があるなら、本の page_presets.yml が古いだけなので vs upgrade を示す
      # @return [Array(String, String), nil] [message, detail]
      def unknown_page_preset_notice(unknown = find_unknown_page_preset)
        return nil unless unknown

        unknown => { name:, source:, type: }
        where = source == :book_yml ? "config/book.yml の page.use: #{name}" : "book.type: #{type} の既定の判型 #{name}"
        known = load_page_presets.keys.map(&:to_s)
        fix = if scaffold_page_preset_names.include?(name)
                '→ vs upgrade で config/page_presets.yml を新しくすると、この判型で組めます'
              else
                "→ config/book.yml の page.use に、次のどれかを書いてください: #{known.join('・')}"
              end
        ["#{where} は config/page_presets.yml にない判型のため、本を組めません", fix]
      end

      # プリセットを当てた後の size: が判型の表（PAGE_SIZES）に無く、page.width と page.height も無ければ、
      # その名前と、どこに書かれていたか。本文は resolve_page_size が黙って B5 で読み、表紙は寸法が決まらずに
      # 途中で止まるので、本を読むコマンドの入口で止める。size: を書いていない本は B5 で、ここでは止めない
      # @return [Hash, nil] { size:, preset: }（preset はプリセットの size: のとき、その名前。book.yml なら nil）
      def find_unknown_page_size(raw_config = load_raw_book_config)
        return nil unless raw_config.is_a?(Hash) && File.file?(PAGE_PRESETS_FILE)

        written = raw_config[:page].is_a?(Hash) ? raw_config[:page] : {}
        fallback_use = BookProfile.defaults_for(BookProfile.type_of(raw_config)).dig(:page, :use)
        page = apply_page_preset(raw_config, fallback_use:)[:page] || {}
        size = page[:size].to_s.strip
        return nil if size.empty? || PAGE_SIZES.key?(size.upcase)
        return nil unless blank?(page[:width]) || blank?(page[:height])

        { size:, preset: written.key?(:size) ? nil : page_preset_name(written, fallback_use) }
      end

      # 表に無い size: の 🔴 の文面
      # @return [Array(String, String)] [message, detail]
      def unknown_page_size_notice(unknown)
        unknown => { size:, preset: }
        where = preset ? "config/page_presets.yml の #{preset} の size: #{size}" : "config/book.yml の page.size: #{size}"
        ["#{where} は vs が知らない判型のため、本を組めません",
         "→ size: に #{PAGE_SIZES.keys.join('・')} のどれかを書くか、" \
         'page.width と page.height に寸法を書いてください（例: width: 148mm と height: 210mm）']
      end

      # 判型が決まらない本の 🔴 の文面（決まれば nil）。プリセットが無いのを先に見る（size: はプリセットから来るので）。
      # 本を読むコマンドの入口（RootCommand#stop_unknown_page_size!）と vs doctor が使う
      # @return [Array(String, String), nil] [message, detail]
      def page_size_notice(raw_config = load_raw_book_config)
        if (unknown = find_unknown_page_preset(raw_config)) then unknown_page_preset_notice(unknown)
        elsif (unknown = find_unknown_page_size(raw_config)) then unknown_page_size_notice(unknown)
        end
      end

      # gem の雛形の page_presets.yml にあるプリセットの名前（本の page_presets.yml が古いかを見分ける）
      def scaffold_page_preset_names
        path = File.join(NewCommands::SCAFFOLD_SOURCE, PAGE_PRESETS_FILE)
        File.file?(path) ? YAML.safe_load_file(path, aliases: true).keys : []
      rescue StandardError
        []
      end

      # safe_load_file に統一（ensure_required_yaml_files! の検証経路と同一ポリシー）。
      # aliases はプリセットの差分定義（<<: *a5_std）に必須のため許可する。
      def load_page_presets
        YAML.safe_load_file(PAGE_PRESETS_FILE, aliases: true, symbolize_names: true)
      end

      # ================================================================
      # Normalization (Unit conversion)
      # ================================================================

      # page 設定の単位を正規化する（仕様: page-unit-conversion-spec.md §3.3）。
      # 文字サイズを先に pt 化し、その結果を基準に行送り（倍率/em）を絶対 pt へ解決する。
      # 行送りを倍率のまま CSS へ渡さないのは、参照箇所ごとの font-size に依存させず
      # 版面の行グリッドを揃えるため（同 §1.3）。
      def normalize_page_units(pcfg)
        sized = pcfg.merge(**normalize_font_sizes(pcfg))
        sized.merge(base_line_height: normalize_line_height(sized)).compact
      end

      def normalize_font_sizes(pcfg)
        FONT_SIZE_KEYS.each_with_object({}) do |key, memo|
          normalized = Units.font_size_to_pt(pcfg[key])
          memo[key] = normalized if normalized
        end
      end

      def normalize_line_height(pcfg)
        case [pcfg[:base_line_height]&.to_s&.strip, Units.pt_value(pcfg[:base_font_size])]
        in [nil | '', _]             then nil
        in [/pt\z/i => s, _]         then s
        in [/q\z/i => s, _]          then Units.format_pt(s.to_f * Units::PT_PER_Q)
        in [_, nil]                  then pcfg[:base_line_height]
        in [/em\z/i => s, f_pt]      then Units.format_pt(f_pt * s.to_f)
        in [/\A[\d.]+\z/ => s, f_pt] then Units.format_pt(f_pt * s.to_f)
        in [other, _]                then other
        end
      end

      # ================================================================
      # Log & UI
      # ================================================================

      # detail 行のインデント幅（半角スペース 8 文字）
      DETAIL_INDENT = '        '

      # ログレベルは起動時に 1 回だけ決めて保持する（cli-argument-parsing-spec.md Part 2）。
      # 従来は log 出力のたびに ARGV をパターンマッチしていたため、Samovar が弾いた入力でも
      # ログレベルだけは効くという捻れがあった。解析結果を唯一の入力とすることで
      # 「--log を宣言していないコマンドでは単に無効なオプション」と一貫させる。
      #
      # module_function されたメソッドは include 先のインスタンスからも呼ばれ、その場合
      # インスタンス変数は別物になってしまうため、状態は必ずモジュール自身に置く。
      class << self
        attr_writer :log_level

        def log_level = @log_level || DEFAULT_LOG_LEVEL
      end

      # 現在のログレベル。error: 0 / warn: 1 / info,success,action: 2 / debug: 3
      def current_log_level = Common.log_level

      # 解析済みコマンドの --log 指定からログレベルを確定する。
      # 呼ぶのは CLI.start の 1 箇所だけ（各所で ARGV を読み直さない）。
      def apply_log_level!(command)
        Common.log_level = resolve_log_level(log_option_value(command))
      end

      # ルートコマンドが受け取った実行対象（サブコマンド）の --log を読む。
      # --log を宣言していないコマンドでは nil になり、既定レベルのままとなる。
      def log_option_value(command)
        target = (command.command if command.respond_to?(:command)) || command
        target.options[:log_level] if target.respond_to?(:options)
      end

      # 値なし `--log` は OptionTokenNormalizer が info へ開いて渡すため、ここには
      # 常に具体的な値か nil だけが来る。大文字は記法を問わず downcase して扱う
      # （従来は `--log=DEBUG` だけが downcase され `--log DEBUG` は info に落ちていた）。
      def resolve_log_level(raw)
        return DEFAULT_LOG_LEVEL if raw.nil?

        LEVELS[raw.to_s.downcase] || warn_unknown_log_level(raw)
      end

      # 不明なログレベルは 🟡 で知らせて info へ倒す。ログ指定のタイプミスでビルドを
      # 止めるのは過剰だが、黙って既定に落とすと間違いに気づけない。
      def warn_unknown_log_level(raw)
        log_warn("--log=#{raw} は不明なログレベルです。",
                 detail: "対処: #{LOG_LEVEL_NAMES.join(' / ')} のいずれかを指定してください" \
                         '（今回は info で続行します）。')
        LEVELS['info']
      end

      # 出力先を差し替えるためのスレッドローカル鍵（with_emit_sink が管理する）
      EMIT_SINK_KEY = :vivlio_starter_emit_sink

      # ログ行を出力する唯一の出口。スピナーが回っていれば行を消してから出す
      # （消さないとスピナーの残骸とログが同じ行に重なる）。
      #
      # 出力先はスレッドごとに差し替えられる。並列ビルドの子枝はここへ配列を挿し、
      # 親が合流時にまとめて吐く——スピナーと 2 つの枝が同じ TTY を奪い合うと行が
      # 混ざるため、**書き手を常に 1 つに保つ**（build-target-parallelization-spec.md §3.4）。
      def emit(line)
        # 設定ファイルなしのビルドでは、作業用の原稿の名前と行を、著者の原稿の名前と行へ読み替える
        line = SourceAliases.localize(line)
        sink = Thread.current[EMIT_SINK_KEY]
        return sink << line if sink

        Spinner.clear_active_line
        puts(line)
      end

      # ブロックの間、このスレッドのログ行を sink（<< を受ける任意のオブジェクト）へ
      # 溜める。溜めた行は呼び出し側が持つので、ブロックが例外で抜けても失われない。
      def with_emit_sink(sink)
        previous = Thread.current[EMIT_SINK_KEY]
        Thread.current[EMIT_SINK_KEY] = sink
        yield
      ensure
        Thread.current[EMIT_SINK_KEY] = previous
      end

      # 補足情報・処理の詳細（🔵）。--log=info 以上で表示。
      def log_info(msg)
        emit("🔵 #{msg}") if current_log_level >= 2
      end

      # 処理の成功（✅）。--log=info 以上で表示。
      def log_success(msg)
        emit("✅ #{msg}") if current_log_level >= 2
      end

      # 注意・警告（🟡）。--log=warn 以上（既定）で表示。
      def log_warn(msg, detail: nil)
        return unless current_log_level >= 1

        emit("🟡 #{msg}")
        format_detail(detail).each { |line| emit("#{DETAIL_INDENT}#{line}") }
      end

      # エラー（🔴）。ログレベルに関わらず常に表示。
      def log_error(msg, detail: nil)
        emit("🔴 #{msg}")
        format_detail(detail).each { |line| emit("#{DETAIL_INDENT}#{line}") }
      end

      # 処理ステップの開始・進行（🔧）。--log=info 以上で表示。
      def log_action(msg)
        emit("🔧 #{msg}") if current_log_level >= 2
      end

      # デバッグ情報（🧪）。--log=debug のみ表示。
      def log_debug(msg)
        emit("🧪 #{msg}") if current_log_level >= 3
      end

      # 検証結果の集計サマリー（🔍）。ログレベルに関わらず常に表示。
      def log_summary(msg, detail: nil)
        emit("🔍 #{msg}")
        format_detail(detail).each { |line| emit("#{DETAIL_INDENT}#{line}") }
      end

      # 処理の最終結果を報告する（✅/❗/❌/📚）。ログレベルに関わらず常に表示。
      # :warning は「警告はあるが処理は成立した」中間の結末を表す
      # （preflight の警告のみ＝終了コード 0 のケース）。
      #
      # **異体字セレクタ（U+FE0F）を伴う絵文字は使わないこと。** `⚠️`（U+26A0 + FE0F）は
      # East Asian Width が N の文字記号を VS16 で絵文字化しているだけなので、
      # **幅の扱いが端末に委ねられ半角で描かれる**——桁が揃わず表が崩れる。
      # ここで使う 4 つはいずれも単一コードポイントで EAW=W（全角固定）。
      # 新しいアイコンを足すときも同じ条件を満たすものを選ぶ。
      # @param status [:success, :warning, :failure, :artifact] アイコンの種別
      def log_result(msg, status:)
        icon = case status
              when :success  then "✅"
              when :warning  then "❗"
              when :failure  then "❌"
              when :artifact then "📚"
              end
        emit("#{icon} #{msg}")
      end

      # アイコンなしで常に表示する汎用出力。
      def log_always(msg)
        emit(msg)
      end

      # 1 度読めばよい大事な案内を、黄色の枠で囲んで常に表示する（Netlify の完了表示の形）。
      # 1 行に詰めると端末で折り返して読みにくかった（改善案.md #87 のプレビューの許可の案内）。
      # emphasis に渡した語（「許可」のように、押すもの・打つもの）だけを緑にする。
      # 色はパイプ・NO_COLOR・TERM=dumb では付けない。枠は色が無くても形で伝わる。
      # @param title [String] 枠の上辺に載せる見出し
      # @param lines [Array<String>] 中身（空文字列で空行）
      # @param emphasis [Array<String>] 緑にする語
      def log_box(title, lines, emphasis: [], io: $stdout, env: ENV)
        color = color_enabled?(io, env)
        width = [lines.map { display_width(it) }.max.to_i, display_width(title) + 2].max
        frame = ->(text) { paint(text, :yellow, enabled: color) }

        emit(frame.("╭─ #{title} #{'─' * (width - 1 - display_width(title))}╮"))
        lines.each do |line|
          body = emphasis.reduce(line) { |text, word| text.gsub(word) { paint(word, :green, enabled: color) } }
          emit("#{frame.('│')} #{body}#{' ' * (width - display_width(line))} #{frame.('│')}")
        end
        emit(frame.("╰#{'─' * (width + 2)}╯"))
      end

      # 書名・副題を、PDF の文書情報・EPUB の書誌・しおりのような「文字だけが入る所」へ入れる形にする。
      # book.yml の書名には、扉で改行させる <br> などのタグを書けるが、そのまま入ると
      # 「…グリッドと<br>やさしい…」と出る（改善案.md #116）。<br> は、前後がどちらも英数字なら
      # 空白に、それ以外は詰める（改行で分けた英単語をくっつけず、和文には空白を挟まない）。
      # ほかのタグは外し、&amp; などは文字に戻す。
      def plain_title(text)
        joined = text.to_s.gsub(%r{\s*<br\s*/?>\s*}i) do
          match = ::Regexp.last_match
          [match.pre_match[-1], match.post_match[0]].all? { it&.match?(/[!-~]/) } ? ' ' : ''
        end
        CGI.unescapeHTML(joined.gsub(/<[^>]*>/, '')).gsub(/\s+/, ' ').strip
      end

      # 端末で占める桁数。全角（漢字・仮名・全角記号）と絵文字を 2 桁、それ以外を 1 桁と数える。
      # 矢印や罫線のような「幅があいまいな字」は、macOS の端末の既定どおり 1 桁とする。
      def display_width(text)
        text.each_char.sum { WIDE_CHAR.match?(it) ? 2 : 1 }
      end

      WIDE_CHAR = /[ᄀ-ᅟ⺀-〾ぁ-㏿㐀-䶿一-鿿ꀀ-꓏가-힣豈-﫿︰-﹏＀-｠￠-￦\u{1F300}-\u{1F64F}\u{1F900}-\u{1F9FF}\u{20000}-\u{3FFFD}]/

      ANSI_COLORS = { yellow: 33, green: 32 }.freeze

      def paint(text, color, enabled:)
        enabled ? "\e[#{ANSI_COLORS.fetch(color)}m#{text}\e[0m" : text
      end

      # 色を付けてよい環境か。NO_COLOR（no-color.org の事実上の標準）と TERM=dumb を尊重し、
      # パイプ・リダイレクト先には付けない（UpgradeCommands#diff_color_enabled? と同じ決まり）
      def color_enabled?(io = $stdout, env = ENV)
        io.tty? && env.fetch('NO_COLOR', '').to_s.empty? && env['TERM'] != 'dumb'
      end

      # 取り返しのつかない操作の前に確認を取る（❓）。ログレベルに関わらず常に表示する。
      # 各コマンドが独自に print していると絵文字も表記も揃わないため、ここに集約する。
      # @param message [String] 「〜しますか？」までの質問文
      # @param default [Boolean] Enter だけで確定したときの答え（既定は「いいえ」）
      # @param input [IO] 応答の読み取り先（テストや DI で差し替える）
      # @return [Boolean] 実行してよいか
      def confirm?(message, default: false, input: $stdin)
        Spinner.clear_active_line
        $stdout.print("❓ #{message} #{default ? '[Y/n]' : '[y/N]'}: ")
        $stdout.flush

        answer = input.gets&.strip&.downcase
        return default if answer.nil? || answer.empty?

        %w[y yes].include?(answer)
      end

      # detail を行配列に変換する。改行区切りの文字列のほかに、行の配列も受け付ける
      # （巻の選び方の案内のように、行ごとに組み立てる detail がある）。nil の場合は空配列を返す。
      # log_* からのみ呼ばれる内部ヘルパー。
      def format_detail(detail)
        Array(detail).flat_map { it.to_s.lines }.map(&:chomp)
      end
      private :format_detail

      # ------------------------------------------------------------
      # 外部コマンド可用性チェック
      # ------------------------------------------------------------
      # PATH を走査してコマンドが実行可能か判定する。外部コマンドの有無はすべてここで見る
      # （doctor・lint・表紙・画像生成がそれぞれ持っていた探し方を 1 つにした）。
      # Windows では PATHEXT の拡張子（.exe など）を補って探し、実行ビットは見ない。
      # @param cmd [String] 実行形式コマンド名（パスも可）
      # @return [Boolean]
      def external_command_available?(cmd)
        candidate = cmd.to_s.strip
        return false if candidate.empty?
        return executable_file?(candidate) if candidate.include?(File::SEPARATOR) || candidate.include?('\\')

        extensions = windows? ? ENV.fetch('PATHEXT', '').split(';').map(&:downcase) : ['']
        ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).any? do |dir|
          extensions.any? do |ext|
            name = ext.empty? || candidate.downcase.end_with?(ext) ? candidate : "#{candidate}#{ext}"
            executable_file?(File.join(dir, name))
          end
        end
      end

      def executable_file?(path)
        File.file?(path) && (windows? || File.executable?(path))
      end

      def windows?
        RbConfig::CONFIG['host_os'].match?(/mswin|mingw|cygwin/i)
      end
      private_class_method :executable_file?, :windows?

      # EXIF の向き（magick の %[orientation]）のうち、90 度回して見せるもの。
      # スマートフォンの写真は、画素を縦に持ち、この指定で横に見せることが多い（改善案.md #194）
      QUARTER_TURN_ORIENTATIONS = %w[LeftTop RightTop RightBottom LeftBottom].freeze

      # 画像の寸法（px）を magick identify で読む。読めない・0 以下なら nil。
      # 寸法を読む所はすべてここを通す（EPUB の縮小・見出し画像・showcase・テーマ画像）。
      # EXIF の向きで 90 度回して見せる写真は、幅と高さを入れ替え、見える向きの寸法を返す。
      # 派生画像は -auto-orient で画素を回して作るので、その寸法と一致する。
      # @param path [String]
      # @return [Array(Integer, Integer), nil] [幅, 高さ]
      def image_size(path)
        require 'open3'
        out, status = Open3.capture2('magick', 'identify', '-format', '%w %h %[orientation]', path.to_s,
                                     err: File::NULL)
        return nil unless status.success?

        width, height, orientation = out.split
        width = width.to_i
        height = height.to_i
        return nil unless width.positive? && height.positive?

        QUARTER_TURN_ORIENTATIONS.include?(orientation) ? [height, width] : [width, height]
      rescue StandardError
        nil
      end

      # 外部コマンドが見つからない際の案内メッセージを生成する。
      # `vs doctor` / `vs doctor --fix` への誘導を含む。
      # @param cmd [String] 不足しているコマンド名
      # @param purpose [String, nil] 用途の人間向け説明（例: 'カバー画像生成'）
      # @return [String]
      def missing_external_command_message(cmd, purpose: nil)
        header = if purpose && !purpose.to_s.strip.empty?
                   "#{purpose}に必要な外部コマンドが見つかりません: #{cmd}"
                 else
                   "必要な外部コマンドが見つかりません: #{cmd}"
                 end
        <<~MSG.strip
          #{header}
          環境診断と自動セットアップを試すには:
              vs doctor         # 不足しているツールの一覧を表示
              vs doctor --fix   # macOS なら Homebrew で自動インストールを試行
        MSG
      end

      # コマンドが見つからない場合は vs doctor 案内付きで例外を送出する。
      # @param cmd [String] 実行形式コマンド名
      # @param purpose [String, nil] 用途説明
      # @raise [StandardError] コマンドが見つからない場合
      def ensure_external_command!(cmd, purpose: nil)
        return if external_command_available?(cmd)

        raise missing_external_command_message(cmd, purpose: purpose)
      end

      # 外部 SVG 変換コマンド（rsvg-convert / ImageMagick 等）を実行し、
      # 失敗した場合はユーザー向けの整形済みエラーメッセージを出力する。
      #
      # 堅牢性仕様 7-1: 不正な SVG XML 等で外部コマンドが失敗した際に、
      # 従来はサイレントに下流で `No such file` となっていた問題を解消する。
      #
      # @param argv [Array<String>] Kernel#system 相当のコマンド配列
      # @param input_path [String] 入力 SVG パス（エラーメッセージ表示用）
      # @param output_path [String, nil] 期待する出力ファイルのパス
      #   （nil 以外の場合、exit 成功でもファイル未生成なら失敗扱い）
      # @param purpose [String, nil] 用途の人間向け説明（例: 'カバー PDF 変換'）
      # @param env [Hash, nil] 追加の環境変数（例: FONTCONFIG_FILE）
      # @return [Boolean] 成功なら true、失敗なら false
      def run_svg_converter!(argv, input_path:, output_path: nil, purpose: nil, env: nil)
        require 'open3'

        capture_args = env&.any? ? [env, *argv] : argv
        _stdout, stderr, status = Open3.capture3(*capture_args)
        exit_ok   = status.success?
        file_ok   = output_path.nil? || File.exist?(output_path)
        return true if exit_ok && file_ok

        command_name = argv.first
        purpose_hint = purpose && !purpose.to_s.strip.empty? ? "（#{purpose}）" : ''
        reason       = if !exit_ok
                         "終了コード: #{status.exitstatus || 'unknown'}"
                       else
                         '出力ファイルが生成されませんでした'
                       end
        stderr_digest = format_converter_stderr(stderr)
        log_error(<<~MSG.strip)
          SVG 変換に失敗しました#{purpose_hint}: #{input_path}
            実行コマンド: #{command_name}
            #{reason}
            #{stderr_digest}
        MSG
        false
      rescue Errno::ENOENT => e
        log_error("SVG 変換コマンドが見つかりません: #{argv.first} (#{e.message})")
        false
      rescue StandardError => e
        log_error("SVG 変換中に予期せぬ例外が発生しました: #{e.class}: #{e.message} (input=#{input_path})")
        false
      end

      # run_svg_converter! 用に stderr テキストをユーザー向けに整形する。
      # 空のとき / 長すぎるときを吸収する。
      def format_converter_stderr(text)
        trimmed = text.to_s.strip
        return 'stderr: （出力なし）' if trimmed.empty?

        lines = trimmed.lines.map(&:chomp)
        shown = if lines.size > 12
                  head = lines.first(8)
                  tail = lines.last(3)
                  [*head, '  ... (中略) ...', *tail]
                else
                  lines
                end
        indented = shown.map { |l| "  #{l}" }.join("\n")
        "stderr:\n#{indented}"
      end

      # ================================================================
      # Helpers
      # ================================================================

      def truthy?(val)
        case val&.to_s&.strip&.downcase
        in true | 'true' | 'yes' | 'on' | '1' then true
        else false
        end
      end

      def blank?(v) = v.nil? || v.to_s.strip.empty?

      # ================================================================
      # Path Utilities
      # ================================================================

      def resolve_path_from_root(path)
        return nil if blank?(path)

        pn = Pathname.new(path)
        pn = Pathname.new(Dir.pwd).join(pn) unless pn.absolute?
        pn.cleanpath.to_s
      rescue StandardError
        path
      end

      def relative_path_from_root(path)
        return path if blank?(path)

        Pathname.new(path).relative_path_from(Pathname.new(Dir.pwd)).to_s
      rescue StandardError
        path.to_s
      end

      def ensure_cache_dir!
        dir = cache_dir
        FileUtils.mkdir_p(dir)
        dir
      end

      # ================================================================
      # Chapter Utilities
      # ================================================================

      def to_roman_lower(n)
        return '' if n.to_i <= 0

        n = n.to_i
        mapping = [
          [1000, 'm'], [900, 'cm'], [500, 'd'], [400, 'cd'],
          [100, 'c'], [90, 'xc'], [50, 'l'], [40, 'xl'],
          [10, 'x'], [9, 'ix'], [5, 'v'], [4, 'iv'], [1, 'i']
        ]
        mapping.each_with_object(String.new) do |(val, sym), res|
          count, n = n.divmod(val)
          res << (sym * count)
        end
      end

      # 付録の章番号をビルド対象の付録の順番に基づいてレター（a〜z）に変換する。
      # entries が渡された場合はその中の付録の順番を使い、
      # 渡されない場合は catalog.yml の付録一覧から順番を取得する。
      # @param num [Integer, String] 付録の章番号（catalog.yml の APPENDICES に書いた原稿の番号）
      # @param entries [Array, nil] ビルド対象の Entry 配列（単章ビルド時に渡す）
      def appendix_number_to_letter(num, entries: nil)
        n = num.to_i
        # ビルド対象のエントリ（付録を含む非空配列）が渡された場合のみ、その並びを使う。
        # 空配列は「指定なし」として扱い catalog 全体から付録順を取り直す。
        # （フルビルドでは本文章のみの override が渡され、付録抽出後に空配列となるため、
        #   ここで全体 resolve に委ねないと末尾フォールバックに落ちて採番がずれる）
        # 分冊の本は、全巻を通した規則で振る（multivolume-spec.md §5.2）。単章ビルドの絞り込みは今までどおり
        if (entries.nil? || entries.empty?) && (letter = Build::Volumes.appendix_letter(n))
          return letter
        end

        appendix_entries = if entries && !entries.empty?
                             Build::CatalogLoader.in_book_order(entries.select { it.kind == :appendix }, &:basename)
                           else
                             resolver = TokenResolver::Resolver.new
                             Build::CatalogLoader.in_book_order(resolver.resolve.select { it.kind == :appendix }, &:basename)
                           end

        # 付録の中での並びの位置から振る。付録の種類は catalog.yml の区分で決まり、番号が 90〜98 に
        # 収まっているとは限らないので、記号は A〜Z まで振れるようにする（catalog-section-kind-spec.md §4.3）
        index = appendix_entries.index { it.number.to_i == n }
        return ('a'..'z').to_a[index] if index

        # 付録として見つからない場合は章番号から直接計算（目次に載る前の付録の名前を決める vs rename のため）
        ('a'..'i').to_a[n - 90] if n.between?(90, 98)
      rescue StandardError
        nil
      end

      # ================================================================
      # Page Size Utilities
      # ================================================================

      # 判型の寸法。本文の @page も表紙（CoverCommands.trim_size）もここから引く。
      # label は著者向けの文面に出す判型の名前（表紙の解像度の警告など）。
      PAGE_SIZES = {
        'A4' => { width: '210mm', height: '297mm', label: 'A4' },
        'A5' => { width: '148mm', height: '210mm', label: 'A5' },
        # 'B5' は技術書慣習により JIS 寸法（182×257）の別名。ISO B5（176×250）は非サポート。
        'B5' => { width: '182mm', height: '257mm', label: 'B5' },
        'JIS-B5' => { width: '182mm', height: '257mm', label: 'B5' },
        # 小説の判型（novel-vertical-spec.md §4.1）。B6 も B5 と同じく JIS の寸法
        # 文庫判は A6 と同じ寸法だが、小説を書く人の呼び方で選べるよう BUNKO と名付ける
        'BUNKO' => { width: '105mm', height: '148mm', label: '文庫' },
        'B6' => { width: '128mm', height: '182mm', label: 'B6' },
        'SHINSHO' => { width: '103mm', height: '182mm', label: '新書' },
        'SHIROKU' => { width: '127mm', height: '188mm', label: '四六' },
        # 絵本の横長と正方形の判型（picture-book-spec.md §4.1）。L は横（landscape）、SQ は正方形の一辺
        'B5L' => { width: '257mm', height: '182mm', label: 'B5 の横' },
        'A4L' => { width: '297mm', height: '210mm', label: 'A4 の横' },
        'SQ210' => { width: '210mm', height: '210mm', label: '210mm の正方形' }
      }.freeze

      # ページサイズを解決する（シンボルキーの Hash 前提）
      # CONFIG.page（Data）を渡す場合は呼び出し側の境界で .to_h してから渡す（spec §2.4）
      def resolve_page_size(pcfg)
        size = pcfg[:size].to_s.strip.upcase
        defaults = PAGE_SIZES[size] || PAGE_SIZES['B5']

        width  = pcfg[:width]&.to_s&.strip
        height = pcfg[:height]&.to_s&.strip

        [
          width.to_s.empty? ? defaults[:width] : width,
          height.to_s.empty? ? defaults[:height] : height
        ]
      end

      def normalize_page_size!(page_cfg)
        return page_cfg unless page_cfg.is_a?(Hash)

        w, h = resolve_page_size(page_cfg)
        page_cfg[:width] = w
        page_cfg[:height] = h
        page_cfg
      end

      # ================================================================
      # Output Filename Generation
      # ================================================================

      def generate_output_filename(target = 'pdf', suffix: nil)
        project = CONFIG&.project
        project_name = project&.name || 'vivlio_starter'
        project_version = project&.version
        include_version = project&.include_version || false

        filename = output_basename(project_name)
        filename += '_print' if target == 'print_pdf'
        filename += "_v#{project_version}" if include_version && !blank?(project_version)
        if suffix && !blank?(suffix) && target == 'pdf'
          filename += (suffix.to_s.start_with?('_') ? suffix : "_#{suffix}")
        end

        ext = case target
              when 'pdf', 'print_pdf' then '.pdf'
              when 'epub' then '.epub'
              when 'kindle' then '.kpf'
              else '.pdf'
              end
        filename + ext
      end

      def generate_print_pdf_filename = generate_output_filename('print_pdf')

      # 成果品の名前の頭。分冊の巻を選んで組んだときは、巻の id を足す（`mybook_lower`・multivolume-spec.md §4.6）。
      # 続けて組んでも前の巻の PDF を上書きしないため。vs clean --purge は project.name から始まる名前を消すので、巻の出力も消える
      def output_basename(project_name)
        volume = Build::Volumes.current
        volume ? "#{project_name}_#{volume.id}" : project_name.to_s.dup
      end

      # 表紙のルート成果品名。入稿用の PDF（generated-assets 移設仕様 §3.4）と、
      # KDP へ上げる電子書籍用の JPEG（ebook-cover-jpeg-spec.md §3）で、拡張子だけが違う。
      # generate_output_filename と同じ include_version 規則に従う。
      # 例: vivlio_starter_frontcover_v1.0.0.pdf / vivlio_starter_frontcover_v1.0.0.jpg
      # @param side [String, Symbol] 'front' | 'back'
      # @param ext [String] 拡張子（ドットなし）
      # @return [String]
      def generate_cover_output_filename(side, ext: 'pdf')
        project = CONFIG&.project
        include_version = project&.include_version || false

        filename = "#{output_basename(project&.name || 'vivlio_starter')}_#{side}cover"
        filename += "_v#{project&.version}" if include_version && !blank?(project&.version)
        "#{filename}.#{ext}"
      end
      def generate_epub_filename = generate_output_filename('epub')
      # Kindle の最終成果物（KPF・ルート直下）。例: vivlio_starter_v1.0.0.kpf
      def generate_kpf_filename = generate_output_filename('kindle')
      # Kindle 用の中間 EPUB（kindlepreviewer の入力）。KPF 生成後は削除される（§1-4）。
      # 例: vivlio_starter_v1.0.0-kindle.epub
      def generate_kindle_epub_filename = generate_kpf_filename.sub(/\.kpf\z/, '-kindle.epub')

      def generate_compressed_pdf_filename(target = 'pdf')
        # 新しい設定構造ではsuffixは"_compressed"に固定
        suffix = 'compressed'
        generate_output_filename(target, suffix: suffix)
      end

      # ================================================================
      # Build Timing & Step Tracking
      # ================================================================

      VIVLIOSTYLE_TIMINGS_KEY = :vivlio_starter_vivliostyle_timings
      VIVLIOSTYLE_CURRENT_STEP_KEY = :vivlio_starter_current_step_label

      def reset_vivliostyle_build_timings
        Thread.current[VIVLIOSTYLE_TIMINGS_KEY] = []
      end

      # Vivliostyle CLI を実行し、所要時間を記録する。
      # `--log=debug` のときだけ出力を通す。組版エンジン側のエラーを追うのはデバッグそのものなので、
      # ログレベルに預ける。
      # @param command [String] 実行するコマンド
      # @param label [String] ログの見出し（pdf / epub）
      # @return [Boolean, nil] system の結果
      def run_vivliostyle_build(command, label:)
        start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        success = current_log_level < 3 ? system(command, out: File::NULL, err: File::NULL) : system(command)
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
        log_info(format('[%<label>s] vivliostyle build 所要時間: %<elapsed>.2fs', label:, elapsed:))
        record_vivliostyle_build(elapsed, current_step_label)
        success
      end

      def record_vivliostyle_build(duration, label = nil)
        timings = Thread.current[VIVLIOSTYLE_TIMINGS_KEY] ||= []
        label_text = label.to_s.empty? ? 'Vivliostyle build' : label.to_s
        timings << { duration: duration.to_f, label: label_text }
      end

      def consume_vivliostyle_build_timings
        timings = Thread.current[VIVLIOSTYLE_TIMINGS_KEY] || []
        Thread.current[VIVLIOSTYLE_TIMINGS_KEY] = []
        timings
      end

      # 別スレッドで集めた計時を、このスレッドの記録へ合流させる。
      # 計時はスレッドローカルなので競合はしないが、そのままでは親が子枝の内訳を
      # 見られない（build-target-parallelization-spec.md §3.5）。
      def merge_vivliostyle_build_timings(entries)
        timings = Thread.current[VIVLIOSTYLE_TIMINGS_KEY] ||= []
        timings.concat(Array(entries))
      end

      def with_current_step_label(label)
        previous = Thread.current[VIVLIOSTYLE_CURRENT_STEP_KEY]
        Thread.current[VIVLIOSTYLE_CURRENT_STEP_KEY] = label.to_s
        yield
      ensure
        Thread.current[VIVLIOSTYLE_CURRENT_STEP_KEY] = previous
      end

      def current_step_label
        Thread.current[VIVLIOSTYLE_CURRENT_STEP_KEY]
      end

      def abort_with_error(msg)
        log_error(msg)
        log_error('コマンドを中止します')
        exit 1
      end

      # 定数を安全に（警告なしで）再定義する
      # @param silent [Boolean] 初期ロード時はログ出力を抑制
      def reload_configuration!(silent: false)
        ensure_required_yaml_files!

        # load_configの結果をDataオブジェクトにラップしてフリーズ
        raw_config = load_config
        # 検査は毎回するが、案内は ensure_configured! まで持ち越す。
        # ここで出すと module load 時（= まだログ level も決まっていない時点）に流れてしまい、
        # かつ CONFIG を読まない new / doctor / help にも無関係な警告が付く。
        @missing_book_keys = missing_book_config_keys(raw_config)
        @missing_book_keys_reported = false
        install_configuration!(wrap_config(raw_config).freeze)

        puts("🧪 Configuration reloaded: #{CONFIG_FILE}") if !silent && current_log_level >= 3
      end

      # CONFIG 定数を差し替える唯一の入口（既存なら削除して再定義警告を回避）。
      # book.yml 由来の reload_configuration! と、YAML を読まずに組み立てる
      # 直接ビルド（build_direct_configuration）の両方がここを通る。
      # @param config [Data, nil] wrap_config 済みの設定（nil = 未ロード状態へ戻す）
      def install_configuration!(config)
        remove_const(:CONFIG) if const_defined?(:CONFIG)
        const_set(:CONFIG, config)
        @traits = nil
      end

      # 本の軸の値（組方向・レイアウト）と、連動して決まる値（v2-architecture-spec.md §2.4）。
      # CONFIG を差し替えるたびに作り直す（install_configuration! が捨てる）
      # @return [BookTraits]
      def traits = @traits ||= BookTraits.resolve(CONFIG)

      # 直接ビルド（vs build myawesome.md）用の CONFIG を YAML を読まずに組み立てる。
      # 「設定ファイルを介さない」が本機能の定義のため book.yml は一切参照せず、
      # 既定値スキーマ＋版面プリセットに呼び出し側の上書きを重ねるだけで完結させる。
      # 仕様: direct-build-spec.md §2.3
      # @param overrides [Hash] 既定値へ深くマージする設定（シンボルキー）
      # @return [Data] frozen な CONFIG 相当オブジェクト
      def build_direct_configuration(overrides = {})
        base = merge_hardcoded_defaults({ page: direct_page_settings })
        wrap_config(deep_merge_config(base, overrides)).freeze
      end

      # 直接ビルドの版面。page の版面キー（size/margin_* 等）は既定値スキーマに無く
      # page_presets.yml 由来のため、ここでプリセットを 1 つ解決して埋める。
      # プリセットが読めない環境でも組版自体は base/page.css の既定で成立する。
      def direct_page_settings
        apply_page_preset({ page: { use: DIRECT_PAGE_PRESET } })[:page]
      rescue StandardError => e
        log_debug("[direct] 版面プリセットの解決に失敗しました（既定値で続行）: #{e.message}")
        { use: DIRECT_PAGE_PRESET }
      end

      # 本の言語（`book.language`）。未設定は `ja` へ寄せる。
      #
      # **唯一の実装にする。** 消費者は `<html lang>`（章・目次・索引・用語集）・
      # EPUB の `dc:language`・vivliostyle の config・kindlepreviewer の `-locale` と
      # 散らばっており、同じ「空なら ja」の規則を各所へ写すと必ずどれかが取り残される
      # ——実際、目次・索引・用語集は `lang="ja"` のベタ書きのまま残っていた。
      #
      # @return [String] BCP 47 の言語タグ（`ja` / `en-US` など）
      def book_language
        language = CONFIG.book.language.to_s.strip
        language.empty? ? 'ja' : language
      end

      # 未設定だと成果物が目に見えて欠ける主要キーと、その記入例。
      # 記入例は警告の「直し方」としてそのまま見せるので、著者が貼って直せる形で書く。
      REQUIRED_BOOK_KEYS = ConfigKeys.authored_examples.freeze

      # 主要キーのうち book.yml に書かれていないものを返す。
      # @param cfg [Hash] シンボルキー化された book.yml の内容
      # @return [Array<Array<Symbol>>] 未設定キーのパス（欠落なしなら空配列）
      def missing_book_config_keys(cfg)
        REQUIRED_BOOK_KEYS.keys.select { blank?(cfg.dig(*it)) }
      end

      # 主要キーの欠落を、廃止キー案内と同じ関門（ensure_configured!）で 1 回だけ案内する。
      # 「タイトルが空欄の PDF ができてから気付く」のを避けるのが目的。
      # 既存の最小構成プロジェクトを弾かないよう abort はしない。
      def warn_missing_book_config
        return if @missing_book_keys_reported

        @missing_book_keys_reported = true
        missing = Array(@missing_book_keys)
        return if missing.empty?

        log_warn("config/book.yml の推奨キーが未設定です: #{missing.map { it.join('.') }.join(', ')}",
                 detail: "→ config/book.yml に次のように書いてください。\n" \
                         "#{missing_book_config_example(missing)}\n" \
                         'このままでも動作しますが、PDF のタイトル・著者・出力ファイル名が空欄になります。')
      end

      # 未設定キーを book.yml の記法どおり（セクションごと）に並べた記入例を組み立てる。
      def missing_book_config_example(missing)
        missing.group_by(&:first).flat_map do |section, paths|
          ["#{section}:", *paths.map { "  #{it.last}: #{REQUIRED_BOOK_KEYS[it]}" }]
        end.join("\n")
      end

      # 初期ロード実行（モジュール定義時は静かに）
      # プロジェクト外（book.yml なし）でも --version, --help, new, doctor が
      # 動作するよう、設定ファイルが見つからない場合は CONFIG を nil にとどめる。
      # 破損（YAML 解析不能）の場合も同様に nil とする。ロード時に abort すると
      # 修復手段である vs doctor --fix 自体が起動できなくなるため、検出・報告は
      # 各コマンドの ensure_configured! と doctor の診断に委ねる（Phase 5）。
      if required_yaml_files_loadable?
        reload_configuration!(silent: true)
      else
        remove_const(:CONFIG) if const_defined?(:CONFIG)
        const_set(:CONFIG, nil)
      end

      # CONFIG が未ロード（プロジェクト外）の場合に呼び出し元で検査するためのヘルパー
      def configured? = !CONFIG.nil?

      # @param retired_notice [Boolean] 廃止キーを案内するか。vs upgrade は計画に載せて直すので案内しない
      def ensure_configured!(retired_notice: true)
        warn_retired_config_keys if retired_notice
        warn_missing_book_config
        return if configured?

        # 欠落と破損で正確な理由を出し分けるため、ファイル単位の検証に委ねて abort する
        # （破損時は vs doctor --fix による修復導線も案内される）
        ensure_required_yaml_files!
        abort_with_error('設定ファイルの読み込みに失敗しました: config/book.yml')
      end

      # ================================================================
      # 派生定数（CONFIG から動的に取得）
      # ================================================================

      # ディレクトリ関連
      #
      # かつては book.yml の directories.* で改名できたが、2026-08-08 にシステム定数へ戻した。
      # 設定として提供しながら**半分のコードしか見ていなかった**——定数直参照が 48 箇所、
      # このメソッド経由が 43 箇所で、改名すると両者が別の場所を指す。加えて `vs create` の
      # 案内文や原稿の解説（「contents/ に原稿を書きます」）がすべて嘘になる。
      # メソッドは呼び出し 43 箇所のために残す（定数を返すだけ）。
      def config_dir         = CONFIG_DIR
      def config_dir_path    = resolve_path_from_root(config_dir)
      def contents_dir       = CONTENTS_DIR
      def stylesheets_dir    = STYLESHEETS_DIR
      def images_dir         = IMAGES_DIR
      def data_dir           = DATA_DIR
      def templates_dir      = TEMPLATES_DIR
      def covers_dir         = COVERS_DIR

      def template_path(name)
        File.join(templates_dir, "#{name}.md")
      end

      def chapter_template_path = template_path('chapter')
      def preface_template_path = template_path('preface')
      def appendix_template_path = template_path('appendix')
      def postface_template_path = template_path('postface')
      # 固定レイアウト（絵本）の原稿の見本。番号の範囲に意味が無いので、どの番号でもこれを使う
      def page_template_path = template_path('page')

      # キャッシュ関連（directories 同様、2026-08-08 にシステム定数へ戻した）
      def cache_dir          = CACHE_DIR
      def cache_enabled?     = true

      # 生成資産キャッシュ（covers 生成物・テーマ画像バリアント）。
      # cache.dir 設定で cache_dir が変わっても追従するようヘルパ経由で参照する。
      def cover_cache_dir        = File.join(cache_dir, 'covers')
      def theme_images_cache_dir = File.join(cache_dir, 'theme-images')

      # ワークスペース関連（P4）
      def asset_prefix       = ASSET_PREFIX
      def build_dir          = BUILD_DIR
      def build_html_dir     = BUILD_HTML_DIR
      def build_pdf_dir      = BUILD_PDF_DIR
      def index_matches_file = INDEX_MATCHES_FILE

      # 4 消費者 dir を作成してワークスペースを準備する
      def ensure_build_workspace!
        [BUILD_HTML_DIR, BUILD_PDF_DIR, BUILD_EPUB_DIR, BUILD_KINDLE_DIR].each { FileUtils.mkdir_p(it) }
        BUILD_DIR
      end

      # コマンド関連
      def vfm_command        = VFM_COMMAND

      # カバー設定関連（CONFIG&. は CONFIG 未ロード（プロジェクト外）を吸収する。
      # 各セクションは既定値スキーマで存在保証されるため、以降はドットで辿れる）
      def cover_theme        = CONFIG&.book&.cover
      # 表紙のテーマを書いた場所（案内に使う）。巻で上書きしていれば catalog.yml の巻を指す
      def cover_setting_label
        volume = Build::Volumes.current
        return 'config/book.yml の book.cover' unless volume&.settings&.key?('cover')

        "config/catalog.yml の#{volume.name}の cover"
      end
      # master の画像が足りないときの次の一手。下敷きは判型ごとにあるので、その本の判型のものを名指す
      # （cover-size-independence-spec.md §5）。判型が決まらない本では置き場だけを示す
      def master_cover_guidance
        name = CoverCommands.trim_size&.name
        underlay = if name
                     "#{File.join(covers_dir, 'templates', "frontcover_#{name}.png")}（裏表紙は backcover_#{name}.png）"
                   else
                     "#{File.join(covers_dir, 'templates')}/ の雛形"
                   end
        "→ #{underlay}を下敷きに画像を作って置くか、#{cover_setting_label} を light にしてください"
      end
      # 表紙の元の画像（PNG・JPEG・WebP）のうち、最初に見つかったもののパス。無ければ nil
      # @param base [String] 拡張子を除いた名前（frontcover_master・frontcover_master_bleed）
      def cover_raster_path(base, dir: covers_dir)
        COVER_RASTER_EXTENSIONS.map { File.join(dir, "#{base}.#{it}") }.find { File.exist?(it) }
      end
      # 表紙の元（画像か SVG）があるか
      # @param base [String] 拡張子を除いた名前（frontcover_master）
      def cover_source?(base, dir: covers_dir) = !cover_raster_path(base, dir:).nil? || File.exist?(File.join(dir, "#{base}.svg"))
      def pdf_combined?      = CONFIG&.output&.pdf&.combined == true
      def pdf_compress?      = CONFIG&.output&.pdf&.compress == true
      def epub_embed?        = CONFIG&.output&.epub&.embed == true
      # 索引・用語集機能。前処理が「`[用語]` を素のテキストへ落とすか」を決めるのに使う——
      # 有効なら索引スキャナがタグを付けるので、前処理で括弧を外してはならない
      # （index-markup-plain-fallback-spec.md §2.1）。IndexCommands.index_enabled? も
      # ここへ委譲する。前処理から IndexCommands を参照すると index/* → pre_process/* の
      # 逆向き依存と噛み合って読み込み順が壊れるため、述語だけを共通の置き場へ出す。
      # 縦書きの本と固定レイアウトの本は、索引と用語集のページを作らない（novel-vertical-spec.md §2.2・
      # picture-book-spec.md §6）。設定に true とあっても偽を返し、Guards::TraitCombinationCheck が 🟡 で示す
      def index_enabled?     = CONFIG&.index_glossary&.enabled == true && !traits.vertical? && !traits.fixed?
      # 小説投稿サイトの書き方を読むか（notation.web_novel。novel-vertical-spec.md §5.4）。
      # 前処理の段の条件（BuildPlan）と、同じ読み替えを通して原稿を見る vs lint が読む
      def web_novel?         = truthy?(CONFIG&.dig(:notation, :web_novel))
      # Kindle 表紙の埋め込み。未設定時は false（二重表紙回避・§1-6）。
      def kindle_embed?      = CONFIG&.output&.kindle&.embed == true
      # 本文にフチなし（塗り足しまで届く）要素があるか。true の本は閲覧用 PDF から
      # 塗り足しを復元できないため、入稿用 PDF を個別レンダリングする（既定 false = 導出）。
      def print_pdf_full_bleed? = truthy?(CONFIG&.output&.print_pdf&.full_bleed)

      # 製本の方式（output.print_pdf.binding）として書ける値（cover-spread-spec.md §2.1）
      BOOKBINDINGS = %i[perfect saddle].freeze

      # 製本の方式。:perfect（無線綴じ）・:saddle（中綴じ）・nil（書いていない）。
      # 綴じの向き（traits.binding の左綴じ・右綴じ）と紛れないよう、コードでは bookbinding と呼ぶ。
      # 知らない値は nil として読み、Guards::BookbindingCheck が 🔴 で示す
      def bookbinding
        raw = CONFIG&.dig(:output, :print_pdf, :binding).to_s.strip.downcase
        BOOKBINDINGS.find { it.to_s == raw }
      end

      # 節見出し（h2）が CSS で自動改ページするか（page.section_pagebreak）。
      # truthy? を使えないのは**既定が true** だからで、未設定は「改ページする」に倒す。
      # 二重改ページの正規化（PostProcessCommands::PageBreakNormalizer）と、原稿の
      # 記法チェック（Guards::StrayPageBreakCheck）が同じ判定を必要とするため、
      # 述語をここへ集約する（index_enabled? と同じ理由・同じ置き場）。
      def section_pagebreak_enabled?
        return true unless configured?

        case CONFIG.page.section_pagebreak.to_s.strip.downcase
        in 'false' | 'no' | 'off' | '0' then false
        else true
        end
      end

      # カバー設定のバリデーション。
      # book.cover は既定値 light を持つため「未設定」の状態は存在しない。
      # 画像が足りない場合は下の存在チェックが具体的に指摘する。
      def validate_cover_settings
        theme = cover_theme

        # 標準テーマの場合は有効
        return true if %w[light dark].include?(theme)

        # master は、片面だけでも通す。
        # Re:VIEW Starter の本は裏表紙が無いことが多く（vs import）、ここで止めると
        # 取り込めた表紙まで本から消える。足りない面は check_master_files が知らせる。
        if theme == 'master'
          return true if %w[front back].any? { cover_source?("#{it}cover_#{theme}") }

          log_error("マスター画像 '#{theme}' の画像ファイル（PNG・JPEG・WebP・SVG）が見つかりません", detail: master_cover_guidance)
          return false
        end

        # テーマ名はファイル名（covers/frontcover_<テーマ名>.png）になるので、ファイル名に安全な文字に限る
        unless theme.match?(/\A[a-z0-9_-]+\z/)
          log_error("テーマ名 '#{theme}' に使えない文字があります",
                    detail: "→ 半角の英小文字・数字・_・- で書いてください（例: my-floral）")
          return false
        end

        # カスタムテーマは、表・裏それぞれに画像（PNG・JPEG・WebP）か SVG があればよい（改善案.md #65）。
        # 絵を描くのが苦手な著者が、SVG を編集して独自の表紙を作れるようにするため。
        missing = %w[front back].reject { cover_source?("#{it}cover_#{theme}") }
        return true if missing.empty?

        log_error("カスタム画像 '#{theme}' の画像ファイル（PNG・JPEG・WebP・SVG）が見つかりません",
                  detail: missing.map { "covers/#{it}cover_#{theme}.png（.jpg・.webp・.svg も可）" }.join("\n") +
                          "\n→ #{cover_setting_label} のテーマ名と、covers/ に置いたファイル名が合っているか確かめてください")
        false
      end

      # 廃止キー検出の内部実装。外から呼ぶと「記述の有無」を著者の意図の代理に
      # 使ってしまう（config-retirement-guidelines.md §3 の失敗例）。
      private_class_method :authored_keys, :authored_key?

      # エンドレスメソッド定義を module_function として明示的に公開
      module_function :abort_with_error, :appendix_number_to_letter, :apply_page_preset, :configured?, :ensure_configured!,
                      :warn_retired_config_keys, :warn_moved_config_key, :collect_key_paths,
                      :ensure_external_command!, :external_command_available?, :image_size,
                      :missing_external_command_message, :run_svg_converter!, :format_converter_stderr,
                      :blank?, :cache_dir, :cache_enabled?,
                      :cover_cache_dir, :theme_images_cache_dir, :generate_cover_output_filename,
                      :asset_prefix, :build_dir, :build_html_dir, :build_pdf_dir,
                      :index_matches_file, :ensure_build_workspace!,
                      :stylesheets_dir, :templates_dir, :to_roman_lower,
                      :template_path, :chapter_template_path, :preface_template_path,
                      :appendix_template_path, :postface_template_path, :page_template_path,
                      :config_dir_path,
                      :consume_vivliostyle_build_timings, :contents_dir, :covers_dir,
                      :cover_theme, :cover_setting_label, :master_cover_guidance, :cover_raster_path, :cover_source?, :pdf_combined?, :pdf_compress?, :epub_embed?, :kindle_embed?,
                      :print_pdf_full_bleed?,
                      :current_log_level, :apply_log_level!, :resolve_log_level, :log_option_value,
                      :warn_unknown_log_level,
                      :current_step_label, :deep_merge_config,
                      :build_direct_configuration, :direct_page_settings, :install_configuration!, :traits,
                      :default_config_schema, :theme_specs, :theme_specs_for,
                      :log_always, :ensure_cache_dir!,
                      :ensure_required_yaml_files!, :required_yaml_files_loadable?,
                      :generate_compressed_pdf_filename, :generate_epub_filename,
                      :generate_kpf_filename, :generate_kindle_epub_filename,
                      :generate_output_filename, :generate_print_pdf_filename, :output_basename,
                      :images_dir, :data_dir, :load_config, :load_page_presets, :log_action,
                      :page_preset_name, :find_unknown_page_preset, :unknown_page_preset_notice,
                      :find_unknown_page_size, :unknown_page_size_notice, :page_size_notice,
                      :scaffold_page_preset_names, :load_raw_book_config,
                      :emit, :confirm?, :log_debug, :log_error, :log_info, :log_success, :log_warn,
                      :merge_hardcoded_defaults, :normalize_font_sizes,
                      :normalize_line_height, :normalize_page_size!,
                      :normalize_page_units,
                      :record_vivliostyle_build,
                      :reload_configuration!, :relative_path_from_root,
                      :missing_book_config_keys, :missing_book_config_example, :warn_missing_book_config,
                      :resolve_page_size, :resolve_path_from_root,
                      :reset_vivliostyle_build_timings, :stylesheets_dir, :to_roman_lower,
                      :truthy?, :vfm_command, :validate_cover_settings, :warn_reserved_config_keys,
                      :with_current_step_label, :wrap_config
    end
  end
end
