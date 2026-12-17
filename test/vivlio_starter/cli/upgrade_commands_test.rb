# frozen_string_literal: true

# ================================================================
# Test: upgrade_commands_test.rb
# ================================================================
# テスト対象:
#   UpgradeCommands（lib/vivlio_starter/cli/upgrade.rb）
#   ScaffoldLock（lib/vivlio_starter/cli/scaffold_lock.rb）
#
# 検証内容（project-upgrade-command-spec.md §3）:
#   - §1.2 の分類（追加/更新/競合/最新）× lock あり/なし
#   - 著者データ領域（contents/・著者辞書）が計画に載らず触られない
#   - 著者辞書が無い場合は「空の辞書」を追加（雛形サンプルは配らない）
#   - 上書き前のバックアップ（スキップ分は退避されない）
#   - lock の生成・更新（適用分だけハッシュが進む・スキップ分は旧ハッシュのまま）
#   - --dry-run はファイルシステムに一切書き込まない（lock 含む）
#
# 3-way マージ（upgrade-three-way-merge-spec.md §8）:
#   - 別の場所を変えた競合は質問されず合流する／同じ場所なら従来どおり尋ねる
#   - 祖先の調達 2 経路（旧版 gem・保存基準）とその不在・git 不在のフォールバック
#   - 保存基準は lock と歩調を合わせる（スキップした競合の祖先を進めない）
#
# 三段オーケストレーション（upgrade-unification-spec.md）:
#   - 自己更新: 新版なし/dry-run/非対話/更新失敗 の各分岐（exec は relaunch! を検知）
#   - プロジェクト外では雛形追従だけをスキップし、ツール更新は実行される
#   - 終了コードは各フェーズの悪い方（max）
#
# テーマと custom.css（theme-contract-spec.md §7.3・css-layer-restructure-spec.md §7.2。S6-9）:
#   - lock に記録のあるテーマだけを更新し、著者のテーマは触らない・使うテーマだけを足す
#   - 著者のテーマの契約の版が合わなければ 🟡
#   - 雛形から無くなったテーマのファイルは、変えていなければ退避して削除・変えていれば残して最後に 🟡（S6-10）
#   - custom.css の 1.x の変数の名前は、行を全部見せて尋ね、いいえなら何も変えない
#
# 1.x の配置からの移行（v2-migration-plan.md §5.2・§5.3。S11a）:
#   - 変えていない 1.x の CSS・画像は削除し、変えた CSS は stylesheets/_v1/ へ移す・著者の画像は残す
#   - --yes でも尋ね、いいえなら何も変えない・Git の作業ツリーが汚れていれば止める
#   - 1.x の gem が残っていれば差分のコマンドを示す・原稿の `]{.` を示す
#
# テスト環境:
#   - Dir.mktmpdir にミニ雛形とプロジェクトを組み、scaffold_source を DI で差し替え
#   - ネットワーク・外部コマンドは tool_deps（Deps）を DI で差し替えて遮断
# ================================================================

require 'test_helper'
require 'rbconfig'
require 'tmpdir'
require 'fileutils'
require 'stringio'
require 'open3'
require 'samovar'
require 'vivlio_starter/cli/samovar'

