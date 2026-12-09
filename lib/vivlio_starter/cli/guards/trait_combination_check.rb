# frozen_string_literal: true

require_relative '../theme'
require 'did_you_mean'
require_relative '../build/targets'

module VivlioStarter
  module CLI
    module Guards
      # 本の種類と軸（組方向・レイアウト）の値と、その組み合わせを検査する
      # （v2-architecture-spec.md §2.5）。vs build と vs preflight の入口で同じものを走らせる。
      #
      # 設定の読み込みは、知らない値を既定として読んで止めない（vs doctor・vs upgrade を
      # 起動できるようにするため）。値の誤りを著者に示すのは、この検査である。
      class TraitCombinationCheck < BaseCheck
        # 著者に示す軸の値の名前（テーマの supports: の検査）
        VALUE_LABELS = {
          writing_mode: { horizontal: '横書き', vertical: '縦書き' },
          layout: { reflowable: 'リフロー', fixed: '固定レイアウト' },
          targets: { pdf: '閲覧用 PDF', print_pdf: '印刷用 PDF', epub: 'EPUB', kindle: 'Kindle' }
        }.freeze

        # @param config [Data, nil] 検査する設定（既定: Common::CONFIG）
        # @param root [String] 本のルート（テーマを探す）
        # @param bundled_root [String] 同梱のテーマの置き場（対応するテーマの名前を示す）
        def initialize(config: Common::CONFIG, root: Dir.pwd, bundled_root: Theme::BUNDLED_ROOT)
          @config = config
          @root = root
          @bundled_root = bundled_root
          super()
        end

        # @return [Array<Violation>]
        def validate
          return [] unless @config

          # 固定レイアウトの EPUB・Kindle を 🔴 で止めている間は、索引の 🟡 を重ねない（組めない本に、次の直しを示さない）
          [unknown_type, unknown_value(:writing_mode, BookTraits::WRITING_MODES),
           unknown_value(:layout, BookTraits::LAYOUTS), fixed_layout || fixed_layout_with_index,
           vertical_with_index, *theme_violations].compact
        end

        private

        def traits = @traits ||= BookTraits.resolve(@config)

        def unknown_type
          name = BookProfile.unknown_type(@config) or return

          error("config/book.yml の book.type に、知らない種類が書かれています: #{name}",
                detail: "書ける値: #{BookProfile.types.join('・')}")
        end

        # @param key [Symbol] page の下のキー
        # @param known [Array<Symbol>] 有効な値
        def unknown_value(key, known)
          raw = @config.dig(:page, key).to_s.strip
          return if raw.empty? || known.any? { it.to_s == raw.downcase }

          error("config/book.yml の page.#{key} に、知らない値が書かれています: #{raw}",
                detail: "書ける値: #{known.join('・')}")
        end

        # 固定レイアウトの経路は、出力先ごとに作る（picture-book-spec.md §9.2 の決まり 1）。PDF と入稿用 PDF は
        # S9-3 で組めるようになった。EPUB（S9-4）と Kindle（S9-5）は、作るまで止める。無いまま組むと
        # リフローの EPUB の段が走り、壊れた本ができる
        def fixed_layout
          return unless traits.fixed?

          targets = Build::Targets.resolve(@config)
          blocked = %i[epub kindle].select { targets.public_send(it) }
          return if blocked.empty?

          names = blocked.join('・')
          error("固定レイアウト（page.layout: fixed）の本は、この版ではまだ #{names} を組めません",
                detail: "config/book.yml の output.targets から #{names} を外してください（pdf と print_pdf は組めます）")
        end

        def fixed_layout_with_index
          return unless traits.fixed? && Common.truthy?(@config.dig(:index_glossary, :enabled))

          warning('固定レイアウトの本では、索引と用語集のページを作りません',
                  detail: 'config/book.yml の index_glossary.enabled を false にしてください')
        end

        # 縦書きの本の索引は、横組みにして巻末から逆向きに綴じる形が要り、この版では扱わない
        # （novel-vertical-spec.md §2.2）。索引の段は Common.index_enabled? が止める
        def vertical_with_index
          return unless traits.vertical? && Common.truthy?(@config.dig(:index_glossary, :enabled))

          warning('縦書きの本では、索引と用語集のページを作りません',
                  detail: 'config/book.yml の index_glossary.enabled を false にしてください')
        end

        # テーマが読めない（無い・壊れている・契約の版が合わない）なら 🔴 だけを出す。
        # 読めたら、知らないキーの 🟡 と、テーマが対応しない組方向・レイアウト・出力先の 🔴
        # （v2-architecture-spec.md §2.5）
        def theme_violations
          theme = Theme.resolve(Theme.selected_name(@config), root: @root)
          [*theme.warnings.map { warning(it) }, *unknown_theme_keys(theme),
           unsupported(theme, :writing_mode, [traits.writing_mode], 'page.writing_mode'),
           unsupported(theme, :layout, [traits.layout], 'page.layout'),
           unsupported(theme, :targets, Build::Targets.resolve(@config).to_h.filter_map { |target, on| target if on }, 'output.targets')]
        rescue Theme::Error => e
          [error(e.message, detail: e.detail)]
        end

        # book.yml の theme: の、選ばれたテーマの options: にも機能の宣言にも無いキー（theme-contract-spec.md §3.3）。
        # 前のテーマのオプションが残ったのか打ち間違いかは区別できないので、文面は一つ。値は読まない。
        # 廃止キー（ConfigKeys::RETIRED）は廃止の案内だけを出す（二重に知らせない）
        def unknown_theme_keys(theme)
          declared = [[:name], *theme.all_options.map(&:path)]
          groups = declared.flat_map { |path| (1...path.size).map { path.first(it) } }.uniq
          retired = ConfigKeys::RETIRED.keys.filter_map { it.drop(1) if it.first == :theme }
          collect_unknown(@config.dig(:theme), [], declared, groups, retired).map do |path|
            unknown_theme_key_warning(theme, path, declared + groups)
          end
        end

        # 宣言に無いキーの並び（入れ子の節の下は、節が宣言にあるときだけたどる）
        def collect_unknown(node, prefix, declared, groups, retired)
          table = node.respond_to?(:to_h) && !node.is_a?(String) ? node.to_h : {}
          table.keys.flat_map do |key|
            path = prefix + [key.to_sym]
            next [] if declared.include?(path) || retired.any? { path.first(it.size) == it }
            next collect_unknown(table[key], path, declared, groups, retired) if groups.include?(path)

            [path]
          end
        end

        def unknown_theme_key_warning(theme, path, known)
          siblings = known.filter_map { it.last.to_s if it.size == path.size && it.first(path.size - 1) == path[0...-1] }.uniq
          near = DidYouMean::SpellChecker.new(dictionary: siblings).correct(path.last.to_s).first
          where = ['theme', *path[0...-1]].join('.')
          warning("config/book.yml の theme.#{path.join('.')} は、テーマ #{theme.name} には無い設定です",
                  detail: [*("直すなら: #{path.last} → #{near}" if near),
                           "テーマ #{theme.name} の #{where}: に書けるキー: #{siblings.join('・')}"])
        end

        # @param values [Array<Symbol>] 本が求める値（出力先は複数）
        def unsupported(theme, axis, values, key)
          missing = values - theme.supports.fetch(axis)
          return if missing.empty?

          value = missing.first
          label = VALUE_LABELS.fetch(axis).fetch(value)
          error("テーマ #{theme.name} は#{label}（#{key}: #{value}）に対応していません",
                detail: [alternatives(theme, axis, value, label), *("#{key} から #{value} を外すと組めます" if axis == :targets)])
        end

        # 対応するテーマを、本の themes/ と同梱のテーマから探して示す
        def alternatives(theme, axis, value, label)
          names = Theme.available(root: @root, bundled_root: @bundled_root)
                       .select { |name, found| name != theme.name && found.supports.fetch(axis).include?(value) }.keys.sort
          return "#{label}に対応するテーマは、まだ同梱されていません" if names.empty?

          # 本に無い同梱のテーマは、vs theme:add で入れてから選ぶ
          shown = names.map { File.file?(File.join(@root, Theme::DIR, it, Theme::Manifest::FILE)) ? it : "#{it}（vs theme:add #{it} で入れます）" }
          "#{label}に対応するテーマ: #{shown.join('・')}（config/book.yml の theme.name に書きます）"
        end

      end
    end
  end
end
