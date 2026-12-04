# frozen_string_literal: true

# ================================================================
# Test: theme_import_test.rb
# ================================================================
# テスト対象:
#   vs theme:add の git の URL と npm のパッケージ名の経路、公式テーマの形のパッケージの変換
#   （ThemeCommands.add・Theme::Install・Theme::Import・Theme::Tarball）
#
# 検証内容（theme-contract-spec.md §6.2・§6.3・§7.2・§9 の S7）:
#   - npm のパッケージ名で、公式テーマの形のパッケージと依存（theme-base）を取得し、vs のテーマへ変換する。
#     @import は写した先の相対パスになり、theme.yml・bridge.css ができ、見本（templates/・example/）は写さない
#   - .tgz に展開先の外を指すパスかリンクがあれば、展開せずに止める
#   - 手元のパッケージのディレクトリは、依存を上の階層の node_modules/ から読み、ネットワークへ出ない
#   - git の URL は clone し、許可の表のファイルだけを写す。中のスクリプトと hooks は走らない。一時ディレクトリは残らない
#   - theme.name の vivliostyle-<x> が本に無ければ、取り込む 1 行を示す
#
# ネットワークは使わない。npm は FakeRemote が、テストの中で作った .tgz を返す。git は file:// の材料を使う。
# ================================================================

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'json'
require 'open3'
require 'rubygems/package'
require 'zlib'
require 'vivlio_starter/cli/common'
require 'vivlio_starter/cli/theme_commands'