module VivlioStarter
  module CLI
    # UpgradeCommands の統合テスト
    class UpgradeCommandsTest < Minitest::Test
      FakeCmd = Data.define(:options)

      OLD_CSS = "body { color: black; }\n"
      NEW_CSS = "body { color: navy; }\n"
      CUSTOM_CSS = "body { color: hotpink; }\n"

      # --- §1.2 分類（lock あり）: 追加/更新/競合/最新が正しく提示される ---
      def test_should_classify_files_with_lock_using_three_way_comparison
        within_project do |scaffold|
          # 追加: 雛形にだけある新規ファイル
          write(scaffold, 'stylesheets/new.css', NEW_CSS)
          # 更新: 雛形が改良・プロジェクトは展開時のまま
          write(scaffold, 'stylesheets/improved.css', NEW_CSS)
          write('.', 'stylesheets/improved.css', OLD_CSS)
          # 競合: 雛形も著者も変更
          write(scaffold, 'stylesheets/custom.css', NEW_CSS)
          write('.', 'stylesheets/custom.css', CUSTOM_CSS)
          # 最新: 雛形が変わっていない
          write(scaffold, 'stylesheets/same.css', OLD_CSS)
          write('.', 'stylesheets/same.css', OLD_CSS)
          # 著者データ領域: 雛形側が変わっても、計画に載せない
          write(scaffold, 'contents/10-sample.md', "# 新しいサンプル\n")
          write('.', 'contents/10-sample.md', "# 著者の原稿\n")
          write_lock(scaffold_overrides: {
                       'stylesheets/improved.css' => OLD_CSS,
                       'stylesheets/custom.css' => OLD_CSS,
                       'contents/10-sample.md' => "# 旧サンプル\n"
                     })

          out, = capture_io { run_upgrade(scaffold, dry_run: true) }

          assert_match(/追加\s+stylesheets\/new\.css/, out)
          assert_match(/更新\s+stylesheets\/improved\.css/, out)
          assert_match(/競合\s+stylesheets\/custom\.css/, out)
          refute_includes out, 'contents/10-sample.md'
          refute_match(/stylesheets\/same\.css/, out, '最新のファイルは計画に載らないべき')
        end
      end

      # --- §1.2 分類（lock なし）: 一致は最新扱い・不一致はすべて競合 ---
      def test_should_treat_all_diffs_as_conflicts_when_lock_is_missing
        within_project do |scaffold|
          write(scaffold, 'stylesheets/changed.css', NEW_CSS)
          write('.', 'stylesheets/changed.css', OLD_CSS)
          write(scaffold, 'stylesheets/same.css', OLD_CSS)
          write('.', 'stylesheets/same.css', OLD_CSS)
          write(scaffold, 'stylesheets/new.css', NEW_CSS)

          out, = capture_io { run_upgrade(scaffold, dry_run: true) }

          assert_match(/scaffold\.lock が見つかりません/, out)
          assert_match(/競合\s+stylesheets\/changed\.css/, out)
          assert_match(/追加\s+stylesheets\/new\.css/, out)
          refute_match(/stylesheets\/same\.css/, out)
        end
      end

      # --- 適用: 追加＋更新はバックアップの上で適用され、lock のハッシュが進む ---
      def test_should_apply_add_and_update_with_backup_and_lock_progress
        within_project do |scaffold|
          write(scaffold, 'stylesheets/new.css', NEW_CSS)
          write(scaffold, 'stylesheets/improved.css', NEW_CSS)
          write('.', 'stylesheets/improved.css', OLD_CSS)
          write_lock(scaffold_overrides: { 'stylesheets/improved.css' => OLD_CSS })

          capture_io { run_upgrade(scaffold, yes: true) }

          assert_equal NEW_CSS, File.read('stylesheets/new.css'), '追加ファイルがコピーされるべき'
          assert_equal NEW_CSS, File.read('stylesheets/improved.css'), '未カスタムの更新は自動適用されるべき'

          backups = Dir.glob('.vs-backup/upgrade/*/stylesheets/improved.css')
          assert_equal 1, backups.size, '上書き前の現物が退避されるべき'
          assert_equal OLD_CSS, File.read(backups.first)

          lock = ScaffoldLock.read('.')
          assert_equal digest(NEW_CSS), lock[:files]['stylesheets/improved.css'], '適用分の lock ハッシュが進むべき'
        end
      end

      # --- 以前の版の退避（.cache/vs/upgrade-backup/）は .vs-backup/upgrade/ へ移す ---
      # キャッシュの下に残すと、次の vs clean で消える。雛形が最新でも移す
      def test_should_move_legacy_backups_out_of_the_cache
        within_project do |scaffold|
          write_lock
          write('.cache/vs/upgrade-backup/20261001-100000', 'config/book.yml', "book: {}\n")
          write('.cache/vs/upgrade-backup/20261002-100000', 'stylesheets/custom.css', OLD_CSS)

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          assert_equal "book: {}\n", File.read('.vs-backup/upgrade/20261001-100000/config/book.yml')
          assert_equal OLD_CSS, File.read('.vs-backup/upgrade/20261002-100000/stylesheets/custom.css')
          refute Dir.exist?('.cache/vs/upgrade-backup'), '移した後の古い置き場は残さないべき'
          assert_includes out, '✅ 以前の退避 2 件を .vs-backup/upgrade/ へ移しました'
        end
      end

      # 同じ日時のフォルダが移し先にもあれば、移し先に無いファイルだけを足す（移し先の中身を残す）
      def test_should_merge_a_legacy_backup_into_the_same_timestamp
        within_project do |scaffold|
          write_lock
          write('.vs-backup/upgrade/20261001-100000', 'config/book.yml', "book: { first: true }\n")
          write('.cache/vs/upgrade-backup/20261001-100000', 'config/book.yml', "book: {}\n")
          write('.cache/vs/upgrade-backup/20261001-100000', 'stylesheets/custom.css', OLD_CSS)

          capture_io { run_upgrade(scaffold, yes: true) }

          assert_equal "book: { first: true }\n", File.read('.vs-backup/upgrade/20261001-100000/config/book.yml')
          assert_equal OLD_CSS, File.read('.vs-backup/upgrade/20261001-100000/stylesheets/custom.css')
          refute Dir.exist?('.cache/vs/upgrade-backup')
        end
      end

      # --dry-run は移すことを示すだけで、ファイルを動かさない
      def test_should_not_move_legacy_backups_on_dry_run
        within_project do |scaffold|
          write_lock
          write('.cache/vs/upgrade-backup/20261001-100000', 'config/book.yml', "book: {}\n")

          out, = capture_io { run_upgrade(scaffold, dry_run: true) }

          assert File.exist?('.cache/vs/upgrade-backup/20261001-100000/config/book.yml')
          refute Dir.exist?('.vs-backup')
          assert_includes out, '📣 以前の退避 1 件を .vs-backup/upgrade/ へ移します。--dry-run のため移しません。'
        end
      end

      # --- Acrobat で字が抜ける字の組を抱いた作り置きの図を消す（改善案 #227） ---
      # 置くのは、技術書典の審査で否承認になった本のキャッシュにあった SVG そのもの
      STALE_MATH_SVG = File.expand_path('../fixtures/maxp/stale-math-6649a79a.svg', __dir__)

      def test_should_remove_cached_figures_with_a_broken_subset
        within_project do |scaffold|
          write_lock
          write('.cache/vs/math', '6649a79a47f2ded7.svg', File.read(STALE_MATH_SVG))
          write('.cache/vs/math', 'plain.svg', '<svg xmlns="http://www.w3.org/2000/svg"/>')

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          refute File.exist?('.cache/vs/math/6649a79a47f2ded7.svg')
          assert File.exist?('.cache/vs/math/plain.svg'), '書体を抱かない図は残す'
          assert_includes out, '✅ Acrobat で字が抜ける書体を抱いた作り置きの図 1 個を消しました。次の vs build で作り直します'
        end
      end

      def test_should_not_remove_cached_figures_on_dry_run
        within_project do |scaffold|
          write_lock
          write('.cache/vs/math', '6649a79a47f2ded7.svg', File.read(STALE_MATH_SVG))

          out, = capture_io { run_upgrade(scaffold, dry_run: true) }

          assert File.exist?('.cache/vs/math/6649a79a47f2ded7.svg')
          assert_includes out, '📣 Acrobat で字が抜ける書体を抱いた作り置きの図 1 個を消します。--dry-run のため消しません。'
        end
      end

      # --- 競合: n でスキップ → 現物は無傷・退避されず・lock は旧ハッシュのまま ---
      def test_should_skip_conflict_and_keep_old_lock_hash_when_user_declines
        within_project do |scaffold|
          write(scaffold, 'stylesheets/custom.css', NEW_CSS)
          write('.', 'stylesheets/custom.css', CUSTOM_CSS)
          write_lock(scaffold_overrides: { 'stylesheets/custom.css' => OLD_CSS })

          with_stdin("n\n") { capture_io { run_upgrade(scaffold) } }

          assert_equal CUSTOM_CSS, File.read('stylesheets/custom.css'), 'スキップした競合は無傷であるべき'
          assert_empty Dir.glob('.vs-backup/upgrade/**/*.css'), 'スキップ分は退避されないべき'
          lock = ScaffoldLock.read('.')
          assert_equal digest(OLD_CSS), lock[:files]['stylesheets/custom.css'], 'スキップ分の lock は旧ハッシュのままであるべき（次回また競合になる）'
        end
      end

      # --- 競合: diff にどちらが自分のファイルか示す凡例が出る ---

      # `-` / `+` だけでは「gem 側が ○○ でプロジェクト側が ××」が読み取れない。
      # 記号の意味と「適用するとどうなるか」を毎回添える（2026-08-12 の実測より）
      def test_should_show_which_side_is_mine_in_conflict_diff
        within_project do |scaffold|
          write(scaffold, 'stylesheets/custom.css', NEW_CSS)
          write('.', 'stylesheets/custom.css', CUSTOM_CSS)
          write_lock(scaffold_overrides: { 'stylesheets/custom.css' => OLD_CSS })

          out, = with_stdin("n\n") { capture_io { run_upgrade(scaffold) } }

          assert_includes out, '著者の今のファイル'
          assert_includes out, '新しい雛形'
          assert_includes out, '適用すると + の側になります'
        end
      end

      # --- 競合: y で適用 → バックアップの上で雛形版に置き換わる ---
      def test_should_apply_conflict_with_backup_when_user_confirms
        within_project do |scaffold|
          write(scaffold, 'stylesheets/custom.css', NEW_CSS)
          write('.', 'stylesheets/custom.css', CUSTOM_CSS)
          write_lock(scaffold_overrides: { 'stylesheets/custom.css' => OLD_CSS })

          out, = with_stdin("y\n") { capture_io { run_upgrade(scaffold) } }

          assert_match(/競合 stylesheets\/custom\.css/, out)
          assert_match(/-body \{ color: hotpink; \}/, out, '現物側の行が - で表示されるべき')
          assert_match(/\+body \{ color: navy; \}/, out, '雛形側の行が + で表示されるべき')
          assert_equal NEW_CSS, File.read('stylesheets/custom.css')

          backups = Dir.glob('.vs-backup/upgrade/*/stylesheets/custom.css')
          assert_equal CUSTOM_CSS, File.read(backups.first), '上書き前の著者版が退避されるべき'
        end
      end

      # --- 著者データ領域: 雛形と差分があっても計画に載らず、絶対に触られない ---
      def test_should_never_touch_author_data_areas
        within_project do |scaffold|
          write(scaffold, 'contents/10-sample.md', "# 新サンプル\n")
          write('.', 'contents/10-sample.md', "# 著者の原稿\n")
          write(scaffold, 'config/index_glossary_terms.yml', "terms:\n- term: sample\n")
          write('.', 'config/index_glossary_terms.yml', "terms:\n- term: 著者の用語\n")
          write(scaffold, 'videos/23-figures/haruka-mirai.mp4', "見本の動画\n")
          write('.', 'videos/23-figures/haruka-mirai.mp4', "著者が差し替えた動画\n")
          write_lock

          capture_io { run_upgrade(scaffold, yes: true) }

          assert_equal "# 著者の原稿\n", File.read('contents/10-sample.md')
          assert_includes File.read('config/index_glossary_terms.yml'), '著者の用語', '著者辞書は上書きされてはならない'
          assert_equal "著者が差し替えた動画\n", File.read('videos/23-figures/haruka-mirai.mp4'), '動画は画像と同じく著者のデータ'
          assert_empty Dir.glob('.vs-backup/upgrade/**/*'), '著者データは退避（＝上書き）対象にならないべき'
        end
      end

      # --- 同梱素材: 表紙のテンプレート・雛形・扉絵・テーマ色は更新し、新しいファイルも届ける ---
      def test_should_deliver_bundled_assets_to_existing_projects
        within_project do |scaffold|
          write('.', 'covers/bundled/frontcover.svg', "<svg>旧</svg>\n")
          write('.', 'stylesheets/theme.css', ":root { --accent-red: #c00; }\n")
          write('.', 'covers/frontcover_master.png', "著者の表紙\n")
          write_lock

          write(scaffold, 'covers/bundled/frontcover.svg', "<svg>新</svg>\n")
          write(scaffold, 'covers/bundled/floral.svg', "<svg>新しい表紙</svg>\n")
          write(scaffold, 'covers/templates/frontcover_b5.png', "雛形\n")
          write(scaffold, 'stylesheets/images/bundled/nadeshiko.webp', "新しい扉絵\n")
          write(scaffold, 'stylesheets/theme.css', ":root { --accent-red: #c00; --accent-wine: #722; }\n")
          write(scaffold, 'covers/frontcover_master.png', "雛形の見本\n")

          capture_io { run_upgrade(scaffold, yes: true) }

          assert_equal "<svg>新</svg>\n", File.read('covers/bundled/frontcover.svg')
          assert_equal "<svg>新しい表紙</svg>\n", File.read('covers/bundled/floral.svg')
          assert_equal "雛形\n", File.read('covers/templates/frontcover_b5.png')
          assert_equal "新しい扉絵\n", File.read('stylesheets/images/bundled/nadeshiko.webp')
          assert_includes File.read('stylesheets/theme.css'), '--accent-wine'
          assert_equal "著者の表紙\n", File.read('covers/frontcover_master.png'), 'covers/ 直下は著者のもの'
        end
      end

      # --- 同梱素材は、中身が lock と違っても尋ねずに置き換え、手元の版は退避する（改善案 #150） ---
      # 見本は covers/ の直下へ写して直す決まり（43 章）。書体の注記 MODIFICATION-NOTICE.md を
      # 開発中に直接写した本で「どうしますか」と尋ねたが、著者には答えようがなかった
      def test_should_replace_differing_bundled_assets_without_asking
        within_project do |scaffold|
          write('.', 'covers/bundled/frontcover.svg', "<svg>手元の版</svg>\n")
          write('.', 'stylesheets/fonts/Keyboard_font/MODIFICATION-NOTICE.md', "開発中の注記\n")
          write_lock(scaffold_overrides: { 'covers/bundled/frontcover.svg' => "<svg>旧</svg>\n",
                                           'stylesheets/fonts/Keyboard_font/MODIFICATION-NOTICE.md' => "旧の注記\n" })
          write(scaffold, 'covers/bundled/frontcover.svg', "<svg>新</svg>\n")
          write(scaffold, 'stylesheets/fonts/Keyboard_font/MODIFICATION-NOTICE.md', "新の注記\n")

          out, = with_stdin("y\n") { capture_io { run_upgrade(scaffold) } }

          assert_match(%r{更新\s+covers/bundled/frontcover\.svg\s+（同梱物 → 手元の版を退避）}, out)
          refute_match(/競合/, out)
          assert_equal "<svg>新</svg>\n", File.read('covers/bundled/frontcover.svg')
          assert_equal "新の注記\n", File.read('stylesheets/fonts/Keyboard_font/MODIFICATION-NOTICE.md')
          backups = Dir.glob('.vs-backup/upgrade/*/covers/bundled/frontcover.svg')
          assert_equal ["<svg>手元の版</svg>\n"], backups.map { File.read(it) }, '手元の版は退避に残る'
        end
      end

      # --- 雛形から外したファイルは、配った版のままなら整理で消し、手を加えてあれば残す（改善案 #149） ---
      def test_should_remove_retired_scaffold_files_only_when_untouched
        retired = ScaffoldLock::RETIRED_FILES.keys
        within_project do |scaffold|
          stub_const_digests(retired.first => "雛形が配った版\n", retired.last => "雛形が配った版 2\n") do
            write('.', retired.first, "雛形が配った版\n")
            write('.', retired.last, "著者が足した語\n")
            write_lock

            out, = with_stdin("y\n") { capture_io { run_upgrade(scaffold) } }

            assert_match(/整理\s+#{Regexp.escape(retired.first)}/, out)
            assert_includes out, '雛形から外したので削除します'
            refute_path_exists retired.first
            assert_equal ["雛形が配った版\n"], Dir.glob(".vs-backup/upgrade/*/#{retired.first}").map { File.read(it) }
            assert_path_exists retired.last, '手を加えたものは残す'
            assert_includes out, '手を加えてあるので残します'
          end
        end
      end

      # --- 著者辞書が無い場合: 雛形サンプルではなく「空の辞書」を追加する ---
      def test_should_add_empty_dictionary_when_author_dictionary_is_missing
        within_project do |scaffold|
          write(scaffold, 'config/index_glossary_terms.yml', "terms:\n- term: 開発リポジトリの用語\n")
          write(scaffold, 'config/spellcheck_user_dictionary.yml', %(- "vivliostyle"\n- "kindle"\n))
          write_lock

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          assert_match(/追加\s+config\/index_glossary_terms\.yml.*空の辞書/, out)
          terms = YAML.safe_load_file('config/index_glossary_terms.yml')
          assert_equal [], terms['terms'], '空の辞書が用意されるべき（雛形サンプルは配らない）'
          refute_includes File.read('config/spellcheck_user_dictionary.yml'), 'vivliostyle',
                          'スペルチェックのユーザー辞書も空で用意されるべき'
        end
      end

      # --- 旧名のユーザー辞書（spellcheck_allowlist.yml）は、登録した語ごと新しい名前へ移す ---
      # 雛形の空の辞書を新しい名前で足すだけだと、著者が登録した語が読まれなくなる。
      # 名前を変えたことは、--log を付けなくても最後に報告する。
      def test_should_move_old_spellcheck_allowlist_to_user_dictionary
        within_project do |scaffold|
          write(scaffold, 'config/spellcheck_user_dictionary.yml', %(- "vivliostyle"\n))
          write('.', 'config/spellcheck_allowlist.yml', %(- "htmx"\n))
          write_lock

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          refute File.exist?('config/spellcheck_allowlist.yml'), '旧名のファイルは残さない'
          assert_equal %(- "htmx"\n), File.read('config/spellcheck_user_dictionary.yml'),
                       '著者が登録した語を引き継ぎ、雛形の語で上書きしない'
          assert_match(/✅ 設定ファイルの名前を変えました（中身はそのままです）/, out)
          assert_match(%r{config/spellcheck_allowlist\.yml → config/spellcheck_user_dictionary\.yml}, out)
        end
      end

      # 改名も著者のファイルを変えるので、計画の表に載せ、確認で「いいえ」なら名前を変えない
      def test_should_not_rename_when_the_author_declines
        within_project do |scaffold|
          write(scaffold, 'config/spellcheck_user_dictionary.yml', %(- "vivliostyle"\n))
          write('.', 'config/spellcheck_allowlist.yml', %(- "htmx"\n))
          write_lock

          out, = with_stdin("n\n") { capture_io { run_upgrade(scaffold) } }

          assert_match(%r{改名   config/spellcheck_allowlist\.yml\n\s+→ config/spellcheck_user_dictionary\.yml（中身はそのままです）}, out)
          assert_match(/適用しますか？ 追加 0 件・更新 0 件・改名 1 件/, out)
          assert File.exist?('config/spellcheck_allowlist.yml'), '断ったら名前を変えない'
          refute File.exist?('config/spellcheck_user_dictionary.yml'), '空の辞書も足さない'
          refute_match(/名前を変えました/, out)
        end
      end

      # 改名したファイルを指す設定も、確認の後で書き換える（書き換える前の中身は退避する）
      def test_should_rewrite_references_to_renamed_file_after_confirmation
        within_project do |scaffold|
          write('.', 'config/textlint_prh.yml', "rules: []\n")
          write('.', 'config/.textlintrc.yml', "rules:\n  prh:\n    rulePaths:\n      - ./textlint_prh.yml\n")
          write_lock

          out, = with_stdin("y\n") { capture_io { run_upgrade(scaffold) } }

          assert_match(%r{config/\.textlintrc\.yml\n\s+中で指している \./textlint_prh\.yml を \./textlint_rewrite\.yml に書き換えます}, out)
          assert File.exist?('config/textlint_rewrite.yml')
          assert_includes File.read('config/.textlintrc.yml'), './textlint_rewrite.yml'
          backups = Dir.glob('.vs-backup/upgrade/*/config/.textlintrc.yml', File::FNM_DOTMATCH)
          assert_equal 1, backups.size, '書き換える前の .textlintrc.yml を退避する'
          assert_includes File.read(backups.first), './textlint_prh.yml'
        end
      end

      def test_should_show_planned_renames_on_dry_run_without_moving
        within_project do |scaffold|
          write(scaffold, 'config/spellcheck_user_dictionary.yml', %(- "vivliostyle"\n))
          write('.', 'config/spellcheck_allowlist.yml', %(- "htmx"\n))
          write_lock

          out, = capture_io { run_upgrade(scaffold, dry_run: true) }

          assert File.exist?('config/spellcheck_allowlist.yml'), '--dry-run では名前を変えない'
          assert_match(%r{改名   config/spellcheck_allowlist\.yml}, out)
          assert_match(/・改名 1 件）/, out)
          refute_match(/追加\s+config\/spellcheck_user_dictionary\.yml/, out, '改名で用意される辞書を、空の辞書として足す計画にしない')
        end
      end

      # --- README.md は著者のファイル: 雛形の README が改まっても、追加も上書きもしない ---
      def test_should_leave_author_readme_untouched
        within_project do |scaffold|
          write('.', 'README.md', "# わたしの本\n執筆の計画\n")
          write_lock(scaffold_overrides: { 'README.md' => "# 旧い雛形\n" })
          write(scaffold, 'README.md', "# 新しい雛形\n")

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          refute_match(/README\.md/, out, '計画に載せない')
          assert_equal "# わたしの本\n執筆の計画\n", File.read('README.md')
        end
      end

      def test_should_not_add_readme_the_author_does_not_have
        within_project do |scaffold|
          write(scaffold, 'README.md', "# 雛形\n")
          write_lock

          capture_io { run_upgrade(scaffold, yes: true) }

          refute File.exist?('README.md'), '著者が置いていない README を足さない'
        end
      end

      # --- --dry-run: lock 含めファイルシステムに一切書き込まない ---
      def test_should_write_nothing_on_dry_run
        within_project do |scaffold|
          write(scaffold, 'stylesheets/new.css', NEW_CSS)
          write(scaffold, 'stylesheets/improved.css', NEW_CSS)
          write('.', 'stylesheets/improved.css', OLD_CSS)

          before = Dir.glob('**/*', File::FNM_DOTMATCH).sort
          capture_io { run_upgrade(scaffold, dry_run: true) }

          assert_equal before, Dir.glob('**/*', File::FNM_DOTMATCH).sort, 'dry-run で新規ファイルが増えてはならない'
          refute File.exist?('config/scaffold.lock'), 'dry-run で lock を書いてはならない'
          assert_equal OLD_CSS, File.read('stylesheets/improved.css')
        end
      end

      # --- lock なしで全ファイル一致: lock を記録して「最新」扱いになる ---
      def test_should_record_lock_for_legacy_project_when_everything_matches
        within_project do |scaffold|
          write(scaffold, 'stylesheets/same.css', OLD_CSS)
          write('.', 'stylesheets/same.css', OLD_CSS)

          out, = capture_io { run_upgrade(scaffold) }

          assert_match(/最新/, out)
          lock = ScaffoldLock.read('.')
          refute_nil lock, '旧プロジェクトでも一致確認後に lock が記録されるべき'
          assert_equal digest(OLD_CSS), lock[:files]['stylesheets/same.css']
        end
      end

      # ==============================================================
      # 雛形の更新の知らせ（scaffold-update-notice-spec.md）
      # ==============================================================

      def test_should_record_the_book_keys_of_the_scaffold_in_the_lock
        within_project do |scaffold|
          capture_io { run_upgrade(scaffold) }

          assert_equal %w[book book.main_title], ScaffoldLock.read('.')[:book_keys]
        end
      end

      def test_should_remember_a_declined_conflict_with_the_digest_of_the_scaffold
        within_project do |scaffold|
          write(scaffold, 'stylesheets/custom.css', NEW_CSS)
          write('.', 'stylesheets/custom.css', CUSTOM_CSS)
          write_lock(scaffold_overrides: { 'stylesheets/custom.css' => OLD_CSS })

          with_stdin("n\n") { capture_io { run_upgrade(scaffold) } }

          lock = ScaffoldLock.read('.')
          assert_equal digest(NEW_CSS), lock[:declined]['stylesheets/custom.css']
          assert_equal digest(OLD_CSS), lock[:files]['stylesheets/custom.css'], '次回また尋ねるため lock は進めない'
        end
      end

      def test_should_forget_a_declined_conflict_once_the_author_accepts_it
        within_project do |scaffold|
          write(scaffold, 'stylesheets/custom.css', NEW_CSS)
          write('.', 'stylesheets/custom.css', CUSTOM_CSS)
          write_lock(scaffold_overrides: { 'stylesheets/custom.css' => OLD_CSS })

          with_stdin("n\n") { capture_io { run_upgrade(scaffold) } }
          with_stdin("y\n") { capture_io { run_upgrade(scaffold) } }

          assert_empty ScaffoldLock.read('.')[:declined]
        end
      end

      def test_should_add_new_book_keys_and_report_them_after_the_tool_updates
        within_project do |scaffold|
          write(scaffold, 'config/book.yml', "book:\n  main_title: \"{{MAIN_TITLE}}\"\n  cover: master # 表紙\n")
          ScaffoldLock.write('.', version: '0.9.0', files: {}, book_keys: %w[book book.main_title])

          out, = capture_io { run_upgrade(scaffold, yes: true, tool_output: '外部ツールの更新の表示') }

          assert_equal "book:\n  main_title: \"わたしの本\"\n  cover: master # 表紙\n", File.read('config/book.yml')
          assert_includes out, 'book.yml に新しい設定を 1 つ追加しました'
          assert_includes out, 'book.cover'
          assert_operator out.index('外部ツールの更新の表示'), :<, out.index('book.yml に新しい設定'),
                          'ツールの更新で流れないよう、いちばん最後に出す'

          again, = capture_io { run_upgrade(scaffold, yes: true) }

          refute_includes again, 'book.yml に新しい設定', '足すのは 1 回だけ'
        end
      end

      # 著者が消したキーは lock に載っているので、戻さない
      def test_should_not_bring_back_a_key_the_author_removed
        within_project do |scaffold|
          write(scaffold, 'config/book.yml', "book:\n  main_title: \"{{MAIN_TITLE}}\"\n  cover: master # 表紙\n")
          ScaffoldLock.write('.', version: '0.9.0', files: {}, book_keys: %w[book book.main_title book.cover])

          capture_io { run_upgrade(scaffold) }

          refute_includes File.read('config/book.yml'), 'cover'
        end
      end

      def test_should_keep_the_original_book_yml_in_the_backup
        within_project do |scaffold|
          write(scaffold, 'config/book.yml', "book:\n  main_title: \"{{MAIN_TITLE}}\"\n  cover: master # 表紙\n")
          ScaffoldLock.write('.', version: '0.9.0', files: {}, book_keys: %w[book book.main_title])
          original = File.read('config/book.yml')

          capture_io { run_upgrade(scaffold, yes: true) }

          backups = Dir.glob('.vs-backup/upgrade/*/config/book.yml')
          assert_equal [original], backups.map { File.read(it) }
        end
      end

      # 廃止キーの整理と差し込みが同じ秒に走っても、退避には整理の前の中身が残る
      def test_should_keep_the_first_backup_when_two_phases_rewrite_book_yml
        within_project do |scaffold|
          write(scaffold, 'config/book.yml', "book:\n  main_title: \"{{MAIN_TITLE}}\"\n  cover: master # 表紙\n")
          write('.', 'config/book.yml', "book:\n  main_title: \"本\"\nmetrics:\n  clause_length: 1\n")
          ScaffoldLock.write('.', version: '0.9.0', files: {}, book_keys: %w[book book.main_title])

          capture_io { run_upgrade(scaffold, yes: true) }

          assert_equal "book:\n  main_title: \"本\"\n  cover: master # 表紙\n", File.read('config/book.yml')
          assert(Dir.glob('.vs-backup/upgrade/*/config/book.yml').any? { File.read(it).include?('clause_length') })
        end
      end

      def test_should_show_new_book_keys_in_a_dry_run_without_writing
        within_project do |scaffold|
          write(scaffold, 'config/book.yml', "book:\n  main_title: \"{{MAIN_TITLE}}\"\n  cover: master # 表紙\n")
          ScaffoldLock.write('.', version: '0.9.0', files: {}, book_keys: %w[book book.main_title])
          original = File.read('config/book.yml')

          out, = capture_io { run_upgrade(scaffold, dry_run: true) }

          assert_includes out, 'cover: master # 表紙'
          assert_equal original, File.read('config/book.yml')
          assert_equal %w[book book.main_title], ScaffoldLock.read('.')[:book_keys]
        end
      end

      # 差し込めない書き方の本では、書き換えずに行を案内する
      def test_should_leave_a_book_it_cannot_rewrite_and_print_the_lines
        within_project do |scaffold|
          write(scaffold, 'config/book.yml', "book:\n  main_title: \"{{MAIN_TITLE}}\"\n  cover: master # 表紙\n")
          write('.', 'config/book.yml', "book: { main_title: 本 }\n")
          ScaffoldLock.write('.', version: '0.9.0', files: {}, book_keys: %w[book book.main_title])

          out, = capture_io { run_upgrade(scaffold) }

          assert_equal "book: { main_title: 本 }\n", File.read('config/book.yml')
          assert_includes out, 'book.yml へ自動で追加できなかった設定が 1 つあります'
          assert_includes out, 'cover: master # 表紙'
        end
      end

      # ==============================================================
      # 三段オーケストレーション（本体更新 → 雛形追従 → ツール更新）
      # ==============================================================

      GEM_LATEST_URL = format(DoctorCommands::ToolUpgrader::RUBYGEMS_LATEST_URL, 'vivlio-starter')

      # 起動の入口で止まらないこと（処理を直接呼ぶ下のテストでは確かめられない）
      def test_should_start_outside_a_project_from_the_command_line
        repo = File.expand_path('../../..', __dir__)
        Dir.mktmpdir do |dir|
          out, status = Open3.capture2e(RbConfig.ruby, '-I', "#{repo}/lib", "#{repo}/bin/vs", 'upgrade', '--help', chdir: dir)

          assert_predicate status, :success?, out
          assert_includes out, '--dry-run'
          refute_includes out, '必須設定ファイルが見つかりません'
        end
      end

      # 省くのは本の外だけ。本の中で book.yml が壊れていたら、入口の案内で止める
      def test_should_need_the_project_check_only_inside_a_book
        Dir.mktmpdir do |dir|
          Dir.chdir(dir) do
            assert_predicate SamovarCommands::UpgradeCommand.new([]), :projectless?

            write('.', 'config/book.yml', "book: [\n")

            refute_predicate SamovarCommands::UpgradeCommand.new([]), :projectless?
          end
        end
      end

      # --- プロジェクト外: 雛形追従だけスキップされ、ツール更新は実行される ---
      def test_should_skip_scaffold_sync_outside_project_but_still_run_tool_upgrade
        Dir.mktmpdir do |dir|
          Dir.chdir(dir) do
            UpgradeCommands.tool_deps = stub_tool_deps
            tools_called = false
            out, = capture_io do
              DoctorCommands::ToolUpgrader.stub(:run!, lambda { |*|
                tools_called = true
                0
              }) do
                UpgradeCommands.run_from_command(FakeCmd.new(options: { dry_run: false, yes: true }))
              end
            end

            assert_match(/プロジェクト外のため、雛形の追従はスキップ/, out)
            assert tools_called, 'プロジェクト外でもツール更新フェーズは実行されるべき'
            refute File.exist?('config/scaffold.lock'), 'プロジェクト外で lock を書いてはならない'
          end
        ensure
          UpgradeCommands.tool_deps = nil
        end
      end

      # --- gem 自身のリポジトリ: book.yml があっても雛形追従はしない（Gemfile・README が競合として上書きされうる）---
      def test_should_skip_scaffold_sync_in_the_gem_repository
        within_project do |scaffold|
          write(scaffold, 'Gemfile', "gem 'vivlio-starter'\n")
          write(scaffold, 'sources/quickstart.pdf', "%PDF\n")
          File.write('vivlio-starter.gemspec', "# gemspec\n")
          File.write('Gemfile', "gemspec\n")

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          assert_match(/開発リポジトリのため、雛形の追従はスキップ/, out)
          assert_equal "gemspec\n", File.read('Gemfile'), 'gem 開発用の Gemfile に触れない'
          refute File.exist?('sources/quickstart.pdf'), '雛形の新しいファイルも足さない'
          refute File.exist?('config/scaffold.lock'), 'lock を書かない'
        end
      end

      # --- 最後のまとめの行: 全部の段が終わった後に、雛形と外部ツールの結果を 1 行で出す ---
      # 改名の報告などで終わると、まだ続きがあるように見えて、終わったと分からなかった
      def test_should_end_with_a_completion_line_after_every_phase
        within_project do |scaffold|
          write(scaffold, 'stylesheets/new.css', "a {}\n")
          UpgradeCommands.scaffold_source = scaffold
          tools = lambda do |*, report: nil, **|
            report&.call('すべて最新')
            0
          end
          out, = capture_io do
            DoctorCommands::ToolUpgrader.stub(:run!, tools) do
              UpgradeCommands.run_from_command(FakeCmd.new(options: { dry_run: false, yes: true, skip_self_update: true }))
            end
          end

          assert_match(/雛形を更新しました: 追加 1・更新 0・スキップ 0/, out)
          assert_equal '✅ vs upgrade が完了しました（雛形: 追加 1・更新 0／外部ツール: すべて最新）', out.lines.last.chomp
        ensure
          UpgradeCommands.scaffold_source = nil
        end
      end

      # 失敗した段があれば、完了とは言わず、上の報告を確かめるよう促す
      def test_should_end_with_a_warning_line_when_a_phase_failed
        within_project do |scaffold|
          UpgradeCommands.scaffold_source = scaffold
          out, = capture_io do
            DoctorCommands::ToolUpgrader.stub(:run!, 1) do
              UpgradeCommands.run_from_command(FakeCmd.new(options: { dry_run: false, yes: true, skip_self_update: true }))
            end
          end

          assert_match(/\A❗ vs upgrade が終わりました。上の 🔴・🟡 を確かめてください（雛形: 最新）\z/, out.lines.last.chomp)
        ensure
          UpgradeCommands.scaffold_source = nil
        end
      end

      # --- 終了コード: ツール更新フェーズの失敗（1）が全体の終了コードに反映される ---
      def test_should_propagate_tool_phase_failure_to_exit_code
        within_project do |scaffold|
          UpgradeCommands.scaffold_source = scaffold
          code = nil
          capture_io do
            DoctorCommands::ToolUpgrader.stub(:run!, 1) do
              code = UpgradeCommands.run_from_command(
                FakeCmd.new(options: { dry_run: false, yes: true, skip_self_update: true })
              )
            end
          end

          assert_equal 1, code
        ensure
          UpgradeCommands.scaffold_source = nil
        end
      end

      # ==============================================================
      # Gemfile.lock の追随（②の仕上げ）
      # ==============================================================

      # specs 節だけの最小 lock。%s に固定したい版を入れる
      LOCK_TEMPLATE = <<~LOCK
        GEM
          remote: https://rubygems.org/
          specs:
            vivlio-starter (%s)

        DEPENDENCIES
          vivlio-starter
      LOCK

      # --- 古い版を指す lock は、いま動いている版へ合わせる ---
      def test_should_refresh_gemfile_lock_when_it_pins_an_older_version
        within_project do |scaffold|
          File.write('Gemfile.lock', format(LOCK_TEMPLATE, '0.9.0'))
          executed = []

          out, = capture_io { run_upgrade(scaffold, yes: true, deps: stub_tool_deps(executed:)) }

          assert_includes executed, 'bundle update vivlio-starter', '古い lock は bundler に追随させるべき'
          assert_match(/Gemfile\.lock を追随させています/, out)
        end
      end

      # --- 一致している lock には触れない（毎回 bundler を起動しない） ---
      def test_should_leave_gemfile_lock_alone_when_it_already_matches
        within_project do |scaffold|
          File.write('Gemfile.lock', format(LOCK_TEMPLATE, Gem::Version.new(VivlioStarter::VERSION).to_s))
          executed = []

          capture_io { run_upgrade(scaffold, yes: true, deps: stub_tool_deps(executed:)) }

          assert_empty executed, '版が一致しているなら bundler を呼ぶ必要はない'
        end
      end

      # --- dry-run はずれを知らせるだけ。書き込みも bundler 起動もしない ---
      def test_should_only_announce_stale_gemfile_lock_on_dry_run
        within_project do |scaffold|
          File.write('Gemfile.lock', format(LOCK_TEMPLATE, '0.9.0'))
          executed = []

          out, = capture_io { run_upgrade(scaffold, dry_run: true, deps: stub_tool_deps(executed:)) }

          assert_empty executed, '--dry-run で bundler を走らせてはならない'
          assert_match(/0\.9\.0 を指しています/, out)
        end
      end

      # --- lock の無いプロジェクト（bundle install 未実施）では何もしない ---
      def test_should_do_nothing_when_the_project_has_no_gemfile_lock
        within_project do |scaffold|
          executed = []

          capture_io { run_upgrade(scaffold, yes: true, deps: stub_tool_deps(executed:)) }

          assert_empty executed, 'lock がなければ bundler を呼ぶ理由がない'
          refute_path_exists 'Gemfile.lock', 'なかった lock を勝手に作ってはならない'
        end
      end

      # ==============================================================
      # 自己更新
      # ==============================================================

      # --- 自己更新: 最新なら何もしない ---
      def test_self_update_should_do_nothing_when_gem_is_latest
        deps = stub_tool_deps(fetch: { GEM_LATEST_URL => '{"version":"1.0.0"}' })

        result = UpgradeCommands.self_update!({ yes: true }, deps, current: '1.0.0')

        assert_equal :none, result
      end

      # --- 自己更新: --dry-run は新版の案内のみ ---
      def test_self_update_should_announce_only_on_dry_run
        executed = []
        deps = stub_tool_deps(fetch: { GEM_LATEST_URL => '{"version":"2.0.0"}' }, executed:)

        result = nil
        out, = capture_io { result = UpgradeCommands.self_update!({ dry_run: true }, deps, current: '1.0.0') }

        assert_equal :skipped, result
        assert_match(/2\.0\.0 が公開されています/, out)
        assert_empty executed, 'dry-run では gem update を実行しない'
      end

      # --- 自己更新: 非対話（tty でない）かつ --yes なしでは案内してスキップ ---
      def test_self_update_should_skip_with_guidance_when_non_interactive
        deps = stub_tool_deps(fetch: { GEM_LATEST_URL => '{"version":"2.0.0"}' })

        result = nil
        out, = capture_io { result = UpgradeCommands.self_update!({ yes: false }, deps, current: '1.0.0') }

        assert_equal :skipped, result
        assert_match(/gem update vivlio-starter/, out, '手動更新コマンドを必ず案内する')
      end

      # --- 自己更新: gem update 失敗は警告して続行（:failed） ---
      def test_self_update_should_continue_as_failed_when_gem_update_fails
        executed = []
        deps = stub_tool_deps(fetch: { GEM_LATEST_URL => '{"version":"2.0.0"}' },
                              run_ok: { 'gem update vivlio-starter' => false }, executed:)

        result = nil
        capture_io { result = UpgradeCommands.self_update!({ yes: true }, deps, current: '1.0.0') }

        assert_equal :failed, result
        assert_includes executed, 'gem update vivlio-starter'
      end

      # --- 自己更新: 成功したら新しい版の vs upgrade --skip-self-update へ引き継ぐ ---
      def test_self_update_should_relaunch_with_skip_flag_after_successful_update
        executed = []
        deps = stub_tool_deps(fetch: { GEM_LATEST_URL => '{"version":"2.0.0"}' }, executed:)
        relaunched_with = nil

        capture_io do
          UpgradeCommands.stub(:relaunch!, ->(options) { relaunched_with = options }) do
            UpgradeCommands.self_update!({ yes: true }, deps, current: '1.0.0')
          end
        end

        assert_includes executed, 'gem update vivlio-starter'
        refute_nil relaunched_with, '更新成功後は新しい版で再実行されるべき'
      end

      # --- 自己更新: 再実行は RubyGems の vs から起動する。これが実行時に最新版を選ぶ ---
      def test_relaunch_command_should_use_rubygems_binstub
        Dir.mktmpdir do |dir|
          binstub = File.join(dir, 'vs')
          File.write(binstub, "#!/bin/sh\n")
          File.chmod(0o755, binstub)

          Gem.stub(:bindir, dir) do
            assert_equal binstub, UpgradeCommands.send(:relaunch_command)
          end
        end
      end

      # --- 自己更新: RubyGems の vs が見つからなければ、いま動いている vs を起動する ---
      def test_relaunch_command_should_fall_back_to_program_name
        Dir.mktmpdir do |dir|
          Gem.stub(:bindir, dir) do
            assert_equal $PROGRAM_NAME, UpgradeCommands.send(:relaunch_command)
          end
        end
      end

      # ================================================================
      # 競合レビューの見せ方（upgrade-conflict-review-spec.md）
      # ================================================================

      # --- §3(a) 双方が同じ内容に到達したものは競合ではない ---

      # lock だけが取り残された状態。diff は空になるので y/n のどちらを選んでも
      # 結果が変わらない——問いを立てること自体が誤りである
      def test_should_not_ask_when_current_and_scaffold_already_agree
        within_project do |scaffold|
          write(scaffold, 'stylesheets/custom.css', NEW_CSS)
          write('.', 'stylesheets/custom.css', NEW_CSS)
          write_lock(scaffold_overrides: { 'stylesheets/custom.css' => OLD_CSS })

          out, = capture_io { run_upgrade(scaffold, dry_run: true) }

          refute_match(/競合/, out, '中身が同じものを競合として尋ねるべきではない')
          refute_match(%r{stylesheets/custom\.css}, out)
        end
      end

      # --- §3(b) ハンク分割 ---

      # 事故の真因。分割しないと最初の変更から最後の変更までが 1 塊になり、
      # 間の無変更行が肝心の変更をプレビュー外へ押し出す（2026-08-12 の実測）
      def test_should_split_distant_changes_into_separate_hunks
        mine, theirs = two_sided_change(mine_at: 4, theirs_at: 34)

        lines = diff_lines(mine, theirs)

        assert_equal 2, lines.grep(/@@/).size, '離れた 2 箇所は別々のハンクになるべき'
        refute_includes lines, '    line 20', 'ハンクの間の無変更行は出ないべき'
        assert_includes lines, '   -わたしの 5 行目', '著者の変更が消える側として見えるべき'
        assert_includes lines, '   +雛形の 35 行目'
      end

      # 文脈で埋まる程度の隙間なら 1 つに残す（標準の unified diff と同じ規則）
      def test_should_merge_nearby_changes_into_one_hunk
        mine, theirs = two_sided_change(mine_at: 9, theirs_at: 13)

        lines = diff_lines(mine, theirs)

        assert_equal 1, lines.grep(/@@/).size, '間が CONTEXT_LINES × 2 以下なら 1 ハンクにまとまるべき'
      end

      # ハンク見出しの行番号は著者の現物基準。追加行では行数を進めない
      def test_should_number_hunks_by_the_authors_current_file
        mine, theirs = two_sided_change(mine_at: 4, theirs_at: 34)

        lines = diff_lines(mine, theirs)

        assert_includes lines, '   @@ 3 行目付近 @@'
        assert_includes lines, '   @@ 33 行目付近 @@'
      end

      # --- §3(c) 要約と切り詰め警告 ---

      def test_should_summarize_hunk_count_and_line_delta_before_the_prompt
        mine, theirs = two_sided_change(mine_at: 4, theirs_at: 34)

        lines = diff_lines(mine, theirs)

        assert_equal '   変更 2 箇所（+2 / -2 行）', lines.first, '要約は diff の先頭（prompt より前）に出るべき'
      end

      # 「残り N 行」だけでは「読まなくてよい続き」と読めてしまう。
      # 実際に、見ていない変更が y で承認された
      def test_should_warn_that_y_applies_to_hidden_hunks_when_truncated
        mine   = (1..200).map { "line #{it}" }
        theirs = mine.dup
        (0...10).each { theirs[it * 20] = "雛形の変更 #{it}" }
        diff = diff_lines("#{mine.join("\n")}\n", "#{theirs.join("\n")}\n")

        out, = capture_io { UpgradeCommands.send(:print_diff, diff, limit: UpgradeCommands::DIFF_PREVIEW_LINES) }

        assert_match(/未表示 \d+ 箇所/, out, '見えていないハンクが何箇所あるか示すべき')
        assert_match(/\[y\] は表示していない箇所にも適用されます/, out)
      end

      # 切れてはいるが、隠れているのが文脈行だけの場合。警告を出すと狼少年になり、
      # 本当に変更が隠れている場面での警告まで軽く扱われる（実測で踏んだ: 21 行の
      # diff がプレビュー上限 20 行を 1 行だけ超え、その 1 行が文脈行だった）
      def test_should_not_warn_when_only_context_lines_are_hidden
        mine, theirs = two_sided_change(mine_at: 4, theirs_at: 34)
        diff = diff_lines(mine, theirs)

        out, = capture_io { UpgradeCommands.send(:print_diff, diff, limit: diff.size - 1) }

        assert_match(/残り 1 行/, out, '切り詰めたこと自体は伝えるべき')
        refute_match(/表示していない箇所/, out, '隠れているのが文脈行だけなら警告すべきではない')
      end

      def test_should_not_warn_about_hidden_changes_when_the_diff_fits
        mine, theirs = two_sided_change(mine_at: 4, theirs_at: 34)
        diff = diff_lines(mine, theirs)

        out, = capture_io { UpgradeCommands.send(:print_diff, diff, limit: UpgradeCommands::DIFF_PREVIEW_LINES) }

        refute_match(/表示していない箇所/, out, '全部見えているときに警告を出すべきではない')
      end

      # --- §3(d) 色付け ---

      # 色は「diff の生成」ではなく「出力」の関心事。生成側が素のままだから、
      # diff の中身を検査する上のテスト群が色の有無に影響されない
      def test_should_keep_generated_diff_plain_and_colorize_only_on_output
        mine, theirs = two_sided_change(mine_at: 4, theirs_at: 34)

        diff = diff_lines(mine, theirs)

        assert_empty diff.grep(/\e\[/), 'unified_diff の戻り値は色を持たないべき'
        assert_equal "\e[31m   -x\e[0m", UpgradeCommands.send(:paint_diff_line, '   -x', enabled: true)
        assert_equal "\e[32m   +x\e[0m", UpgradeCommands.send(:paint_diff_line, '   +x', enabled: true)
        assert_equal '   -x', UpgradeCommands.send(:paint_diff_line, '   -x', enabled: false)
      end

      # 記号の判定に lstrip を使うと、CSS のカスタムプロパティを含む文脈行が
      # 削除行に化けて赤く塗られる。位置（添字 3）で判定していることの回帰テスト
      def test_should_not_mistake_a_custom_property_context_line_for_a_deletion
        context = '    --preface-h3-marker: "📚 ";'

        assert_equal context, UpgradeCommands.send(:paint_diff_line, context, enabled: true)
      end

      def test_should_respect_no_color_and_dumb_terminal_even_on_a_tty
        tty = FakeIO.new(tty: true)

        assert UpgradeCommands.send(:diff_color_enabled?, tty, {})
        refute UpgradeCommands.send(:diff_color_enabled?, tty, { 'NO_COLOR' => '1' }), 'NO_COLOR があれば色を付けないべき'
        refute UpgradeCommands.send(:diff_color_enabled?, tty, { 'TERM' => 'dumb' }), 'TERM=dumb では色を付けないべき'
        refute UpgradeCommands.send(:diff_color_enabled?, FakeIO.new(tty: false), {}), 'パイプ・リダイレクト先には付けないべき'
      end

      # ================================================================
      # 3-way マージ（upgrade-three-way-merge-spec.md）
      # ================================================================

      # --- §8-1 自動合流: 別の場所を変えた競合は尋ねずに両立する ---
      def test_should_merge_changes_on_different_places_without_asking
        within_project do |scaffold|
          base, mine, theirs = three_way_sources
          write(scaffold, 'stylesheets/custom.css', theirs)
          write('.', 'stylesheets/custom.css', mine)
          write_base('stylesheets/custom.css', base)
          write_lock(scaffold_overrides: { 'stylesheets/custom.css' => base })

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          merged = File.read('stylesheets/custom.css')
          assert_includes merged, 'わたしの 1 行目', '著者の変更が残るべき'
          assert_includes merged, '雛形の 12 行目', '雛形の変更が取り込まれるべき'
          assert_match(/合流\s+stylesheets\/custom\.css/, out)
          refute_match(/競合\s+stylesheets\/custom\.css/, out, '合流できたものは競合として出さない')
        end
      end

      # --- §8-2 真の競合: 同じ場所を変えていれば従来どおり尋ねる ---
      def test_should_still_ask_when_both_changed_the_same_place
        within_project do |scaffold|
          base = "line 1\nline 2\nline 3\n"
          write(scaffold, 'stylesheets/custom.css', "line 1\n雛形の 2 行目\nline 3\n")
          write('.', 'stylesheets/custom.css', "line 1\nわたしの 2 行目\nline 3\n")
          write_base('stylesheets/custom.css', base)
          write_lock(scaffold_overrides: { 'stylesheets/custom.css' => base })

          out, = with_stdin("n\n") { capture_io { run_upgrade(scaffold) } }

          assert_match(/競合\s+stylesheets\/custom\.css/, out)
          assert_includes out, '同じ場所を変えています', '合流できない理由を名指しするべき'
          assert_equal "line 1\nわたしの 2 行目\nline 3\n", File.read('stylesheets/custom.css')
        end
      end

      # --- §8-3 祖先の調達 A: インストール済みの旧版 gem の雛形が使われる ---
      def test_should_use_old_gem_scaffold_as_ancestor
        within_project do |scaffold|
          base, mine, theirs = three_way_sources
          write(scaffold, 'stylesheets/custom.css', theirs)
          write('.', 'stylesheets/custom.css', mine)
          write_lock(scaffold_overrides: { 'stylesheets/custom.css' => base })
          gem_home = write_gem_base(File.join(Dir.tmpdir, "vs-gem-#{Process.pid}"), 'stylesheets/custom.css', base)

          begin
            capture_io { run_upgrade(scaffold, yes: true, gem_paths: [gem_home]) }
          ensure
            FileUtils.rm_rf(gem_home)
          end

          merged = File.read('stylesheets/custom.css')
          assert_includes merged, 'わたしの 1 行目'
          assert_includes merged, '雛形の 12 行目'
        end
      end

      # --- §8-4 祖先の調達 B: 保存基準だけでも合流できる（旧 gem が消えていても） ---
      def test_should_use_saved_base_as_ancestor_when_no_old_gem_exists
        within_project do |scaffold|
          base, mine, theirs = three_way_sources
          write(scaffold, 'stylesheets/custom.css', theirs)
          write('.', 'stylesheets/custom.css', mine)
          write_base('stylesheets/custom.css', base)
          write_lock(scaffold_overrides: { 'stylesheets/custom.css' => base })

          capture_io { run_upgrade(scaffold, yes: true, gem_paths: []) }

          assert_includes File.read('stylesheets/custom.css'), '雛形の 12 行目'
        end
      end

      # --- 祖先の照合: 中身が lock と食い違う候補は祖先として採らない ---

      # 版の取り違えや古い保存基準を、経路ごとの場合分けではなく内容そのもので弾く。
      # 祖先を間違えたマージは「衝突なく合流した」顔で誤った中身を書く
      def test_should_reject_ancestor_whose_digest_does_not_match_the_lock
        within_project do |scaffold|
          base, mine, theirs = three_way_sources
          write(scaffold, 'stylesheets/custom.css', theirs)
          write('.', 'stylesheets/custom.css', mine)
          write_base('stylesheets/custom.css', "まったく別の版の中身\n")
          write_lock(scaffold_overrides: { 'stylesheets/custom.css' => base })

          out, = with_stdin("n\n") { capture_io { run_upgrade(scaffold) } }

          assert_match(/競合\s+stylesheets\/custom\.css/, out, '照合できない祖先は使わず 2-way へ落とすべき')
          refute_includes out, '同じ場所を変えています', '祖先がない競合で「同じ場所」とは断定できない'
          assert_equal mine, File.read('stylesheets/custom.css')
        end
      end

      # --- §8-5 祖先なし: 例外にせず 2-way の競合へ落ちる ---
      def test_should_fall_back_to_two_way_conflict_when_no_ancestor_is_available
        within_project do |scaffold|
          _base, mine, theirs = three_way_sources
          write(scaffold, 'stylesheets/custom.css', theirs)
          write('.', 'stylesheets/custom.css', mine)
          write_lock(scaffold_overrides: { 'stylesheets/custom.css' => "むかしの中身\n" })

          out, = with_stdin("n\n") { capture_io { run_upgrade(scaffold) } }

          assert_match(/競合\s+stylesheets\/custom\.css/, out)
          assert_equal mine, File.read('stylesheets/custom.css')
        end
      end

      # --- §8-6 git なし: マージできない環境でも 2-way へ落ちる ---
      def test_should_fall_back_to_two_way_conflict_when_git_is_missing
        within_project do |scaffold|
          base, mine, theirs = three_way_sources
          write(scaffold, 'stylesheets/custom.css', theirs)
          write('.', 'stylesheets/custom.css', mine)
          write_base('stylesheets/custom.css', base)
          write_lock(scaffold_overrides: { 'stylesheets/custom.css' => base })

          out = nil
          Open3.stub(:capture3, ->(*_args) { raise Errno::ENOENT, 'git' }) do
            out, = with_stdin("n\n") { capture_io { run_upgrade(scaffold) } }
          end

          assert_match(/競合\s+stylesheets\/custom\.css/, out)
          assert_equal mine, File.read('stylesheets/custom.css')
        end
      end

      # --- 合流の適用: バックアップを取り、lock は新しい雛形まで進む ---
      def test_should_back_up_and_advance_lock_when_merging
        within_project do |scaffold|
          base, mine, theirs = three_way_sources
          write(scaffold, 'stylesheets/custom.css', theirs)
          write('.', 'stylesheets/custom.css', mine)
          write_base('stylesheets/custom.css', base)
          write_lock(scaffold_overrides: { 'stylesheets/custom.css' => base })

          capture_io { run_upgrade(scaffold, yes: true) }

          backups = Dir.glob('.vs-backup/upgrade/*/stylesheets/custom.css')
          assert_equal 1, backups.size, '合流も上書きなので退避されるべき'
          assert_equal mine, File.read(backups.first), '退避されるのは合流前の著者のファイル'

          lock = ScaffoldLock.read('.')
          assert_equal digest(theirs), lock[:files]['stylesheets/custom.css'], '合流分の lock は新しい雛形まで進むべき'
          assert_equal theirs, File.read('.cache/vs/scaffold-base/stylesheets/custom.css'), '次回の祖先も新しい雛形になるべき'
        end
      end

      # --- 保存基準は lock と歩調を合わせる ---

      # スキップした競合の基準まで新版で上書きすると、次回は祖先＝新版となり、
      # 「雛形は何も変えていない」ことになって**雛形側の変更を黙って捨てる**合流が起きる
      def test_should_not_advance_saved_base_for_a_skipped_conflict
        within_project do |scaffold|
          write(scaffold, 'stylesheets/custom.css', NEW_CSS)
          write('.', 'stylesheets/custom.css', CUSTOM_CSS)
          write(scaffold, 'stylesheets/improved.css', NEW_CSS)
          write('.', 'stylesheets/improved.css', OLD_CSS)
          write_lock(scaffold_overrides: { 'stylesheets/custom.css' => OLD_CSS,
                                           'stylesheets/improved.css' => OLD_CSS })

          with_stdin("n\n") { capture_io { run_upgrade(scaffold, yes: true) } }

          refute_path_exists '.cache/vs/scaffold-base/stylesheets/custom.css',
                             'スキップした競合の基準を進めてはならない'
          assert_equal NEW_CSS, File.read('.cache/vs/scaffold-base/stylesheets/improved.css'),
                       '適用したファイルの基準は進むべき'
        end
      end

      # --- §8-7 バイナリ・生成物は基準の複製対象に入らない ---

      # 雛形 7,749 件のうち 7,445 件は twemoji の SVG/WebP で、著者が編集して
      # 競合することはない。テキストだからと SVG まで抱えると保存量が桁で変わる
      def test_should_not_copy_binaries_or_generated_assets_into_the_base
        within_project do |scaffold|
          write(scaffold, 'stylesheets/custom.css', OLD_CSS)
          write(scaffold, 'stylesheets/twemoji/1f600.svg', "<svg/>\n")
          write(scaffold, 'stylesheets/fonts/sample.ttf', "\x00\x01binary")
          write(scaffold, 'contents/10-sample.md', "# 原稿\n")
          write('.', 'stylesheets/custom.css', OLD_CSS)
          write_lock

          capture_io { run_upgrade(scaffold, yes: true) }

          assert_path_exists '.cache/vs/scaffold-base/stylesheets/custom.css'
          refute_path_exists '.cache/vs/scaffold-base/stylesheets/twemoji/1f600.svg'
          refute_path_exists '.cache/vs/scaffold-base/stylesheets/fonts/sample.ttf'
          refute_path_exists '.cache/vs/scaffold-base/contents/10-sample.md'
        end
      end

      # --- 合流は全体確認に含める（個別の y/n/d は競合だけ） ---
      def test_should_include_merges_in_the_single_bulk_confirmation
        within_project do |scaffold|
          base, mine, theirs = three_way_sources
          write(scaffold, 'stylesheets/custom.css', theirs)
          write('.', 'stylesheets/custom.css', mine)
          write_base('stylesheets/custom.css', base)
          write_lock(scaffold_overrides: { 'stylesheets/custom.css' => base })

          out, = with_stdin("y\n") { capture_io { run_upgrade(scaffold) } }

          assert_includes out, '合流 1 件'
          refute_includes out, '[y]適用', '合流は個別の y/n/d を出さない'
          assert_includes File.read('stylesheets/custom.css'), '雛形の 12 行目'
        end
      end

      # --- --dry-run では合流も書き込まない ---
      def test_should_not_write_merged_content_on_dry_run
        within_project do |scaffold|
          base, mine, theirs = three_way_sources
          write(scaffold, 'stylesheets/custom.css', theirs)
          write('.', 'stylesheets/custom.css', mine)
          write_base('stylesheets/custom.css', base)
          write_lock(scaffold_overrides: { 'stylesheets/custom.css' => base })

          out, = capture_io { run_upgrade(scaffold, dry_run: true) }

          assert_includes out, '合流 1 件'
          assert_equal mine, File.read('stylesheets/custom.css'), '--dry-run は現物を書き換えないべき'
        end
      end

      # --- 著者データの整理（改善案 #114）: 廃止キーと原稿の無い章を指す main: を片づける ---
      def test_should_remove_retired_keys_and_orphan_main_references_with_backup
        within_project do |scaffold|
          book_yml = <<~YAML
            book:
              main_title: "わたしの本"
            verify:
              images: true # 画像パスの存在チェック
              external_links: false # 外部 URL の到達性
          YAML
          write('.', 'config/book.yml', book_yml)
          write('.', 'contents/11-intro.md', "# はじめに\n")
          write('.', 'config/index_glossary_terms.yml', <<~YAML)
            terms:
            - term: 索引
              flags: ig
              main:
              - 33-index-glossary
            - term: 原稿
              flags: i
              main:
              - 11-intro
              - 44-build
            - term: 付けない語
              flags: i
              main: []
          YAML
          write_lock

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          assert_includes out, '廃止キーを削除します（verify.images）'
          assert_includes out, '主要参照を外します（2 語）'
          assert_equal <<~YAML, File.read('config/book.yml'), '廃止キーの行だけが消え、コメントとほかのキーは残るべき'
            book:
              main_title: "わたしの本"
            verify:
              external_links: false # 外部 URL の到達性
          YAML
          terms = YAML.safe_load_file('config/index_glossary_terms.yml')['terms'].to_h { [it['term'], it['main']] }
          assert_equal({ '索引' => nil, '原稿' => ['11-intro'], '付けない語' => [] }, terms,
                       '空になった語は main ごと消え、残る章と main: [] は保たれるべき')
          backups = Dir.glob('.vs-backup/upgrade/*/config/*').map { File.basename(it) }.sort
          assert_equal %w[book.yml index_glossary_terms.yml], backups
        end
      end

      # 移した先のある廃止キー（output.cover → book.cover）は、消さずに移す（multivolume-spec.md §3.5）。
      # 消すと master の表紙で組んでいた本が、黙って既定の表紙に戻るため
      def test_should_move_output_cover_to_book_cover
        within_project do |scaffold|
          write('.', 'config/book.yml', <<~YAML)
            book:
              main_title: "わたしの本"
            output:
              cover: light # 標準添付の表紙
              targets: pdf
            verify:
              images: true
          YAML
          write_lock

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          assert_includes out, 'output.cover を book.cover へ移します（light）'
          assert_includes out, '廃止キーを削除します（verify.images）'
          assert_equal <<~YAML, File.read('config/book.yml')
            book:
              main_title: "わたしの本"
              cover: light # 標準添付の表紙
            output:
              targets: pdf
          YAML
        end
      end

      def test_should_drop_output_cover_when_book_cover_is_already_written
        within_project do |scaffold|
          write('.', 'config/book.yml', "book:\n  main_title: \"わたしの本\"\n  cover: dark\noutput:\n  cover: master\n")
          write_lock

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          assert_includes out, 'book.cover がすでにあるので、output.cover の行を削除します'
          assert_includes out, 'book.cover: dark を残し、output.cover: master を削除します'
          assert_equal "book:\n  main_title: \"わたしの本\"\n  cover: dark\n", File.read('config/book.yml')
        end
      end

      # 雛形で誤りを直した説明コメントは、古い文言と一字一句同じ行だけを直す（改善案 #187）。
      # 値・字下げ・著者が書き足したコメントには触れない
      def test_should_fix_corrected_comments_word_for_word
        within_project do |scaffold|
          write('.', 'config/book.yml', <<~YAML)
            #  • verify       : 原稿の検証（画像パス、裸URL、外部URL）
            book:
              main_title: "わたしの本"
            theme:
              frontispiece:
                image: koubou   # 上巻の章扉
                                # images/内の独自画像も指定可
                edge_inset:      8mm # 扉絵を紙の端から内側へ引っ込める量
                heading_chars:  10   # images/内の独自画像も指定可（自分で書いたメモ）
          YAML
          write_lock

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          assert_includes out, 'theme.frontispiece.edge_inset の説明を直します（扉絵を紙の端から内側へ引っ込める量 → 扉絵の上下と紙の端の間の余白）'
          assert_equal <<~YAML, File.read('config/book.yml')
            #  • verify       : 原稿の検証（画像パス、外部URL）
            book:
              main_title: "わたしの本"
            theme:
              frontispiece:
                image: koubou   # 上巻の章扉
                                # stylesheets/images/ の独自画像も指定可
                edge_inset:      8mm # 扉絵の上下と紙の端の間の余白
                heading_chars:  10   # images/内の独自画像も指定可（自分で書いたメモ）
          YAML
          assert_equal ['config/book.yml'], Dir.glob('.vs-backup/upgrade/*/config/*').map { it.split('/', 4).last }
        end
      end

      # catalog.yml に残った、--volume を廃止する前の雛形の説明も直す（改善案 #202）。
      # 著者が自分で書いた --volume の文は、雛形の文言と違うので触れない
      def test_should_fix_retired_volume_comments_in_catalog
        within_project do |scaffold|
          write('.', 'config/book.yml', "book:\n  main_title: \"わたしの本\"\n")
          write('.', 'config/catalog.yml', <<~YAML)
            # 上巻・下巻の目次。vs build --volume upper で組む。
            CHAPTERS:
              - 11-intro
            # id には、出力ファイル名や vs build --volume で巻を指定するための名前を書きます。
            # vs build --volume all を実行すると、各巻を順番にビルドします。
            #   vs build --volume lower で下巻を、vs build --volume all で全巻を続けて組む。
          YAML
          write_lock

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          assert_includes out, '【巻を組む】 の説明を直します（vs build --volume all を実行すると、各巻を順番にビルドします。 → ' \
                               'vs build all を実行すると、全巻を巻の順に一巻ずつ組みます。）'
          assert_equal <<~YAML, File.read('config/catalog.yml')
            # 上巻・下巻の目次。vs build --volume upper で組む。
            CHAPTERS:
              - 11-intro
            # id には、vs build upper のように各巻を選ぶときと、出力ファイル名に使う識別子を書きます。
            # vs build all を実行すると、全巻を巻の順に一巻ずつ組みます。
            #   vs build lower で下巻を、vs build all で全巻を続けて組む。
          YAML
          assert_equal "book:\n  main_title: \"わたしの本\"\n", File.read('config/book.yml'), 'book.yml の行は catalog.yml の一覧で直さない'
          assert_equal ['config/catalog.yml'], Dir.glob('.vs-backup/upgrade/*/config/*').map { it.split('/', 4).last }
        end
      end

      # 雛形の catalog.yml の【巻ごとに章扉・節絵を変える】の塊（見出しから次の見出しの前まで）
      VOLUME_THEME_SCAFFOLD = <<~YAML
        CHAPTERS:
          - 11-intro
        # 【巻ごとに章扉・節絵を変える】
        # 各巻の theme: の下に frontispiece（章扉）・ornament（節絵）を書きます。
        #
        #   - name: 下巻
        #     theme:
        #       frontispiece: ajisai
        #
        # 【巻を組む】
        # vs build upper のように id を指定すると、その巻だけを組みます。
      YAML

      # 分冊の本で、どの巻にも theme: が無ければ、雛形の説明を catalog.yml の末尾に足す（改善案 #203）。
      # 二度目の upgrade では、見出しがあるので足さない
      def test_should_append_volume_theme_note_to_volume_catalog_once
        within_project do |scaffold|
          write(scaffold, 'config/catalog.yml', VOLUME_THEME_SCAFFOLD)
          write('.', 'config/catalog.yml', "VOLUMES:\n  - name: 上巻\n    id: upper\n    CHAPTERS:\n      - 11-intro\n\n")
          write_lock

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          assert_includes out, '末尾に、巻ごとに章扉・節絵を変える説明（【巻ごとに章扉・節絵を変える】）を足します'
          assert_equal <<~YAML, File.read('config/catalog.yml')
            VOLUMES:
              - name: 上巻
                id: upper
                CHAPTERS:
                  - 11-intro

            # 【巻ごとに章扉・節絵を変える】
            # 各巻の theme: の下に frontispiece（章扉）・ornament（節絵）を書きます。
            #
            #   - name: 下巻
            #     theme:
            #       frontispiece: ajisai
          YAML

          appended = File.read('config/catalog.yml')
          capture_io { run_upgrade(scaffold, yes: true) }
          assert_equal appended, File.read('config/catalog.yml'), '見出しがあれば二度足さない'
        end
      end

      # 分冊でない本と、巻に theme: を書いた本には足さない
      def test_should_not_append_volume_theme_note_to_single_or_themed_catalog
        ["CHAPTERS:\n  - 11-intro\n",
         "VOLUMES:\n  - name: 上巻\n    id: upper\n    theme:\n      frontispiece: kiku\n    CHAPTERS:\n      - 11-intro\n"].each do |catalog|
          within_project do |scaffold|
            write(scaffold, 'config/catalog.yml', VOLUME_THEME_SCAFFOLD)
            write('.', 'config/catalog.yml', catalog)
            write_lock

            out, = capture_io { run_upgrade(scaffold, yes: true) }

            refute_includes out, '章扉・節絵を変える説明', catalog
            assert_equal catalog, File.read('config/catalog.yml'), catalog
          end
        end
      end

      def test_should_only_report_tidying_on_dry_run
        within_project do |scaffold|
          write('.', 'config/book.yml', "book:\n  main_title: \"わたしの本\"\nverify:\n  bare_urls: true\n")
          write('.', 'config/index_glossary_terms.yml', "terms:\n- term: 索引\n  main:\n  - 33-index-glossary\n")
          before = Dir.glob('**/*', File::FNM_DOTMATCH).sort.to_h { [it, File.file?(it) ? File.read(it) : nil] }

          out, = capture_io { run_upgrade(scaffold, dry_run: true) }

          assert_includes out, '廃止キーを削除します（verify.bare_urls）'
          assert_includes out, '--dry-run のため適用しません'
          after = Dir.glob('**/*', File::FNM_DOTMATCH).sort.to_h { [it, File.file?(it) ? File.read(it) : nil] }
          assert_equal before, after, '--dry-run は整理でも書き込まないべき'
        end
      end

      def test_should_stay_silent_when_there_is_nothing_to_tidy
        within_project do |scaffold|
          write('.', 'contents/11-intro.md', "# はじめに\n\n原稿を書きます。\n")
          write('.', 'config/index_glossary_terms.yml', "terms:\n- term: 原稿\n  main:\n  - 11-intro\n")
          write_lock

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          refute_includes out, '整理'
          assert_empty Dir.glob('.vs-backup/upgrade/**/*')
        end
      end

      # --- 使われなくなった特別ページ: contents/ の扉・免責・奥付・部扉を退避して消す ---
      def test_should_remove_special_pages_left_in_contents_with_backup
        within_project do |scaffold|
          %w[_titlepage _legalpage _colophon _part1].each { write('.', "contents/#{it}.md", "<h1>#{it}</h1>\n") }
          write('.', 'contents/_README.md', "# 原稿の置き場\n")
          write('.', 'contents/11-intro.md', "# はじめに\n")
          write_lock

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          assert_includes out, "整理   contents/_colophon.md\n            今の版では使わないので削除します"
          assert_equal %w[11-intro.md _README.md], Dir.children('contents').sort
          backups = Dir.glob('.vs-backup/upgrade/*/contents/*').map { File.basename(it) }.sort
          assert_equal %w[_colophon.md _legalpage.md _part1.md _titlepage.md], backups
        end
      end

      def test_should_keep_special_pages_on_dry_run
        within_project do |scaffold|
          write('.', 'contents/_titlepage.md', "<h1>扉</h1>\n")

          out, = capture_io { run_upgrade(scaffold, dry_run: true) }

          assert_includes out, "整理   contents/_titlepage.md\n            今の版では使わないので削除します"
          assert File.exist?('contents/_titlepage.md'), '--dry-run では消さないべき'
        end
      end

      # 索引辞書の見直しは vs index:auto の 5 節の仕事で、vs upgrade は口を出さない
      def test_should_not_comment_on_terms_absent_from_the_manuscript
        within_project do |scaffold|
          write('.', 'contents/11-intro.md', "# はじめに\n\n原稿を書きます。\n")
          write('.', 'config/index_glossary_terms.yml', "terms:\n- term: Vivliostyle\n  flags: ig\n")
          write_lock

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          refute_includes out, '原稿のどこにも出てきません'
        end
      end

      # --- book.yml の整理は計画に載せ、確認の対象にする ---

      def grown_project(scaffold)
        write(scaffold, 'config/book.yml', "book:\n  main_title: \"{{MAIN_TITLE}}\"\n  cover: master # 表紙\n")
        write(scaffold, 'stylesheets/theme.css', "/* 新しい */\n")
        write('.', 'config/book.yml', "book:\n  main_title: \"わたしの本\"\nmetrics:\n  clause_length: 1\n")
        ScaffoldLock.write('.', version: '0.9.0', files: {}, book_keys: %w[book book.main_title])
      end

      def test_should_show_the_book_yml_changes_before_asking
        within_project do |scaffold|
          grown_project(scaffold)

          out, = with_stdin("y\n") { capture_io { run_upgrade(scaffold) } }

          question = out.index('適用しますか？')
          assert_includes out, <<~ROW.gsub(/^(?=\S)/, '   ').gsub('   ＋', ' ' * 12)
            整理   config/book.yml
            ＋廃止キーを削除します（metrics.clause_length）
            ＋新しい設定キーを追加します（book.cover）
          ROW
          assert_operator out.index('整理   config/book.yml'), :<, question
          assert_operator out.index('新しい設定キーを追加します（book.cover）'), :<, question
          assert_includes out, '追加 1 件・更新 0 件・整理 1 件'
          refute_includes out, '保持', '何もしないファイルは計画に載せない'
        end
      end

      def test_should_change_nothing_when_the_answer_is_no
        within_project do |scaffold|
          grown_project(scaffold)
          original = File.read('config/book.yml')

          out, = with_stdin("n\n") { capture_io { run_upgrade(scaffold) } }

          assert_includes out, '中止しました（ファイルは変更していません）'
          assert_equal original, File.read('config/book.yml')
          refute_path_exists 'stylesheets/theme.css'
          assert_equal %w[book book.main_title], ScaffoldLock.read('.')[:book_keys]
          refute_includes out, '新しい設定を 1 つ追加しました'
        end
      end

      # 雛形が最新でも、book.yml を書き換えるなら確かめる
      def test_should_ask_even_when_only_book_yml_changes
        within_project do |scaffold|
          write('.', 'config/book.yml', "book:\n  main_title: \"わたしの本\"\nmetrics:\n  clause_length: 1\n")
          write_lock
          original = File.read('config/book.yml')

          out, = with_stdin("n\n") { capture_io { run_upgrade(scaffold) } }

          assert_includes out, '適用しますか？ 追加 0 件・更新 0 件・整理 1 件'
          assert_equal original, File.read('config/book.yml')

          with_stdin("y\n") { capture_io { run_upgrade(scaffold) } }

          refute_includes File.read('config/book.yml'), 'clause_length'
        end
      end

      # 同じ名前のファイルが雛形にあっても、著者のファイルは計画に載せない
      def test_should_not_list_author_data_in_the_plan
        within_project do |scaffold|
          write(scaffold, 'contents/99-postface.md', "# 雛形の後書き\n")
          write(scaffold, 'config/catalog.yml', "CHAPTERS:\n  - 11-new\n")
          write('.', 'contents/99-postface.md', "# 著者の後書き\n")
          write('.', 'config/catalog.yml', "CHAPTERS:\n  - 11-mine\n")
          write_lock

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          refute_includes out, '保持'
          refute_includes out, '99-postface'
          refute_includes out, 'catalog.yml'
          assert_equal "# 著者の後書き\n", File.read('contents/99-postface.md')
          assert_includes out, 'プロジェクトは雛形の最新状態です'
        end
      end

      def test_should_apply_without_asking_with_yes
        within_project do |scaffold|
          grown_project(scaffold)

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          refute_includes out, '適用しますか？'
          assert_equal "book:\n  main_title: \"わたしの本\"\n  cover: master # 表紙\n", File.read('config/book.yml')
        end
      end

      def test_should_show_the_plan_and_write_nothing_on_a_dry_run
        within_project do |scaffold|
          grown_project(scaffold)
          original = File.read('config/book.yml')

          out, = capture_io { run_upgrade(scaffold, dry_run: true) }

          assert_includes out, '整理   config/book.yml'
          assert_includes out, '--dry-run のため適用しません（追加 1 件・更新 0 件・競合 0 件・整理 1 件）'
          assert_equal original, File.read('config/book.yml')
        end
      end

      def test_should_list_the_files_it_tidies
        within_project do |scaffold|
          write('.', 'contents/_titlepage.md', "# 扉\n")
          write('.', 'contents/11-intro.md', "# はじめに\n")
          write('.', 'config/index_glossary_terms.yml', "terms:\n- term: 原稿\n  main:\n  - 90-gone\n")
          write_lock

          out, = with_stdin("y\n") { capture_io { run_upgrade(scaffold) } }

          question = out.index('適用しますか？')
          assert_operator out.index('整理   config/index_glossary_terms.yml'), :<, question
          assert_operator out.index('整理   contents/_titlepage.md'), :<, question
          refute_path_exists 'contents/_titlepage.md'
        end
      end

      # ================================================================
      # テーマ（theme-contract-spec.md §7.3）
      # ================================================================

      THEME_YML = "name: standard\ncontract: 1\n"

      # 雛形から来たテーマ（lock に記録がある）は更新し、記録の無いテーマは同梱と同じ名前でも触らない
      def test_should_update_scaffold_themes_and_leave_authors_themes_alone
        within_project do |scaffold|
          write(scaffold, 'themes/standard/theme.yml', THEME_YML)
          write(scaffold, 'themes/standard/simple-header.css', NEW_CSS)
          write(scaffold, 'themes/bunko/theme.yml', "name: bunko\ncontract: 1\n")
          write(scaffold, 'themes/bunko/bunko.css', NEW_CSS)
          write('.', 'themes/standard/theme.yml', THEME_YML)
          write('.', 'themes/standard/simple-header.css', OLD_CSS)
          write_lock
          write('.', 'themes/bunko/theme.yml', "name: bunko\ncontract: 1\n")
          write('.', 'themes/bunko/bunko.css', CUSTOM_CSS)
          lock = ScaffoldLock.read('.')
          ScaffoldLock.write('.', version: '0.9.0', files: lock[:files].reject { |relative, _| relative.start_with?('themes/bunko/') })

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          assert_match(%r{更新\s+themes/standard/simple-header\.css}, out)
          refute_includes out, 'themes/bunko'
          assert_equal NEW_CSS, File.read('themes/standard/simple-header.css')
          assert_equal CUSTOM_CSS, File.read('themes/bunko/bunko.css'), '著者が入れたテーマは触らない'
          assert_empty ScaffoldLock.read('.')[:files].keys.grep(%r{\Athemes/bunko/}), '著者のテーマは lock に載せない'
        end
      end

      # 1.x の本（themes/ が無い）には、使うテーマ（既定の standard）だけを足す。ほかの同梱のテーマは足さない
      def test_should_add_only_the_theme_the_book_uses
        within_project do |scaffold|
          write(scaffold, 'themes/standard/theme.yml', THEME_YML)
          write(scaffold, 'themes/bunko/theme.yml', "name: bunko\ncontract: 1\n")
          write_lock

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          assert_match(%r{追加\s+themes/standard/theme\.yml}, out)
          assert_path_exists 'themes/standard/theme.yml'
          refute_path_exists 'themes/bunko'
          assert_equal digest(THEME_YML), ScaffoldLock.read('.')[:files]['themes/standard/theme.yml'], '足したテーマは次から更新の対象'
          assert_empty ScaffoldLock.read('.')[:files].keys.grep(%r{\Athemes/bunko/})
        end
      end

      # theme.name を書いていない小説の本には、種類の既定のテーマ（novel）を足す（BookProfile）
      def test_should_add_the_default_theme_of_the_book_type
        within_project do |scaffold|
          write(scaffold, 'themes/standard/theme.yml', THEME_YML)
          write(scaffold, 'themes/novel/theme.yml', "name: novel\ncontract: 1\n")
          File.write('config/book.yml', "book:\n  type: novel\n  main_title: \"わたしの本\"\n")
          write_lock

          capture_io { run_upgrade(scaffold, yes: true) }

          assert_path_exists 'themes/novel/theme.yml'
          refute_path_exists 'themes/standard'
        end
      end

      # 著者のテーマの土台（extends:）が本に無ければ、同梱のものを足す
      def test_should_add_the_bundled_base_of_the_authors_theme
        within_project do |scaffold|
          write(scaffold, 'themes/standard/theme.yml', THEME_YML)
          write('.', 'config/book.yml', "book:\n  main_title: \"わたしの本\"\ntheme:\n  name: mono\n")
          write('.', 'themes/mono/theme.yml', "name: mono\ncontract: 1\nextends: standard\n")
          write_lock
          lock = ScaffoldLock.read('.')
          ScaffoldLock.write('.', version: '0.9.0', files: lock[:files].reject { |relative, _| relative.start_with?('themes/') })

          capture_io { run_upgrade(scaffold, yes: true) }

          assert_path_exists 'themes/standard/theme.yml'
        end
      end

      # 著者のテーマの契約の版がこの vs に合わなければ、最後に 🟡 で知らせる（更新はしない）
      def test_should_warn_about_an_authors_theme_this_vs_cannot_read
        within_project do |scaffold|
          write('.', 'themes/future/theme.yml', "name: future\ncontract: 2\n")
          write('.', 'themes/fine/theme.yml', "name: fine\ncontract: 1\n")
          ScaffoldLock.write('.', version: '0.9.0', files: {})

          out, = capture_io { run_upgrade(scaffold, yes: true, tool_output: '外部ツールの出力') }

          assert_includes out, 'テーマ future の契約の版（contract: 2）に、この vs は対応していません'
          assert_includes out, 'この vs が読める契約の版: 1'
          assert_includes out, 'themes/future/ は著者が入れたテーマなので、vs upgrade は更新していません'
          assert_includes out, '→ この vs に合う版のテーマを、vs theme:add で入れ直してください'
          refute_includes out, 'vs upgrade で vs を新しく'
          refute_includes out, 'テーマ fine'
          assert_operator out.index('外部ツールの出力'), :<, out.index('テーマ future'), 'ツールの出力で流れないよう最後に出す'
        end
      end

      # 雛形から無くなったテーマのファイル（§7.3。S6-10）は、本の中身が lock の記録と同じなら、
      # 計画に「削除」と出し、退避してから消す。lock の記録も消す
      def test_should_remove_theme_files_gone_from_the_scaffold_with_backup
        within_project do |scaffold|
          write(scaffold, 'themes/standard/theme.yml', THEME_YML)
          write('.', 'themes/standard/theme.yml', THEME_YML)
          write('.', 'themes/standard/kindle.css', OLD_CSS)
          write_lock

          out, = capture_io { run_upgrade(scaffold, yes: true) }

          assert_match(%r{削除\s+themes/standard/kindle\.css\s+（雛形からなくなったファイル）}, out)
          assert_includes out, '削除 1'
          refute_path_exists 'themes/standard/kindle.css'
          assert_equal [OLD_CSS], Dir.glob('.vs-backup/upgrade/*/themes/standard/kindle.css').map { File.read(it) }
          refute ScaffoldLock.read('.')[:files].key?('themes/standard/kindle.css')
        end
      end

      # 著者が変えたファイルは残し、lock の記録だけを消して、最後に 🟡 で示す。著者が足したファイル
      # （lock に記録が無い）は触らず、知らせない
      def test_should_keep_changed_theme_files_gone_from_the_scaffold_and_warn_at_the_end
        within_project do |scaffold|
          write(scaffold, 'themes/standard/theme.yml', THEME_YML)
          write('.', 'themes/standard/theme.yml', THEME_YML)
          write('.', 'themes/standard/epub.css', OLD_CSS)
          write('.', 'themes/standard/images/old.svg', '<svg/>')
          write_lock
          write('.', 'themes/standard/epub.css', CUSTOM_CSS)
          write('.', 'themes/standard/images/old.svg', '<svg id="mine"/>')
          write('.', 'themes/standard/extra.css', CUSTOM_CSS)

          out, = capture_io { run_upgrade(scaffold, yes: true, tool_output: '外部ツールの出力') }

          assert_equal CUSTOM_CSS, File.read('themes/standard/epub.css')
          assert_path_exists 'themes/standard/images/old.svg'
          assert_includes out, 'themes/standard/epub.css は雛形からなくなったファイルですが、変更があるので残しました'
          assert_match(/epub\.css は.*\n.*置いてあるかぎり読まれます。要らなければ削除してください/, out)
          assert_match(%r{images/old\.svg は.*\n.*読まれません}, out)
          assert_operator out.index('外部ツールの出力'), :<, out.index('themes/standard/epub.css は'), 'ツールの出力で流れないよう最後に出す'
          refute_includes out, 'extra.css'
          assert_equal CUSTOM_CSS, File.read('themes/standard/extra.css')
          assert_empty ScaffoldLock.read('.')[:files].keys.grep(%r{epub\.css|old\.svg}), '次からは知らせない'
        end
      end

      # --dry-run は「削除」の行を見せるだけで、ファイルも lock も変えない
      def test_should_only_show_theme_removals_on_dry_run
        within_project do |scaffold|
          write(scaffold, 'themes/standard/theme.yml', THEME_YML)
          write('.', 'themes/standard/theme.yml', THEME_YML)
          write('.', 'themes/standard/kindle.css', OLD_CSS)
          write_lock
          lock_before = ScaffoldLock.read('.')

          out, = capture_io { run_upgrade(scaffold, dry_run: true) }

          assert_match(%r{削除\s+themes/standard/kindle\.css}, out)
          assert_includes out, '削除 1 件'
          assert_path_exists 'themes/standard/kindle.css'
          assert_equal lock_before, ScaffoldLock.read('.')
          refute_path_exists '.vs-backup'
        end
      end

      # ================================================================
      # custom.css の 1.x の変数の名前（css-layer-restructure-spec.md §7.2）
      # ================================================================

      LEGACY_CUSTOM_CSS = <<~CSS
        :root {
          --color-link: #1a73e8;
          --theme-accent: var(--book-color-accent);
        }
        /* 見出しは --theme-accent の色 */
        h2 { color: var(--theme-accent); }
        p { color: black; }
      CSS

      # 置き換える行を全部見せてから尋ね、「いいえ」なら何も変えない。--yes でも尋ねる
      def test_should_show_every_line_and_change_nothing_when_declined
        within_project do |scaffold|
          write('.', 'stylesheets/custom.css', LEGACY_CUSTOM_CSS)
          write_lock

          out, = with_stdin("n\n") { capture_io { run_upgrade(scaffold, yes: true) } }

          assert_includes out, 'stylesheets/custom.css の 1.x の変数の名前を、新しい名前に置き換えます（3 行）'
          assert_match(/2 行目  - --color-link: #1a73e8;\n\s+\+ --book-color-link: #1a73e8;/, out)
          assert_match(/5 行目  - .*\n\s+\+ \/\* 見出しは --book-color-accent の色 \*\//, out)
          assert_match(/6 行目  - h2 \{ color: var\(--theme-accent\); \}/, out)
          assert_operator out.index('6 行目'), :<, out.index('stylesheets/custom.css を書き換えますか？')
          assert_includes out, 'stylesheets/custom.css は変えていません'
          assert_equal LEGACY_CUSTOM_CSS, File.read('stylesheets/custom.css')
          assert_empty Dir.glob('.vs-backup/upgrade/**/custom.css')
        end
      end

      # 「はい」で置き換え、元を退避する。自分自身を読む定義になる行は残す
      def test_should_rename_legacy_tokens_with_backup_and_keep_self_referring_lines
        within_project do |scaffold|
          write('.', 'stylesheets/custom.css', LEGACY_CUSTOM_CSS)
          write_lock

          out, = with_stdin("y\n") { capture_io { run_upgrade(scaffold) } }

          assert_equal <<~CSS, File.read('stylesheets/custom.css')
            :root {
              --book-color-link: #1a73e8;
              --theme-accent: var(--book-color-accent);
            }
            /* 見出しは --book-color-accent の色 */
            h2 { color: var(--book-color-accent); }
            p { color: black; }
          CSS
          assert_match(/3 行目    --theme-accent: var\(--book-color-accent\);/, out)
          assert_includes out, '置き換えると自分自身を読む定義になります'
          assert_equal [LEGACY_CUSTOM_CSS], Dir.glob('.vs-backup/upgrade/*/stylesheets/custom.css').map { File.read(it) }
          assert_includes out, 'stylesheets/custom.css の変数の名前を置き換えました（3 行'
        end
      end

      # --dry-run は行を見せるだけで、尋ねず、書き換えない
      def test_should_only_show_legacy_token_lines_on_dry_run
        within_project do |scaffold|
          write('.', 'stylesheets/custom.css', LEGACY_CUSTOM_CSS)
          write_lock

          out, = capture_io { run_upgrade(scaffold, dry_run: true) }

          assert_includes out, '置き換えます（3 行）'
          assert_includes out, '--dry-run のため置き換えません'
          refute_includes out, '書き換えますか？'
          assert_equal LEGACY_CUSTOM_CSS, File.read('stylesheets/custom.css')
        end
      end

      # ================================================================
      # 1.x の配置からの移行（v2-migration-plan.md §5.2・§5.3。S11a）
      # ================================================================

      V1_THEME_CSS = ":root { --theme-accent: green; }\n"
      V1_COMPONENTS_CSS = ".column { border: 1px solid; }\n"
      AUTHOR_COMPONENTS_CSS = ".column { border: 2px dashed; }\n"

      # 1.x の雛形から作った本と、2.0 の配置のミニ雛形を組む。
      # theme.css は雛形のまま・components.css は著者が直した・雛形の扉絵 2 枚（うち 1 枚は著者が差し替え）・
      # 著者が足した画像 1 枚。lock は 1.x の雛形の中身を記録する
      def v1_project(scaffold, lock: true)
        write('.', 'stylesheets/theme.css', V1_THEME_CSS)
        write('.', 'stylesheets/components.css', AUTHOR_COMPONENTS_CSS)
        write('.', 'stylesheets/images/bundled/sakura.webp', "雛形の桜\n")
        write('.', 'stylesheets/images/bundled/ume.webp', "著者が差し替えた梅\n")
        if lock
          write_lock(scaffold_overrides: { 'stylesheets/components.css' => V1_COMPONENTS_CSS,
                                           'stylesheets/images/bundled/ume.webp' => "雛形の梅\n" })
        end
        # 著者が足した画像は lock に記録が無い（write_lock はその時点の全ファイルを雛形として記録する）
        write('.', 'stylesheets/images/my-door.webp', "著者の扉絵\n")
        write(scaffold, 'stylesheets/parts/box.css', ".column { border: 1px solid var(--book-color-accent); }\n")
        write(scaffold, 'themes/standard/theme.yml', "name: standard\ncontract: 1\n")
        write(scaffold, 'themes/standard/images/sakura.webp', "テーマの桜\n")
      end

      # --- 変えていない 1.x の CSS・画像は消し、変えた CSS は _v1/ へ移し、2.0 の配置を置く ---
      def test_should_migrate_v1_stylesheets_to_the_new_layout
        within_project do |scaffold|
          v1_project(scaffold)

          out, = with_stdin("y\n") { capture_io { run_upgrade(scaffold) } }

          assert_includes out, '1.x の配置から 2.0 の配置へ移します'
          assert_match(%r{削除\s+stylesheets/theme\.css}, out)
          assert_match(%r{退避\s+stylesheets/components\.css}, out)
          refute_path_exists 'stylesheets/theme.css'
          assert_equal AUTHOR_COMPONENTS_CSS, File.read('stylesheets/_v1/components.css'), '著者の変更は中身ごと移すべき'
          refute_path_exists 'stylesheets/components.css'
          refute_path_exists 'stylesheets/images/bundled/sakura.webp'
          assert_equal "著者が差し替えた梅\n", File.read('stylesheets/images/bundled/ume.webp'), '差し替えた画像は残すべき'
          assert_equal "著者の扉絵\n", File.read('stylesheets/images/my-door.webp'), '著者が足した画像は残すべき'
          assert_path_exists 'stylesheets/parts/box.css'
          assert_path_exists 'themes/standard/theme.yml'

          lock = ScaffoldLock.read('.')
          refute lock[:files].key?('stylesheets/theme.css'), '1.x の雛形のファイルは lock から外すべき'
          assert lock[:files].key?('stylesheets/parts/box.css')
          assert_includes out, '変更のあった 1 ファイルを stylesheets/_v1/ へ移しました'
          assert_includes out, 'stylesheets/custom.css へ写してください'
          assert_includes out, 'stylesheets/_v1/components.css（1.x で読んでいたページ: :is(body.chapter, body.appendix, body.preface, body.postface)）'
          assert_includes out, '選択子の前に、読んでいたページを付けてください（例: :is(body.chapter, body.appendix, body.preface, body.postface) .book-title）'
          refute_includes out, 'diff -u', '1.x の gem がなければ差分のコマンドは示さない'
          refute V1Migration.legacy?, '移した後は 1.x の本と見なさない'
        end
      end

      # --- 雛形の画像を全部消したら、空いたディレクトリも消す ---
      def test_should_remove_emptied_image_directories
        within_project do |scaffold|
          write('.', 'stylesheets/theme.css', V1_THEME_CSS)
          write('.', 'stylesheets/images/bundled/sakura.webp', "雛形の桜\n")
          write_lock
          write(scaffold, 'stylesheets/parts/box.css', ".column {}\n")

          with_stdin("y\n") { capture_io { run_upgrade(scaffold) } }

          refute_path_exists 'stylesheets/images/bundled'
        end
      end

      # --- 確認に「いいえ」と答えると、何も変えない（§4.3 の完了の条件 2） ---
      def test_should_change_nothing_when_the_migration_is_declined
        within_project do |scaffold|
          v1_project(scaffold)
          before = Dir.glob('**/*', File::FNM_DOTMATCH).select { File.file?(it) }.to_h { [it, File.read(it)] }

          out, = with_stdin("n\n") { capture_io { run_upgrade(scaffold) } }

          after = Dir.glob('**/*', File::FNM_DOTMATCH).select { File.file?(it) }.to_h { [it, File.read(it)] }
          assert_includes out, '中止しました（ファイルは変更していません）'
          assert_equal before, after
        end
      end

      # --- 1.x からの移行は、--yes でも全体の確認を尋ねる ---
      def test_should_ask_before_migrating_even_with_yes
        within_project do |scaffold|
          v1_project(scaffold)

          out, = with_stdin("n\n") { capture_io { run_upgrade(scaffold, yes: true) } }

          assert_includes out, '適用しますか？'
          assert_path_exists 'stylesheets/theme.css'
          refute_path_exists 'stylesheets/parts/box.css'
        end
      end

      # --- --dry-run は削除と退避を計画に載せ、何も書かない ---
      def test_should_show_the_migration_in_dry_run_without_writing
        within_project do |scaffold|
          v1_project(scaffold)

          out, = capture_io { run_upgrade(scaffold, dry_run: true) }

          assert_match(%r{退避\s+stylesheets/components\.css\s+（変更あり → stylesheets/_v1/）}, out)
          assert_includes out, '→ stylesheets/_v1/components.css（2.0 では読みません）'
          assert_includes out, '削除 2 件・退避 1 件'
          assert_path_exists 'stylesheets/theme.css'
          refute_path_exists 'stylesheets/_v1'
        end
      end

      # --- lock の無い本でも、インストール済みの 1.x の gem の雛形と同じなら変えていないと見なす ---
      def test_should_treat_files_matching_an_installed_v1_scaffold_as_unchanged
        within_project do |scaffold|
          v1_project(scaffold, lock: false)
          gem_home = File.join(Dir.tmpdir, "vs-v1-gem-#{Process.pid}")
          write_gem_base(gem_home, 'stylesheets/theme.css', V1_THEME_CSS)
          write_gem_base(gem_home, 'stylesheets/images/bundled/sakura.webp', "雛形の桜\n")

          begin
            with_stdin("y\n") { capture_io { run_upgrade(scaffold, gem_paths: [gem_home]) } }
          ensure
            FileUtils.rm_rf(gem_home)
          end

          refute_path_exists 'stylesheets/theme.css'
          refute_path_exists 'stylesheets/images/bundled/sakura.webp'
          assert_path_exists 'stylesheets/_v1/components.css', 'どの雛形とも違うファイルは移すべき'
        end
      end

      # --- 1.x の gem が残っていれば、移したファイルと元の雛形の差分を見るコマンドを示す ---
      def test_should_show_how_to_diff_retired_stylesheets_against_the_v1_scaffold
        within_project do |scaffold|
          v1_project(scaffold)
          write('.', 'stylesheets/table.css', "table { width: 90%; }\n")
          write_lock(scaffold_overrides: { 'stylesheets/components.css' => V1_COMPONENTS_CSS,
                                           'stylesheets/table.css' => "table {}\n",
                                           'stylesheets/images/bundled/ume.webp' => "雛形の梅\n" })
          gem_home = File.join(Dir.tmpdir, "vs-v1-diff-#{Process.pid}")
          write_gem_base(gem_home, 'stylesheets/components.css', V1_COMPONENTS_CSS)
          write_gem_base(gem_home, 'stylesheets/table.css', "table {}\n")

          out, = begin
            with_stdin("y\n") { capture_io { run_upgrade(scaffold, gem_paths: [gem_home]) } }
          ensure
            FileUtils.rm_rf(gem_home)
          end

          original = File.join(gem_home, 'gems', 'vivlio-starter-0.9.0', 'lib', 'project_scaffold', 'stylesheets')
          assert_includes out, "for f in components.css table.css; do diff -u #{original}/$f stylesheets/_v1/$f; done"
        end
      end

      # --- Git の作業ツリーにコミットしていない変更があれば、移す前に止める ---
      def test_should_stop_migrating_when_the_git_tree_has_uncommitted_changes
        within_project do |scaffold|
          v1_project(scaffold)
          git = ->(*args) { Open3.capture2e('git', *args) }
          git.('init', '-q')
          git.('add', '-A')
          git.('-c', 'user.name=t', '-c', 'user.email=t@example.com', 'commit', '-qm', 'init')
          write('.', 'stylesheets/theme.css', ":root { --theme-accent: red; }\n")

          code = nil
          out, = with_stdin("y\n") { capture_io { code = run_upgrade(scaffold) } }

          assert_equal 1, code
          assert_includes out, 'コミットしていない変更をコミットしてください'
          assert_includes out, 'M stylesheets/theme.css'
          refute_path_exists 'stylesheets/parts/box.css'
        end
      end

      # --- 2.0 で行内の属性として読まれる `[文字]{.class}` を、コードの外だけから探して示す（§5.2）。
      #     行末の、段落に付けるクラス（`…[用語]{.text-right}`・`…[用語]{.aki}`）は 1.x と同じに組まれるので数えない ---
      def test_should_report_inline_attribute_sequences_outside_code
        within_project do |scaffold|
          v1_project(scaffold)
          write('.', 'contents/10-intro.md', <<~MD)
            # はじめに

            [注意]{.red} と書いた行
            `[コード]{.x}` の中は数えない
            右に寄せる段落の[用語]{.text-right}
            下を空ける段落の[用語]{.aki}

            ```
            [フェンス]{.x}
            ```
          MD

          out, = with_stdin("y\n") { capture_io { run_upgrade(scaffold) } }

          assert_includes out, '原稿に「[文字]{.class}」の形が 1 か所あります'
          assert_includes out, 'contents/10-intro.md:3 - [注意]{.red} と書いた行'
          refute_includes out, '1.x と同じに組むには'
          refute_includes out, 'フェンス]'
        end
      end

      # package.json の行の下には、著者が使うツール（devDependencies）の版の変化を並べる。
      # 脆弱性への対策で固定している dependencies・overrides の版は添えない
      def test_should_show_tool_version_changes_for_package_json
        package = lambda do |cli, core|
          JSON.pretty_generate('devDependencies' => { '@vivliostyle/cli' => cli, '@vivliostyle/vfm' => '^2.7.2' },
                               'dependencies' => { '@vivliostyle/core' => core })
        end
        within_project do |scaffold|
          write('.', 'package.json', package.('11.3.3', '^2.45.1'))
          write_lock
          write(scaffold, 'package.json', package.('11.6.0', '^2.47.0'))

          out, = capture_io { run_upgrade(scaffold, dry_run: true) }

          assert_match(/更新   package\.json +（著者は未変更）\n {12}Vivliostyle CLI 11\.3\.3 → 11\.6\.0\n/, out)
        end
      end

      def test_should_keep_plain_note_when_tool_versions_do_not_change
        within_project do |scaffold|
          write('.', 'package.json', JSON.pretty_generate('devDependencies' => { '@vivliostyle/cli' => '11.6.0' }))
          write_lock
          write(scaffold, 'package.json', JSON.pretty_generate('devDependencies' => { '@vivliostyle/cli' => '11.6.0' },
                                                               'overrides' => { 'tar' => '>=7.5.22' }))

          out, = capture_io { run_upgrade(scaffold, dry_run: true) }

          assert_match(/更新   package\.json +（著者は未変更）\n(?! )/, out)
        end
      end

      private

      # 色付け判定（diff_color_enabled?）の DI 用スタブ
      FakeIO = Data.define(:tty) do
        def tty? = tty
      end

      # 著者と雛形が別の場所を変えた 2 つの内容を作る（添字は 0 起点）
      def two_sided_change(mine_at:, theirs_at:, size: 40)
        mine   = (1..size).map { "line #{it}" }
        theirs = mine.dup
        mine[mine_at]     = "わたしの #{mine_at + 1} 行目"
        theirs[theirs_at] = "雛形の #{theirs_at + 1} 行目"
        ["#{mine.join("\n")}\n", "#{theirs.join("\n")}\n"]
      end

      # 表示行を得る（unified_diff は 雛形パス・現物パス の順で受ける）
      def diff_lines(current, scaffold_new)
        Dir.mktmpdir do |dir|
          File.write(File.join(dir, 'new'), scaffold_new)
          File.write(File.join(dir, 'current'), current)
          UpgradeCommands.send(:unified_diff, File.join(dir, 'new'), File.join(dir, 'current'))
        end
      end

      # ミニ雛形＋プロジェクトディレクトリを用意し、プロジェクト直下で yield する
      def within_project
        Dir.mktmpdir do |dir|
          scaffold = File.join(dir, 'scaffold')
          project  = File.join(dir, 'project')
          # プロジェクトの目印（著者データ領域なので upgrade は触らない）
          write(scaffold, 'config/book.yml', "book:\n  main_title: \"{{MAIN_TITLE}}\"\n")
          write(project, 'config/book.yml', "book:\n  main_title: \"わたしの本\"\n")
          Dir.chdir(project) { yield scaffold }
        end
      end

      # 雛形追従フェーズだけを検証する（自己更新はフラグで、ツール更新はスタブで遮断）。
      # gem_paths は既定で空——実際にインストール済みの gem を祖先の候補にすると、
      # 開発機に何が入っているかでテストの結果が変わる
      def run_upgrade(scaffold, dry_run: false, yes: false, gem_paths: [], deps: nil, tool_output: nil)
        UpgradeCommands.scaffold_source = scaffold
        UpgradeCommands.tool_deps = deps
        ScaffoldBase.gem_paths = gem_paths
        update_tools = lambda do |*, **|
          puts tool_output if tool_output
          0
        end
        DoctorCommands::ToolUpgrader.stub(:run!, update_tools) do
          UpgradeCommands.run_from_command(FakeCmd.new(options: { dry_run:, yes:, skip_self_update: true }))
        end
      ensure
        UpgradeCommands.scaffold_source = nil
        UpgradeCommands.tool_deps = nil
        ScaffoldBase.gem_paths = nil
      end

      # 祖先・著者・雛形の 3 つを作る。著者は先頭・雛形は末尾を変える（＝離れた変更）
      def three_way_sources(size: 12)
        base   = (1..size).map { |n| "line #{n}" }
        mine   = base.dup
        theirs = base.dup
        mine[0]          = 'わたしの 1 行目'
        theirs[size - 1] = "雛形の #{size} 行目"
        [base, mine, theirs].map { "#{it.join("\n")}\n" }
      end

      # 共通祖先をプロジェクト内の保存基準（経路 B）として置く
      def write_base(relative, content)
        write(File.join('.cache', 'vs', 'scaffold-base'), relative, content)
      end

      # 旧版 gem を模した GEM_HOME を作り、その雛形へ祖先を置く（経路 A）
      def write_gem_base(gem_home, relative, content)
        write(File.join(gem_home, 'gems', 'vivlio-starter-0.9.0', 'lib', 'project_scaffold'), relative, content)
        gem_home
      end

      def write(root, relative, content)
        path = File.join(root, relative)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, content, encoding: 'utf-8')
      end

      def digest(content) = "sha256:#{Digest::SHA256.hexdigest(content)}"

      # 展開時点の lock を組み立てる。既定では「現在の現物＝展開時の雛形」とみなし、
      # scaffold_overrides で「展開時の雛形はこの内容だった」を上書き指定できる。
      def write_lock(scaffold_overrides: {})
        files = Dir.glob('**/*', base: '.').select { File.file?(it) }.to_h { [it, digest(File.read(it))] }
        scaffold_overrides.each { |relative, content| files[relative] = digest(content) }
        ScaffoldLock.write('.', version: '0.9.0', files:)
      end

      def with_stdin(input)
        $stdin = StringIO.new(input)
        yield
      ensure
        $stdin = STDIN
      end

      # 雛形から外したファイルの「配った版」を、テストで書く中身に差し替える
      # （本物の版は 1 万語の辞書なので、テストに置かない）
      def stub_const_digests(contents)
        original = ScaffoldLock::RETIRED_FILES
        stubbed = original.to_h do |path, file|
          [path, contents.key?(path) ? file.with(digests: [digest(contents[path])]) : file]
        end
        ScaffoldLock.send(:remove_const, :RETIRED_FILES)
        ScaffoldLock.const_set(:RETIRED_FILES, stubbed.freeze)
        yield
      ensure
        ScaffoldLock.send(:remove_const, :RETIRED_FILES)
        ScaffoldLock.const_set(:RETIRED_FILES, original)
      end

      # ツール更新・自己更新用の Deps スタブ（ネットワーク・外部コマンドを遮断）。
      # 素の StringIO は tty? が false のため、既定で非対話環境として振る舞う。
      def stub_tool_deps(fetch: {}, run_ok: {}, executed: [])
        DoctorCommands::ToolUpgrader::Deps.new(
          run: lambda { |cmd|
            executed << cmd
            run_ok.fetch(cmd, true)
          },
          capture: ->(_cmd) { ['', false] },
          fetch: ->(url) { fetch[url] },
          stdin: StringIO.new
        )
      end
    end
  end
end
