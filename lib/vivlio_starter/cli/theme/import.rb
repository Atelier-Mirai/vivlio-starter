# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/theme/import.rb
# ================================================================
# 責務:
#   Vivliostyle の公式テーマの形のパッケージ（theme.yml が無く、package.json に vivliostyle.theme が
#   ある）を、vs のテーマの形へ変換する（theme-contract-spec.md §6.2 の「取り込みのときの変換」）。
#   書き出した先は theme.yml のあるディレクトリになり、その後は Theme::Install の複製の決まりを通る。
#
# 変換:
#   1. 入口の CSS（vivliostyle.theme.style）から @import と url() でたどれるファイルだけを写す。
#      名前で指す @import（`@vivliostyle/theme-base/appendix`）は、依存のパッケージを vendor/<名前>/ へ
#      写し、パッケージの exports で解いた相対パスに書き換える
#   2. theme.yml を作る（supports: は §6.2 の表。kindle は含めない）
#   3. bridge.css を作る（vs の部品の読み直しと、vs の値を公式テーマの変数へ渡す対応表。§6.3・§11.17）
#
# 入れ子の書き方は開かない（vs が平らな CSS を作るときに開く）。結果は保証しない（§6.2）。
# ================================================================

require 'fileutils'
require 'json'
require 'pathname'
require 'yaml'
require_relative 'contract'
require_relative 'manifest'
require_relative '../css/entry_writer'

