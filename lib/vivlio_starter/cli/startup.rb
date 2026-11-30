# frozen_string_literal: true

# `CLI.start` と無効入力時のヘルプ表示を単一定義するエントリ層。
# `bin/vs` / `bin/vivlio-starter` および `require 'vivlio_starter'` から同じ経路で参照される。

require 'vivlio_starter/version'
require_relative 'loader'

module VivlioStarter
  module CLI
    # このファイルの出力に `Kernel#warn` を使ってはならない。`bin/vs` は起動時に
    # `RUBYOPT=-W0` を付けて自身を再実行しており、`-W0` は処理系の警告だけでなく
    # **`Kernel#warn` の出力も丸ごと捨てる**（`ruby -W0 -e 'warn "x"'` は無出力）。
    # 例外・シグナルのハンドラは**最後の砦**であり、`Common` が壊れている状況でも
    # 動き、ログレベルにも左右されてはいけないので `$stderr.puts` を直に使う。
    # 通常の警告は `Common.log_warn` へ寄せる（`cli-warning-delivery-spec.md` §5.1）。
    module_function

    # 廃止したオプション（改善案 #202）。tokens を commands で打つと、使い方の代わりに、
    # 廃止したことと直した後のコマンドを出して止める。古い書き方は本のコメント・README・作業メモ・
    # スクリプトなど、どこに残っているか分からないので、打った時点で直し方を示す。
    # keep_value は、値を引数として残すか（`--volume all` → `all`）。廃止したら、ここへ 1 行足す
    RetiredOption = Data.define(:tokens, :commands, :hint, :keep_value) do
      def initialize(keep_value: false, **) = super

      # 打った語がこのオプションか（`--volume=all` の形も含む）
      def match?(token) = tokens.any? { token == it || (it.start_with?('--') && token.start_with?("#{it}=")) }
    end

    RETIRED_OPTIONS = [
      RetiredOption.new(tokens: %w[--volume], commands: %w[build preflight lint metrics cover], keep_value: true,
                        hint: '巻は、%<command>s upper・%<command>s all のように id を引数に書きます。'),
      RetiredOption.new(tokens: %w[--no-verify], commands: %w[build preflight],
                        hint: '画像の実在と、リンクの記法で書いていない URL は、いつも確かめます。'),
      RetiredOption.new(tokens: %w[--force -f --yes -y], commands: %w[delete import],
                        hint: '確認を省くことはできません。確認に y で答えてください。'),
      RetiredOption.new(tokens: %w[--force -f --yes -y], commands: %w[rename renumber],
                        hint: '確認を省くことはできません。確認に y で答えてください。' \
                              'スクリプトから動かすときは、yes | %<command>s 11 12 のように答えを渡します。'),
      RetiredOption.new(tokens: %w[--verbose -v], commands: %w[delete index:auto index:apply],
                        hint: 'エラーの詳しい記録が要るときは、VS_DEBUG=1 %<command>s のように実行します。')
    ].freeze

    def start(argv)
      args = Array(argv).dup
      return 1 if report_retired_option(args)

      command = VivlioStarter::CLI::SamovarCommands::RootCommand.parse(args)
      # ログレベルはここで 1 回だけ確定する。解析より前の出力（未知コマンドのエラー等）は
      # 既定レベルで出す——解析に失敗した入力の --log 指定を尊重する必要はない。
      Common.apply_log_level!(command)
      result = command.call
      result.is_a?(Integer) ? result : 0
    rescue Samovar::InvalidInputError => e
      print_usage_for_invalid_input(e)
      # 無効入力（未知のコマンド・オプション）は POSIX 慣習に従い非 0 で終了する。
      # シェルスクリプトや CI からタイプミスを検知できるようにする（契約テスト CL-02）
      1
    rescue SystemExit => e
      e.status
    rescue Interrupt
      handle_interrupt
    rescue SignalException => e
      handle_signal(e)
    rescue Exception => e
      handle_unexpected_error(e)
    end

    # Ctrl+C（SIGINT）受信時のハンドラ。
    # 既存の ensure ブロックでの一時ファイルクリーンアップが走った後、
    # UNIX 規約（128 + SIGINT=2）で終了する。
    def handle_interrupt
      $stderr.puts "\n🟡 処理が中断されました（Ctrl+C）"
      130
    end

    # SIGTERM 等のシグナル受信時のハンドラ。
    # ensure による後片付けが走った後、128 + signo で終了する。
    def handle_signal(error)
      $stderr.puts "\n🟡 処理が中断されました（#{error.message}）"
      128 + (Signal.list[error.signm.sub(/\ASIG/, '')] || 15)
    end

    # 想定外の Exception 受信時のハンドラ。
    # デバッグ用にはスタックトレースを出すが、通常はメッセージのみ表示。
    def handle_unexpected_error(error)
      $stderr.puts "🔴 #{error.class}: #{error.message}"
      $stderr.puts error.backtrace.join("\n") if ENV['VS_DEBUG']
      1
    end

    def print_usage_for_invalid_input(error)
      command = error.command

      # error.message は Samovar の英語（Could not parse token ...）なので著者へ見せない
      $stderr.puts "🔴 「#{error.token}」は指定できません。"

      VivlioStarter::CLI::Common.log_warn('代わりに --help を表示します。') if defined?(VivlioStarter::CLI::Common)

      # `vs hogehoge` のような未知のコマンドは、RootCommand の nested が既定の help を
      # 選ぶため error.command が HelpCommand になる。この場合に help 自身の usage
      # （`help [-h/--help]`）を見せても手がかりにならないので、`vs --help` と同じ
      # 主要コマンド一覧を出す。既知コマンドのオプション誤りは、そのコマンドの
      # 使い方を見せたいので従来どおり print_usage を呼ぶ。preflight・open・resize・
      # pdf:read は print_usage を private で書き直しているので、private も見る。
      if command.is_a?(VivlioStarter::CLI::SamovarCommands::HelpCommand)
        command.call
      elsif command.respond_to?(:print_usage, true)
        command.send(:print_usage)
      else
        VivlioStarter::CLI::SamovarCommands::RootCommand.new(['--help']).print_usage
      end
    rescue StandardError => e
      $stderr.puts "🔴 #{e.class}: #{e.message}"
      $stderr.puts e.backtrace.join("\n") if ENV['VS_DEBUG']
    end

    # 廃止したオプションを打っていれば、直した後のコマンドを示す（RETIRED_OPTIONS）。
    # 引数の解析より前に見る。解析に任せると、引数を 1 つ取るコマンドは `--volume` を巻の id として
    # 受け取り、次の `all` を「指定できません」と言ってしまう（`vs cover --volume all`）
    # @param args [Array<String>] vs に渡した引数
    # @return [Boolean] 知らせたか
    def report_retired_option(args)
      name, *rest = args
      rest.each do |token|
        retired = RETIRED_OPTIONS.find { it.commands.include?(name) && it.match?(token) } or next

        fixed = rest.flat_map do |arg|
          next [arg] unless retired.match?(arg)

          retired.keep_value && arg.include?('=') ? [arg.split('=', 2).last] : []
        end
        command = "vs #{name}"
        $stderr.puts "🔴 「#{token.split('=', 2).first}」は廃止しました。#{format(retired.hint, command:)}"
        $stderr.puts "   #{[command, *rest].join(' ')} → #{[command, *fixed].join(' ')}"
        return true
      end
      false
    end

    module_function :start, :print_usage_for_invalid_input, :report_retired_option,
                    :handle_interrupt, :handle_signal, :handle_unexpected_error
  end
end
