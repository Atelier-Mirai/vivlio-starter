#!/usr/bin/env ruby
# frozen_string_literal: true

# scripts/copy_to_scaffold.rb
# contents/, stylesheets/, themes/, images/, videos/, config/, codes/, data/, templates/, covers/ を
# lib/project_scaffold/ 以下に上書きコピーする。
#
# 使い方: ruby scripts/copy_to_scaffold.rb

require 'fileutils'

# 複製元はプロジェクトルート（scripts/ の一つ上）。どこから起動しても同じ結果に
# なるよう、カレントディレクトリではなくこのファイルの位置から辿る。
ROOT = File.expand_path('..', __dir__)
SCAFFOLD = File.join(ROOT, 'lib/project_scaffold')

DIRS = %w[contents stylesheets themes images videos config codes data templates covers].freeze

DIRS.each do |dir|
  src = File.join(ROOT, dir)
  dst = File.join(SCAFFOLD, dir)

  unless Dir.exist?(src)
    puts "SKIP  #{dir}/ (not found)"
    next
  end

  FileUtils.rm_rf(dst)
  FileUtils.cp_r(src, dst, verbose: false)
  puts "COPY  #{dir}/ -> lib/project_scaffold/#{dir}/"
end

# ================================================================
# 残骸画像の保険除去
# ================================================================
# バリアント（*_portrait/*_landscape）と covers 生成物は generated-assets 移設で
# .cache/vs/ に出るようになり、ソースツリーには通常発生しない。ここは移設前の
# 残骸や生成途中の中間ファイル (*_alpha* / *_color* / *_merged*) が万一混入しても
# scaffold に運ばないための保険掃除のみ残す。
prune_globs = %w[
  **/*_alpha*.webp **/*_color*.webp **/*_merged*.webp
  **/*_alpha*.png **/*_color*.png **/*_merged*.png
]
generated = Dir.glob(prune_globs.map { File.join(SCAFFOLD, it) })
generated.each { FileUtils.rm_f(it) }
puts "PRUNE 中間生成物の残骸 #{generated.size} 件を除去"

# ================================================================
# covers/ の開発ローカルファイル除去
# ================================================================
# 移設後の covers/ はソースのみだが、開発リポジトリ固有の作業ファイル
# (Keynote ソース .key / .DS_Store / 検証用 PDF など) は scaffold に運ばない。
covers_dir = File.join(SCAFFOLD, 'covers')
if Dir.exist?(covers_dir)
  keep_exts = %w[.png .jpg .jpeg .svg .md].freeze
  removed = Dir.glob(File.join(covers_dir, '**', '*')).select { File.file?(it) }
                                                      .reject { keep_exts.include?(File.extname(it).downcase) }
  removed.each { FileUtils.rm_f(it) }
  puts "PRUNE covers/ の開発ローカルファイル #{removed.size} 件を除去 (#{keep_exts.join(' / ')} 以外)"

  # 本書の表紙は配らない。著者の本に他人の表紙が載るだけで、gem も重くなる。
  guide_covers = Dir.glob(File.join(covers_dir, '*cover_guide.*'))
  guide_covers.each { FileUtils.rm_f(it) }
  puts "PRUNE 本書の表紙 #{guide_covers.size} 件を除去"

  # 表紙の下敷きは、技術書が選べる判型（A4・A5・B5）のぶんだけを配る。小説の判型のぶん（文庫・B6・
  # 新書・四六）は、種類ごとの雛形を作るとき（S8-7）に小説の雛形へ分ける（cover-size-independence-spec.md §5）
  techbook_sizes = %w[a4 a5 b5].freeze
  other_underlays = Dir.glob(File.join(covers_dir, 'templates', '*cover_*.png'))
                       .reject { techbook_sizes.include?(File.basename(it, '.png').split('_').last) }
  other_underlays.each { FileUtils.rm_f(it) }
  puts "PRUNE 技術書の判型でない下敷き #{other_underlays.size} 件を除去"
end

