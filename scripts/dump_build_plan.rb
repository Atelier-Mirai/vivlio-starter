# frozen_string_literal: true

# 本の設定（Common::CONFIG）と、ビルドの段の並びを書き出す。ビルドは走らない。
#
#   ruby scripts/dump_build_plan.rb [本のディレクトリ]   （既定: リポジトリのルート＝本書）
#
# 段の表や設定の解決を変えた小段階で、前後の書き出しを diff して「本書と小説の段の並びが
# 変わらない」ことを確かめる（v2-migration-plan.md §3.6 の「設定・段の表」の行）。
# 段の並びは、出力先の 8 つの組 × 3 つのモード（全章・単章・preflight）と、本の設定のままの
# 全章の 25 通り（S5-3 の確かめと同じ組。v2-architecture-spec.md §10.5）。
#
# 読み込むコードは、この台本の置かれた作業ツリーの lib/ である（古い版と比べるときは、
# その版の作業ツリーにこの台本を写して走らせる）。

require 'json'
require 'yaml'

ROOT = File.expand_path('..', __dir__)
book = File.expand_path(ARGV.fetch(0, ROOT))
Dir.chdir(book) # Common::CONFIG は読み込みのときに、今のディレクトリの config/book.yml を読む
$LOAD_PATH.unshift(File.join(ROOT, 'lib'))
require 'vivlio_starter'

include VivlioStarter::CLI # rubocop:disable Style/MixinUsage

TARGET_SETS = {
  'pdf' => %i[pdf],
  'print_pdf' => %i[print_pdf],
  'pdf+print_pdf' => %i[pdf print_pdf],
  'pdf+epub' => %i[pdf epub],
  'all' => %i[pdf print_pdf epub kindle],
  'epub' => %i[epub],
  'kindle' => %i[kindle],
  'print_pdf+kindle' => %i[print_pdf kindle]
}.freeze

Command = Data.define(:options)

def targets_of(ids) = Build::Targets.new(**%i[pdf print_pdf epub kindle].to_h { [it, ids.include?(it)] })

# 段の並び（ラベル・相・単位）。単章の注意の出力は書き出しに混ぜない
def steps(mode, targets)
  pipeline = $stderr.then do |err|
    $stderr = File.open(File::NULL, 'w')
    BuildCommands::UnifiedBuildPipeline.new(Command.new(options: {}), entries: [], mode:, targets:)
  ensure
    $stderr = err
  end
  pipeline.instance_variable_get(:@steps).map { "#{it.label} [#{it.phase}/#{it.unit}]" }
end

def deep_plain(value)
  case value
  in Data then value.to_h.transform_values { deep_plain(it) }
  in Hash then value.transform_values { deep_plain(it) }
  in Array then value.map { deep_plain(it) }
  else value
  end
end

puts '# Common::CONFIG'
puts JSON.parse(JSON.generate(deep_plain(Common::CONFIG))).to_yaml
puts
puts "# traits: #{Common.traits.to_h}"
puts

TARGET_SETS.each do |name, ids|
  %i[full single preflight].each do |mode|
    puts "## #{name} / #{mode}"
    puts steps(mode, targets_of(ids))
    puts
  end
end
puts '## book.yml のまま / full'
puts steps(:full, nil)
