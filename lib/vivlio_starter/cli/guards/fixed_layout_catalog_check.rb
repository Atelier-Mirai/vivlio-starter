# frozen_string_literal: true

module VivlioStarter
  module CLI
    module Guards
      # 固定レイアウト（絵本）の本の catalog.yml に、固定レイアウトでは組めない書き方があれば 🔴 で止める
      # （picture-book-spec.md §1.3・§2.1）。
      #
      #   分冊（VOLUMES:）   … 固定レイアウトの分冊は 2.0 では作らない（確かめる面を増やさないため）
      #   CHAPTERS: 以外の区分 … 前書き・付録・後書きは章の番号の範囲の決まりで、固定レイアウトの本は
      #                         ページを CHAPTERS: に並べた順につなぐだけである。黙って落とすと、
      #                         書いたページが本から消える
      class FixedLayoutCatalogCheck < BaseCheck
        # 固定レイアウトの本で使える区分
        ALLOWED_SECTION = 'CHAPTERS'

        # @return [Array<Violation>]
        def validate
          return [] unless Common.traits.fixed? && File.file?(Build::CatalogLoader::CATALOG_FILE)

          catalog = Build::CatalogLoader.load_raw_catalog
          return [] unless catalog.is_a?(Hash)

          lines = File.readlines(Build::CatalogLoader::CATALOG_FILE, chomp: true)
          [volumes_error(catalog, lines), *section_errors(catalog, lines)].compact
        rescue StandardError
          # 読めない catalog.yml は CatalogFileCheck が知らせる
          []
        end

        private

        def volumes_error(catalog, lines)
          return unless Build::Volumes.defined_in?(catalog)

          error("#{location(Build::Volumes::KEY, lines)} - 固定レイアウト（絵本）の本は、巻に分けられません",
                detail: ['→ 巻ごとに別の本として作り、それぞれの catalog.yml の CHAPTERS: にページのファイルを並べてください'])
        end

        # 中身のある区分だけを示す（空の PREFACE: が残っているだけの本は止めない）
        def section_errors(catalog, lines)
          (Build::CatalogLoader::SECTION_KEYS - [ALLOWED_SECTION]).filter_map do |section|
            files = Array(catalog[section]).compact
            next if files.empty?

            error("#{location(section, lines)} - 固定レイアウト（絵本）の本では、#{section}: の区分を使えません",
                  detail: ["→ #{files.first} などを CHAPTERS: の並びへ移してください（ページは CHAPTERS: に書いた順につながります）"])
          end
        end

        # 区分の行（config/catalog.yml:3）。見つからなければファイルの名前だけ
        def location(key, lines)
          index = lines.index { it.match?(/\A#{key}\s*:/) }
          index ? "#{Build::CatalogLoader::CATALOG_FILE}:#{index + 1}" : Build::CatalogLoader::CATALOG_FILE
        end
      end
    end
  end
end