# ================================================================
# 索引辞書は空にして配る
# ================================================================
# ルートの辞書はこのマニュアルの語（175 語ほど）で、著者が原稿を自分のものに
# 入れ替えると辞書だけが残る——用語集の語が原稿に出ないという警告が語の数だけ出て、
# レビューにもマニュアルの語が並ぶ（改善案.md #51）。`vs upgrade` と `vs import` が
# 辞書を足すときと同じ空の初期形にそろえる（中身は UpgradeCommands::EMPTY_DICTIONARY_TEMPLATES
# と同じ。このスクリプトは lib を読み込まずに動かしたいので写している）。
# 雛形のマニュアル原稿を組むと索引・用語集は空になるが、`vs index:auto` を一度実行すれば作れる。
EMPTY_DICTIONARIES = {
  'index_glossary_terms.yml' => <<~YAML,
    # 索引・用語集の統合辞書（vs index:auto → vs index:apply が管理します）
    terms: []
  YAML
  'index_glossary_rejected.yml' => <<~YAML
    # 索引候補の却下リスト（vs index:apply が管理します）
    rejected_terms: []
  YAML
}.freeze

EMPTY_DICTIONARIES.each do |basename, content|
  File.write(File.join(SCAFFOLD, 'config', basename), content, encoding: 'utf-8')
  puts "EMPTY config/#{basename}（索引辞書は空で配る）"
end

# sources/ は著者の PDF を置く場所なので丸ごとは写さず、説明だけを運ぶ
FILES = %w[.gitignore package.json sources/_README.md].freeze

FILES.each do |file|
  src = File.join(ROOT, file)
  dst = File.join(SCAFFOLD, file)

  unless File.exist?(src)
    puts "SKIP  #{file} (not found)"
    next
  end

  FileUtils.cp(src, dst, verbose: false)
  puts "COPY  #{file} -> lib/project_scaffold/#{file}"
end

# ================================================================
# 著者のプロジェクト用 README
# ================================================================
# ルートの README.md は gem のリポジトリを訪れた人へ向けたもので、ライセンスや
# 開発者向け情報まで載っている。`vs new` した著者の手元に置かれるのは「あなたの
# 本のプロジェクト」なので、別に用意した README を配る。
scaffold_readme = File.join(__dir__, 'scaffold-README.md')
if File.exist?(scaffold_readme)
  FileUtils.cp(scaffold_readme, File.join(SCAFFOLD, 'README.md'), verbose: false)
  puts 'COPY  scripts/scaffold-README.md -> lib/project_scaffold/README.md'
else
  puts 'SKIP  scripts/scaffold-README.md (not found)'
end

