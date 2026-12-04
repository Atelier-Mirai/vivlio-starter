# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/theme/install.rb
# ================================================================
# 責務:
#   vs theme:add の取得と複製（theme-contract-spec.md §7.2 の「複製の決まり」）。表示と確認は
#   ThemeCommands が行い、ここは誤りを Theme::Error で上げる。
#
# 経路（§7.2 の「経路と段階」）:
#   同梱のテーマの名前・手元のディレクトリ・手元の zip は S6。git の URL と npm のパッケージ名は S7b
#   （取得は Theme::Remote、.tgz の展開は Theme::Tarball）。
#   公式テーマの形のパッケージ（theme.yml が無く package.json に vivliostyle.theme がある）は、
#   Theme::Import が vs のテーマの形へ変換してから、下の決まりを通す（§6.2）。依存のパッケージは、
#   npm と git の経路では npm から、手元のディレクトリでは上の階層の node_modules/ から読む
#
# 複製の決まり（どの経路も同じ）:
#   1. テーマのディレクトリは、theme.yml のあるディレクトリ（指定した場所の直下か、その下の 1 階層）
#   2. 拡張子の許可の表にあるファイルだけを写す。写さなかったものは一覧にする。本の中に実行できる
#      ファイルが入らないので、「スクリプトを実行しない」が作りで成り立つ
#   3. シンボリックリンクは写さない。zip は、展開先の外を指すパス・シンボリックリンクの項目が
#      あれば展開せずに止める。展開は一時ディレクトリで行う
#   4. 置き換えの確認（ThemeCommands）
#   5. extends: の先が本に無ければ、同梱のテーマなら一緒に入れる（ThemeCommands）
# ================================================================

require 'fileutils'
require 'open3'
require 'pathname'
require 'rubygems/package'
require 'yaml'
require 'zlib'
require_relative 'manifest'
require_relative 'contract'
require_relative 'import'
require_relative 'remote'

