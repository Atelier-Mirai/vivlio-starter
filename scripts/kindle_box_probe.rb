# frozen_string_literal: true

# ================================================================
# scripts/kindle_box_probe.rb — Kindle の囲みと吹き出しの計算値を、二つの記録で比べる
# ================================================================
# 使い方:
#   ruby scripts/kindle_box_probe.rb BEFORE AFTER
#     BEFORE・AFTER  build_copy.rb --kindle-record が --collect の kindle-record/ に残した記録
#   終了コード: 0 = 差が無い / 1 = 差がある
#
# なぜ要るか:
#   master を v2 へ取り込むとき（v2-master-merge-spec.md）、1.x の Kindle の規則（chapter-common.css・
#   EpubBuilder）を v2 の targets/kindle.css と Transforms::Kindle の段へ手で写す。master と v2 は
#   Kindle の作りがもともと違う（S3-4 の 46 種類など）ので、kindle_record_diff.rb で全体を比べると
#   差が多すぎて、写し損ないが見えない。写したものだけに絞って、master と同じ値になったかを見る。
#
# 比べるもの:
#   囲み（.tip・.column・.note・.output・.terminal）・包み（.vs-adm-head）・中身の箱（.vs-adm-body）・
#   ラベル（.vs-adm-label）・小さな挿絵の箱と吹き出し（.spot-* とその一つ目の段落）の
#   computedstyle のうち、PROPERTIES の値。要素は出現の順に突き合わせる（数が違うファイルはその旨を出す）。
#   写すものが増えたら、XPATH と PROPERTIES に足す。
# ================================================================

require 'nokogiri'

# 比べる computedstyle のプロパティ
PROPERTIES = %w[border-top-width border-top-style border-top-color border-left-color border-left-width
                padding-top padding-left padding-right padding-bottom margin-top margin-bottom
                background-color page-break-inside text-indent border-bottom-left-radius display width color
                margin-left margin-right text-align clear float].freeze

# クラスを持つ要素（class の語の境目で判定する）
def class_test(name) = %(contains(concat(" ", @class, " "), " #{name} "))

# 比べる要素
XPATH = [
  *%w[vs-adm-head vs-adm-body vs-adm-label tip column note output terminal].map { "//*[#{class_test(it)}]" },
  '//p[not(preceding-sibling::*)][../@class[contains(concat(" ", ., " "), " spot-right ") or ' \
  'contains(concat(" ", ., " "), " spot-left ") or contains(concat(" ", ., " "), " spot-center ")]]',
  # 小さな挿絵の箱（SM-8 で中央の絵 .spot-center を足した）
  *%w[spot-right spot-left spot-center].map { "//div[#{class_test(it)}]" },
  # 色の記法（SM-7）: 蛍光ペンと、色を付けた字
  '//mark',
  *%w[vs-color vs-text-theme red blue green theme].map { "//span[#{class_test(it)}]" }
].join(' | ').freeze

# 変換ごとに付くファイル名の頭（0_1_<16 進>_<16 進>-）
HASH_PREFIX = /\A0_1_\h+_\h+-/

# 記録 1 つの、ファイル名 → [要素の名前, プロパティ → 値] の列
def probe(record)
  Dir[File.join(record, 'intermediate/cTemp/conv_temp/preprocessed/*.xhtml')].sort.to_h do |path|
    doc = Nokogiri::XML(File.read(path, encoding: 'utf-8'))
    doc.remove_namespaces!
    rows = doc.xpath(XPATH).map do |element|
      computed = element['computedstyle'].to_s.split(';').to_h { it.split(':', 2).map(&:strip) }
      balloon = element.parent['class'].to_s.match?(/\bspot-(?:right|left|center)\b/) ? '（吹き出し）' : ''
      ["#{element.name}.#{element['class'].to_s.split.join('.')}#{balloon}", computed.slice(*PROPERTIES)]
    end
    [File.basename(path).sub(HASH_PREFIX, ''), rows]
  end
end

abort 'usage: ruby scripts/kindle_box_probe.rb BEFORE AFTER' unless ARGV.size == 2

before, after = ARGV.map { probe(it) }
differences = 0

before.each do |file, rows|
  other = after[file] or next
  if rows.size != other.size
    puts "#{file}: 要素の数が違うので比べられません（#{rows.size} / #{other.size}）"
    differences += 1
    next
  end

  rows.zip(other).each_with_index do |pair, index|
    (name, values), (other_name, other_values) = pair
    changed = (values.keys | other_values.keys).reject { values[it] == other_values[it] }
    next if changed.empty? && name == other_name

    differences += 1
    label = name == other_name ? name : "#{name} / #{other_name}"
    puts "#{file} ##{index} #{label}: #{changed.map { "#{it}: #{values[it]} → #{other_values[it]}" }.join('、')}"
  end
end

puts "対象の要素: 前 #{before.values.sum(&:size)}・後 #{after.values.sum(&:size)}・差のある要素 #{differences}"
exit(differences.zero? ? 0 : 1)