module VivlioStarter
  module CLI
    module Theme
      # 公式テーマの形のパッケージの変換
      module Import
        PACKAGE_JSON = 'package.json'

        # 依存のパッケージを写す先（テーマのディレクトリからの相対）
        VENDOR = 'vendor'

        # @import の書き方（`@import 'x';`・`@import "x" screen;`・`@import url(x);`）。
        # 1 は url( の有無、3 は引用符の中か url() の中身
        IMPORT = /@import\s+(url\(\s*)?(['"]?)([^'")\s;]+)\2\s*\)?/

        # 宣言の中の url()（@import の url() は IMPORT が扱う）
        URL = /url\(\s*(['"]?)([^'")]+)\1\s*\)/

        # bridge.css で読み直さない vs の部品。見出しと段落は公式テーマの見た目に任せる
        # （v2-feasibility-notes.md §8.6 の D2）
        KEEP_THEME_PARTS = %w[parts/heading.css parts/prose.css].freeze

        # theme-base の番号の表示。番号は vs が契約 HTML に書くので、公式テーマの番号は出さない
        # （出すと「付録A　付録A」と二重になる。v2-feasibility-notes.md §8.7 の 2）
        MARKERS = %w[appendix citation endnote equation figure listing section table theorem].freeze

        # vs が柱とノンブルを出さない名前付きのページ（pages/titlepage.css・legalpage.css・colophon.css・
        # part-title.css の @page）。公式テーマの余白の箱は vs の箱と別の位置にあり、vs の打ち消しが届かない
        BLANK_PAGES = %w[titlepage legalpage colophon part-title].freeze

        # theme-base の余白の箱の中身の変数（--vs-page--mbox-<位置>-content）の位置
        MARGIN_BOXES = [*%w[top bottom].product(%w[left center right left-corner right-corner inside outside
                                                   inside-corner outside-corner]).map { it.join('-') },
                        *%w[left right inside outside].product(%w[top middle bottom]).map { it.join('-') }].freeze

        # 変換の結果。dir は theme.yml のあるディレクトリ、packages は [パッケージ名, 版] の並び（先頭が本体）
        Converted = Data.define(:name, :dir, :packages)

        module_function

        # 公式テーマの形か（theme.yml が無く、package.json に vivliostyle.theme がある）
        def package?(dir)
          return false if File.file?(File.join(dir, Manifest::FILE))

          package = read_package(dir)
          package&.dig('vivliostyle', 'theme').is_a?(Hash)
        end

        # パッケージ名から vs のテーマの名前を作る（`@vivliostyle/theme-bunko` → `vivliostyle-bunko`。§6.2）
        def theme_name(package_name)
          scope, base = package_name.to_s.delete_prefix('@').split('/', 2)
          base ||= scope
          scope = nil if scope == base
          name = [scope, base.delete_prefix('theme-')].compact.join('-').downcase.gsub(/[^a-z0-9-]+/, '-').gsub(/\A-+|-+\z/, '')
          raise Error.new("パッケージ #{package_name} から、テーマの名前を作れません") unless name.match?(Manifest::NAME_PATTERN)

          name
        end

        # @param from [String] パッケージのディレクトリ（package.json のある場所）
        # @param out [String] 書き出す先（空のディレクトリ。theme.yml のあるディレクトリになる）
        # @param dependency [#call] (パッケージ名, 版の範囲) → 依存のパッケージのディレクトリ
        # @return [Converted]
        # @raise [Theme::Error]
        def convert(from, out, dependency:)
          # --- Phase: 本体のパッケージ ---
          package = read_package(from) or raise Error.new("#{PACKAGE_JSON} を読めません")
          name = theme_name(package['name'])
          entry = package.dig('vivliostyle', 'theme', 'style') || package['main'] || 'theme.css'
          raise Error.new("パッケージ #{package['name']} の入口の CSS #{entry} がありません") unless File.file?(File.join(from, entry))

          # --- Phase: 入口からたどれるファイルを写す（依存のパッケージは vendor/ へ） ---
          FileUtils.mkdir_p(out)
          copier = Copier.new(out:, dependency:)
          root = copier.add_package(from, package, prefix: '')
          copier.copy_css(root, entry)

          # --- Phase: theme.yml と bridge.css ---
          own_css = copier.css_of(root)
          vertical = package.dig('vivliostyle', 'theme', 'category') == 'novel' && own_css.any? { it.include?('vertical-rl') }
          spacing_by_theme = own_css.any? { it.match?(/--vs-spacing-rlh\s*:/) }
          File.write(File.join(out, 'bridge.css'), bridge_css(package, vertical:, spacing_by_theme:), encoding: 'utf-8')
          File.write(File.join(out, Manifest::FILE), manifest_yaml(name, package, entry, vertical:), encoding: 'utf-8')
          Converted.new(name:, dir: out, packages: copier.packages.map { [it[:package]['name'], it[:package]['version'].to_s] })
        end

        def read_package(dir)
          path = File.join(dir, PACKAGE_JSON)
          return nil unless File.file?(path)

          data = JSON.parse(File.read(path, encoding: 'utf-8'))
          data.is_a?(Hash) ? data : nil
        rescue JSON::ParserError
          nil
        end

        # パッケージの中の相対パスをつなぎ、`./`・`..` を畳む（同じファイルを 1 回だけ写すため）。接頭辞が空なら付けない
        def join(prefix, relative)
          path = prefix.to_s.empty? || prefix == '.' ? relative : File.join(prefix, relative)
          Pathname.new(path).cleanpath.to_s
        end

        # 名前で指す @import（`@scope/name` で始まる）を、パッケージ名と中の道（`./appendix`）に分ける
        def split_specifier(specifier)
          scope, name, *rest = specifier.split('/')
          ["#{scope}/#{name}", rest.empty? ? '.' : "./#{rest.join('/')}"]
        end

        # パッケージの exports で中の道を解く（`"./*": "./css/*.css"` の形も）。exports が無ければ、
        # 中の道をそのままファイルとして読む
        # @return [String, nil] パッケージのディレクトリからの相対パス
        def resolve_export(package, subpath)
          exports = package['exports']
          target = case exports
                   when String then subpath == '.' ? exports : nil
                   when Hash then export_target(exports, subpath)
                   end
          target ||= subpath == '.' ? (package['main'] || 'theme.css') : subpath
          target = target['default'] || target['style'] if target.is_a?(Hash)
          target.is_a?(String) ? target.delete_prefix('./') : nil
        end

        def export_target(exports, subpath)
          return exports[subpath] if exports.key?(subpath)

          exports.each do |pattern, target|
            prefix, suffix = pattern.split('*', 2)
            next unless suffix && target.is_a?(String) && subpath.start_with?(prefix) && subpath.end_with?(suffix)

            return target.sub('*', subpath.delete_prefix(prefix).delete_suffix(suffix))
          end
          nil
        end

        # 生成する theme.yml（§6.2 の supports: の表）
        def manifest_yaml(name, package, entry, vertical:)
          theme = package.dig('vivliostyle', 'theme')
          data = {
            'name' => name,
            'title' => (theme['name'] || package['name']).to_s,
            'version' => package['version'].to_s,
            'contract' => Contract::CURRENT,
            'license' => package['license'].to_s,
            'supports' => { 'writing_mode' => [vertical ? 'vertical' : 'horizontal'], 'layout' => ['reflowable'],
                            'targets' => %w[pdf print_pdf epub] },
            'features' => [],
            'styles' => [entry, 'bridge.css']
          }
          <<~YAML
            # 自動生成: vs theme:add が #{package['name']} #{package['version']} から作ったテーマ（theme-contract-spec.md §6.2）。
            # Vivliostyle の公式テーマの CSS を写したもので、vs は見た目を保証しません。
            # Kindle には対応しません（公式テーマの :is()・:has() の規則を Kindle は読まない）。
            #{data.to_yaml.delete_prefix("---\n")}
          YAML
        end

        # 生成する bridge.css（§6.3・§11.17）
        def bridge_css(package, vertical:, spacing_by_theme:)
          parts = Css::EntryWriter::BODY_PARTS - KEEP_THEME_PARTS
          parts += [Css::EntryWriter::VERTICAL_PARTS] if vertical
          imports = parts.map { %(@import url("../../stylesheets/#{it}");) }
          spacing = spacing_by_theme ? [] : ['  --vs-spacing-rlh: var(--book-line-height);']
          markers = MARKERS.map { "  --vs-#{it}--marker-display: none;" }
          blank_boxes = MARGIN_BOXES.map { "  --vs-page--mbox-#{it}-content: none;" }
          <<~CSS
            @charset "utf-8";
            /* 自動生成: vs theme:add が #{package['name']} #{package['version']} から作った対応表（theme-contract-spec.md §6.3）。
               本の中のファイルなので手で直せます。vs theme:add で入れ直すと置き換わります。 */

            /* vs の部品を、公式テーマと同じ theme 層でもう一度読む。同じ層の中では詳細度で勝ち負けが決まるので、
               クラスで書いた部品の規則が、要素で書いた公式テーマの規則に勝つ（囲み・表・図の枠が出る）。
               見出しと段落は読み直さず、公式テーマの見た目にする */
            #{imports.join("\n")}

            /* config/book.yml の値を公式テーマの変数へ渡す。:root:lang(ja) は、公式テーマが日本語の文書だけに
               書いた値（番号の表示など）に勝つため */
            :root,
            :root:lang(ja) {
              --vs-font-family: var(--book-font-body);
              --vs--heading-font-family: var(--book-font-heading);
              --vs-font-family-monospace: var(--book-font-code);
              --vs--monospace-font-family: var(--book-font-code);
              --vs-font-size: var(--book-font-size);
              /* 行送りは長さで渡す。1 行の空きを倍率から求める計算（calc(var(--vs-line-height) * 1rem)）は
                 長さでは成り立たないので、空きも直に渡す（テーマが自分で決めていれば渡さない） */
              --vs-line-height: var(--book-line-height);
            #{spacing.join("\n")}
              /* 組方向は vs が決める（縦書きの本の、縦に組むページだけが base/vertical.css で縦になる） */
              --vs-writing-mode: var(--_writing-mode, horizontal-tb);
              /* @page の width・height は紙でなく版面の寸法（紙 − 余白） */
              --vs-page--width: calc(var(--page-width) - var(--book-page-margin-inner) - var(--book-page-margin-outer));
              --vs-page--height: calc(var(--page-height) - var(--book-page-margin-top) - var(--book-page-margin-bottom));
              --vs-page--margin-top: var(--book-page-margin-top);
              --vs-page--margin-bottom: var(--book-page-margin-bottom);
              /* 番号は vs が書くので、公式テーマの番号は出さない */
            #{markers.join("\n")}
            }

            @page :left {
              --vs-page--margin-left: var(--book-page-margin-outer);
              --vs-page--margin-right: var(--book-page-margin-inner);
            }

            @page :right {
              --vs-page--margin-left: var(--book-page-margin-inner);
              --vs-page--margin-right: var(--book-page-margin-outer);
            }

            /* vs が柱とノンブルを出さないページ（本扉・権利ページ・奥付・部扉）では、公式テーマの余白の箱も空にする。
               名前付きのページは :left・:right より詳細度が高いので、公式テーマの @page :left の柱に勝つ */
            @page #{BLANK_PAGES.join(', ')} {
            #{blank_boxes.join("\n")}
            }

            /* ページの名前は vs が決める。公式テーマは章と目次の html・body に文書の名前（chapter-document・
               toc-document）を theme 層で付けるので、vs の名前（pages/chapter.css・preface.css・toc.css・
               whole-toc.css）をここで書き直す。文書の最初のページの名前は html の指定で決まるので、html にも書く。
               最初の章でノンブルを 1 に戻す値は、公式テーマの @page :nth(1) の counter-reset が読む変数で渡す
               （vs の @page body-start:nth(1) の counter-reset は層の順で負ける） */
            html:has(> body.chapter-first),
            body.chapter-first {
              page: body-start;
            }

            html:has(> body.preface),
            html:has(> body.toc),
            html:has(> body.whole_toc),
            body.preface,
            body.toc,
            body.whole_toc {
              page: front;
            }

            @page body-start:nth(1) {
              --vs-document-first-page-counter-reset: page 0;
            }

            /* 前付け（前書き・目次）のノンブルは vs と同じローマ数字にし、柱は出さない。公式テーマの余白の箱は
               位置の変数（top-left）を小口の変数（top-outside）より先に読むので、位置の変数で渡す
               （公式テーマが @page :left で小口の変数に書く柱に勝つ） */
            @page front:left {
              --vs-page--mbox-top-left-content: counter(page, lower-roman);
            }

            @page front:right {
              --vs-page--mbox-top-right-content: counter(page, lower-roman);
            }

            /* 変数を持たないテーマ（電書協の CSS など）にも、本の書体を渡す */
            html,
            body {
              font-family: var(--book-font-body);
            }

            h1, h2, h3, h4, h5, h6 {
              font-family: var(--book-font-heading);
            }

            code, kbd, pre, samp {
              font-family: var(--book-font-code);
            }
          CSS
        end

        # 入口からたどれるファイルを写す役。パッケージごとに写す先の接頭辞を持つ
        class Copier
          attr_reader :packages

          def initialize(out:, dependency:)
            @out = out
            @dependency = dependency
            @packages = []
            @done = {}
          end

          # パッケージを登録し、LICENSE・LICENSES/・README.md を写す
          # @return [Hash] { dir:, package:, prefix: }
          def add_package(dir, package, prefix:)
            item = { dir:, package:, prefix: }
            @packages << item
            Dir.children(dir).sort.each do |child|
              path = File.join(dir, child)
              next if File.symlink?(path)

              write_copy(path, Import.join(prefix, child)) if File.file?(path) && (child == 'README.md' || child.start_with?('LICENSE'))
            end
            licenses = File.join(dir, 'LICENSES')
            if File.directory?(licenses) && !File.symlink?(licenses)
              Dir.children(licenses).sort.each do |child|
                path = File.join(licenses, child)
                write_copy(path, Import.join(prefix, "LICENSES/LICENSE-#{child}")) if File.file?(path) && !File.symlink?(path)
              end
            end
            item
          end

          # パッケージの CSS を、@import を書き換えて写す。@import と url() の先もたどる
          def copy_css(item, relative)
            key = [item[:dir], relative]
            return if @done[key]

            @done[key] = true
            source = inside!(item, relative)
            text = File.read(source, encoding: 'utf-8')
            dest_relative = Import.join(item[:prefix], relative)
            rewritten = text.gsub(IMPORT) do
              match = Regexp.last_match
              target = match[3]
              if target.start_with?('@')
                %(@import url("#{import_package(target, item, dest_relative)}"))
              else
                copy_css(item, Import.join(File.dirname(relative), target)) unless remote?(target)
                match[0]
              end
            end
            text.scan(URL) { |_, target| copy_asset(item, Import.join(File.dirname(relative), target)) unless remote?(target) || target.end_with?('.css') }
            write_text(dest_relative, rewritten)
          end

          # パッケージの CSS の中身（本体のテーマが自分で書いた値を見るため）
          def css_of(item)
            @done.keys.select { |dir, _| dir == item[:dir] }.map { |dir, relative| File.read(File.join(dir, relative), encoding: 'utf-8') }
          end

          private

          def remote?(target) = target.match?(%r{\A(?:[a-z][a-z0-9+.-]*:|/|#)}i)

          # 名前で指す @import を、依存のパッケージの写した先への相対パスにする
          def import_package(specifier, item, dest_relative)
            name, subpath = Import.split_specifier(specifier)
            dep = package_item(name, item)
            file = Import.resolve_export(dep[:package], subpath)
            raise Error.new("#{specifier} を、パッケージ #{name} の中のファイルに解けません") unless file

            copy_css(dep, file)
            relative_path(Import.join(dep[:prefix], file), File.dirname(dest_relative))
          end

          # 依存のパッケージ（同じ名前は 1 回だけ取得する）
          def package_item(name, from_item)
            found = @packages.find { it[:package]['name'] == name }
            return found if found

            range = from_item[:package].fetch('dependencies', {})[name] || from_item[:package].fetch('peerDependencies', {})[name]
            raise Error.new("パッケージ #{from_item[:package]['name']} の CSS が読む #{name} が、dependencies に書かれていません") unless range

            dir = @dependency.call(name, range)
            package = Import.read_package(dir) or raise Error.new("依存のパッケージ #{name} の #{PACKAGE_JSON} を読めません")
            add_package(dir, package, prefix: "#{VENDOR}/#{name.split('/').last}")
          end

          def copy_asset(item, relative)
            source = File.join(item[:dir], relative)
            return unless inside?(item, relative) && File.file?(source) && !File.symlink?(source)

            write_copy(source, Import.join(item[:prefix], relative))
          end

          # パッケージの中のファイルか（.. でパッケージの外へ出ない・シンボリックリンクでない）
          def inside?(item, relative)
            path = File.expand_path(relative, item[:dir])
            path.start_with?("#{File.expand_path(item[:dir])}/") && !File.symlink?(path)
          end

          def inside!(item, relative)
            path = File.join(item[:dir], relative)
            return path if inside?(item, relative) && File.file?(path)

            raise Error.new("パッケージ #{item[:package]['name']} の #{relative} がありません（CSS の @import が指しています）")
          end

          def relative_path(target, from_dir)
            Pathname.new(target).relative_path_from(Pathname.new(from_dir.empty? ? '.' : from_dir)).to_s
          end

          def write_text(relative, text)
            path = File.join(@out, File.expand_path(relative, '/').delete_prefix('/'))
            FileUtils.mkdir_p(File.dirname(path))
            File.write(path, text, encoding: 'utf-8')
          end

          def write_copy(source, relative)
            path = File.join(@out, File.expand_path(relative, '/').delete_prefix('/'))
            FileUtils.mkdir_p(File.dirname(path))
            FileUtils.cp(source, path)
          end
        end
      end
    end
  end
end
