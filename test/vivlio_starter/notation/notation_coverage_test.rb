# frozen_string_literal: true

# =============================================================================
# test/vivlio_starter/notation/notation_coverage_test.rb
#
# 記法網羅フィクスチャ（test/vivlio_starter/fixtures/notation/）を隔離した
# 一時プロジェクトで実ビルドし、**記法が生き残っているか**を見る。
# 仕様: markdown-notation-collision-spec.md §13
#
# なぜ VFM 単体と突き合わせるのか:
#   既存の不変条件は「壊れた痕跡を探す」形で、どう壊れるかを先に知っていないと
#   書けない。2026-08-22 に見つかった 3 件（参照リンク・タスクリスト・字下げ
#   コードブロック）はいずれも既存の条件に掛からなかった。VFM が組めたものが
#   パイプラインで消えていれば落ちる、という形にすれば、壊れ方を知らなくてよい。
#
# なぜリポジトリの contents/ を使わないのか:
#   著者の原稿を差し替えると、中断時に壊れた作業ツリーが残る。`vs new` で
#   一時プロジェクトを作り、そこへフィクスチャを置いて回す。
# =============================================================================

require "test_helper"
require "fileutils"
require "tmpdir"
require "yaml"
require "rbconfig"
require "nokogiri"
require "vivlio_starter/cli/html_contract"