# ================================================================
# book.yml のテンプレート化
# ================================================================
# config/book.yml をそのままコピーした後、vs new で置換されるべき値を
# {{PLACEHOLDER}} 記法に差し替える。キーやコメントはすべて維持する。
book_yml = File.join(SCAFFOLD, 'config', 'book.yml')
if File.exist?(book_yml)
  content = File.read(book_yml, encoding: 'utf-8')

  # main_title: '...' or main_title: "..."
  content.gsub!(/^(\s+main_title:\s*)(['"].+?['"])/, '\1"{{MAIN_TITLE}}"')
  # subtitle: '...' or subtitle: "..." （subtitle_style は除外）
  content.gsub!(/^(\s+subtitle:\s*)(['"].+?['"])(\s*$)/, '\1"{{SUBTITLE}}"\3')
  # author: "..." （コメント付き行にも対応）
  content.gsub!(/^(\s+author:\s*)(['"].+?['"])(\s*#.*)?$/, '\1"{{AUTHOR}}"\3')
  # publisher: "..." （コメント付き行にも対応）
  content.gsub!(/^(\s+publisher:\s*)(['"].+?['"])(\s*#.*)?$/, '\1"{{PUBLISHER}}"\3')
  # project.name: "..."（コメント付き行にも対応）
  content.gsub!(/^(\s+name:\s*)(['"].+?['"])(\s*#.*)?$/, '\1"{{PROJECT_NAME}}"\3')

  # この本固有の値は空にして配る。{{ }} にしないのは vs new の質問を増やさないため
  # （いずれも任意項目で、空でもビルドが通る）。埋め忘れより、他人の連絡先が
  # 初期値として入っているほうが害が大きい——著者が気づかず奥付へ載せうる。
  content.gsub!(/^(\s+series:\s*)(['"].*?['"])(\s*#.*)?$/, '\1""\3')
  content.gsub!(/^(\s+release:\s*)(['"].*?['"])(\s*#.*)?$/, '\1""\3')
  content.gsub!(/^(\s+contact:\s*)(['"].*?['"])(\s*#.*)?$/, '\1""\3')

  # 扉絵は季節を選ばない桜を既定にする（ルートは himawari を選んでいる）
  content.gsub!(/^(\s+image:\s*)himawari(\s*#.*)?$/, '\1sakura\2')

  # ルートの値がそのまま配布物の既定になると具合が悪いものを、配布向けの値へ。
  # ここを書き換えたら ConfigKeys::KEYS の default:（theme: の下は themes/standard/theme.yml と機能の宣言）も
  # 合わせること（config_keys_test.rb が scaffold の book.yml と突き合わせる）。
  #   version      … 本書は 1.0.0 だが、新しく始める本は 0.1.0 から
  #   window_bounds … ルートは 5K の外部モニタ向け。一般的な画面に収まる値へ
  #   preface_color / appendix_color … 本書は前書きと付録の色を変えているが、
  #                   新しく始める本は空欄（color と同じ色）から。既定値も nil。
  #                   空欄だと書き方の手がかりがないので、行末のコメントごと例つきにする
  #   targets      … 執筆中に EPUB や Kindle を試すと作業中の book.yml の値が変わる。
  #                   雛形は閲覧用 PDF だけ（最初の targets の行）を有効にして配る（改善案 #80）
  #   *_pagebreak  … 本書はページ数を抑えるため節の改ページと改丁をやめているが、
  #                   新しく始める本には組版として整った側を渡す
  #   cover        … 本書の guide は配らない。新しく始める本には、書名と著者名が
#                   そのまま入る light を渡す
#   index_glossary.exclude_chapters … 本書は見本の 97 章を索引から外している。
  #                   章立ては本ごとに違うので、雛形は何も外さない [] から
  #   page.use     … 本書は大部なので A4（a4_custom）で組んでいるが、同人誌で
  #                   一般的なのは B5。判型は本の性格そのものなので既定は動かさない
  #                   （a4_custom の中身は page_presets.yml ごと配る。大著を書く人の
  #                     叩き台になるよう、行送りを広げた理由もコメントで残してある）
  content.gsub!(/^(\s+version:\s*)(['"].+?['"])(\s*#.*)?$/, '\1"0.1.0"\3')
  content.sub!(/^ +cover: guide.*\n/, '')
content.sub!(/^( +)# cover: light/, '\1cover: light')
# `use:` は metrics にもあるので、判型プリセットの綴りに限って当てる
  content.gsub!(/^(\s+use:\s*)(?:a4|a5|b5)_\w+(\s*#.*)?$/, '\1b5_standard\2')
  content.gsub!(/^(\s+preface_color:).*$/, '\1 # 前書き/後書きの色（例: teal）。空欄なら color と同じ色')
  content.gsub!(/^(\s+appendix_color:).*$/, '\1 # 付録の色（例: cyan）。空欄なら color と同じ色')
  content.gsub!(/^(\s+)targets:/, '\1# targets:')
  content.sub!(/^(\s+)# targets:/, '\1targets:')
  # metrics にも同じ名前のキーがあるので、索引の行は行末のコメントで見分ける
  content.sub!(/^(\s+exclude_chapters:\s*)\[[^\]]*\](\s*# 索引・用語集の対象から除外する章)/, '\1[]\2')
  content.gsub!(/^(\s+section_pagebreak:\s*)\S+(\s*#.*)?$/, '\1true\2')
  content.gsub!(/^(\s+chapter_pagebreak:\s*)\S+(\s*#.*)?$/, '\1recto\2')
  content.gsub!(/^(\s+toc_depth:\s*)\S+(\s*#.*)?$/, '\13\2')
  # 行末コメントごと差し替える（ルートのコメントは 5K モニタ前提の説明なので、
  # 値だけ替えると配布物で値と説明が食い違う）
  content.gsub!(/^(\s+window_bounds:\s*)(['"].+?['"])(\s*#.*)?$/,
                '\1"{0, 0, 1280, 960}"    # PDF を表示する位置とサイズ')

  File.write(book_yml, content, encoding: 'utf-8')
  puts "TMPL  config/book.yml -> テンプレート記法に置換しました"
end

# ================================================================
# 種類ごとの雛形（v2-architecture-spec.md §2.6）
# ================================================================
# scaffolds/<種類>/ の差分を lib/project_scaffold_types/<種類>/ へ写す。vs new --type <種類> は、
# 共通の雛形（上で写した lib/project_scaffold/）に、この差分を重ねる（ScaffoldTypes）。
# scaffolds/<種類>/ は、それ自体が組める本にするため、共通の部分（stylesheets/・themes/・config/ の
# 設定ファイルなど）を直下へのリンクで持つ。リンクは写さない（共通の雛形にある）。
TYPES_ROOT = File.join(ROOT, 'lib/project_scaffold_types')

# 種類ごとに配る表紙の下敷きの判型（cover-size-independence-spec.md §5）。共通の雛形は技術書の
# A4・A5・B5 を配るので、ここにはそれ以外の判型を書く
TYPE_UNDERLAY_SIZES = { 'novel' => %w[bunko b6 shinsho shiroku], 'picture_book' => %w[b5l a4l sq210] }.freeze

Dir.glob(File.join(ROOT, 'scaffolds', '*')).select { File.directory?(it) }.each do |type_root|
  type = File.basename(type_root)
  dst_root = File.join(TYPES_ROOT, type)
  FileUtils.rm_rf(dst_root)

  copied = 0
  Dir.glob('**/*', File::FNM_DOTMATCH, base: type_root).each do |relative|
    src = File.join(type_root, relative)
    # リンクと、リンクの中は写さない（共通の部分）。組んだときの生成物も写さない
    next if relative.split('/').each_index.any? { File.symlink?(File.join(type_root, *relative.split('/')[0..it])) }
    next if File.directory?(src) || relative.start_with?('.cache/') || File.basename(relative) == '.DS_Store'

    FileUtils.mkdir_p(File.dirname(File.join(dst_root, relative)))
    FileUtils.cp(src, File.join(dst_root, relative))
    copied += 1
  end

  Array(TYPE_UNDERLAY_SIZES[type]).each do |size|
    Dir.glob(File.join(ROOT, 'covers', 'templates', "*cover_#{size}.png")).each do |underlay|
      dst = File.join(dst_root, 'covers', 'templates', File.basename(underlay))
      FileUtils.mkdir_p(File.dirname(dst))
      FileUtils.cp(underlay, dst)
      copied += 1
    end
  end
  puts "COPY  scaffolds/#{type}/ -> lib/project_scaffold_types/#{type}/（#{copied} 件）"

  # book.yml は、vs new で置換する値だけを {{PLACEHOLDER}} にする（空の値も置換の対象にする。
  # vs new は副題と発行者も尋ねる）
  type_book = File.join(dst_root, 'config', 'book.yml')
  next unless File.exist?(type_book)

  content = File.read(type_book, encoding: 'utf-8')
  { 'main_title' => 'MAIN_TITLE', 'subtitle' => 'SUBTITLE', 'author' => 'AUTHOR',
    'publisher' => 'PUBLISHER', 'name' => 'PROJECT_NAME' }.each do |key, placeholder|
    content.sub!(/^(\s+#{key}:\s*)(['"].*?['"])(\s*#.*)?$/) { "#{Regexp.last_match(1)}\"{{#{placeholder}}}\"#{Regexp.last_match(3)}" }
  end
  File.write(type_book, content, encoding: 'utf-8')
  puts "TMPL  lib/project_scaffold_types/#{type}/config/book.yml -> テンプレート記法に置換しました"
end

puts "\nDone."
