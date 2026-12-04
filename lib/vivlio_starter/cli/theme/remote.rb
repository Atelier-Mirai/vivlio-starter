# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/theme/remote.rb
# ================================================================
# 責務:
#   vs theme:add の、ネットワークから一時ディレクトリへ取得する経路（theme-contract-spec.md §7.2 の
#   「経路と段階」・「npm の経路」）。git の URL は clone、npm のパッケージ名は npm pack で取得する。
#
# 取得したものは信用しない:
#   - git は hooks を無効にし（core.hooksPath=/dev/null）、submodule を取らない。取得したディレクトリの
#     中でコマンドを走らせない（bundle・npm・rake・make を呼ばない）
#   - npm は pack だけを走らせ（--ignore-scripts）、install はしない。.tgz の展開は vs が Ruby で行う
#     （Theme::Tarball）
#
# テストはネットワークを使わないので、Theme::Install.fetch へ別の取得役を渡して差し替える。
# ================================================================

require 'json'
require 'open3'

module VivlioStarter
  module CLI
    module Theme
      # git と npm からの取得
      module Remote
        module_function

        # git の URL のテーマを dest へ clone する
        # @raise [Theme::Error]
        def git_clone(url, dest)
          raise Error.new('git の URL からテーマを入れるには git が要ります', detail: 'git を入れてから、もう一度実行してください') unless Common.external_command_available?('git')

          # 認証を尋ねる画面で止まらないよう、端末への問い合わせを切る
          env = { 'GIT_TERMINAL_PROMPT' => '0' }
          _out, err, status = Open3.capture3(env, 'git', '-c', 'core.hooksPath=/dev/null', 'clone', '--quiet', '--depth', '1',
                                             '--no-recurse-submodules', '--', url, dest)
          raise Error.new("#{url} を取得できません", detail: err.lines.first(5).map(&:chomp)) unless status.success?

          dest
        end

        # npm のパッケージを dest へ .tgz で取得する
        # @param spec [String] `@vivliostyle/theme-bunko` か `@vivliostyle/theme-base@3.1.0`
        # @return [String] .tgz のパス
        # @raise [Theme::Error]
        def npm_pack(spec, dest)
          raise Error.new('npm のパッケージからテーマを入れるには npm が要ります', detail: 'Node.js（npm）を入れてから、もう一度実行してください') unless Common.external_command_available?('npm')

          FileUtils.mkdir_p(dest)
          out, err, status = Open3.capture3('npm', 'pack', spec, '--ignore-scripts', '--json', '--pack-destination', dest, chdir: dest)
          raise Error.new("npm のパッケージ #{spec} を取得できません", detail: npm_error_lines(err)) unless status.success?

          filename = JSON.parse(out).first&.fetch('filename', nil)
          path = filename && File.join(dest, File.basename(filename))
          raise Error.new("npm のパッケージ #{spec} を取得できません", detail: 'npm pack の結果に .tgz がありません') unless path && File.file?(path)

          path
        rescue JSON::ParserError
          raise Error.new("npm のパッケージ #{spec} を取得できません", detail: 'npm pack の結果を読めません')
        end

        # npm の誤りの行（`npm error code E404` などの、中身のある行だけ）
        def npm_error_lines(err)
          lines = err.lines.map(&:chomp).grep(/\Anpm (?:error|ERR!)/).reject { it.include?('A complete log') }
          (lines.empty? ? err.lines.map(&:chomp) : lines).first(5)
        end
      end
    end
  end
end