class NotationCoverageTest < Minitest::Test
  REPO_ROOT   = File.expand_path("../../..", __dir__)
  FIXTURE_DIR = File.join(REPO_ROOT, "test", "vivlio_starter", "fixtures", "notation")

  # 記法ごとの検体。signal は**実ビルド後の HTML**に現れるべきしるし。
  #   :kept        … 生き残らなければ失敗
  #   :known_broken … 既知の破れ。🟡 で報告するが失敗にはしない。
  #                   **実装したらこの印を外す**（外し忘れると直ったことに気づけない）
  NOTATIONS = [
    { name: "インラインリンク",   signal: /<a\s[^>]*href="https:\/\/example\.com"/,        state: :kept },
    { name: "画像",               signal: /<img\s/,                                        state: :kept },
    { name: "表",                 signal: /<table[\s>]/,                                   state: :kept },
    { name: "引用",               signal: /<blockquote[\s>]/,                              state: :kept },
    { name: "フェンスコード",     signal: /<pre[^>]*><code/,                               state: :kept },
    { name: "箇条書き",           signal: /<ul[\s>]/,                                      state: :kept },
    { name: "番号付きリスト",     signal: /<ol[\s>]/,                                      state: :kept },
    { name: "見出し h3",          signal: /<h3[\s>]/,                                      state: :kept },
    { name: "脚注",               signal: /footnote|脚注の中身/,                           state: :kept },
    { name: "参照リンク",         signal: /<a\s[^>]*href="https:\/\/example\.com"[^>]*>(?:(?!<\/a>).)*完全形/m,
                                  state: :kept },
    { name: "タスクリスト",       signal: /task-list-item/,                                state: :kept }
  ].freeze

  class << self
    attr_reader :project_dir, :build_error

    # ビルドは 1 度だけ。7 章で 80 秒ほどかかる。
    def build_once!
      return @built if defined?(@built)

      @built = true
      @work = Dir.mktmpdir("vs-notation")
      at_exit { FileUtils.remove_entry(@work) if @work && Dir.exist?(@work) }
      @project_dir = File.join(@work, "notationbook")
      @build_error = setup_project_and_build
      @built
    end

    private

    def setup_project_and_build
      # 表記の検査に doctor は要らず、本物の --fix は開発機のツールを入れたり、Vivliostyle の
      # vs 別名を外したりする（2026-10-18 に rake test が /opt/homebrew/bin/vs を消した）
      unless run_vs(@work, "new", "notationbook", "--yes", env: { "VS_NO_DOCTOR" => "1" })
        return "vs new に失敗しました"
      end

      install_fixture
      return "vs build に失敗しました" unless run_vs(@project_dir, "build", "--no-clean")

      nil
    end

    def install_fixture
      contents = File.join(@project_dir, "contents")
      FileUtils.rm_f(Dir[File.join(contents, "*.md")])
      Dir[File.join(FIXTURE_DIR, "*.md")].each { FileUtils.cp(it, contents) }
      FileUtils.rm_f(File.join(contents, "README.md"))
      write_catalog(contents)
      install_index_dictionary
    end

    # 本書の索引辞書を入れる。コード領域に索引タグが入らないことを確かめるには、
    # フィクスチャに出てくる語（「索引」「コードブロック」など）が辞書に要る。
    # `vs new` の雛形は辞書を空で配るので（改善案.md #51）、ここで補う。
    def install_index_dictionary
      FileUtils.cp(File.join(REPO_ROOT, "config", "index_glossary_terms.yml"),
                   File.join(@project_dir, "config", "index_glossary_terms.yml"))
    end

    # フィクスチャのファイル名から catalog を起こす（番号の約束は Entry と同じ）。
    def write_catalog(contents)
      names = Dir[File.join(contents, "*.md")].map { File.basename(it, ".md") }.sort
      preface   = names.grep(/\A00-/)
      postface  = names.grep(/\A99-/)
      appendix  = names.grep(/\A9[0-8]-/)
      catalog = { "PREFACE" => preface,
                  "CHAPTERS" => names - preface - postface - appendix,
                  "APPENDICES" => appendix,
                  "POSTFACE" => postface }
      File.write(File.join(@project_dir, "config", "catalog.yml"), catalog.to_yaml)
    end

    # **リポジトリの bin/vs を直接叩く。** PATH 上の `vs` は導入済み gem を使うため、
    # 変更が反映されないまま検証してしまう（rake reinstall を要らなくする）。
    # 組んだ PDF をプレビューで開かせない（rake test のたびに notationbook_v0.1.0.pdf が開いていた）。
    def run_vs(dir, *args, env: {})
      system({ "VS_NO_PDF_PREVIEW" => "1" }.merge(env), RbConfig.ruby, "-I#{File.join(REPO_ROOT, 'lib')}", File.join(REPO_ROOT, "bin", "vs"),
             *args, chdir: dir, out: File::NULL, err: File::NULL)
    end
  end

  def setup
    self.class.build_once!
    skip("vfm が見つかりません") unless system("which vfm > /dev/null 2>&1")
    flunk(self.class.build_error) if self.class.build_error
  end

  # VFM が組めたものは、パイプラインを通っても残っていること。
  def test_notations_survive_the_pipeline
    base = vfm_baseline
    pipe = built_html

    broken = []
    NOTATIONS.each do |entry|
      assert_match entry[:signal], base,
                   "フィクスチャが「#{entry[:name]}」を含んでいません（検体を足してください）"

      if entry[:state] == :kept
        assert_match entry[:signal], pipe, "「#{entry[:name]}」がビルドで失われました"
      elsif pipe.match?(entry[:signal])
        broken << "#{entry[:name]}（#{entry[:spec]}）"
      end
    end

    return if broken.empty?

    flunk("既知の破れが直っています。NOTATIONS の :known_broken を外してください: #{broken.join(', ')}")
  end

  # 既知の破れを一覧で見せる（失敗にはしない。直ったら上のテストが落ちる）。
  def test_report_known_broken
    pipe = built_html
    still = NOTATIONS.select { it[:state] == :known_broken && !pipe.match?(it[:signal]) }
    still.each { puts "🟡 未実装のため壊れたまま: #{it[:name]}（#{it[:spec]}）" }
    assert true
  end

  # コード領域へ索引タグが注入されていないこと。
  # 字下げコードブロックは既知の破れ（§6 L-2・非対応と決めた記法）なので数から外す。
  # 目印は **ASCII のまま残る文字列**にする。和文の目印は索引タグが語の途中へ
  # 割り込んで分断され（`<dfn>字下げ</dfn>コードブロック…`）、照合できない。
  INDENTED_MARKER = 'indented = "code block"'

  def test_no_index_tags_inside_code_regions
    polluted = built_html.scan(/<pre[^>]*>[\s\S]*?<\/pre>/).select { it.include?("index-term") }
    others   = polluted.reject { it.include?(INDENTED_MARKER) }

    assert_empty others,
                 "字下げコードブロック以外のコード領域に索引タグが入りました（#{others.size} 件）"
    assert_equal 1, polluted.size - others.size,
                 "字下げコードブロックの検体が壊れています（§6 L-2 の再現に使うため、索引語を含めておくこと）"
  end

  # ---------------------------------------------------------------------------
  # 定義リスト
  #
  # VFM は定義リスト記法を知らず、`用語` と `: 説明` を 1 つの <p> にまとめて
  # 出すだけである（行は <br> で区切られる）。<dl> を組むのは後処理
  # （DefinitionListConverter）なので、**NOTATIONS の VFM 突き合わせには載せられない**
  # ——出来上がりを直接見る。
  # ---------------------------------------------------------------------------
  def test_definition_list_is_assembled_after_vfm
    refute_match(/<dl class="def-list">/, vivlio_baseline,
                 "VFM 単体で <dl> が出るなら、後処理での組み立てはもう要りません")

    assert_match(/<dl class="def-list">/, vivlio_html, "定義リストが <dl> に組まれていません")
    assert_includes vivlio_html, "<dt>用語1</dt>"
    assert_includes vivlio_html, "<dd>用語1の説明です。</dd>"
  end

  # 1 つの用語に説明を並べたときと、字下げで説明を続けたとき。
  #
  # 用語（<dt>）そのもので探さないのは、そこも索引・用語集の対象になり
  # `<dt><dfn …>Ruby</dfn></dt>` のようにタグで包まれるため（これは正しい挙動）。
  def test_definition_list_keeps_multiple_and_continued_definitions
    ruby_entry = definition_lists(vivlio_html).find { it.include?("まつもとゆきひろ") }
    refute_nil ruby_entry, "Ruby の定義リストが見つかりません（検体を足してください）"

    assert_equal 2, ruby_entry.scan("<dd>").size, "1 つの用語に対する 2 つの説明が失われました"
    assert_includes ruby_entry, "<br>動的型付けとオブジェクト指向が特徴です。",
                    "字下げした続きの行が説明に取り込まれていません"
  end

  # **定義リストの中でも、本文と同じ記法が効くこと。**
  # 2026-09-12 まで、前処理が Kramdown で <dl> を作っていたため、Kramdown が
  # 知らない記法（ルビ・索引）だけが定義リストの中で死んでいた。ビルドは成功し、
  # 紙面を見るまで気づけない壊れ方だったので、ここで番人を置く。
  def test_inline_notation_survives_inside_definition_list
    entry = definition_lists(vivlio_html).find { it.include?("<dt>記法の同居</dt>") }
    refute_nil entry, "記法の同居の検体が見つかりません（検体を足してください）"

    assert_includes entry, "<ruby>", "定義リストの中でルビが組まれていません"
    assert_match(/index-term|<dfn/, entry, "定義リストの中で索引が拾われていません")
    assert_includes entry, "<strong>", "定義リストの中で強調が効いていません"
    assert_includes entry, "<code>", "定義リストの中でインラインコードが効いていません"
  end

  # ---------------------------------------------------------------------------
  # 契約 HTML（theme-contract-spec.md §9 の S1 の (b)）
  #
  # 組んだページの HTML に出るクラスは、契約 HTML の表（HtmlContract）の「保証」か
  # 「内部」のどちらかにある。表に無いクラスが出たら、テーマが選んでよいかを決めて表に
  # 足す。見本帳を組むのはここだけなので、(a) と分けてここに置く（html_contract_test.rb）。
  # ---------------------------------------------------------------------------
  def test_built_pages_use_only_classes_in_the_html_contract
    pages = Dir[File.join(self.class.project_dir, ".cache", "vs", "build", "html", "*.html")]
    refute_empty pages, "組んだページの HTML が見つかりません"

    unknown = pages.flat_map do |path|
      doc = Nokogiri::HTML5(File.read(path, encoding: "utf-8"))
      VivlioStarter::CLI::HtmlContract.unclassified_classes(doc).map { "#{File.basename(path)}: .#{it}" }
    end

    assert_empty unknown,
                 "契約 HTML の表に無いクラスが出ました。lib/vivlio_starter/cli/html_contract.rb に分類を足してください:\n" \
                 "#{unknown.join("\n")}"
  end

  private

  def definition_lists(html) = html.scan(%r{<dl class="def-list">[\s\S]*?</dl>})

  def built_html
    @built_html ||= File.read(html_path("01-commonmark"))
  end

  def vivlio_html
    @vivlio_html ||= File.read(html_path("02-vivlio"))
  end

  def vivlio_baseline
    @vivlio_baseline ||= `vfm #{File.join(FIXTURE_DIR, '02-vivlio.md')} 2>/dev/null`
  end

  def vfm_baseline
    @vfm_baseline ||= `vfm #{File.join(FIXTURE_DIR, '01-commonmark.md')} 2>/dev/null`
  end

  def html_path(basename)
    File.join(self.class.project_dir, ".cache", "vs", "build", "html", "#{basename}.html")
  end
end