module VivlioStarter
  module CLI
    module Theme
      # テーマの取得と複製
      module Install
        # 写すファイルの拡張子（§7.2 の 2）。README.md と LICENSE* は名前で許す
        ALLOWED_EXTENSIONS = %w[.yml .css .webp .png .jpg .jpeg .svg .avif .ttf .otf .woff .woff2].freeze

        # npm のパッケージ名（`@vivliostyle/theme-bunko`・`@vivliostyle/theme-bunko@3.1.1`）
        NPM_SPEC = %r{\A@[a-z0-9][a-z0-9._~-]*/[a-z0-9][a-z0-9._~-]*(?:@[^\s/]+)?\z}i

        # git の URL（https・ssh・git・file の URL、git@host:path、.git で終わるもの）
        GIT_URL = %r{\A(?:(?:https?|ssh|git|file)://\S+|git@[^:\s]+:\S+|\S+\.git)\z}i

        # 取得の結果。dir は theme.yml のあるディレクトリ、converted は公式テーマの形から変換したときの
        # Import::Converted（そうでなければ nil）
        Fetched = Data.define(:dir, :converted)

        # 一時ディレクトリに写したテーマ。dir は写した先（<一時>/themes/<名前>）、skipped は写さなかったもの
        Staged = Data.define(:name, :dir, :manifest, :skipped)

        # 本の themes/<名前>/ との違い（本のルートからでなく、テーマのディレクトリからの相対パス）
        Changes = Data.define(:added, :replaced, :removed) do
          def none? = added.empty? && replaced.empty? && removed.empty?
          def replacing? = !replaced.empty? || !removed.empty?
        end

        module_function

        # 指定からテーマのディレクトリを得る（zip・.tgz・git の取得は work の下で行う）
        # @param source [String] 同梱のテーマの名前・ディレクトリ・zip のパス・git の URL・npm のパッケージ名
        # @param work [String] 一時ディレクトリ
        # @param remote [#git_clone, #npm_pack] 取得役（テストはネットワークを使わないものに差し替える）
        # @return [Fetched]
        # @raise [Theme::Error]
        def fetch(source, work, root:, bundled_root: BUNDLED_ROOT, remote: Remote)
          text = source.to_s.strip
          bundled = File.join(bundled_root, DIR, text)
          return Fetched.new(dir: bundled, converted: nil) if text.match?(Manifest::NAME_PATTERN) && File.file?(File.join(bundled, Manifest::FILE))

          path = File.expand_path(text, root)
          return theme_or_package(path, text, work, ->(name, _range) { node_modules_package(path, name) }) if File.directory?(path)
          return Fetched.new(dir: theme_directory(extract_zip(path, File.join(work, 'zip'), text), text), converted: nil) if File.file?(path) && zip?(path)

          from_npm = ->(name, range) { npm_package("#{name}@#{range}", work, remote) }
          return theme_or_package(npm_package(text, work, remote), text, work, from_npm) if text.match?(NPM_SPEC)
          return theme_or_package(remote.git_clone(text, File.join(work, 'git')), text, work, from_npm) if text.match?(GIT_URL)

          names = Dir.glob("*/#{Manifest::FILE}", base: File.join(bundled_root, DIR)).map { File.dirname(it) }.sort
          raise Error.new("テーマ #{text} が見つかりません",
                          detail: ["同梱のテーマ: #{names.join('・')}", 'ディレクトリか zip なら、パスを確かめてください',
                                   'git の URL（https://…）か npm のパッケージ名（@vivliostyle/theme-bunko）も指定できます'])
        end

        def zip?(path) = File.extname(path).casecmp?('.zip')

        # 取得した場所が公式テーマの形のパッケージなら変換し、そうでなければ theme.yml のある場所を探す
        # @param dependency [#call] 依存のパッケージの読み方（Import.convert へ渡す）
        def theme_or_package(path, label, work, dependency)
          return Fetched.new(dir: theme_directory(path, label), converted: nil) unless Import.package?(path)

          name = Import.theme_name(Import.read_package(path)['name'])
          converted = Import.convert(path, File.join(work, 'converted', name), dependency:)
          Fetched.new(dir: converted.dir, converted:)
        end

        # npm のパッケージを取得して展開し、package.json のあるディレクトリを返す
        def npm_package(spec, work, remote)
          dest = File.join(work, 'npm', spec.delete_prefix('@').tr('/@', '--'))
          tgz = remote.npm_pack(spec, File.join(dest, 'pack'))
          Tarball.extract(tgz, File.join(dest, 'files'), spec)
        end

        # 手元のパッケージの依存を、上の階層の node_modules/ から探す（npm install した本の形）
        def node_modules_package(path, name)
          Pathname.new(File.expand_path(path)).ascend do |dir|
            candidate = dir.join('node_modules', *name.split('/'))
            return candidate.to_s if candidate.join(Import::PACKAGE_JSON).file?
          end
          example = Import.read_package(path)&.fetch('name', nil) || '@vivliostyle/theme-bunko'
          raise Error.new("#{File.basename(path)} が読む #{name} が、手元の node_modules/ に見つかりません",
                          detail: "npm のパッケージ名で入れると、依存も一緒に取得します（vs theme:add #{example}）")
        end

        # theme.yml のあるディレクトリ（直下か、その下の 1 階層。§7.2 の 1）
        def theme_directory(path, label)
          return path if File.file?(File.join(path, Manifest::FILE))

          found = Dir.children(path).sort.select do |child|
            dir = File.join(path, child)
            !child.start_with?('.') && !File.symlink?(dir) && File.file?(File.join(dir, Manifest::FILE))
          end
          return File.join(path, found.first) if found.size == 1
          raise Error.new("#{label} に、テーマが #{found.size} 個あります: #{found.join('・')}", detail: '入れるテーマのディレクトリを指定してください') if found.size > 1

          raise Error.new("#{label} に #{Manifest::FILE} が見つかりません",
                          detail: "#{Manifest::FILE} のあるディレクトリ（またはその 1 つ上）を指定してください")
        end

        # zip を検査してから展開する（§7.2 の 3）。検査に通らなければ展開しない
        def extract_zip(path, dest, label)
          problems = ZipInspector.problems(path)
          unless problems.empty?
            raise Error.new("#{label} は展開しません（中に、展開先の外を指すパスかシンボリックリンクがあります）",
                            detail: problems.first(10))
          end
          raise Error.new('zip を展開する unzip が見つかりません', detail: 'zip を展開したディレクトリを指定してください') unless Common.external_command_available?('unzip')

          FileUtils.mkdir_p(dest)
          _out, err, status = Open3.capture3('unzip', '-qq', path, '-d', dest)
          raise Error.new("#{label} を展開できません", detail: err.lines.first(5).map(&:chomp)) unless status.success?

          dest
        end

        # テーマを一時ディレクトリの themes/<名前>/ へ、許可の表のファイルだけ写し、theme.yml を検査する
        # @param from [String] theme.yml のあるディレクトリ
        # @param stage_root [String] 写す先の本のルートに見立てた一時ディレクトリ
        # @return [Staged]
        def stage(from, stage_root)
          name = declared_name(from)
          dir = File.join(stage_root, DIR, name)
          FileUtils.rm_rf(dir)
          FileUtils.mkdir_p(dir)
          skipped = copy_allowed(from, dir)
          manifest = Manifest.load(File.join(DIR, name), root: stage_root).tap { Contract.check!(it) }
          Staged.new(name:, dir:, manifest:, skipped:)
        end

        # theme.yml の name:（写す先のディレクトリの名前になる）
        def declared_name(from)
          raw = YAML.safe_load_file(File.join(from, Manifest::FILE))
          name = raw.is_a?(Hash) ? raw['name'] : nil
          return name if name.is_a?(String) && name.match?(Manifest::NAME_PATTERN)

          raise Error.new("#{Manifest::FILE} の name: が、テーマの名前の形になっていません: #{name.inspect}",
                          detail: 'name: は半角の英小文字・数字・ハイフンで書きます（例: name: mono）')
        rescue Psych::Exception => e
          raise Error.new("#{Manifest::FILE} を読めません", detail: e.message)
        end

        # 許可の表のファイルだけを写す。写さなかったもの（相対パス）を返す。
        # . で始まるディレクトリ（.git など）は中を見ずに 1 行で数える
        def copy_allowed(from, to, relative = '', skipped = [])
          Dir.children(File.join(from, relative)).sort.each do |child|
            path = relative.empty? ? child : File.join(relative, child)
            full = File.join(from, path)
            stat = File.lstat(full)
            if stat.symlink?
              skipped << "#{path}（シンボリックリンク）"
            elsif stat.directory?
              child.start_with?('.') ? skipped << "#{path}/" : copy_allowed(from, to, path, skipped)
            elsif stat.file? && allowed?(child)
              FileUtils.mkdir_p(File.dirname(File.join(to, path)))
              FileUtils.cp(full, File.join(to, path))
            else
              skipped << path
            end
          end
          skipped
        end

        def allowed?(name)
          ALLOWED_EXTENSIONS.include?(File.extname(name).downcase) || name == 'README.md' || name.start_with?('LICENSE')
        end

        # 本の themes/<名前>/ と、写したテーマの違い
        def changes(staged, root)
          dest = File.join(root, DIR, staged.name)
          incoming = files_in(staged.dir)
          current = File.directory?(dest) ? files_in(dest) : []
          replaced = (incoming & current).reject { FileUtils.identical?(File.join(staged.dir, it), File.join(dest, it)) }
          Changes.new(added: incoming - current, replaced:, removed: current - incoming)
        end

        def files_in(dir) = Dir.glob('**/*', File::FNM_DOTMATCH, base: dir).select { File.file?(File.join(dir, it)) }.sort

        # 写したテーマで本の themes/<名前>/ を置き換える
        def apply!(staged, root)
          dest = File.join(root, DIR, staged.name)
          FileUtils.rm_rf(dest)
          FileUtils.mkdir_p(File.dirname(dest))
          FileUtils.cp_r(staged.dir, dest)
        end
      end

      # npm のパッケージ（.tgz）を検査してから展開する（§7.2 の 3・「npm の経路」）。展開は tar の道具に頼らず
      # Ruby で行い、普通のファイルとディレクトリだけを書く。展開先の外を指すパスとリンクの項目があれば、
      # 何も書かずに止める
      module Tarball
        # tar の項目の種類（POSIX の typeflag）。1 はハードリンク、2 はシンボリックリンク
        LINK_TYPES = %w[1 2].freeze
        FILE_TYPES = ['0', "\0", ''].freeze

        module_function

        # @return [String] 展開したパッケージのディレクトリ（npm の .tgz は package/ の下に入っている）
        # @raise [Theme::Error]
        def extract(path, dest, label)
          problems = each_entry(path).filter_map do |name, type|
            if LINK_TYPES.include?(type) then "#{name}（リンク）"
            elsif ZipInspector.unsafe?(name) then "#{name}（展開先の外を指すパス）"
            end
          end
          raise Error.new("#{label} は展開しません（中に、展開先の外を指すパスかリンクがあります）", detail: problems.first(10)) unless problems.empty?

          FileUtils.mkdir_p(dest)
          each_entry(path) do |name, type, entry|
            next unless FILE_TYPES.include?(type)

            file = File.join(dest, name)
            FileUtils.mkdir_p(File.dirname(file))
            File.binwrite(file, entry.read.to_s)
          end
          tops = Dir.children(dest).reject { it.start_with?('.') }
          tops.size == 1 && File.directory?(File.join(dest, tops.first)) ? File.join(dest, tops.first) : dest
        end

        # [名前, 種類, 項目] を順に渡す（ブロックが無ければ [名前, 種類] の並びを返す）
        def each_entry(path)
          found = []
          Zlib::GzipReader.open(path) do |gzip|
            Gem::Package::TarReader.new(gzip).each do |entry|
              name = entry.full_name.to_s.dup.force_encoding(Encoding::UTF_8).scrub
              type = entry.header.typeflag.to_s
              block_given? ? yield(name, type, entry) : found << [name, type]
            end
          end
          found
        rescue Zlib::Error, Gem::Package::Error, EOFError
          raise Error.new("#{File.basename(path)} は .tgz として読めません")
        end
      end

      # zip の中央ディレクトリを読み、展開してはいけない項目を挙げる（§7.2 の 3）。
      # 展開する道具（unzip）の振る舞いに頼らず、展開の前に Ruby で読む
      module ZipInspector
        END_OF_CENTRAL_DIRECTORY = [0x06054b50].pack('V')
        CENTRAL_HEADER = 0x02014b50

        # Unix の S_IFMT と S_IFLNK（外部属性の上位 16 ビット）
        FILE_TYPE_MASK = 0o170000
        SYMLINK = 0o120000

        # 作った OS が Unix（外部属性に Unix のモードが入る）
        UNIX = 3

        module_function

        # @return [Array<String>] 問題のある項目の説明（無ければ空）
        # @raise [Theme::Error] zip として読めない
        def problems(path)
          entries(path).filter_map do |name, symlink|
            if symlink then "#{name}（シンボリックリンク）"
            elsif unsafe?(name) then "#{name}（展開先の外を指すパス）"
            end
          end
        end

        # 絶対パス・ドライブ名・.. を含むパス
        def unsafe?(name)
          name.start_with?('/', '\\') || name.match?(/\A[A-Za-z]:/) || name.split(%r{[/\\]}).include?('..')
        end

        # [名前, シンボリックリンクか] の並び
        def entries(path)
          data = File.binread(path)
          eocd = data.rindex(END_OF_CENTRAL_DIRECTORY)
          raise Error.new("#{File.basename(path)} は zip として読めません") unless eocd

          count, _size, offset = data.byteslice(eocd + 10, 10).unpack('vVV')
          raise Error.new("#{File.basename(path)} は大きすぎて読めません（ZIP64）", detail: '展開したディレクトリを指定してください') if count == 0xFFFF || offset == 0xFFFFFFFF

          position = offset
          Array.new(count) do
            header = data.byteslice(position, 46)
            raise Error.new("#{File.basename(path)} は zip として読めません（壊れています）") unless header&.bytesize == 46 && header.unpack1('V') == CENTRAL_HEADER

            made_by = header.byteslice(4, 2).unpack1('v')
            name_length, extra_length, comment_length = header.byteslice(28, 6).unpack('vvv')
            external = header.byteslice(38, 4).unpack1('V')
            name = data.byteslice(position + 46, name_length).force_encoding(Encoding::UTF_8)
            position += 46 + name_length + extra_length + comment_length
            [name.scrub, (made_by >> 8) == UNIX && ((external >> 16) & FILE_TYPE_MASK) == SYMLINK]
          end
        end
      end
    end
  end
end