module VivlioStarter
  module CLI
    class ThemeImportTest < Minitest::Test
      REPO_ROOT = File.expand_path('../../..', __dir__)

      # npm の取得の差し替え。spec（`@vivliostyle/theme-fake`・`@vivliostyle/theme-base@^9.0.0`）を
      # パッケージ名で引き、作っておいた .tgz を渡された先へ写す。git は呼ばれたら失敗にする
      class FakeRemote
        attr_reader :specs

        def initialize(tarballs)
          @tarballs = tarballs
          @specs = []
        end

        def npm_pack(spec, dest)
          @specs << spec
          name = spec.sub(/\A(@[^@]+)@.*\z/, '\1')
          source = @tarballs.fetch(name) { raise Theme::Error, "npm のパッケージ #{spec} を取得できません" }
          FileUtils.mkdir_p(dest)
          FileUtils.cp(source, dest)
          File.join(dest, File.basename(source))
        end

        def git_clone(url, _dest) = raise("git を呼ぶテストではありません: #{url}")
      end

      def test_should_convert_an_official_theme_from_npm
        with_book do |root, work|
          remote = FakeRemote.new('@vivliostyle/theme-fake' => write_tgz(File.join(work, 'fake.tgz'), fake_theme_entries),
                                  '@vivliostyle/theme-base' => write_tgz(File.join(work, 'base.tgz'), fake_base_entries))
          out, = capture_io { assert_equal 0, ThemeCommands.add('@vivliostyle/theme-fake', root:, remote:) }

          # 依存は package.json の dependencies の版で取りに行く
          assert_equal ['@vivliostyle/theme-fake', '@vivliostyle/theme-base@^9.0.0'], remote.specs
          dir = File.join(root, 'themes', 'vivliostyle-fake')
          assert_equal %w[LICENSE bridge.css img/dot.png theme.css theme.yml
                          vendor/theme-base/LICENSES/LICENSE-MIT.txt vendor/theme-base/css/figure/index.css
                          vendor/theme-base/css/reset.css vendor/theme-base/theme.css],
                       Theme::Install.files_in(dir)

          css = File.read(File.join(dir, 'theme.css'))
          assert_includes css, '@import url("vendor/theme-base/theme.css");'
          assert_includes css, '@import url("vendor/theme-base/css/figure/index.css");'
          refute_includes css, "'@vivliostyle/theme-base"
          # パッケージの中の相対の @import はそのまま（写した先でも同じ位置にある）
          assert_includes File.read(File.join(dir, 'vendor/theme-base/theme.css')), '@import url(css/reset.css);'

          manifest = Theme::Manifest.load('themes/vivliostyle-fake', root:)
          assert_pattern do
            manifest => { name: 'vivliostyle-fake', version: '1.2.3', license: 'CC0-1.0', contract: 1,
                          supports: { writing_mode: [:vertical], layout: [:reflowable], targets: %i[pdf print_pdf epub] },
                          styles: ['theme.css', 'bridge.css'] }
          end

          bridge = File.read(File.join(dir, 'bridge.css'))
          assert_includes bridge, '@import url("../../stylesheets/parts/box.css");'
          assert_includes bridge, '@import url("../../stylesheets/parts/vertical.css");'
          refute_includes bridge, 'parts/heading.css'
          refute_includes bridge, 'parts/prose.css'
          assert_includes bridge, '--vs-line-height: var(--book-line-height);'
          assert_includes bridge, '--vs-spacing-rlh: var(--book-line-height);'
          assert_includes bridge, '--vs-section--marker-display: none;'

          assert_includes out, 'Vivliostyle のテーマ @vivliostyle/theme-fake 1.2.3 を、vs のテーマ vivliostyle-fake に変換しました（土台: @vivliostyle/theme-base 9.0.1）'
          assert_includes out, 'name: vivliostyle-fake'
          # 公式テーマの CSS の 🟡 は件数だけ（著者が直すものではない）
          assert_includes out, 'vs の HTML に当たらない規則などが 1 件あります（一覧は vs theme:check vivliostyle-fake）'
          refute_includes out, '🟡'
          # book.yml は書き換えない
          assert_includes File.read(File.join(root, 'config', 'book.yml')), 'name: standard'
        end
      end

      # テーマが 1 行の空き（--vs-spacing-rlh）を自分で決めていれば、bridge.css は渡さない
      def test_should_leave_the_spacing_to_a_theme_that_sets_it
        with_book do |root, work|
          entries = fake_theme_entries.map { |name, body| name == 'package/theme.css' ? [name, "#{body}:root { --vs-spacing-rlh: 0; }\n"] : [name, body] }
          remote = FakeRemote.new('@vivliostyle/theme-fake' => write_tgz(File.join(work, 'fake.tgz'), entries),
                                  '@vivliostyle/theme-base' => write_tgz(File.join(work, 'base.tgz'), fake_base_entries))
          capture_io { assert_equal 0, ThemeCommands.add('@vivliostyle/theme-fake', root:, remote:) }

          refute_includes File.read(File.join(root, 'themes', 'vivliostyle-fake', 'bridge.css')), '--vs-spacing-rlh'
        end
      end

      def test_should_refuse_tarballs_that_point_outside_or_link
        with_book do |root, work|
          { 'outside' => [['package/../../evil.css', 'x']], 'link' => [['package/theme.css', 'x', :symlink]] }.each do |label, extra|
            tgz = write_tgz(File.join(work, "#{label}.tgz"), fake_theme_entries + extra)
            out, = capture_io { assert_equal 1, ThemeCommands.add('@vivliostyle/theme-fake', root:, remote: FakeRemote.new('@vivliostyle/theme-fake' => tgz)) }

            assert_includes out, '@vivliostyle/theme-fake は展開しません', label
            refute File.exist?(File.join(root, 'themes', 'vivliostyle-fake')), label
          end
          refute File.exist?(File.join(work, 'evil.css'))
        end
      end

      # npm install した本の node_modules/ を指すと、依存も node_modules/ から読み、取得役を呼ばない
      def test_should_read_dependencies_from_node_modules_for_a_local_package
        with_book do |root, work|
          { 'theme-fake' => fake_theme_entries, 'theme-base' => fake_base_entries }.each do |name, entries|
            extract_entries(entries, File.join(root, 'node_modules', '@vivliostyle', name))
          end
          remote = FakeRemote.new({})
          capture_io { assert_equal 0, ThemeCommands.add('node_modules/@vivliostyle/theme-fake', root:, remote:) }

          assert_empty remote.specs
          assert File.file?(File.join(root, 'themes', 'vivliostyle-fake', 'vendor', 'theme-base', 'css', 'figure', 'index.css'))

          # 依存が手元に無ければ止め、npm のパッケージ名で入れる書き方を示す
          FileUtils.rm_rf(File.join(root, 'node_modules', '@vivliostyle', 'theme-base'))
          out, = capture_io { assert_equal 1, ThemeCommands.add('node_modules/@vivliostyle/theme-fake', root:, remote:, input: StringIO.new("y\n")) }
          assert_includes out, 'theme-fake が読む @vivliostyle/theme-base が、手元の node_modules/ に見つかりません'
          assert_includes out, 'vs theme:add @vivliostyle/theme-fake'
          _ = work
        end
      end

      # git の経路の確かめ方（theme-contract-spec.md §9 の S7）: 材料のスクリプト・hooks は走らず、
      # 許可の表の拡張子のファイルしか入らず、一時ディレクトリが消えている
      def test_should_clone_a_git_theme_without_running_anything
        skip 'git がありません' unless Common.external_command_available?('git')

        with_book do |root, work|
          marker = File.join(work, 'ran')
          repo = File.join(work, 'repo')
          write_files(repo, {
                        'mono/theme.yml' => "name: mono\ncontract: 1\nextends: standard\n",
                        'mono/README.md' => '# mono',
                        'mono/images/a.png' => 'png',
                        'package.json' => JSON.generate({ 'scripts' => { 'postinstall' => "touch #{marker}" } }),
                        'Rakefile' => "File.write('#{marker}', 'rake')",
                        'Makefile' => "all:\n\ttouch #{marker}\n",
                        'mono/setup.sh' => "#!/bin/sh\ntouch #{marker}\n"
                      })
          File.chmod(0o755, File.join(repo, 'mono', 'setup.sh'))
          git(repo, 'init', '-q')
          File.write(File.join(repo, '.git', 'hooks', 'post-checkout'), "#!/bin/sh\ntouch #{marker}\n")
          File.chmod(0o755, File.join(repo, '.git', 'hooks', 'post-checkout'))
          git(repo, 'add', '.')
          git(repo, '-c', 'user.name=t', '-c', 'user.email=t@example.com', 'commit', '-q', '-m', 'theme')

          clones = []
          recorder = Object.new
          recorder.define_singleton_method(:git_clone) { |url, dest| clones << dest && Theme::Remote.git_clone(url, dest) }
          recorder.define_singleton_method(:npm_pack) { |spec, _dest| raise "npm を呼ぶテストではありません: #{spec}" }
          out, = capture_io { assert_equal 0, ThemeCommands.add("file://#{repo}", root:, remote: recorder) }

          assert_equal %w[README.md images/a.png theme.yml], Theme::Install.files_in(File.join(root, 'themes', 'mono'))
          refute File.exist?(marker), '材料のスクリプトか hooks が走った'
          assert_equal 1, clones.size
          refute File.exist?(clones.first), '一時ディレクトリが残っている'
          assert_includes out, 'setup.sh'
        end
      end

      # theme.name に公式テーマの名前を書いた本にテーマが無ければ、取り込む 1 行を示す（§6.2 の「取り込みの時点」）
      def test_should_tell_how_to_add_an_official_theme_named_in_book_yml
        with_book do |root, _work|
          error = assert_raises(Theme::Error) { Theme.resolve('vivliostyle-bunko', root:) }

          assert_includes Array(error.detail).first, 'vs theme:add @vivliostyle/theme-bunko'
        end
      end

      def test_should_name_imported_themes_after_the_package
        assert_equal 'vivliostyle-bunko', Theme::Import.theme_name('@vivliostyle/theme-bunko')
        assert_equal 'acme-novel', Theme::Import.theme_name('@acme/novel')
        assert_equal 'css/x/index.css', Theme::Import.resolve_export({ 'exports' => { './*' => './css/*/index.css' } }, './x')
        assert_equal 'theme.css', Theme::Import.resolve_export({ 'exports' => { '.' => './theme.css' } }, '.')
      end

      private

      def with_book
        Dir.mktmpdir('vs-theme-import') do |tmp|
          base = File.realpath(tmp)
          root = File.join(base, 'book')
          work = File.join(base, 'work')
          FileUtils.mkdir_p([File.join(root, 'config'), File.join(root, 'themes'), work])
          File.symlink(File.join(REPO_ROOT, 'stylesheets'), File.join(root, 'stylesheets'))
          File.write(File.join(root, 'config', 'book.yml'), "theme:\n  name: standard\n")
          FileUtils.cp_r(File.join(REPO_ROOT, 'themes', 'standard'), File.join(root, 'themes'))
          yield root, work
        end
      end

      # 公式テーマの形の材料（npm の .tgz と同じく package/ の下）。見本の原稿と設定は写されない
      def fake_theme_entries
        [['package/package.json', JSON.generate({ 'name' => '@vivliostyle/theme-fake', 'version' => '1.2.3', 'license' => 'CC0-1.0',
                                                  'main' => 'theme.css',
                                                  'dependencies' => { '@vivliostyle/theme-base' => '^9.0.0' },
                                                  'vivliostyle' => { 'theme' => { 'name' => 'Fake', 'style' => 'theme.css',
                                                                                  'category' => 'novel' } } })],
         ['package/theme.css', "@import '@vivliostyle/theme-base';\n@import \"@vivliostyle/theme-base/figure\";\n" \
                               ":root { --vs-writing-mode: vertical-rl; }\n.x { background: url(img/dot.png); }\n"],
         ['package/img/dot.png', 'png'],
         ['package/LICENSE', 'CC0'],
         ['package/templates/default/sample.md', '# 見本'],
         ['package/vivliostyle.config.js', 'export default {}']]
      end

      def fake_base_entries
        [['package/package.json', JSON.generate({ 'name' => '@vivliostyle/theme-base', 'version' => '9.0.1', 'main' => 'theme.css',
                                                  'exports' => { '.' => './theme.css', './figure' => './css/figure/index.css',
                                                                 './*' => './css/*.css' } })],
         ['package/theme.css', "@import url(css/reset.css);\n"],
         ['package/css/reset.css', '* { margin: 0; }'],
         ['package/css/figure/index.css', 'figure { margin: 0; }'],
         ['package/css/unused.css', 'p { color: red; }'],
         ['package/example/01.md', '# 見本'],
         ['package/LICENSES/MIT.txt', 'MIT']]
      end

      # [名前, 中身, :symlink] の並びを .tgz にする（npm pack と同じ gzip の tar）
      def write_tgz(path, entries)
        File.open(path, 'wb') do |file|
          Zlib::GzipWriter.wrap(file) do |gzip|
            Gem::Package::TarWriter.new(gzip) do |tar|
              entries.each do |name, body, kind|
                if kind == :symlink then tar.add_symlink(name, '/etc/passwd', 0o777)
                else tar.add_file_simple(name, 0o644, body.bytesize) { it.write(body) }
                end
              end
            end
          end
        end
        path
      end

      # npm install した形（package/ を除いてディレクトリへ置く）
      def extract_entries(entries, dir)
        write_files(dir, entries.to_h { |name, body| [name.delete_prefix('package/'), body] })
      end

      def write_files(dir, files)
        files.each do |path, body|
          FileUtils.mkdir_p(File.dirname(File.join(dir, path)))
          File.write(File.join(dir, path), body)
        end
      end

      def git(dir, *args)
        _out, err, status = Open3.capture3('git', *args, chdir: dir)
        raise err unless status.success?
      end
    end
  end
end
