# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/build/epub_builder.rb
# ================================================================
# 責務:
#   EPUB 出力に必要な中間ファイルを生成する。
#   - EPUB 専用 entries.js（目次・裏表紙を除外）
#   - EPUB 専用 vivliostyle.config.js（cover / output を EPUB 用に調整）
#
# 仕様書: epub_output_spec.md
#
# 設計方針:
#   - PDF 用の vivliostyle.config.js を直接書き換えず、
#     EPUB 専用の設定ファイル vivliostyle.config.epub.js を生成する。
#   - これにより PDF ビルドへの副作用を完全に排除する。
# ================================================================

require 'cgi'
require 'digest'
require 'fileutils'
require 'open3'
require 'tmpdir'
require_relative '../doctor'
require_relative '../entries'
require_relative '../code_line_blocks'
require_relative '../units'
require_relative 'derived_image'
require_relative 'derived_svg'
require_relative 'variant_glyph_font'
require_relative 'vivliostyle_config_writer'
require_relative 'heading_image_composer'
require_relative 'math_text_renderer'
require_relative '../post_process/html_parser'
require_relative '../pre_process/frontmatter_generator'
require_relative '../pre_process/generated_asset_cache'
require_relative '../pre_process/book_settings_css'

module VivlioStarter
  module CLI
    module Build
      # EPUB ビルド用の中間ファイル生成モジュール
      module EpubBuilder
        # EPUB 専用設定ファイル名
        EPUB_CONFIG_FILE  = 'vivliostyle.config.epub.js'
        # EPUB 専用 entries ファイル名
        EPUB_ENTRIES_FILE = 'entries.epub.js'
        # EPUB デフォルト出力ファイル名
        EPUB_OUTPUT_FILE  = 'output.epub'
        # EPUB へ同梱する book-settings.css の配置先（消費者 dir 直下）。
        # 生成物の正規の置き場は .cache/vs/ だが、EPUB パッケージルート（= 消費者 dir）の
        # 外にあるため、dir 直下へ url() を組み替えた変種をコピーして同梱する（§7.2 → P4 §5.4）。
        EPUB_BOOK_SETTINGS_FILE = 'book-settings.css'

        # EPUB で除外する特殊ページ
        # 目次は EPUB リーダーが自動生成するため不要
        EXCLUDED_BASENAMES = %w[_toc].freeze

        # 題を持たない HTML の、目次に出す題。奥付は <title> が無く、そのままではファイル名が出る。
        EPUB_ENTRY_TITLES = { '_colophon' => '奥付' }.freeze

        # @page マージンボックス（@bottom-center 等）と @footnote at-rule を検出する正規表現。
        # epubcheck はこれらの構文そのものを CSS-008 ERROR として拒否する
        # （@footnote は Vivliostyle が float: footnote 要素を収めるマージン at-rule）。
        # いずれも 1 段ネスト（`@bottom-center { content: ...; }`）を前提に非貪欲で本体を捕捉する。
        # `margin-bottom` 等のプロパティ名（先頭 @ 無し）には誤マッチしない。
        MARGIN_BOX_PATTERN = /@(?:(?:top|bottom|left|right)-[a-z-]+|footnote)\s*\{[^{}]*\}/

        # @font-face ブロックを検出する正規表現（1 段ネスト前提）。
        # フォント非埋め込み時、EPUB から fonts/ を除外すると src の参照が切れて
        # RSC-007 になるため、EPUB パッケージ内 CSS から @font-face ごと除去する。
        FONT_FACE_PATTERN = /@font-face\s*\{[^{}]*\}/

        # 非埋め込みでも保持する @font-face。keyfont（keyfont_asset? で実体も同梱される）と、
        # Kindle の異体字の 1 字書体（apply_variant_glyph_fonts_for_kindle! が消費者 dir へ書く）。
        KEPT_FACE_PATTERN = /font-family:\s*["']?(?:keyfont\b|vs-variant-)/i

        # fonts/ 配下を参照する @import を検出する正規表現。
        # page-settings.css は FontManager 生成の `@import url("fonts/google-fonts.css")`
        # を持つ。非埋め込みで fonts/ を除外すると参照切れ（RSC-007）になるため、
        # @font-face とあわせて EPUB 内 CSS から除去する。
        FONT_IMPORT_PATTERN = /@import\s+url\(\s*["']?fonts\/[^"')]+["']?\s*\)\s*;?/

        # インライン <style> 内の `--xxx: url(...webp)...;` 宣言を 1 つ検出する正規表現。
        # WEBP_URL_PATTERN の `[a-zA-Z-]+` はカスタムプロパティ名の数字（例 --h3-marker）で
        # 途中切れし `--h3` 断片を残して CSS-008 を生むため、プロパティ名を `[\w-]+`（数字込み）で
        # 丸ごと拾う専用パターンを用いる（strip_webp_inline_styles_for_kindle! で使用）。
        INLINE_WEBP_DECL_PATTERN = /[\w-]+\s*:\s*[^;{}]*url\([^)]*\.webp[^)]*\)[^;}]*;?/i

        # `url(....webp)` を含む CSS 宣言を 1 つ検出する正規表現（1 宣言＝1 マッチ）。
        # WebP は Kindle の EPUB へ同梱しない（localize_assets! が除外）ため、CSS の
        # `background-image: url(...webp)` や `--frontispiece-image: url(...webp)` が参照切れ
        # （RSC-007 / Kindle W14010）になる。これらの背景はリフロー EPUB で元々描画されない
        # （扉絵/節絵は合成画像へ置換済み）ので、宣言ごと EPUB 内 CSS から除去する。
        # `[^;{}]*` で宣言境界を跨がず、`url(...)` 内は `[^)]*` で 1 つの url に限定する。
        WEBP_URL_PATTERN = /[a-zA-Z-]+\s*:\s*[^;{}]*url\([^)]*\.webp[^)]*\)[^;}]*;?/i

        # `url("data:…")` を含む CSS 宣言を 1 つ検出する正規表現（1 宣言＝1 マッチ）。
        # Kindle Previewer は同梱 CSS の data URI を `W14224: 無効な datauri` として拾う。
        # 本書で唯一これに当たるのはチェックボックスの鉤（`chapter-common.css`）だが、
        # **Kindle ではそもそも実体の文字（□ / ■）へ差し替わるので描画されない**。
        # 警告だけが残るので、Kindle 向けの CSS からは宣言ごと落とす。
        # 境界の取り方は WEBP_URL_PATTERN と同じ（宣言を跨がず、url は 1 つに限定）。
        # `%r{…}` は使わない——`[^;}]` の `}` が区切りとして閉じてしまい、正規表現が途中で切れる。
        DATA_URI_DECL_PATTERN = /[a-zA-Z-]+\s*:\s*[^;{}]*url\(["']?data:[^)]*\)[^;}]*;?/i

        # techbook の絵文字画像 <img class="... vs-emoji ...">  を検出する正規表現。
        # 絵文字画像化（twemoji SVG 差し替え）は Chromium が PDF で絵文字を Type 3 化する
        # 障害への対策で、PDF 専用。EPUB はリフロー型で Type 3 が存在せず、リーダーの
        # カラー絵文字で描画されるため、EPUB 経路では alt の元絵文字へ戻す（Fix-8）。
        # 囲み数字（vs-circled-number）は alt が数字でアクセント色付き画像のため除外する。
        EMOJI_IMG_PATTERN = /<img\b[^>]*\bclass="[^"]*\bvs-emoji\b[^"]*"[^>]*>/

        module_function

        # ================================================================
        # ワークスペース消費者 dir（P4 段階 4・実験 E2 の確定案）
        # ================================================================
        # EPUB/Kindle はそれぞれ .cache/vs/build/{epub,kindle}/ で完結する。
        # html/ の原本から asset_prefix を剥がしてステージし、参照資産を dir 内へ
        # ローカライズ（選択コピー）することで、entryContext = dir がそのまま
        # EPUB パッケージルートになる（dot-dir 混入が構造的に起こらない・§4-1）。
        # ================================================================

        # html/ の全 HTML を消費者 dir へ展開する（asset_prefix 剥がし）。
        # 剥がした後の参照（stylesheets/… ・images/…）は dir 基準の相対となり、
        # ローカライズされた資産と対応する。章間リンクは同一 dir 内のため不変。
        #
        # `data-vs-source` も外す。詰めた SVG（image-trim-spec.md §3.4）が PDF の書体の差し替えへ
        # 渡すための控えで、ビルド機のパスを EPUB に残す理由はない。
        #
        # @param dir [String] 消費者 dir（BUILD_EPUB_DIR / BUILD_KINDLE_DIR）
        def stage_consumer_htmls!(dir)
          FileUtils.mkdir_p(dir)
          Dir.glob(File.join(Common::BUILD_HTML_DIR, '*.html')).each do |src|
            content = File.read(src, encoding: 'utf-8').gsub(Common::ASSET_PREFIX, '')
                          .gsub(/\s+data-vs-source="[^"]*"/, '')
            File.write(File.join(dir, File.basename(src)), content, encoding: 'utf-8')
          end
        end

        # EPUB が参照する資産を消費者 dir 内へローカライズする（E2: 選択コピーが必須。
        # copyAsset は entryContext 配下を全同梱するため、「必要物だけを dir に置く」ことが
        # そのままパッケージ内容の選択になる。旧 copyAsset.excludes の知識はここへ移した）。
        # - images/**: _epub_assets/ と headings/ は除外（消費者 dir 内へ直接生成されるため、
        #   ルートの stale な残骸を拾わない）。kindle は WebP も除外（transcode 済み・非対応）。
        # - stylesheets/**: twemoji 直下 svg（絵文字マスター・プレーン復元で未参照）と
        #   フォント実体（非埋め込み時）を除外。kindle は WebP も除外（CSS 参照は sanitize が除去）。
        # - theme-images/**: 生成バリアント webp（生成キャッシュ）のうち book-settings.css が
        #   参照する分を同梱（:epub のみ・移設仕様 §3.2）。
        # - カバー画像: embed 有効時のみ dir/covers/ へコピー（cover は entryContext 基準で解決）。
        #
        # @param dir [String] 消費者 dir
        # @param flavor [Symbol] :epub / :kindle
        def localize_assets!(dir, flavor:)
          copy_asset_tree!(Common.images_dir, dir, flavor:) { localized_image?(it, flavor) }
          # ビルド生成画像（数式 SVG）は workspace の html/images/ 配下から同梱する（P4b §2.3）。
          # EPUB 内の最終パスは images/math/… でルートの著者画像と同一階層に収まる。
          copy_asset_tree!(File.join(Common::BUILD_HTML_DIR, 'images'), dir, dest_root: 'images', flavor:) do
            localized_image?(it, flavor)
          end
          copy_asset_tree!(Common.stylesheets_dir, dir, flavor:) { localized_stylesheet?(it, flavor) }
          drop_unresolvable_font_imports!(dir)
          localize_theme_variant_images!(dir, flavor)
          localize_cover_image!(dir, flavor)
          Common.log_info("[EPUB] 参照資産を #{dir} 内へローカライズしました（flavor: #{flavor}）")
        end

        # 運ばなかった fonts/ を指す @import を、ローカライズ後の CSS から外す。
        #
        # **Vivliostyle へ渡す前に外す必要がある。** 同じ除去を EPUB 内の CSS に対しても
        # sanitize_epub_css! が行うが、あちらが走るのは vivliostyle build の**後**である。
        # 11.0.2 までは解決できない @import を黙って無視していたので後片付けで足りていたが、
        # 11.3.3 は build の時点で解決を試み、失敗すると EPUB 生成ごと止める（実測）。
        #
        #   ERROR Failed to resolve the CSS imports: …/stylesheets/page-settings.css
        #   Could not resolve the CSS import: fonts/google-fonts.css
        #
        # フォントを埋め込む設定なら fonts/ ごと運んでいるので、外す必要はない。
        #
        # @param dir [String] ローカライズ先ディレクトリ
        def drop_unresolvable_font_imports!(dir)
          return if embed_fonts?

          Dir.glob(File.join(dir, 'stylesheets', '**', '*.css')).each do |css|
            source = File.read(css)
            stripped = source.gsub(FONT_IMPORT_PATTERN, '')
            next if stripped == source

            File.write(css, stripped)
            Common.log_debug("[EPUB] 参照切れの @import を外しました: #{css}")
          end
        end

        # 生成バリアント webp（.cache/vs/theme-images/）を dir/theme-images/ へ同梱する。
        # 旧配置（stylesheets/images/**）では stylesheets コピーへの相乗りで同梱されていたが、
        # 生成キャッシュへの移設で相乗りが消えたため、book-settings.css が url() で参照する
        # 分だけを選択コピーする（キャッシュに溜まった他テーマの変種を運ばない）。
        # url は CSS 位置からの相対のため組替不要（cache 内でもパッケージ内でも
        # 'theme-images/…' のまま解決する・移設仕様 §3.2）。
        # kindle は WebP 非対応で url() ごと sanitize_epub_css! が除去するためスキップする。
        def localize_theme_variant_images!(dir, flavor)
          return if flavor == :kindle

          source = PreProcessCommands::BookSettingsCss.output_path
          return unless File.exist?(source)

          css = File.read(source, encoding: 'utf-8')
          css.scan(%r{url\(\s*["']?(theme-images/[^"')\s]+)["']?\s*\)}).flatten.uniq.each do |rel|
            src = File.join(Common.cache_dir, rel)
            next unless File.exist?(src)

            dest = File.join(dir, rel)
            FileUtils.mkdir_p(File.dirname(dest))
            # 章扉・節絵も画面幅で頭打ちにする（2880px は 2048px 画面には過剰）。
            # ページ全面に敷かれるので割合は 1.0 になり、実質は上限だけが効く。
            copy_asset!(src, dest, flavor)
          end
        end

        # src_root 配下のファイルを、フィルタ（root からの相対パスを yield）を通して
        # dir/dest_root/ へミラーコピーする。dest_root 既定は src_root（cwd 相対の著者資産は
        # そのままの相対階層で dir 下へ接がる）。ワークスペース配下の生成物は src_root が
        # 深い絶対的相対になるため dest_root: 'images' 等で置き場を明示する（P4b §2.3）。
        def copy_asset_tree!(src_root, dir, dest_root: src_root, flavor: nil)
          return unless Dir.exist?(src_root)

          Dir.glob(File.join(src_root, '**', '*')).each do |src|
            next unless File.file?(src)

            rel = src.delete_prefix("#{src_root}/")
            next unless yield(rel)

            dest = File.join(dir, dest_root, rel)
            FileUtils.mkdir_p(File.dirname(dest))
            copy_asset!(src, dest, flavor)
          end
        end

        # 画面幅に対して過剰な画素数を落としてコピーする。画像以外はそのまま複製する。
        #
        # **リフローでは「組んでから測る」ができない。** ページが確定せず、表示幅は端末・
        # フォントサイズ・向きで変わるからである。しかし**版面に対する割合は組版系によらない**
        # ——版面の半分に並べた見本は EPUB でも画面の半分を占める。そこで PDF 側で測った割合
        # （`DerivedImage.viewport_target`）を画面幅に掛けて必要画素数を出す。`width=30%` の
        # 指定も 2 列に並べた表も、PDF の測定に既に現れている。
        #
        # PDF を組んでいなければ画面幅そのものが上限になる（＝安全側）。
        def copy_asset!(src, dest, flavor)
          edge = shrink_edge_for(src, flavor)
          return FileUtils.cp(src, dest) unless edge

          shrunk = system('magick', src, '-auto-orient', '-resize', "#{edge}x#{edge}>", '-strip', dest,
                          out: File::NULL, err: File::NULL) && File.size?(dest)
          # 変換に失敗しても運ばないより運ぶほうがよい（画像が欠けるより重いほうがまし）
          FileUtils.cp(src, dest) unless shrunk
        end

        # 縮小が要るなら長辺（px）を、要らなければ nil を返す。
        def shrink_edge_for(src, flavor)
          return nil unless src.match?(/\.(webp|png|jpe?g)\z/i)

          viewport = flavor == :kindle ? KINDLE_IMAGE_MAX_EDGE : EPUB_IMAGE_MAX_EDGE
          width, height = Common.image_size(src)
          return nil unless width&.positive?

          edge = DerivedImage.viewport_target(width, height, viewport)
          edge < [width, height].max ? edge : nil
        end

        # images/ 配下でローカライズ対象とするか（rel は images/ からの相対パス）。
        # 図解注釈（showcase）の合成 SVG・mermaid 図の SVG は、localize_showcase_images! が
        # 参照を対のラスターへ差し替え済みで未参照になるため、両フレーバとも同梱しない
        # （パッケージ肥大の防止・explanatory-diagram-spec §7.9・mermaid-diagram-spec §4.4）。
        def localized_image?(rel, flavor)
          return false if rel.start_with?("#{EPUB_ASSETS_REL_SUBDIR}/", "#{HEADINGS_REL_SUBDIR}/")
          return false if rel.start_with?("#{SHOWCASE_REL_SUBDIR}/", "#{MERMAID_REL_SUBDIR}/") && rel.match?(/\.svg\z/i)
          return false if flavor == :kindle && talk_avatar_asset?(rel)
          return false if flavor == :kindle && rel.match?(/\.webp\z/i)

          true
        end

        # 会話文のアバター（著者が置いた images/characters/… と自動生成の images/talk-avatars/…）。
        # Kindle は decorate_talk_for_kindle! が <img> ごと除去して inline 形式へ組み替えるため、
        # どのみち表示されない。WebP は既に拡張子で弾かれるが、png/jpg のアバターも
        # 未参照のまま同梱されてパッケージを太らせるので、サブディレクトリごと除外する。
        def talk_avatar_asset?(rel)
          rel.start_with?("#{TALK_CHARACTERS_REL_SUBDIR}/", "#{TALK_AVATARS_REL_SUBDIR}/")
        end

        # stylesheets/ 配下でローカライズ対象とするか（rel は stylesheets/ からの相対パス）。
        # twemoji 直下の絵文字マスターは restore_plain_emoji_for_epub! がプレーン絵文字へ
        # 戻すため未参照になる。両フレーバで除外する（vs-techbook/ サブツリーの囲み数字等は
        # 実際に参照されるので同梱維持）。**形式を問わず直下を丸ごと外す** —— 以前は
        # `\Atwemoji/[^/]+\.svg\z` と svg 限定だったため、実体である webp 3689 件（約 3MB）が
        # 未参照のままクリーン EPUB へ同梱され続けていた（Kindle は WebP 除外で偶然弾けていた）。クリーン EPUB（:epub）は
        # WebP を高画質のまま同梱維持する ── EPUB 3.3 では image/webp がコアメディアタイプ（§4）。
        def localized_stylesheet?(rel, flavor)
          return false if rel.match?(%r{\Atwemoji/[^/]+\z})
          return keyfont_asset?(rel) if rel.start_with?('fonts/') && !embed_fonts?
          return false if flavor == :kindle && rel.match?(/\.webp\z/i)

          true
        end

        # フォント非埋め込みの既定でも同梱する keyfont 資産（kbd キーキャップ描画用 TTF・約 90KB）。
        # 本文フォントと違いリーダー側に代替が存在せず、非同梱だと 〘Ctrl〙 が素の等幅文字へ
        # 落ちるため、この 1 書体だけ実体を運ぶ（sanitize_epub_css! も対の @font-face を保持する）。
        # OTF は PDF の Type 3 回避で TTF へ変換する前の原本なので運ばない（ライセンス表記は
        # gem 同梱の stylesheets/fonts/Keyboard_font/LICENSE* を正とする）。
        def keyfont_asset?(rel)
          rel.start_with?('fonts/Keyboard_font/') && rel.end_with?('.ttf')
        end

        # 表紙埋め込みが有効なフレーバに限り、カバー画像を dir/covers/ へコピーする。
        # config の cover: './covers/…' は entryContext 基準で解決されるため（CLI 実装確認済み）、
        # パッケージに必要なのは埋め込み対象の 1 枚のみ（frontcover/backcover PNG は同梱しない）。
        # コピー元は生成キャッシュ・コピー先は config が指すパッケージ内 covers/ 固定
        # （ソース相対を dest に流用しない・移設仕様 §3.2）。
        def localize_cover_image!(dir, flavor)
          embed = flavor == :kindle ? Common.kindle_embed? : Common.epub_embed?
          return unless embed

          cover = resolve_cover_image_path
          return unless cover && File.exist?(cover)

          dest = File.join(dir, 'covers', File.basename(cover))
          FileUtils.mkdir_p(File.dirname(dest))
          # **表紙は本文画像の上限を適用しない。** ストアが表紙に固有の寸法を求めており
          # （KDP の推奨は長辺 2560px で、既定の 1600×2560 はまさにその値）、本文と同じ
          # 基準で落とすと要件を割る。得られるものも 1 枚ぶんしかない。
          FileUtils.cp(cover, dest)
        end

        # EPUB 用 entries.js を生成する
        # PDF 用の構成から目次・裏表紙を除外した EPUB 専用エントリを生成
        #
        # @param base_dir [String] ベースディレクトリ
        # @param entries [Array<TokenResolver::Entry>] ビルド対象の Entry 配列
        # @param flavor [Symbol] :epub（Kobo/Apple Books 向けクリーン）/ :kindle（Amazon 向け劣化）
        # @return [Array<String>] EPUB に含める HTML ファイルパスの配列
        def generate_epub_entries!(base_dir, entries, flavor: :epub)
          Common.log_action("[EPUB] entries.epub.js を生成しています…（flavor: #{flavor}）")

          chapter_htmls = collect_epub_htmls(base_dir, entries)

          if chapter_htmls.empty?
            Common.log_warn('[EPUB] 対象 HTML が見つかりません。スキップします。')
            return []
          end

          # --- Phase: 両フレーバ共通（XHTML 妥当性に必要な最小処理・§1-2）---
          # EPUB リフロー文脈の目印 vs-epub を全 body に付与（クリーン・Kindle 共通）。
          # クリーン EPUB のコード折返し等、PDF を壊さず EPUB だけに効かせる体裁の足場（§6 A 案）。
          mark_body_for_epub!(chapter_htmls)
          # 生成物 book-settings.css を消費者 dir 直下へ同梱（パッケージルート内へ・§7.2 → P4 §5.4）
          bundle_book_settings_for_epub!(chapter_htmls, base_dir)
          # 段落内脚注 span の重複 id を除去（XHTML の id 重複 ERROR を回避）
          strip_inline_footnote_ids_for_epub!(chapter_htmls)
          # テーブルの align 属性を style へ変換（XHTML5 で廃止された属性の ERROR を回避）
          rewrite_table_align_for_epub!(chapter_htmls)
          # 絵文字画像をプレーン絵文字へ復元（EPUB は Type 3 非該当。twemoji 非同梱で軽量化）
          restore_plain_emoji_for_epub!(chapter_htmls)
          # 扉絵（h1）・節絵（h2）の合成画像を注入。クリーンは高画質 SVG、Kindle は JPEG（§1-2）。
          inject_heading_images_for_epub!(chapter_htmls, flavor:)
          # 図解注釈（showcase）の参照を SVG→PNG へ差し替え（EPUB は SVG 内 base64 を運べない）
          localize_showcase_images!(chapter_htmls)
          # 左右に並べる囲み（side-by-side）は上下に積むので、中の図を PDF の片側の幅に抑える
          shrink_side_by_side_figures_for_epub!(chapter_htmls)
          # Prism の行番号付き pre を「1 論理行 = 1 ブロック＋ぶら下げインデント」へ変換（F 案・
          # epub-code-line-numbers-spec §2.1）。長行折返しでの番号ずれ（クリーン EPUB）と
          # テーブルセル起因の崩れ（Kindle）を同じ構造で解消するため、両フレーバ共通で行う。
          convert_code_blocks_for_epub!(chapter_htmls)
          # 脚注に番号を実テキストで注入する（両フレーバ共通）。
          decorate_footnotes_for_epub!(chapter_htmls)
          # 索引・用語集を EPUB 用に書き換え（空リンクに章の短い名前を挿入）。
          # 共通フェーズの最後に置く——このフェーズは「参照先 id が EPUB に実在するか」を
          # 照合して死リンクを解除する（RSC-012 恒常対策）ので、id を消しうる処理が
          # すべて終わったあとの DOM を見なければならない。以前は先頭に置いており、
          # あとから走る inject_heading_images_for_epub! が見出しの中身を
          # 合成画像へ差し替えた時点でアンカーが消え、照合をすり抜けた死リンクが
          # そのまま残っていた（実測 102 件）。
          post_process_index_glossary_for_epub!(chapter_htmls)

          # --- Phase: Kindle 専用 rewrite（クリーン EPUB は無改変のまま・§1-2）---
          # Kindle(KFX) は WebP・CSS Grid・position:absolute・var()・外部 CSS の画像サイズを解さない。
          # そこで body.vs-kindle マーカー配下で WebP→JPEG・画像 inline 制約・数式 px 化・
          # コード行番号の実テキスト注入・admonition ラベル注入を行う。クリーン EPUB（:epub）はこれを
          # 一切適用せず、::before 角タブ・var() テーマ色・WebP を維持した高品質 EPUB のままにする。
          if flavor == :kindle
            # 会話文のアイコン <img> 除去は WebP 変換より先に行う（除去される画像を
            # 変換して未使用の _epub_assets を作らないため）。
            decorate_talk_for_kindle!(chapter_htmls)
            # 残った <img> 参照 WebP を JPEG/PNG へ変換（<img> の出入り確定後＝扉絵/絵文字処理の後）。
            transcode_webp_images_for_epub!(chapter_htmls)
            # インライン <style> 内の webp url()（Techbook の Type3 対策マーカー）を除去（RSC-007 回避）。
            strip_webp_inline_styles_for_kindle!(chapter_htmls)
            mark_body_for_kindle!(chapter_htmls)
            restore_h3_markers_for_kindle!(chapter_htmls)
            constrain_layout_images_for_epub!(chapter_htmls)
            compose_pictures_for_kindle!(chapter_htmls)
            # 原稿の style 属性で変えた吹き出しの色を、吹き出しの段落へ色で書き込む（var() 非対応）。
            literalize_spot_balloon_colors_for_kindle!(chapter_htmls)
            # 蛍光ペンの style 属性の色を、背の色へ書き換える（変数を読まないため）。
            literalize_mark_colors_for_kindle!(chapter_htmls)
            # 単純なインライン数式を先にテキスト化する（フォントサイズ追従）。残った複雑な式には
            # 直後の convert_math_units_for_epub! が px フォールバックを効かせる（この順序が肝）。
            textify_simple_math_for_kindle!(chapter_htmls)
            # ディスプレイ数式は PNG で送る（テキスト化しない）。Σ・∫ を含む大きな式を
            # 独立行に組むのがディスプレイ数式の意図なので、組版を保つ。convert_math_units_for_epub!
            # より前に置き、差し替えた <img> にも px フォールバックが効くようにする。
            rasterize_display_math_for_kindle!(chapter_htmls)
            convert_math_units_for_epub!(chapter_htmls)
            keep_cell_math_inline_for_kindle!(chapter_htmls)
            align_code_cells_for_kindle!(chapter_htmls)
            inject_code_line_numbers_for_kindle!(chapter_htmls)
            decorate_admonitions_for_epub!(chapter_htmls)
            decorate_list_markers_for_epub!(chapter_htmls)
            layout_index_columns_for_kindle!(chapter_htmls)
            # 回転テーブルを PDF ページの画像へ差し替える（KFX は transform も
            # position:absolute も解さない）。PDF 枝の成果物を待つ点だけが他と違う。
            replace_rotate_tables_for_kindle!(chapter_htmls)
            # 異体字セレクタ付きの字を 1 字書体で出す（KFX はセレクタを読まない）。
            # ほかの書き換えでテキストノードが動き終わった後に置く。
            apply_variant_glyph_fonts_for_kindle!(chapter_htmls, base_dir)
          end

          write_epub_entries(base_dir, chapter_htmls)
          Common.log_success("[EPUB] entries.epub.js を生成しました（#{chapter_htmls.size} エントリ・flavor: #{flavor}）")
          chapter_htmls
        end

        # EPUB 専用 vivliostyle.config.js を生成する
        # cover.embed 設定に応じて表紙画像の埋め込みを制御
        #
        # パス表記の規則（実験 E1/E2 で確定・P4 §6.1）:
        #   - entryContext / output / workspaceDir は cwd（プロジェクトルート）相対で書く。
        #     実行 cwd はルート固定。
        #   - entries の path は entryContext 基準（'./xx.html'）。
        #   - cover は entryContext 基準で解決される → ローカライズ済みの 'covers/…' がそのまま通る。
        #   - copyAsset の選択は「dir 内に必要資産だけを置く」ローカライズ（localize_assets!）が担う
        #     ため excludes は不要（E2: copyAsset 既定は entryContext 配下を全同梱）。
        #   - workspaceDir はワークスペース内を指定し、ルートへの一時 .vivliostyle/ 生成を
        #     なくす（P4 §5.6・段階 5）。消費者 dir 内に置くと copyAsset がパッケージへ
        #     巻き込むため dir の外へ置く。PDF 用生成 config（VivliostyleConfigWriter）とは
        #     **別の兄弟 dir** を使い、枝を並列に走らせても踏み合わないようにする
        #     （build-target-parallelization-spec.md §3.1）。
        #
        # @param flavor [Symbol] :epub（表紙は book.yml の embed 設定に従う）/ :kindle（embed:false 固定・§1-6）
        # @param dir [String] 消費者 dir（= entryContext・生成先。既定 '.' は単体テスト用）
        # @return [String] 生成されたファイルパス
        def generate_epub_config!(flavor: :epub, dir: '.')
          Common.log_action("[EPUB] vivliostyle.config.epub.js を生成しています…（flavor: #{flavor}）")

          config = Common::CONFIG
          validate_epub_layout_setting!(config, flavor:)

          # JS 文字列に安全に埋め込むための簡易エスケープ
          esc = ->(s) { s.to_s.gsub('\\', '\\\\').gsub("'", "\\'") }

          # メタデータ解決は VivliostyleConfigWriter へ一本化する（P3-4 §2.6）。
          # title は main_title + subtitle 合成 → プレースホルダ、
          # author / language は空文字もプレースホルダへ寄せる（vivliostyle 11 の
          # config スキーマが 1 文字以上を要求するため）。規則の二重管理を避け、
          # ルート config・パイプライン config・EPUB config で同一値を保証する。
          title    = VivliostyleConfigWriter.resolve_title
          author   = VivliostyleConfigWriter.resolve_author
          language = VivliostyleConfigWriter.resolve_language

          # ページサイズを解決
          page_size = resolve_page_size(config)

          # 表紙画像の埋め込み設定を取得（kindle は二重表紙回避のため embed:false 固定・§1-6）
          cover_line = build_cover_config_line(config, esc, flavor:)

          # 横書き固定（将来の縦書き対応に備えてハードコーディング）
          reading_progression = 'ltr'

          config_content = <<~JS
            import entries from './#{EPUB_ENTRIES_FILE}';

            // @ts-check
            // EPUB 専用設定ファイル（自動生成・編集不要）
            /** @type {import('@vivliostyle/cli').VivliostyleConfigSchema} */
            const vivliostyleConfig = {
              title: '#{esc.call(title)}',
              author: '#{esc.call(author)}',
              language: '#{esc.call(language)}',
              size: '#{esc.call(page_size)}',
              readingProgression: '#{esc.call(reading_progression)}',
              workspaceDir: '#{Common::BUILD_VIVLIOSTYLE_EPUB_DIR}',
              entryContext: '#{esc.call(dir)}',
            #{cover_line}  entry: entries,
              output: [
                '#{esc.call(File.join(dir, EPUB_OUTPUT_FILE))}'
              ]
            };

            export default vivliostyleConfig;
          JS

          config_path = File.join(dir, EPUB_CONFIG_FILE)
          File.write(config_path, config_content)
          Common.log_success("[EPUB] #{config_path} を生成しました")
          config_path
        end

        # book.yml の output.epub.layout / output.kindle.layout を検証する。
        # 現在サポートするのは reflowable（リフロー型）のみ。fixed（固定レイアウト型）は
        # 将来対応の予約値のため、指定されていたら警告して reflowable として続行する
        # （黙って無視すると「設定したのに効かない」事故になるため）。
        def validate_epub_layout_setting!(config, flavor:)
          layout = config.output[flavor]&.layout.to_s.strip.downcase
          return if layout.empty? || layout == 'reflowable'

          Common.log_warn(
            "output.#{flavor}.layout: #{layout} は未対応です。reflowable として出力します",
            detail: "対応: config/book.yml の output.#{flavor}.layout を reflowable に変更してください（fixed は将来対応予定）"
          )
        end

        # EPUB に含める HTML ファイルを収集する
        # PDF 向けの構成から目次・裏表紙を除外
        #
        # @param base_dir [String] ベースディレクトリ
        # @param entries [Array<TokenResolver::Entry>] Entry 配列
        # @return [Array<String>] HTML ファイルパスの配列
        def collect_epub_htmls(base_dir, entries)
          # 前書き（PDF と同じく組む章で絞らない）
          preface_html = Build::ChapterConfig.htmls_for_kind(base_dir, :preface)

          # 本文章 HTML（中扉を挿入）
          main_htmls = Build::ChapterConfig.htmls_for_kind(base_dir, :chapter, entries)
          main_htmls_with_parts = Build::PartTitleGenerator.insert_part_titles_into(main_htmls, base_dir)

          # 付録
          appx_htmls = Build::ChapterConfig.htmls_for_kind(base_dir, :appendix, entries)

          # 用語集・索引（リフロー型ではページ番号は無意味だがリンクは有効）
          glossary_html = if IndexCommands.index_enabled?
                            [File.join(base_dir, '_glossarypage.html')].select { File.exist?(it) }
                          else
                            []
                          end

          # 後書き
          post_htmls = Build::ChapterConfig.htmls_for_kind(base_dir, :postface, entries)

          # 索引
          index_html = if IndexCommands.index_enabled?
                         [File.join(base_dir, '_indexpage.html')].select { File.exist?(it) }
                       else
                         []
                       end

          # 奥付（書籍の最後尾に置く）。PDF と異なり EPUB ではカバーのみ埋め込むため、
          # 奥付は本文 HTML として明示的に収録しないと EPUB に含まれない。
          colophon_html = [File.join(base_dir, '_colophon.html')].select { File.exist?(it) }

          # 書籍構成順序: 前書き → [全巻目次] → [中扉+本文] → 付録 → 用語集 → 後書き → 索引 → 奥付
          # ※ 目次（_toc）と裏表紙は除外。全巻目次は分冊の巻にだけある（multivolume-spec.md §9）
          [
            preface_html,
            Build::WholeTocGenerator.htmls(base_dir),
            main_htmls_with_parts,
            appx_htmls,
            glossary_html,
            post_htmls,
            index_html,
            colophon_html
          ].flatten.reject { excluded_basename?(it) }
        end

        # EPUB 用 entries.js をファイルに書き出す。
        # path は entryContext（= base_dir）基準の './xx.html' で書く（E2 の確定案。
        # 全エントリは base_dir 直下にあるため basename がそのまま entryContext 相対になる）。
        #
        # @param base_dir [String] ベースディレクトリ（= 消費者 dir）
        # @param html_files [Array<String>] HTML ファイルパスの配列
        def write_epub_entries(base_dir, html_files)
          entries = html_files.map do |html|
            entry = CLI::EntriesCommands.build_entry(html).merge(path: "./#{File.basename(html)}")
            title = EPUB_ENTRY_TITLES.fetch(File.basename(html, '.html'), entry[:title])
            entry.merge(title: [chapter_number_display(html), title].compact.join(' '))
          end

          File.open(File.join(base_dir, EPUB_ENTRIES_FILE), 'w') do |f|
            f.puts 'export default ['
            entries.each_with_index do |entry, i|
              f.puts '  {'
              f.puts %(    "path": "#{entry[:path]}",)
              f.puts %(    "title": "#{entry[:title]}")
              f.puts "  }#{',' if i < entries.length - 1}"
            end
            f.puts ']'
          end
        end

# 章の見出しに付いた番号（「第1章」「付録 A」）。前書き・部扉・用語集など番号の無い文書と、
# heading_numbering: none の本では nil。
#
# 読書アプリの目次（EPUB の nav・Kindle の Table of Contents）は entries の title から作られ、
# title は各章の <title>（章題だけ）なので、「執筆ワークフローとクイックスタート」と番号無しで
# 並んでいた。本文中の参照は「第1章「…」」と番号で指すので、目次にも添える。
def chapter_number_display(html)
  File.read(html, encoding: 'utf-8')[/<h1\b[^>]*\bdata-chapter-number-display="([^"]+)"/, 1]&.strip
rescue StandardError
  nil
end

        # 除外対象の basename かどうかを判定する
        #
        # @param html_path [String] HTML ファイルパス
        # @return [Boolean]
        def excluded_basename?(html_path)
          basename = File.basename(html_path, '.html')
          EXCLUDED_BASENAMES.include?(basename)
        end

        # cover 設定行を生成する
        # 新しい設定構造に対応
        #
        # @param config [Object] Common::CONFIG
        # @param esc [Proc] JS エスケープ用 Proc
        # @return [String] cover 設定行（末尾改行付き）
        def build_cover_config_line(config, esc, flavor: :epub)
          # 表紙埋め込みはフレーバごとの設定（book.yml: output.epub.embed / output.kindle.embed）に従う。
          # kindle は二重表紙回避のため既定 false（§1-6）。
          embed = flavor == :kindle ? Common.kindle_embed? : Common.epub_embed?
          unless embed
            key = flavor == :kindle ? 'kindle.embed: false' : 'epub.embed: false'
            return "  // cover: 表紙埋め込みなし（#{key}）\n"
          end

          cover_image = resolve_cover_image_path
          return "  // cover: 表紙画像が見つかりません\n" unless cover_image && File.exist?(cover_image)

          # パッケージ内の固定パスを書く。ソースは生成キャッシュにあり、
          # localize_cover_image! が dir/covers/ 配下の同じ basename へコピーする
          # （ソース相対＝パッケージ相対の偶然一致に依存しない・移設仕様 §3.2）
          "  cover: './covers/#{esc.call(File.basename(cover_image))}',\n"
        end

        # EPUB にフォント実体を埋め込むかどうか。
        # 既定は false（非埋め込み = リーダーのフォントに委ねる）。技術書では
        # 明朝/ゴシック/等幅の generic フォールバック（page-settings.css の --font-*）で
        # 十分なため、サイズ最適化を優先する。
        #
        # NOTE: v2.0 で小説等の執筆に対応する際、book.yml の設定
        # （例: output.epub.embed_fonts）でこの判定を切り替える拡張点。
        # true を返せば fonts/ の同梱と @font-face の保持が復活し、埋め込み EPUB を
        # 生成できる（コード経路は両対応のまま維持してある）。
        #
        # @return [Boolean]
        def embed_fonts?
          false
        end

        # 表紙画像のパスを解決する
        # 生成物 cover JPG は生成資産キャッシュ .cache/vs/covers/ に出る（移設仕様 §3.2）
        #
        # @return [String, nil] 表紙画像の相対パス
        def resolve_cover_image_path
          theme = Common.cover_theme
          return nil unless theme

          # 拡張子は .jpg / .jpeg のどちらでも表紙として受け付ける（.jpg 優先）。
          # 実在する方を返し、いずれも無ければ既定の .jpg パスを返して
          # 呼び出し側に「見つかりません」と判定させる。
          candidates = %w[jpg jpeg].map { File.join(Common.cover_cache_dir, "cover_#{theme}.#{it}") }
          candidates.find { File.exist?(it) } || candidates.first
        end

        # book.yml のページ設定から Vivliostyle CLI 用サイズ文字列を解決する
        #
        # @param config [Object] Common::CONFIG
        # @return [String] 'A5', 'B5', 'A4', または '148mm 210mm' 形式
        def resolve_page_size(config)
          page_cfg = config.page
          return 'A5' unless page_cfg

          # 版面キーはプリセット由来で存在保証がないため [] で参照する
          size_name = page_cfg[:size].to_s.strip.upcase
          return size_name unless size_name.empty?

          w, h = Common.resolve_page_size(page_cfg.to_h)
          "#{w} #{h}"
        end

        # ================================================================
        # EPUB 用 索引・用語集 後処理
        # ================================================================
        # CSS target-counter() は EPUB リーダーで非対応のため、
        # 空の <a> タグにテキストを挿入して可視化する。
        # PDF ビルド完了後に元ファイルを直接修正する方式。
        # （コピーを作ると本文中の †リンクが _glossarypage.html を参照して切れるため）
        # ================================================================

        # 索引・用語集 HTML を EPUB 用に直接修正する
        # リフローにページ番号は無いので、リンクの文字は章の短い名前（序章・第7部 など）にする
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列（書籍構成順）
        # @return [Array<String>] そのままの配列（パス変更なし）
        def post_process_index_glossary_for_epub!(html_files)
          chapter_map = build_chapter_label_map(html_files)
          # 索引・用語集の参照先 id が EPUB 内に実在するか照合するための id 集合（RSC-012 恒常対策）
          existing_ids = collect_existing_fragment_ids(html_files)

          html_files.each do |path|
            basename = File.basename(path, '.html')
            case basename
            when '_indexpage'
              rewrite_index_for_epub!(path, chapter_map, existing_ids)
            when '_glossarypage'
              rewrite_glossary_for_epub!(path, chapter_map, existing_ids)
            end
          end
          html_files
        end

        # EPUB に含まれる全 HTML から id 属性値を収集する（RSC-012 恒常対策）。
        # 索引（#idx-…）・用語集バックリンク（#gls-src-…）の参照先が実在するかの照合に使う。
        # epubcheck は当該 EPUB に存在しないフラグメントを指すリンクを RSC-012 ERROR とするため、
        # ここで集めた集合に無い id を指すリンクは rewrite 時に素のテキストへフォールバックする。
        #
        # 重要: 正規表現で `id="…"` を拾うと、コード例として本文に載った
        # `&lt;span id="idx-…"&gt;`（エスケープ済みテキスト）まで実在 id と誤カウントし、
        # 実 DOM には無い id を「実在」と判定して死リンクを温存してしまう（RSC-012 残存）。
        # epubcheck と同じく **実 DOM の要素 id だけ**を数えるため Nokogiri でパースする。
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Set<String>] EPUB 内に実在する（要素として存在する）id 値の集合
        def collect_existing_fragment_ids(html_files)
          ids = Set.new
          html_files.each do |path|
            next unless File.exist?(path)

            doc = PostProcessCommands::HtmlParser.parse_html_document(File.read(path, encoding: 'utf-8'))
            doc.xpath('//*[@id]').each { |node| ids << node['id'] }
          end
          ids
        end

        # 索引・用語集 HTML 内で、参照先フラグメント id が EPUB に実在しないリンクを
        # 素のテキスト（内側の中身）へフォールバックして解除する（RSC-012 恒常対策・付録 A-2）。
        # 索引リンク・用語集バックリンクは中身が空の <a> のため、解除されたリンクは消える。
        # ハッシュ（#）を含まない外部・絶対 URL や、実在 id を指すリンクはそのまま残す。
        #
        # @param html [String] 対象 HTML
        # @param existing_ids [Set<String>] EPUB 内に実在する id 値の集合
        # @return [Array(String, Integer)] [解除後の HTML, 解除したリンク数]
        def unlink_missing_fragment_links(html, existing_ids)
          removed = 0
          updated = html.gsub(%r{<a\b[^>]*\shref="([^"]*)"[^>]*>(.*?)</a>}m) do
            whole = ::Regexp.last_match(0)
            href = ::Regexp.last_match(1)
            inner = ::Regexp.last_match(2)

            fragment = href.split('#', 2)[1]
            # フラグメントを持たないリンク・実在 id へのリンクは温存する
            next whole if fragment.nil? || fragment.empty?
            next whole if existing_ids.include?(decoded_fragment(fragment))

            removed += 1
            inner
          end
          [updated, removed]
        end

        # href のフラグメントを id 属性と同じ土俵へ戻す。
        #
        # href は URL エンコードされて出力される（`#gls-src-31-lint-css組版-1` は
        # `#gls-src-31-lint-css%E7%B5%84%E7%89%88-1`）が、id 属性は素の UTF-8 のまま。
        # 素で突き合わせると CJK を含むアンカーが必ず不一致になり、**実在するリンクまで
        # 解除**してしまう。`+` を空白に変える unescape ではなくパーセント記号だけを解く
        # unescapeURIComponent を使う——id に `+` は現れないが、フラグメントの意味として
        # 正しいのはこちら。
        def decoded_fragment(fragment)
          CGI.unescapeURIComponent(fragment)
        rescue ArgumentError
          fragment # 壊れたエスケープ列は素のまま照合する（握り潰して死リンクを残さない）
        end

        # ファイル名プレフィックス → リンクに出す章の名前 のマッピングを構築する。
        # かつては書籍構成順の連番（0, 1, 2）を出していたが、読者にはどの章か分からなかった。
        # 例: { "07" => "序章", "33" => "第7部", "53" => "特別編" }
        # 題が読めない HTML だけ、構成順の番号で埋める。
        #
        # @param html_files [Array<String>] 書籍構成順の HTML ファイルパス
        # @return [Hash{String => String}] プレフィックス → 章の短い名前
        def build_chapter_label_map(html_files)
          mapping = {}
          html_files.each do |path|
            basename = File.basename(path, '.html')
            next unless basename.match?(/\A\d{2}(?=-|\z)/) # 番号だけの原稿（22.html）も章

            mapping[basename[0, 2]] ||= chapter_label(CLI::EntriesCommands.extract_html_title(path)) || mapping.size.to_s
          end
          Common.log_info("[EPUB] 章の名前: #{mapping.map { |k, v| "#{k}→#{v}" }.join(', ')}")
          mapping
        end

        # 章の題から、索引へ並べられる短い名前を取り出す。
        # 「第7部　通信・システム編」→「第7部」、「第14章 ビルド」→「第14章」。
        # 区切りの無い題はそのまま使い、長ければ切り詰める。
        def chapter_label(title)
          text = title.to_s.strip
          return nil if text.empty?

          head = text[/\A[^　]+(?=　)/] || text[/\A\S*[章部編](?=\s)/] || text
          head.size > CHAPTER_LABEL_MAX ? "#{head[0, CHAPTER_LABEL_MAX]}…" : head
        end


        # 索引 HTML を EPUB 用に書き換える
        # - 空リンクに章の名前を挿入
        # - 連続するリンク間に ", " 区切りを追加
        #
        # @param path [String] _indexpage.html のパス
        # @param chapter_map [Hash{String => String}] プレフィックス → 章の名前
        # @param existing_ids [Set<String>] EPUB 内に実在する id 値の集合（RSC-012 恒常対策）
        def rewrite_index_for_epub!(path, chapter_map, existing_ids)
          html = File.read(path, encoding: 'utf-8')

          # Step 0: 参照先 id が EPUB に実在しない索引リンクを解除（RSC-012 恒常対策）。
          # 名前の挿入・併合より前に行い、死リンクを空 <a> のうちに取り除く。
          html, removed = unlink_missing_fragment_links(html, existing_ids)
          Common.log_info("[EPUB] #{File.basename(path)} の未定義フラグメント索引リンクを #{removed} 件解除しました") if removed.positive?

          # Step 1: 空の <a> タグに章の名前を挿入
          html = html.gsub(%r{(<a\s+href="(\d{2})[^"]*"[^>]*)>\s*</a>}) do
            tag_open = ::Regexp.last_match(1)
            prefix = ::Regexp.last_match(2)
            "#{tag_open}>#{chapter_map[prefix] || prefix.to_i}</a>"
          end

          # Step 2: 同一番号（同一章＝EPUB 上の同一ページ）を指す連続リンクを併合
          html = dedup_sequential_number_links(html)

          # Step 3: 連続する </a><a を </a>, <a に変換（カンマ区切り）。末尾の別の巻の案内の前も区切る
          html = html.gsub(%r{</a>\s*(<a\s+href="|<span class="index-other-volume">)}, '</a>, \1')

          File.write(path, html, encoding: 'utf-8')
          Common.log_info("[EPUB] #{File.basename(path)} を書き換えました（章の名前のリンク＋併合＋区切り挿入）")
        end

        # 用語集 HTML を EPUB 用に書き換える
        # - 空バックリンクに章の名前を挿入
        #   CSS の ::before が "→ " を付加するため記号は不要
        #
        # @param path [String] _glossarypage.html のパス
        # @param chapter_map [Hash{String => String}] プレフィックス → 章の名前
        # @param existing_ids [Set<String>] EPUB 内に実在する id 値の集合（RSC-012 恒常対策）
        def rewrite_glossary_for_epub!(path, chapter_map, existing_ids)
          html = File.read(path, encoding: 'utf-8')

          # RSC-005 是正（§1-8）: <dl class="glossary-list"> 直下のグループ見出し <div> は
          # XHTML5 の dl 内容モデル違反。見出しを <dl> の外（兄弟 <p role=heading>）へ出し、
          # 頭文字ごとに <dl> を分割する。PDF は生成元 HTML をそのまま使うため無影響（EPUB 専用後処理）。
          html = split_glossary_groups_for_epub(html)

          # 参照先 id が EPUB に実在しない用語集バックリンク（#gls-src-…）を解除（RSC-012 恒常対策）。
          # 名前の挿入・併合より前に行い、死リンクを空 <a> のうちに取り除く。
          html, removed = unlink_missing_fragment_links(html, existing_ids)
          Common.log_info("[EPUB] #{File.basename(path)} の未定義フラグメントバックリンクを #{removed} 件解除しました") if removed.positive?

          # 空の <a> タグに章の名前を挿入
          html = html.gsub(%r{(<a\s+href="(\d{2})[^"]*"[^>]*)>\s*</a>}) do
            tag_open = ::Regexp.last_match(1)
            prefix = ::Regexp.last_match(2)
            "#{tag_open}>#{chapter_map[prefix] || prefix.to_i}</a>"
          end

          # 同一番号（同一章＝EPUB 上の同一ページ）を指す連続バックリンクを併合
          html = dedup_sequential_number_links(html)

          File.write(path, html, encoding: 'utf-8')
          Common.log_info("[EPUB] #{File.basename(path)} を書き換えました（章の名前のバックリンク＋併合）")
        end

        # 用語集の <dl> 直下のグループ見出し <div> を <dl> の外へ出し、頭文字ごとに <dl> を分割する。
        # 例: <dl><div class="glossary-group-header">A-Z</div><dt>..</dt><dd>..</dd>..</dl>
        #  → <p class="glossary-group-header">A-Z</p><dl><dt>..</dt><dd>..</dd>..</dl>
        # 各見出しで「dl を閉じ → p 見出し → dl を開く」に置換し、先頭に生じる空の <dl> を除去する。
        # 見出しの role/aria-level 属性はそのまま <p> へ引き継ぐ（見た目はクラスセレクタで不変）。
        #
        # @param html [String] 用語集 HTML
        # @return [String] dl を分割した HTML（RSC-005 解消）
        def split_glossary_groups_for_epub(html)
          split = html.gsub(%r{<div class="glossary-group-header"([^>]*)>([^<]*)</div>}) do
            attrs = ::Regexp.last_match(1)
            label = ::Regexp.last_match(2)
            %(</dl>\n<p class="glossary-group-header"#{attrs}>#{label}</p>\n<dl class="glossary-list">)
          end
          # 先頭の見出し置換で生じる空の <dl></dl> を取り除く
          split.gsub(%r{<dl class="glossary-list">\s*</dl>\s*}, '')
        end

        # 索引・用語集のリンクのうち、同じ章を指す連続リンクを最初の 1 つに併合する。
        # PDF のページ番号併合（Step 8 の backlink dedup）に相当する処理を、章の名前に対して
        # 文字列処理で行う。名前の挿入後・カンマ区切り挿入前に適用する想定。空白区切りで隣接する
        # <a ...>名前</a> の連なりを対象とし、各連なり内で名前が初出のリンクだけを残す。
        #
        # @param html [String] 章の名前を挿入済みの索引/用語集 HTML
        # @return [String] 同じ章のリンクを併合した HTML
        def dedup_sequential_number_links(html)
          html.gsub(%r{(?:<a\s[^>]*>[^<]+</a>\s*){2,}}) do |run|
            links = run.scan(%r{<a\s[^>]*>[^<]+</a>})
            links.uniq { |link| link[%r{>([^<]+)</a>\z}, 1] }.join(' ')
          end
        end

        # ================================================================
        # EPUB 用 脚注 id 重複の解消
        # ================================================================
        # footnote_converter は段落内脚注に対し span（画面用）と aside（印刷用）へ
        # 同じ本文 HTML を流し込む（PDF の脚注二重描画回避。PDF 経路では変更禁止）。
        # XHTML では同一文書内の id 重複が ERROR になるため、EPUB 経路でのみ
        # span 側の id を除去して aside 側に一意化する。
        # 残す側を aside にするのは、EPUB で読者に見えるのが aside だから
        # （components.css の `.page-footnote-inline { display: none }` と
        # `body.vs-epub aside.page-footnote { display: block }`）。索引・用語集の
        # リンク先も、読者が実際に読む側に着地させる。
        # ================================================================

        # 段落内脚注 span（page-footnote-inline）自身と、その中身から id を除去する。
        #
        # span 自身の id だけを外していたため、脚注本文に索引語・用語集語があると
        # `idx-…` / `gls-src-…` が span と aside の両方に残って重複していた
        # （実測: 22 章「CSS」・33 章「ノンブル」で epubcheck RSC-005 ERROR）。
        # span は丸ごと aside の控えなので、中の id もすべて控え側から外す。
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def strip_inline_footnote_ids_for_epub!(html_files)
          html_files.each do |path|
            doc = PostProcessCommands::HtmlParser.parse_html_document(File.read(path, encoding: 'utf-8'))
            removed = doc.css('span.page-footnote-inline').sum { strip_ids_within!(it) }
            next if removed.zero?

            PostProcessCommands::HtmlParser.save_html_document(path, doc)
            Common.log_info("[EPUB] #{File.basename(path)} の脚注 span から id を #{removed} 件除去しました")
          end
          html_files
        end

        # 要素自身とその子孫から id 属性を外す。
        # @return [Integer] 外した id の数
        def strip_ids_within!(element)
          targets = [element, *element.css('[id]')].select { it['id'] }
          targets.each { it.remove_attribute('id') }
          targets.size
        end

        # ================================================================
        # EPUB 用 テーブル align 属性の変換
        # ================================================================
        # VFM はテーブル列の整列（|:--| 等）を <th align="left"> という
        # 廃止済みプレゼンテーション属性で出力する。XHTML5 では align 属性は
        # 不許可で epubcheck の RSC-005 ERROR になるため、EPUB 経路でのみ
        # style="text-align:..." へ変換する。PDF（Vivliostyle）は align を
        # 許容するため PDF 経路は従来どおり（共有 HTML の書き換えは Step E =
        # PDF 完成後のため安全）。
        # ================================================================

        # th/td の align 属性を style の text-align へ変換する
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def rewrite_table_align_for_epub!(html_files)
          html_files.each do |path|
            html = File.read(path, encoding: 'utf-8')
            rewritten = html.gsub(/<t[hd]\b[^>]*\salign="(?:left|center|right|justify)"[^>]*>/) do
              convert_cell_align_to_style(it)
            end
            next if rewritten == html

            File.write(path, rewritten, encoding: 'utf-8')
            Common.log_info("[EPUB] #{File.basename(path)} のテーブル align 属性を style へ変換しました")
          end
          html_files
        end

        # 1 つの th/td 開始タグ内で align 属性を除去し、text-align を style に統合する。
        # align と style の属性順序に依存しないようタグ全体を受け取って組み立て直す
        # （部分捕捉だと捕捉範囲外に style が残り、style 属性が二重になるため）。
        #
        # @param tag [String] '<th align="left">' のような開始タグ全体
        # @return [String] 変換後のタグ
        def convert_cell_align_to_style(tag)
          value = tag[/\salign="(left|center|right|justify)"/, 1]
          stripped = tag.sub(/\salign="(?:left|center|right|justify)"/, '')

          if stripped.match?(/\sstyle="/)
            stripped.sub(/\sstyle="/, %( style="text-align:#{value};))
          else
            stripped.sub(/\A(<t[hd]\b)/, %(\\1 style="text-align:#{value}"))
          end
        end

        # ================================================================
        # EPUB 用 絵文字プレーン復元
        # ================================================================
        # techbook の絵文字画像化（EmojiReplacer）は PDF の Type 3 障害対策で、
        # EPUB には不要（EPUB に Type 3 は存在せずリーダーのカラー絵文字で描画される）。
        # EPUB 経路でのみ <img class="... vs-emoji ...">  を alt の元絵文字へ戻し、
        # twemoji 画像の同梱を不要にして軽量化する（localize_assets! が
        # stylesheets/twemoji 直下 svg を除外）。囲み数字（vs-circled-number）は alt が数字で
        # 字形・アクセント色を保てないため画像のまま残す。
        # ================================================================

        # 絵文字 <img> を alt の絵文字テキストへ復元する（vs-circled-number は除く）
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def restore_plain_emoji_for_epub!(html_files)
          html_files.each do |path|
            html = File.read(path, encoding: 'utf-8')
            restored = html.gsub(EMOJI_IMG_PATTERN) do |tag|
              # 囲み数字は数字 alt・アクセント色付き画像のため画像のまま維持する
              next tag if tag.include?('vs-circled-number')

              tag[/\salt="([^"]*)"/, 1] || tag
            end
            next if restored == html

            File.write(path, restored, encoding: 'utf-8')
            Common.log_info("[EPUB] #{File.basename(path)} の絵文字をプレーン文字へ復元しました")
          end
          html_files
        end

        # ================================================================
        # EPUB 用 扉絵（h1）・節絵（h2）の合成画像注入（③-a）
        # ================================================================
        # PDF は @page 背景＋固定寸法で扉絵を全面描画するが、リフロー型 EPUB は
        # 背景・固定寸法・重ね合わせが（特に Kindle で）描画されない。そこで EPUB
        # 経路でのみ、飾り画像＋見出しを 1 枚に焼き込んだ合成画像（HeadingImageComposer
        # が SVG を組み JPEG にラスタライズ）を <img> として見出しに差し込む。
        # Kindle は SVG 内 base64 を非対応のため SVG ではなくフラット JPEG を配る。
        # 目次（nav）は各章の <title> から生成され h1 テキストに依存しないため、見出しを
        # 画像へ置換しても目次は壊れない（見出しテキストは <img alt> に保持）。
        # PDF 完成後に共有 HTML を書き換えるため PDF 経路へ副作用はない（Step E）。
        # ================================================================

        # 合成画像の出力先（images/headings/）。クリーン対象（clean.rb）。
        HEADINGS_REL_SUBDIR = 'headings'

        # 扉絵・節絵を合成画像として見出しに焼き込む（theme.style=image のときのみ）。
        # 画像解決や合成に失敗したファイルは注入をスキップし simple 相当へ縮退する（§B-5）。
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def inject_heading_images_for_epub!(html_files, flavor: :epub)
          return html_files unless Common::CONFIG.theme.style == 'image'

          theme = read_theme_heading_assets
          return html_files unless theme

          context = {
            frontispiece: theme[:frontispiece],
            ornament: theme[:ornament],
            font_family: epub_heading_font_family,
            metrics: epub_heading_metrics,
            number_color: theme[:number_color],
            flavor:
          }

          html_files.each { |path| inject_heading_images_into_file!(path, context) }
          html_files
        end

        # 見出しの寸法。合成画像側の字面・折返しをこれで決める。
        # 既定値は PDF 側（BookSettingsCss::DEFAULT_*_CHARS ＝ theme.css の既定）と共有する
        # ——別々に持つと同じ原稿の扉・節絵が PDF と EPUB で違う字数に組まれる（§5-2）。
        # 節題だけは、字数でなく章題との大きさの比を PDF にそろえる（epub_ornament_chars）。
        # @return [Hash]
        def epub_heading_metrics(settings = nil)
          settings ||= PreProcessCommands::FrontmatterGenerator.parse_theme_settings
          bsc = PreProcessCommands::BookSettingsCss
          heading_chars = settings[:heading_chars_value] || bsc::DEFAULT_HEADING_CHARS
          ornament_chars = settings[:ornament_heading_chars_value] || bsc::DEFAULT_ORNAMENT_HEADING_CHARS
          { heading_chars:, ornament_chars: epub_ornament_chars(heading_chars, ornament_chars) }
        end

        # EPUB の節題の字数。章題に対する節題の大きさを、PDF と同じ比にそろえる。
        #
        # PDF の章題は判型で決まる大きさ、節題は版面幅 ÷ ornament.heading_chars で、A4 なら
        # 節題は章題の 0.73 倍になる。EPUB の章扉は横長の帯で、左右の飾りを避けて章題を
        # 中央 60% に組むぶん、PDF より小さい。節題を book.yml の字数のまま組むと、章題と
        # ほぼ同じ大きさに見える（Kindle Previewer で 0.94 倍）。そこで節題を、PDF の比に
        # なる字数へ置き換える（A4・章題 10 字・節題 14 字なら 18 字）。
        def epub_ornament_chars(heading_chars, ornament_chars)
          bsc = PreProcessCommands::BookSettingsCss
          page_cfg = bsc.build_page_cfg(Common::CONFIG)
          scale = bsc.paper_scale_of(page_cfg)
          section_q = bsc.section_title_font_q(ornament_chars, bsc.text_area_width_mm(page_cfg), scale).to_f
          ratio = section_q / bsc.chapter_title_font_q(scale)
          HeadingImageComposer::ORNAMENT_TEXT_WIDTH / (ratio * HeadingImageComposer.frontispiece_title_ratio(heading_chars))
        rescue StandardError
          ornament_chars
        end

        # 図解注釈（showcase）の生成物サブディレクトリ（images/showcase/）。
        SHOWCASE_REL_SUBDIR = 'showcase'

        # mermaid 図の生成物サブディレクトリ（images/mermaid/）。SVG（PDF 用）と PNG（EPUB/
        # Kindle 用）を対で焼き、EPUB では PNG を参照する（mermaid-diagram-spec.md §4.4）。
        MERMAID_REL_SUBDIR = 'mermaid'

        # 会話文の話者アバター。著者が置く images/characters/ と、
        # 自動生成の images/talk-avatars/（TalkAvatarGenerator::REL_BASE と対）。
        TALK_CHARACTERS_REL_SUBDIR = 'characters'
        TALK_AVATARS_REL_SUBDIR = 'talk-avatars'

        # data-vs-raster を持つ <img>（図解注釈 showcase・mermaid 図）の参照を、SVG から
        # 対のラスターへ差し替える（explanatory-diagram-spec §7.9・mermaid-diagram-spec §4.4）。
        # showcase の合成 SVG は元画像を base64 data URI で内包し、mermaid SVG は図中テキストを
        # <text> で持つ——どちらも Kindle（KFX）で確実に運ぶにはラスター化が要る。前処理が
        # SVG とラスターを必ず対で焼き、参照先を data-vs-raster に明示しているため、ここは
        # 参照の書き換えだけで済む（拡張子は推測せず属性の値をそのまま使う）。同梱側は
        # localized_image? が showcase / mermaid の .svg を弾くので、未参照 SVG がパッケージへ
        # 紛れ込むこともない（クリーン EPUB も同じラスターを使い、両フレーバで見た目を揃える）。
        # ラスター実体が無い場合（通常起きない）は参照を変えず警告に留める。
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def localize_showcase_images!(html_files)
          html_files.each do |path|
            doc = PostProcessCommands::HtmlParser.parse_html_document(File.read(path, encoding: 'utf-8'))
            images = doc.css('img[data-vs-raster]')
            next if images.empty?

            images.each { |img| localize_showcase_image!(img, path) }
            PostProcessCommands::HtmlParser.save_html_document(path, doc)
            Common.log_info("[EPUB] #{File.basename(path)} の図版 #{images.size} 件をラスター参照へ差し替えました")
          end
          html_files
        end

        # <img> 1 つを data-vs-raster の参照へ差し替え、EPUB に不要な同属性を取り除く。
        # 実体確認は消費者 dir ではなく生成元（html/images/showcase/）に対して行う——
        # 資産のローカライズ（localize_assets!）はこの書き換えより後に走るため、
        # この時点の消費者 dir にはまだ画像が置かれていない。
        def localize_showcase_image!(img, html_path)
          raster = img['data-vs-raster'].to_s
          img.remove_attribute('data-vs-raster')

          if raster.empty? || !File.exist?(File.join(Common::BUILD_HTML_DIR, raster))
            Common.log_warn(
              "[EPUB] 図解注釈のラスター画像が見つかりません: #{raster}",
              detail: "→ #{File.basename(html_path)} は SVG 参照のまま出力します（Kindle では表示されない可能性があります）"
            )
            return
          end

          img['src'] = raster
        end

        # 扉絵・節絵の実画像パスと節番号色を取得する。
        # PDF と同一画像を単一の参照元から使う（二重解決を避ける・§B-4）。
        #
        # P3 以降、theme.css は読み取り専用のテーマ資産となり book.yml の設定は
        # book-settings.css へ書き出されるため、theme.css の正規表現読みでは設定変更を
        # 拾えず既定値に化ける（調査報告 §7.1）。そこで生成器と同じ参照元
        # （parse_theme_settings の計算値）を直接使う。節番号色（--section-number-color）は
        # in-place 版でも書換対象外で常に var(--theme-accent) だったため、book.yml で選ばれた
        # theme accent を、パレット定義（theme.css の --accent-* は P3 でも不変）で具体色へ解決する。
        #
        # @return [Hash, nil] { frontispiece:, ornament:, number_color: }。解決不能時は nil
        def read_theme_heading_assets
          settings = PreProcessCommands::FrontmatterGenerator.parse_theme_settings
          theme_css_path = File.join(Common::STYLESHEETS_DIR, 'theme.css')
          palette_css = File.exist?(theme_css_path) ? File.read(theme_css_path, encoding: 'utf-8') : ''

          {
            frontispiece: resolve_theme_image_file(theme_image_rel(frontispiece_landscape_path(settings))),
            ornament: resolve_theme_image_file(theme_image_rel(settings[:ornament_path])),
            number_color: resolve_css_color(palette_css, settings[:theme_accent_value])
          }
        rescue StandardError => e
          Common.log_warn("[EPUB] テーマ設定の読み取りに失敗（扉絵の画像化をスキップ）: #{e.message}")
          nil
        end

        # EPUB の扉絵に使う、theme.frontispiece.image の横長（landscape）版。PDF の章扉は縦長版を
        # ページの背景に敷くが、EPUB の章扉は見出しだけの横長の帯にする（chapter-lead-size-spec.md §2.2.1）。
        # 横長版は節絵と同じ解決で探し、無ければ生成する（著者が置いた画像でも作れる。
        # 未指定なら既定の sakura）。
        def frontispiece_landscape_path(settings)
          raw = settings[:theme_cfg]&.dig(:frontispiece)
          source = raw.is_a?(String) ? raw : raw&.dig(:image)
          PreProcessCommands::ThemeImageResolver.resolve_ornament_path(source, allow_generation: true)
        end

        # テーマ画像の解決結果（素の相対パス or url(...) or 外部 URL）から
        # stylesheets/ 基準の相対パスを取り出す。url(...) 形式ならその内側を返す。
        def theme_image_rel(value)
          v = value.to_s.strip
          return v unless v.start_with?('url(')

          v[/\Aurl\(\s*["']?(.*?)["']?\s*\)\z/i, 1].to_s
        end

        # 生成物 book-settings.css を EPUB へ同梱する（調査報告 §7.2 → P4 §5.4）。
        # 正規の置き場 .cache/vs/ はパッケージルート（= 消費者 dir）の外のため、link を
        # そのままにすると RSC-007（参照切れ）になる。消費者 dir 直下へ変種をコピーし、
        # 章 HTML の link href をその相対（book-settings.css）へ書き換える。dir 直下 CSS からは
        # 画像相対が stylesheets/ 基準へ変わるため url() も組み替える。Kindle の webp url() 除去や
        # マージンボックス除去は sanitize_epub_css! が同梱後の CSS へ自動適用する。
        #
        # @param html_files [Array<String>] 章 HTML パスの配列
        # @param base_dir [String] 消費者 dir（変種 CSS の配置先）
        # @return [Array<String>] そのままの配列
        def bundle_book_settings_for_epub!(html_files, base_dir)
          source = PreProcessCommands::BookSettingsCss.output_path
          # ステージ済み HTML の link href は asset_prefix 剥がし後の cwd 相対（= source と同値）
          src_href = source

          unless File.exist?(source)
            Common.log_warn("[EPUB] #{source} が見つかりません。book-settings.css の link を除去します。")
            strip_book_settings_link!(html_files, src_href)
            return html_files
          end

          # .cache/vs/ 基準（../../stylesheets/）→ パッケージルート基準（stylesheets/）へ url() を組替
          css = File.read(source, encoding: 'utf-8').gsub('../../stylesheets/', 'stylesheets/')
          File.write(File.join(base_dir, EPUB_BOOK_SETTINGS_FILE), css, encoding: 'utf-8')

          rewrote = html_files.count do |path|
            html = File.read(path, encoding: 'utf-8')
            updated = html.gsub(src_href, EPUB_BOOK_SETTINGS_FILE)
            next false if updated == html

            File.write(path, updated, encoding: 'utf-8')
            true
          end
          Common.log_success("[EPUB] book-settings.css を同梱しました（#{rewrote} エントリの link を書換）")
          html_files
        end

        # book-settings.css が無い異常時に、参照切れを避けるため link 要素を除去する。
        def strip_book_settings_link!(html_files, href)
          pattern = /[ \t]*<link\b[^>]*href="#{Regexp.escape(href)}"[^>]*>\s*\n?/
          html_files.each do |path|
            html = File.read(path, encoding: 'utf-8')
            updated = html.gsub(pattern, '')
            File.write(path, updated, encoding: 'utf-8') unless updated == html
          end
        end

        # テーマ画像の url(...) 値を実ファイルパスへ解決する。
        # 生成バリアント（theme-images/…）は生成キャッシュ基準、それ以外（images/…）は
        # stylesheets/ 基準で解決する（返却 2 形・移設仕様 §3.1/§3.2）。
        #
        # @param rel [String, nil] 例: "theme-images/bundled/sakura_portrait.webp" / "images/mypic.webp"
        # @return [String, nil] 存在する実ファイルパス、無ければ nil
        def resolve_theme_image_file(rel)
          return nil if rel.nil? || rel.strip.empty?
          return nil if rel.start_with?('data:', 'http://', 'https://')

          path = if rel.start_with?('theme-images/')
                   File.join(Common.cache_dir, rel)
                 else
                   File.join(Common::STYLESHEETS_DIR, rel)
                 end
          File.exist?(path) ? path : nil
        end

        # CSS 色値を具体色へ解決する。var(--theme-accent) → var(--accent-yellow) → #f0a000 の
        # 連鎖を theme.css 内の定義から辿る。解決できなければ既定のダークを返す。
        #
        # @param css [String] theme.css 全文
        # @param value [String, nil] --section-number-color の値
        # @return [String] 具体的な CSS 色
        def resolve_css_color(css, value, depth = 0)
          v = value.to_s.strip
          return '#333333' if v.empty? || depth > 5

          if (m = v.match(/\Avar\(\s*(--[a-z0-9-]+)\s*\)\z/i))
            referenced = css[/#{Regexp.escape(m[1])}:\s*([^;]+);/, 1]
            return resolve_css_color(css, referenced, depth + 1)
          end

          v
        end

        # EPUB の見出し <text> 用フォントスタック（フォント非埋め込み・§B-3）。
        # book の見出しフォントを先頭に、リーダー標準の和文 sans フォールバックを併記する。
        # SVG 属性内に直接入れるため各名は単一引用符で囲む（属性は二重引用符）。
        #
        # @return [String]
        def epub_heading_font_family
          book_font = Common::CONFIG.typography.heading.font.to_s.strip
          stack = []
          stack << "'#{book_font}'" unless book_font.empty?
          stack.concat(["'Hiragino Sans'", "'Hiragino Kaku Gothic ProN'", "'Noto Sans JP'",
                        "'Noto Sans CJK JP'", 'sans-serif'])
          stack.join(', ')
        end

        # 1 ファイルの h1（扉絵）・h2（節絵）へ合成画像を注入する。
        # 本文章（番号 1..89）のみが対象。付録・前付・後付は simple 版とする（§B-4・PDF と整合）。
        def inject_heading_images_into_file!(path, context)
          return unless main_chapter_file?(path)

          # 合成画像は HTML と同じ消費者 dir 配下（images/headings/）へ生成する（P4 §5.2-b）
          context = context.merge(base_dir: File.dirname(path))

          html = File.read(path, encoding: 'utf-8')
          doc = PostProcessCommands::HtmlParser.parse_html_document(html)

          changed = false
          changed |= inject_frontispiece_headings!(doc, context)
          changed |= inject_ornament_headings!(doc, context)
          return unless changed

          PostProcessCommands::HtmlParser.save_html_document(path, doc)
          Common.log_info("[EPUB] #{File.basename(path)} に扉絵/節絵の合成画像を注入しました")
        rescue StandardError => e
          Common.log_warn("[EPUB] #{File.basename(path)} の扉絵注入に失敗（simple 縮退）: #{e.message}")
        end

        # 本文章か。付録・前書き・後書き・特殊ページ（_toc 等）は対象外として simple 版にする。
        # 種類は catalog.yml の区分で決まる（catalog-section-kind-spec.md §2.1）
        def main_chapter_file?(path)
          base = File.basename(path, '.html')
          base.match?(/\A\d{2}(?=-|\z)/) && TokenResolver::Resolver.new.resolve_file(base).kind == :chapter
        end

        # 本文の章の h1 へ扉絵の合成画像を注入する。
        # 横長の扉絵に章番号と章題だけを焼き込む。リード（chapter-lead）は焼き込まず、扉絵の
        # 次に本文の文字として残す——端末の文字サイズに従い、切れない（chapter-lead-size-spec.md §2.2.1）。
        #
        # 章扉かどうかは番号ではなく章の種類で決める（呼び出し側の main_chapter_file?）。
        # 章番号を振らない本（heading-numbering-spec.md R4）でも、番号の行を空けて題を焼き込む
        def inject_frontispiece_headings!(doc, context)
          return false unless context[:frontispiece]

          changed = false
          doc.css('h1').each do |h1|
            next if h1['class'].to_s.split.include?('vs-image-heading-epub') # 冪等ガード（§4.5）

            number = h1['data-chapter-number-display'].to_s.strip
            title = h1['data-chapter-title'].to_s.strip
            next if number.empty? && title.empty?

            src = heading_image_src(
              image_path: context[:frontispiece], number:, title:, kind: :frontispiece,
              metrics: context[:metrics],
              font_family: context[:font_family], flavor: context[:flavor], base_dir: context[:base_dir]
            )
            next unless src

            apply_image_heading!(h1, src, [number, title], doc)
            changed = true
          end
          changed
        end

        # 節扉（article.section-topic 直下の h2）に節絵画像を注入する。
        def inject_ornament_headings!(doc, context)
          return false unless context[:ornament]

          changed = false
          doc.css('article.section-topic > h2').each do |h2|
            number = h2['data-section-number-display'].to_s.strip
            title  = h2['data-section-title'].to_s.strip
            next if number.empty? && title.empty?

            src = heading_image_src(
              image_path: context[:ornament], number:, title:, kind: :ornament,
              font_family: context[:font_family], number_color: context[:number_color],
              metrics: context[:metrics],
              flavor: context[:flavor], base_dir: context[:base_dir]
            )
            next unless src

            apply_image_heading!(h2, src, [number, title], doc)
            mark_section_topic_for_epub!(h2)
            changed = true
          end
          changed
        end

        # 見出し要素の中身を合成画像 <img> へ置換する。
        # 目次（nav）は各章 HTML の <title> から生成され h1 テキストに依存しないため、
        # 見出しテキストは <img alt> に格納する（読み上げ・検索・画像非表示時のフォールバック）。
        #
        # 中身と一緒に消える索引・用語集のアンカーは、空の <span> として見出しに残す。
        # 索引・用語集はこの id を行き先にしているので、要素ごと失うと行き先の無い
        # リンクになり epubcheck が RSC-012 ERROR を出す。主要参照は
        # 「章題にしか無い語は、その章題を指すほかない」（IndexMatchScanner#main_reference?）
        # の分岐で見出し・章リードへ着地しやすく、実測では 89 件中 27 件がここで消えていた。
        # 見出しは章・節の入口そのものなので、着地点としても主要参照の意図と一致する。
        #
        # 相互参照のアンカー（見出しラベル・暗黙の章ラベルの span.vs-sec-anchor）も同じ理由で残す。
        # `@chapref:ch-build` は章題の中のアンカーを行き先にしているので、章扉を画像にすると
        # 章への参照がすべて行き先を失う（chapter-reference-spec.md §6）。
        #
        def apply_image_heading!(heading, src, segments, doc)
          label = segments.reject(&:empty?).join(' ')
          anchor_ids = link_anchor_ids_within(heading)

          heading.children.remove
          add_class(heading, 'vs-image-heading-epub')

          img = Nokogiri::XML::Node.new('img', doc)
          img['class'] = 'vs-image-heading-img'
          img['src'] = src
          img['alt'] = label
          heading.add_child(img)

          anchor_ids.each { heading.add_child(link_anchor_span(it, doc)) }
        end

        # 索引・用語集がリンク先にしているアンカー id の綴り。
        # 2 種の接頭辞に絞るのは、脚注 id のように別のフェーズが意図して外した id を
        # ここで復活させないため（strip_inline_footnote_ids_for_epub! と競合する）。
        INDEX_ANCHOR_ID_PATTERN = /\A(?:idx|gls-src)-/

        # 消える要素の中から、リンクの行き先になっているアンカー id を集める
        # （索引・用語集のアンカーと、相互参照の span.vs-sec-anchor）。
        def link_anchor_ids_within(*nodes)
          nodes.compact
               .flat_map { |node| node.css('[id]').to_a }
               .select { INDEX_ANCHOR_ID_PATTERN.match?(it['id']) || it['class'].to_s.split.include?('vs-sec-anchor') }
               .map { it['id'] }
               .uniq
        end

        # 中身の無いアンカー。紙面・画面の見た目には出さず、リンクの着地点だけを担う。
        def link_anchor_span(id, doc)
          span = Nokogiri::XML::Node.new('span', doc)
          span['id'] = id
          span['class'] = 'vs-epub-anchor'
          span
        end

        # 節絵を入れた h2 の親 article.section-topic に EPUB 用クラスを付け、
        # PDF 用の固定寸法グリッド（150px 行など）を components.css で解除できるようにする。
        def mark_section_topic_for_epub!(h2)
          article = h2.parent
          add_class(article, 'vs-section-topic-epub') if article && article['class'].to_s.split.include?('section-topic')
        end

        # 合成画像を生成・キャッシュし、HTML から参照する相対パスを返す。
        # クリーン EPUB（:epub）は高画質の合成 SVG（base64 画像を内包）をそのまま配り、
        # Kindle（:kindle）は SVG 内 base64 を非対応のため平坦 JPEG へラスタライズして配る（§1-2）。
        # 入力（フレーバ・種別・画像・番号・タイトル・フォント・色）のハッシュをファイル名にして
        # 同一見出しを使い回す。フレーバを鍵に含め SVG/JPEG のキャッシュ衝突を避ける。
        # 出力先は base_dir（消費者 dir）配下の images/headings/（著者 dir を汚さない・P4 §5.2-b）。
        # ツール不在・合成失敗時は nil（→ simple 縮退）。
        def heading_image_src(image_path:, number:, title:, kind:, font_family:,
                              number_color: '#333333', flavor: :epub, base_dir: '.', metrics: nil)
          # LAYOUT_VERSION ソルトでレイアウト刷新（縦長→横長の扉絵など）を鍵に反映する——
          # image_path/番号/タイトルが同じでもレイアウトが変わるため、--no-clean 時に残る旧画像を
          # 掴む事故を防ぐ（§4.4）。metrics も鍵に含め、文字数指定の差異を取りこぼさない
          # （字数を変えたのに旧画像が使われる事故を防ぐ）。
          key = Digest::SHA256.hexdigest(
            [HeadingImageComposer::LAYOUT_VERSION, flavor, kind, image_path,
             number, title, metrics, font_family, number_color].join('|')
          )[0, 16]
          dir = File.join(base_dir, Common.images_dir, HEADINGS_REL_SUBDIR)
          filename = "#{kind}-#{key}.#{flavor == :kindle ? 'jpg' : 'svg'}"
          abs = File.join(dir, filename)

          unless File.exist?(abs)
            composer_args = { image_path:, number:, title:, kind:, font_family:, number_color: }
            composer_args[:metrics] = metrics if metrics
            data = if flavor == :kindle
                     HeadingImageComposer.render(**composer_args)
                   else
                     HeadingImageComposer.compose(**composer_args)
                   end
            return nil unless data

            FileUtils.mkdir_p(dir)
            File.binwrite(abs, data)
          end

          "#{Common.images_dir}/#{HEADINGS_REL_SUBDIR}/#{filename}"
        end

        # 要素へ CSS クラスを追加（重複は付けない）。
        def add_class(node, klass)
          classes = node['class'].to_s.split
          return if classes.include?(klass)

          node['class'] = (classes << klass).join(' ')
        end

        # ================================================================
        # EPUB 用 WebP → JPEG/PNG トランスコード（§5-1）
        # ================================================================
        # Kindle は WebP 非対応のため、EPUB の <img> 参照 WebP を JPEG/PNG へ変換し
        # src を差し替える（epub-kindle-webp-transcode-spec.md）。PDF 経路は
        # WebP のまま（無影響）。出力は images/_epub_assets/<hash>.{jpg,png} に集約し、
        # 元の png/jpg ソースの上書き・問題のあるファイル名（アポストロフィ等）の同梱を
        # 同時に避ける。CSS 背景の WebP は EPUB で描画されないため対象外（除外する）。
        # 劣化方針: 元画像が残っていれば WebP を経由せず元から変換（二重劣化回避）。
        # 出力形式: 透過/可逆は PNG（無劣化）、不透過写真は JPEG(q90)。
        # ================================================================

        # EPUB 用トランスコード出力の集約サブディレクトリ（images/ 配下）。クリーン対象（clean.rb）。
        EPUB_ASSETS_REL_SUBDIR = '_epub_assets'

        # クリーン EPUB 用画像の長辺上限（px）。iPad Pro 12.9" の画面幅が 2048px で、
        # ここを超える表示先が事実上ないため頭打ちにする。Kindle と違い Kobo / Apple Books
        # には配信料の従量課金が無いので、上限は緩めに取る。
        EPUB_IMAGE_MAX_EDGE = 2048

        # Kindle 用画像の長辺上限（px）。この変換経路は :kindle でしか呼ばれないため、
        # クリーン EPUB（iPad 等の高精細画面で読まれうる）には影響しない。
        #
        # 1024 にする根拠: Amazon は入稿 KPF の画像を**すべて JPEG へ再エンコード**して配信する
        # （実測: KFX resources は 244 件すべて JPEG・透過は白へフラット化）。1600px のまま送っても
        # 端末表示に対して過剰で、配信サイズだけが増える。クリーン EPUB は 1600px を維持し、
        # 高精細画面向けの画質を落とさない。
        KINDLE_IMAGE_MAX_EDGE = 1024

        # 各 HTML の <img src="*.webp"> を JPEG/PNG へ変換し src を差し替える。
        # 変換結果はソース src 文字列でメモ化し、同一画像の重複変換を避ける。
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def transcode_webp_images_for_epub!(html_files)
          cache = {}
          html_files.each { |path| transcode_webp_in_file!(path, cache) }
          html_files
        end

        # クリーン EPUB 用に、PNG / JPEG の `<img>` 参照を WebP へ変換して差し替える。
        #
        # **EPUB では WebP がもっとも小さい。** ZIP へ素材のまま入るうえ、同じ絵で
        # WebP 280KB / JPEG 441KB という開きがある（実測）。EPUB 3.3 では image/webp が
        # コアメディアタイプなので、変換して困る読者はいない。
        #
        # 効くのは**素材を PNG / JPEG で置いている本**だけである。素材が既に WebP なら
        # 対象が 1 件も無く、何も起きない（本書がこれに当たる）。Kindle は WebP 非対応
        # なので通さない——あちらは逆向きに JPEG / PNG へ落とす。
        # ================================================================
        # 著者の SVG 図版を、書体を抱かせた派生へ差し替える（両フレーバ）
        # ================================================================
        # `<img>` 参照の SVG は独立文書なので、本文の @font-face も CSS 変数も届かない
        # （`type3-font-embedding-notes.md` §4）。この事情は PDF だけの話ではなく、
        # **EPUB でも図の書体は解決されない**。しかも EPUB は本文書体を埋め込まない
        # （`embed_fonts?` は false・本文は読者の書体で組まれる）ので、図が拠れる書体は
        # 図自身が持つものしかない。
        #
        # そこで PDF と同じ `DerivedSvg` の派生をそのまま配る。ラスタライズして逃げる手は
        # 採らない——librsvg は data: URI の @font-face を読まず（実測: 埋め込み前後の PNG が
        # バイト一致）、macOS では fontconfig に登録した書体も見ないため、**焼いた機械の
        # OS 書体**が焼き付いて成果物が再現しなくなる。ベクタのまま運べば決定論で、
        # 高精細画面でも鮮明で、しかも軽い。
        #
        # Kindle だけは KFX が SVG を扱えないのでここで焼く。書体が OS のものになるのは
        # 見出し画像（`heading_image_src`）が既に受け入れている割り切りと同じで、
        # この経路で新たに悪くなるものはない。
        #
        # **ローカライズより後に呼ぶこと。** 差し替えた元 SVG をパッケージから落とすので、
        # コピーが済んでいないと空振りし、未参照の重複が残る（`transcode_to_webp_for_clean_epub!`
        # と同じ理由）。
        # ================================================================
        def stage_author_svg_for_epub!(html_files, flavor:)
          cache = {}
          html_files.each { |path| stage_author_svg_in_file!(path, flavor, cache) }
          html_files
        end

        # 1 ファイル分の SVG 参照を派生へ差し替える。
        def stage_author_svg_in_file!(path, flavor, cache)
          html = File.read(path, encoding: 'utf-8')
          changed = false

          updated = html.gsub(/<img\b[^>]*>/i) do |tag|
            src = tag[/\ssrc="([^"]*)"/i, 1]
            svg_data_uri = flavor == :kindle && src&.start_with?(SVG_DATA_URI_PREFIX)
            next tag unless svg_data_uri || src&.match?(/\.svg\z/i)

            staged = cache.fetch(src) do
              cache[src] = svg_data_uri ? stage_svg_data_uri(src, File.dirname(path)) : stage_author_svg(src, File.dirname(path), flavor)
            end
            next tag unless staged

            changed = true
            tag.sub(/(\ssrc=")[^"]*(")/i, "\\1#{staged}\\2")
          end
          return unless changed

          File.write(path, updated, encoding: 'utf-8')
          # Kindle は文字を持たない図も焼くので、「書体入りの派生」では言い過ぎになる。
          kind = flavor == :kindle ? 'ラスタ' : '書体入りの派生'
          Common.log_info("[EPUB] #{File.basename(path)} の SVG 図版を#{kind}へ差し替えました")
        end

        # src の SVG を派生へ差し替え、staging の相対パスを返す。できなければ nil（src 据え置き）。
        # 変換元は cwd（ルート）の著者資産を読み、出力は base_dir（消費者 dir）配下の
        # images/_epub_assets/ に置く（著者 dir を汚さない・P4 §5.3）。
        def stage_author_svg(src_attr, base_dir, flavor)
          source = decode_html_entities(src_attr)
          unless File.exist?(source)
            candidate = File.join(Common::BUILD_HTML_DIR, source)
            source = candidate if File.exist?(candidate)
          end
          return nil unless File.exist?(source)

          embedded = DerivedSvg.prepare(source)
          # 文字を持たない図・既に書体を抱えた生成 SVG は派生を作らない。
          # クリーン EPUB は素材のまま運ぶ（ベクタの利点が残る）。
          #
          # **Kindle は派生が無くても原本を焼く。** Previewer 4 は同梱された SVG を
          # KVG へ変換しようとし、1 枚でも躓くと Enhanced Typesetting ごと無効にして
          # KPF ではなく Mobi を出す（`kindle-css-compatibility-notes.md` §5.5）。
          # 文字が無い図——ロゴや QR——も例外ではない。
          return nil if embedded.nil? && flavor != :kindle

          place_author_svg(embedded || source, src_attr, base_dir, flavor)
        rescue StandardError => e
          Common.log_warn("[EPUB] SVG 図版の差し替えに失敗（#{src_attr}）: #{e.message}")
          nil
        end

        # 本文に data: URI で埋め込んだ SVG。見つからない画像の代わりに置く代替画像
        # （ImagePathNormalizer#placeholder_image_path）がこの形になる。
        SVG_DATA_URI_PREFIX = 'data:image/svg+xml'

        # data: URI の SVG を Kindle 用に画像ファイルへ焼き、参照用の相対パスを返す（できなければ nil）。
        # Kindle Previewer は data: URI の SVG を「無効な datauri」（W14224）とし、内部エラーで変換を
        # 止めて KPF を出さない。焼く元の SVG はパッケージの外（一時ディレクトリ）に書く——
        # 同梱された SVG は 1 枚でも Enhanced Typesetting を落とすため（stage_author_svg と同じ事情）。
        def stage_svg_data_uri(src_attr, base_dir)
          header, data = decode_html_entities(src_attr).split(',', 2)
          svg = header.include?(';base64') ? data.to_s.unpack1('m') : CGI.unescape(data.to_s)
          dir = File.join(base_dir, Common.images_dir, EPUB_ASSETS_REL_SUBDIR)
          FileUtils.mkdir_p(dir)

          Dir.mktmpdir('vs-svg-data-uri') do |tmp|
            source = File.join(tmp, 'image.svg')
            File.write(source, svg)
            rasterize_author_svg(source, dir, Digest::SHA256.hexdigest(src_attr)[0, 16])
          end
        rescue StandardError => e
          Common.log_warn("[EPUB] data: URI の SVG を画像にできませんでした: #{e.message}")
          nil
        end

        # 派生を消費者 dir へ置き、参照用の相対パスを返す。
        def place_author_svg(embedded, src_attr, base_dir, flavor)
          ext = flavor == :kindle ? 'raster' : 'svg'
          key = Digest::SHA256.hexdigest(
            [File.expand_path(embedded), File.mtime(embedded).to_i, ext].join('|')
          )[0, 16]
          dir = File.join(base_dir, Common.images_dir, EPUB_ASSETS_REL_SUBDIR)
          FileUtils.mkdir_p(dir)

          rel = flavor == :kindle ? rasterize_author_svg(embedded, dir, key) : copy_author_svg(embedded, dir, key)
          return nil unless rel

          drop_packaged_original(base_dir, decode_html_entities(src_attr))
          rel
        end

        # クリーン EPUB: ベクタのまま置く。
        def copy_author_svg(embedded, dir, key)
          abs = File.join(dir, "#{key}.svg")
          FileUtils.cp(embedded, abs) unless File.exist?(abs)
          "#{Common.images_dir}/#{EPUB_ASSETS_REL_SUBDIR}/#{key}.svg" if File.size?(abs)
        end

        # Kindle: PNG へ焼いてから、透過の有無で PNG / JPEG を選ぶ。
        #
        # 形式の選び分けは WebP 経路（`epub_image_extension_for`）と同じ規則にする——
        # Kindle 端末のダークモードは背景を黒にするが画像は反転しないため、透過を白へ
        # 潰すと図の矩形が地の上に浮く。透過が無ければ JPEG のほうが小さい。
        def rasterize_author_svg(embedded, dir, key)
          png = File.join(dir, "#{key}.tmp.png")
          return nil unless system('rsvg-convert', '-w', KINDLE_IMAGE_MAX_EDGE.to_s, '-f', 'png',
                                   embedded, '-o', png, out: File::NULL, err: File::NULL) && File.size?(png)

          ext = image_has_alpha?(png) ? 'png' : 'jpg'
          abs = File.join(dir, "#{key}.#{ext}")
          converted = File.exist?(abs) || convert_image_for_epub(png, abs, ext)
          "#{Common.images_dir}/#{EPUB_ASSETS_REL_SUBDIR}/#{key}.#{ext}" if converted && File.size?(abs)
        ensure
          FileUtils.rm_f(png) if png
        end

        def transcode_to_webp_for_clean_epub!(html_files)
          cache = {}
          html_files.each { |path| transcode_to_webp_in_file!(path, cache) }
          html_files
        end

        # 1 ファイル分の PNG / JPEG 参照を WebP へ差し替える。
        def transcode_to_webp_in_file!(path, cache)
          html = File.read(path, encoding: 'utf-8')
          changed = false

          updated = html.gsub(/<img\b[^>]*>/i) do |tag|
            src = tag[/\ssrc="([^"]*)"/i, 1]
            next tag unless src&.match?(/\.(png|jpe?g)\z/i)

            staged = cache.fetch(src) { cache[src] = stage_webp_derivative(src, File.dirname(path)) }
            next tag unless staged

            changed = true
            tag.sub(/(\ssrc=")[^"]*(")/i, "\\1#{staged}\\2")
          end
          return unless changed

          File.write(path, updated, encoding: 'utf-8')
          Common.log_info("[EPUB] #{File.basename(path)} の PNG/JPEG を WebP へ差し替えました")
        end

        # src の PNG / JPEG を WebP へ変換し、staging の相対パスを返す。できなければ nil。
        # 置き場と鍵の作り方は Kindle 側（`stage_webp_replacement`）と揃える。
        def stage_webp_derivative(src_attr, base_dir)
          source = decode_html_entities(src_attr)
          unless File.exist?(source)
            candidate = File.join(Common::BUILD_HTML_DIR, source)
            source = candidate if File.exist?(candidate)
          end
          return nil unless File.exist?(source)

          key = Digest::SHA256.hexdigest(
            [File.expand_path(source), File.mtime(source).to_i, 'webp'].join('|')
          )[0, 16]
          dir = File.join(base_dir, Common.images_dir, EPUB_ASSETS_REL_SUBDIR)
          abs = File.join(dir, "#{key}.webp")
          rel = "#{Common.images_dir}/#{EPUB_ASSETS_REL_SUBDIR}/#{key}.webp"
          return rel if File.exist?(abs)

          FileUtils.mkdir_p(dir)
          return nil unless convert_to_webp_for_epub(source, abs)

          drop_packaged_original(base_dir, decode_html_entities(src_attr))
          rel
        rescue StandardError => e
          Common.log_warn("[EPUB] WebP 変換に失敗（#{src_attr}）: #{e.message}")
          nil
        end

        # 差し替えた元ファイルを、パッケージから落とす（未参照のまま太らせない）。
        #
        # **`localized_image?` で png / jpg を丸ごと外す手は採らない。** Kindle が WebP を
        # 外すのは KFX が読めないからで、外さなければ壊れる。クリーン EPUB にとって
        # png / jpg の除去は最適化にすぎず、著者の CSS が `images/` の画像を参照していれば
        # 壊す側に回る。**実際に差し替えたものだけ**を落とせば、その危険がない。
        def drop_packaged_original(base_dir, relative_src)
          packaged = File.join(base_dir, relative_src)
          FileUtils.rm_f(packaged) if File.file?(packaged)
        end

        # ================================================================
        # EPUB パッケージから、参照の切れた画像を回収する
        # ================================================================
        # ローカライズは images/・stylesheets/ を**参照を見ずに**丸ごと運ぶ。原稿から
        # 使っていない雛形の画像（扉絵の花・サンプル章の写真・絵文字の囲み数字）まで
        # 入り、1 章だけの本のクリーン EPUB が 19MB になっていた（うち 18.6MB が未参照・
        # 実測 2026-10-12）。差し替えを全部終えた後で、誰も見ていない画像を落とす。
        #
        # **Kindle では SVG を残すと KPF にならない。** Kindle Previewer 4 は同梱された
        # SVG を KVG へ変換しようとし、1 枚でも躓くと Enhanced Typesetting ごと無効にして
        # KPF ではなく Mobi を出す。参照されているかどうかは問わない——manifest に
        # 載っているだけで落ちる（実測 2026-09-22）。本文からの参照は、この時点で既に
        # 他の形式へ移っている。
        #
        #   ディスプレイ数式 → PNG   （`rasterize_display_math_for_kindle!`）
        #   インライン数式   → テキスト（`textify_simple_math_for_kindle!`）
        #   図版・ロゴ・QR   → ラスタ （`stage_author_svg_for_epub!`）
        #
        # **ローカライズと差し替えの両方より後に呼ぶこと。** 参照の有無で判断するので、
        # HTML の書き換えが終わっていないと、まだ使われている画像を落としてしまう。
        # 表紙（covers/）は Vivliostyle がこの後で作る cover.xhtml から参照されるので対象外。
        # ================================================================

        # 回収の対象にする画像の拡張子。
        SWEPT_IMAGE_GLOB = '*.{svg,png,jpg,jpeg,gif,webp}'

        def sweep_unreferenced_assets!(dir, flavor:)
          covers = File.join(dir, 'covers', '')
          images = Dir.glob(File.join(dir, '**', SWEPT_IMAGE_GLOB), File::FNM_CASEFOLD).reject { it.start_with?(covers) }
          return if images.empty?

          text = asset_reference_text(dir)
          kept, orphans = images.partition { text.include?(File.basename(it)) }

          freed = orphans.sum { File.size(it) }
          orphans.each { FileUtils.rm_f(it) }
          prune_empty_dirs!(dir)
          if orphans.any?
            Common.log_info("[EPUB] 参照の切れた画像をパッケージから外しました: #{orphans.size} 件" \
                            "（#{(freed / 1024.0).round} KB・flavor: #{flavor}）")
          end
          warn_svg_left_in_kindle_package(kept.grep(/\.svg\z/i)) if flavor == :kindle
        end

        # 参照元になりうるテキスト（章 HTML・CSS・SVG）をひとまとめにする。
        #
        # 照合はファイル名で行う（CSS の url() は CSS の場所からの相対で、パスでは突き合わせにくい）。
        # 同じ名前の画像が別の章にあれば両方残るが、消しすぎるより安全である。
        # 日本語のファイル名は href で %XX に符号化されうるので、復号した形も足しておく。
        # SVG を含めるのは、図版の中から別の画像を参照することがあるため。
        # EPUB に入らない目次（_toc）は数えない。章題の数式の画像がここから参照され続け、
        # Kindle パッケージに SVG が残っていた。
        def asset_reference_text(dir)
          text = Dir.glob(File.join(dir, '**', '*.{html,xhtml,css,svg}'))
                    .reject { excluded_basename?(it) }
                    .map { File.read(it, encoding: 'utf-8') }
                    .join("\n")
          "#{text}\n#{CGI.unescapeURIComponent(text.scrub)}"
        end

        # 落とせなかった SVG は、そのまま出すと KPF にならない。黙って通さない。
        def warn_svg_left_in_kindle_package(kept)
          return if kept.empty?

          names = kept.first(5).map { File.basename(it) }.join('、')
          names += "、ほか #{kept.size - 5} 件" if kept.size > 5
          Common.log_warn(
            "[EPUB] Kindle パッケージに SVG が #{kept.size} 件残りました: #{names}",
            detail: '→ Kindle Previewer は SVG があると Enhanced Typesetting を無効にし、KPF ではなく Mobi を出します。' \
                    '`vs doctor` で rsvg-convert（librsvg）が入っているかを確かめてください。'
          )
        end

        # 空になったディレクトリを畳む。
        #
        # **Kindle Previewer 4 は、空ディレクトリを含む EPUB の変換に失敗する**
        # （実測 2026-09-22: `Book Conversion failed` が 1 秒で返り、ログも出ない）。
        # epubcheck は PKG-014 の**警告**で通してしまうので、検証を足しても気づけない。
        # 入れ子で空になる場合があるため、変化がなくなるまで繰り返す。
        def prune_empty_dirs!(dir)
          loop do
            empty = Dir.glob(File.join(dir, '**', '*')).select { File.directory?(it) && Dir.children(it).empty? }
            break if empty.empty?

            empty.each { Dir.rmdir(it) }
          end
        end

        # PNG / JPEG → WebP。透過はそのまま保つ（EPUB は紙ではないので白へ落とさない）。
        # 画面幅に対して過剰な画素数はここでも落とす。
        def convert_to_webp_for_epub(source, dest)
          edge = target_edge_for(source, EPUB_IMAGE_MAX_EDGE)
          cmd = ['magick', source, '-auto-orient', '-resize', "#{edge}x#{edge}>", '-strip',
                 '-quality', '85', '-define', 'webp:method=4', dest]
          system(*cmd, out: File::NULL, err: File::NULL) && File.size?(dest)
        rescue StandardError
          false
        end

        # 1 ファイル分の <img> WebP 参照を変換・差し替える。
        def transcode_webp_in_file!(path, cache)
          html = File.read(path, encoding: 'utf-8')
          changed = false
          gallery = gallery_image_srcs(html)

          updated = html.gsub(/<img\b[^>]*>/i) do |tag|
            src = tag[/\ssrc="([^"]*)"/i, 1]
            next tag unless src&.match?(/\.webp\z/i)

            full = gallery.include?(decode_html_entities(src))
            staged = cache.fetch([src, full]) { cache[[src, full]] = stage_webp_replacement(src, File.dirname(path), full:) }
            next tag unless staged

            changed = true
            tag.sub(/(\ssrc=")[^"]*(")/i, "\\1#{staged}\\2")
          end
          return unless changed

          File.write(path, updated, encoding: 'utf-8')
          Common.log_info("[EPUB] #{File.basename(path)} の WebP 画像を JPEG/PNG へ差し替えました")
        end

        # 写真を横に並べる囲み（.pictures・.image-group）の中にある画像の src。
        def gallery_image_srcs(html)
          return [] unless html.match?(/class="(?:pictures|image-group)\b/)

          doc = PostProcessCommands::HtmlParser.parse_html_document(html)
          doc.css('div.pictures img, div.image-group img').filter_map { it['src'] }.uniq
        end

        # src の WebP を変換し、staging の相対パスを返す。変換不能なら nil（src 据え置き）。
        # 変換元は cwd（ルート）の著者資産を読み、出力は base_dir（消費者 dir）配下の
        # images/_epub_assets/ に置く（著者 dir を汚さない・P4 §5.3）。
        #
        # full: 写真を横に並べる囲みの画像は、紙面での割合で縮めない（convert_image_for_epub）。
        def stage_webp_replacement(src_attr, base_dir, full: false)
          webp_path = decode_html_entities(src_attr)
          # 著者資産（cwd 相対）で見つからない場合はワークスペース生成物（html/images/data/ 等）を
          # フォールバックで探す。DataImageResolver が置いた data 画像は cwd に実体が無い（spec §3.5）。
          unless File.exist?(webp_path)
            candidate = File.join(Common::BUILD_HTML_DIR, webp_path)
            webp_path = candidate if File.exist?(candidate)
          end
          return nil unless File.exist?(webp_path)

          source = transcode_source_for(webp_path)
          ext = epub_image_extension_for(source)
          key = Digest::SHA256.hexdigest(
            [File.expand_path(source), File.mtime(source).to_i, ext, (full ? 'full' : nil)].compact.join('|')
          )[0, 16]

          dir = File.join(base_dir, Common.images_dir, EPUB_ASSETS_REL_SUBDIR)
          abs = File.join(dir, "#{key}.#{ext}")
          rel = "#{Common.images_dir}/#{EPUB_ASSETS_REL_SUBDIR}/#{key}.#{ext}"
          return rel if File.exist?(abs)

          FileUtils.mkdir_p(dir)
          convert_image_for_epub(source, abs, ext, full:) ? rel : nil
        rescue StandardError => e
          Common.log_warn("[EPUB] WebP 変換に失敗（#{src_attr}）: #{e.message}")
          nil
        end

        # 変換元を決める。同名の元画像（png/jpg）が残っていれば二重劣化回避のため優先する。
        def transcode_source_for(webp_path)
          base = webp_path.sub(/\.webp\z/i, '')
          %w[.png .jpg .jpeg].each do |ext|
            candidate = "#{base}#{ext}"
            return candidate if File.exist?(candidate)
          end
          webp_path
        end

        # EPUB 用の出力拡張子を決める。透過/PNG/可逆 WebP は PNG（無劣化）、それ以外は JPEG。
        def epub_image_extension_for(source)
          return 'png' if File.extname(source).casecmp?('.png')
          return 'png' if image_has_alpha?(source)
          return 'png' if webp_lossless?(source)

          'jpg'
        end

        # 画像がアルファチャンネルを持つか（magick identify %A）。判定不能時は false。
        def image_has_alpha?(path)
          out, status = Open3.capture2('magick', 'identify', '-format', '%A', path)
          status.success? && %w[true blend].include?(out.strip.downcase)
        rescue StandardError
          false
        end

        # WebP が可逆圧縮か（magick identify -verbose の Compression 行）。webp 以外は false。
        def webp_lossless?(path)
          return false unless File.extname(path).casecmp?('.webp')

          out, status = Open3.capture2('magick', 'identify', '-verbose', path)
          status.success? && out.match?(/Compression:\s*Lossless/i)
        rescue StandardError
          false
        end

        # 変換元 → 出力（JPEG は白フラット化、PNG は透過保持）。成否を返す。
        #
        # 縮小先は端末の画面幅そのものではなく、**紙面で占めていた割合を掛けた値**にする
        # （`DerivedImage.viewport_target`）。版面の半分に並べた見本は Kindle でも画面の
        # 半分を占めるので、画面幅いっぱいの画素数は要らない。PDF を組んでいなければ
        # 従来どおり画面幅が上限になる。
        #
        # 写真を横に並べる囲み（.pictures・.image-group）の画像は `full: true` で、割合を掛けない。
        # PDF では 3 枚並びで版面の 3 分の 1 弱だったが、Kindle では 1 行 2 枚で画面の半分を占める
        # （lay_out_pictures_for_kindle!）。割合で縮めると長辺 322 px ほどになり、画面の半分に
        # 広げるには画素数が足りない。
        def convert_image_for_epub(source, dest, ext, full: false)
          edge = full ? KINDLE_IMAGE_MAX_EDGE : target_edge_for(source, KINDLE_IMAGE_MAX_EDGE)
          resize = ['-resize', "#{edge}x#{edge}>"]
          cmd = if ext == 'png'
                  ['magick', source, '-auto-orient', *resize, '-strip', dest]
                else
                  ['magick', source, '-auto-orient', '-background', 'white', '-flatten',
                   *resize, '-strip', '-quality', '90', dest]
                end
          system(*cmd, out: File::NULL, err: File::NULL)
        rescue StandardError
          false
        end

        # 画面幅に対して要る長辺（px）。寸法が読めなければ画面幅をそのまま返す。
        def target_edge_for(source, viewport_px)
          width, height = Common.image_size(source)
          return viewport_px unless width&.positive?

          DerivedImage.viewport_target(width, height, viewport_px)
        end

        # HTML 実体参照をデコードしてディスク上のパスへ戻す（&apos; を含む src の解決・§5-4）。
        # &amp; は最後に展開し二重デコードを避ける。
        def decode_html_entities(str)
          str.gsub('&apos;', "'").gsub('&quot;', '"').gsub('&lt;', '<').gsub('&gt;', '>').gsub('&amp;', '&')
        end

        # ================================================================
        # EPUB 用 Kindle レイアウト是正（epub-kindle-layout-spec.md）
        # ================================================================
        # Kindle のリフローは CSS Grid / position:absolute / ex 単位を解さないため、
        # PDF 向け CSS のままだと画像・数式・コード行番号が崩れる。EPUB 経路でのみ
        # 是正する。CSS で済むもの（book-card / img-text の画像上限）は body.vs-kindle
        # ガードの CSS（components.css / layout-utils.css / code.css）に置き、ここでは
        # マークアップ変更が要る 3 件（body マーカー付与・数式 ex→em・コードのテーブル化）を
        # 行う。PDF 完成後の共有 HTML を書き換えるため PDF へ副作用はない。
        # ================================================================

        # ex→em の換算係数。CSS 慣用の 1ex ≈ 0.5em（MathJax SVG の ex/em 比の近似）。
        # 端末フォント非依存の近似で、EPUB の本文サイズに収めるには十分（§3-2）。
        EX_TO_EM = 0.5

        # 表セル内の数式（単位記号など）の最低高さ（em）。Kindle は多列の表を縮小しがちで、
        # ×0.5 だと単位記号が読めなくなるため、表内に限り最低この高さを確保し等比拡大する。
        MIN_TABLE_MATH_EM = 1.0

        # 数式の画像だけのセルへ添える字（keep_cell_math_inline_for_kindle!）。ゼロ幅の空白。
        CELL_MATH_GLUE = "\u200B"

        # コードで始まるセルの頭へ添える字（align_code_cells_for_kindle!）。ゼロ幅の空白。
        CELL_CODE_GLUE = "\u200B"

        # 索引・用語集のリンクに出す章の名前の長さの上限（字）。
        CHAPTER_LABEL_MAX = 8

        # ディスプレイ数式のラスター化（Kindle 限定・§3-2.4）。
        # SVG は viewBox しか持たないので、焼く幅を <img> の ex 値から見積もる。
        # 1ex ≒ 8px（本文 16px 相当）に 3 倍のスケールを掛け、高 DPI でも粗く見えないようにする。
        DISPLAY_MATH_RASTER_KIND = 'math-png'
        DISPLAY_MATH_EX_PX = 8
        DISPLAY_MATH_SCALE = 3
        DISPLAY_MATH_FALLBACK_EX = 30 # style に ex が無いとき（通常起きない）の見積もり
        DISPLAY_MATH_MIN_PX = 200
        DISPLAY_MATH_MAX_PX = 2000

        # EPUB の基準フォント px（1em の近似）。数式 SVG は固有寸法を持たないため、Kindle が
        # inline の em/ex を無視すると img 既定の 300×150px で巨大表示される。これを防ぐため
        # em 値 × この係数を width/height の HTML 属性（px）として与え、Kindle でも本文相当に固定する。
        EPUB_BASE_FONT_PX = 16

        # 各 EPUB 章 HTML の <body> に vs-kindle クラスを付与する。
        # body.vs-kindle ガードの CSS（画像上限・コードテーブル体裁等）を効かせるための目印。
        # PDF 用 HTML には付かないため PDF では当該 CSS が不発で無害。
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def mark_body_for_kindle!(html_files) = mark_body!(html_files, 'vs-kindle')

        # Kindle 専用: 章 HTML のインライン <style> 内の webp url() 宣言を除去する（RSC-007 回避）。
        # Techbook が PDF の Type3 対策で head に注入する :root{ --h3-marker: url(...webp) } 等は、
        # Kindle では WebP を同梱しない（localize_assets! が除外）ため参照切れになる。
        # Kindle は var() も解さずこのマーカーを描画しないので、宣言ごと除去して無害化する。
        # sanitize_epub_css! は EPUB 内の .css ファイルが対象でインライン <style> は拾わないため、
        # ここで章 HTML の <style> ブロックを処理する。
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def strip_webp_inline_styles_for_kindle!(html_files)
          html_files.each do |path|
            html = File.read(path, encoding: 'utf-8')
            updated = html.gsub(%r{<style\b[^>]*>.*?</style>}m) { it.gsub(INLINE_WEBP_DECL_PATTERN, '') }
            next if updated == html

            File.write(path, updated, encoding: 'utf-8')
            Common.log_info("[EPUB] #{File.basename(path)} のインライン style から webp 参照を除去しました")
          end
          html_files
        end

        # Kindle 専用: h3 の印を文字へ戻す。Techbook は印を WebP の背景で描くために
        # span を空にするが、Kindle には WebP も var() も届かず、印だけが消えて字下げが残る。
        # ::before に頼らず実体の文字を入れるのは、Techbook でない本は span に印が残っていて
        # 二重になるため（KFX が :empty を解するかに賭けない）。
        def restore_h3_markers_for_kindle!(html_files)
          marker = Common::CONFIG.theme.markers.h3 || '♣'
          html_files.each do |path|
            doc = PostProcessCommands::HtmlParser.parse_html_document(File.read(path, encoding: 'utf-8'))
            empty = doc.css('span.subsection-marker').select { it.text.empty? }
            next if empty.empty?

            empty.each { it.content = marker }
            PostProcessCommands::HtmlParser.save_html_document(path, doc)
          end
          html_files
        end

        # 各 EPUB 章 HTML の <body> に vs-epub クラスを付与する（クリーン・Kindle 両フレーバ共通）。
        # body.vs-epub は「EPUB リフロー文脈」の目印で、PDF を壊さず EPUB だけに効かせたい
        # 体裁調整（例: コードブロックの折返し・改ページ許容）の足場にする。劣化用途ではない
        # （Kindle 専用の劣化は別途 vs-kindle で行う）。PDF 用 HTML には付かないため PDF では無害。
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def mark_body_for_epub!(html_files) = mark_body!(html_files, 'vs-epub')

        # 各 HTML の body にクラスを足す。
        def mark_body!(html_files, css_class)
          html_files.each do |path|
            html = File.read(path, encoding: 'utf-8')
            doc = PostProcessCommands::HtmlParser.parse_html_document(html)
            body = doc.at_css('body')
            next unless body

            add_class(body, css_class)
            PostProcessCommands::HtmlParser.save_html_document(path, doc)
          end
          html_files
        end

        # 横並びレイアウト（book-card / sideimage / img-text 系）のコンテナ画像に、幅と回り込みを
        # inline style で課す。Kindle は外部 CSS の画像サイズ指定を無視するが inline は尊重するため、
        # grid 崩壊時の全幅化を inline で確実に防ぐ。container クラス → 幅(%)・float 側の対応表で制御。
        LAYOUT_IMAGE_RULES = {
          'book-card' => { width: 40, float: 'left' },
          # sideimage 系は text 3 : image 1（画像 1/4 ＝ 25%）。本文を主役にし画像は脇に小さく添える。
          'sideimage' => { width: 25, float: 'left' },
          'sideimage-left' => { width: 25, float: 'left' },
          'sideimage-right' => { width: 25, float: 'right' },
          'img-text' => { width: 45, float: 'left' },
          'img-text2' => { width: 45, float: 'left' },
          'img-text3' => { width: 45, float: 'left' },
          'text-img' => { width: 45, float: 'right' },
          'text2-img' => { width: 45, float: 'right' },
          'text3-img' => { width: 45, float: 'right' }
        }.freeze

        # 横並びコンテナ内の画像に inline で幅・float を付与する。
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def constrain_layout_images_for_epub!(html_files)
          html_files.each do |path|
            html = File.read(path, encoding: 'utf-8')
            doc = PostProcessCommands::HtmlParser.parse_html_document(html)

            changed = false
            LAYOUT_IMAGE_RULES.each do |klass, rule|
              doc.css(".#{klass}").each do |container|
                target = layout_image_target(container)
                next unless target

                if target.parent == container && container.ancestors(FRAMED_BOX_SELECTOR).any?
                  lay_out_in_table!(container, target, rule)
                else
                  apply_inline_image_constraint!(target, rule)
                  # float は後ろの本文にしか回り込まない。本文 → 画像の順の原稿では、
                  # 画像が本文の下へ落ちるので先頭へ動かす。
                  first = container.element_children.first
                  first.add_previous_sibling(target) if target.parent == container && first != target
                end
                changed = true
              end
            end
            next unless changed

            PostProcessCommands::HtmlParser.save_html_document(path, doc)
            Common.log_info("[EPUB] #{File.basename(path)} の横並び画像を inline で制約しました")
          end
          html_files
        end

        # side-by-side の片側が本文の幅に占める割合（PDF は左右 2 列）。
        SIDE_BY_SIDE_COLUMN_RATIO = 0.5

        # 左右に並べる囲み（side-by-side）の中の図を、PDF と同じ大きさに抑える（両フレーバ）。
        #
        # EPUB・Kindle は side-by-side を上下に積む（画面の幅が分からず、狭い画面では左右とも
        # 読めなくなる・layout-utils.css）。積むと中の図が本文の幅いっぱいに広がり、PDF では
        # 片側に収まっていた mermaid の図がタブレットの画面を占めていた。図の幅を、書かれた幅
        # （{width=60%} など。無ければ 100%）に片側の割合を掛けた値にして、中央に置く。
        # Kindle は外部 CSS の画像の大きさを無視するので inline で付け、中央寄せは
        # margin-left / margin-right の auto で書く（margin-inline の auto は 0 に解かれる）。
        # ディスプレイ数式は文字の大きさに合わせてあるので触らない。
        def shrink_side_by_side_figures_for_epub!(html_files)
          html_files.each do |path|
            doc = PostProcessCommands::HtmlParser.parse_html_document(File.read(path, encoding: 'utf-8'))
            figures = doc.css('.side-by-side figure').reject { it['class'].to_s.split.include?('vs-math') || !it.at_css('img') }
            next if figures.empty?

            figures.each do |figure|
              written = figure['style'].to_s[/(?:\A|;)\s*width:\s*([\d.]+)%/, 1]&.to_f || 100.0
              width = (written * SIDE_BY_SIDE_COLUMN_RATIO).round(1)
              style = figure['style'].to_s.gsub(/(?:\A|;)\s*(?:max-)?width:[^;]*/, '').sub(/\A;/, '').strip
              figure['style'] = style
              add_inline_style(figure, "width: #{width}%; max-width: #{width}%; margin-left: auto; margin-right: auto;")
              add_inline_style(figure.at_css('img'), 'width: 100%; height: auto;')
            end
            PostProcessCommands::HtmlParser.save_html_document(path, doc)
            Common.log_info("[EPUB] #{File.basename(path)} の side-by-side の図 #{figures.size} 枚を片側の幅に抑えました")
          end
          html_files
        end

        # 写真を横に並べる囲み（.pictures）の、Kindle での 1 行の枚数の上限。
        # PDF とクリーン EPUB は 1 枚を 12em 以上にして、画面の幅に合わせて折り返す（A4 の本文では
        # 3 枚）。KFX は画面の幅で組み方を変えられないので、スマートフォンでも小さくなりすぎない
        # 2 枚を上限にする（3 枚なら 2 枚と 1 枚の 2 行。2026-11-07 ユーザー判断）
        KINDLE_PICTURES_MAX_COLUMNS = 2

        # 合成する 1 行の画像の幅（px）と、写真の間（幅に対する割合）。
        # どの行も同じ幅のキャンバスに焼き、Kindle では本文の幅いっぱいに表示する
        KINDLE_PICTURES_ROW_WIDTH = KINDLE_IMAGE_MAX_EDGE
        KINDLE_PICTURES_GAP_RATIO = 0.02

        # 写真を横に並べる囲み（.pictures・.image-group）を、Kindle では 1 行ずつ 1 枚の画像に
        # 合成して差し替える（:::{.showcase} の注釈と同じ考え方）。
        #
        # PDF は .pictures を flex、.image-group を grid で組むが、KFX はどちらも解さず、写真が
        # 1 枚ずつ本文の幅いっぱいに並んでいた。CSS で横に並べる手はどれも端末で崩れた
        # （Previewer で確かめた 2026-11-07・kindle-css-compatibility-notes.md）:
        # inline-block の箱に幅を付けると行の左の箱が約 1 字分狭くなり、img に幅を付けると
        # Phone で幅が守られず縦に並び、1 行の表は 1 ページに 1 枚になる。画像に焼けば、
        # どの端末でも PDF と同じ並びになる。
        #
        # 組み方は PDF に合わせる。.pictures は同じ幅で、行の高さはいちばん高い写真に合わせ、
        # ほかは中央で切り抜く（object-fit: cover）。1 枚だけの行も同じ幅で中央に置く。
        # .image-group は {width=40%} から作った比の幅で、上をそろえる（align-items: start）。
        def compose_pictures_for_kindle!(html_files)
          html_files.each do |path|
            doc = PostProcessCommands::HtmlParser.parse_html_document(File.read(path, encoding: 'utf-8'))
            containers = doc.css('div.pictures, div.image-group')
            next if containers.empty?

            html_dir = File.dirname(path)
            composed = containers.count { compose_picture_container!(it, html_dir) }
            next if composed.zero?

            PostProcessCommands::HtmlParser.save_html_document(path, doc)
            Common.log_info("[EPUB] #{File.basename(path)} の写真の並び #{composed} か所を 1 行 1 枚の画像に合成しました")
          end
          html_files
        end

        # 囲み 1 つを、行ごとの合成画像に差し替える。合成できなければ何もせず false を返す
        # （写真は 1 枚ずつ縦に並ぶ。欠けるよりよい）。
        def compose_picture_container!(container, html_dir)
          images = container.css('figure img')
          return false if images.size < 2

          sources = images.map { resolve_picture_source(it['src'].to_s, html_dir) }
          return false if sources.any?(&:nil?)

          group = container['class'].to_s.split.include?('image-group')
          rows = sources.zip(images.map { it['alt'].to_s }).each_slice(group ? 2 : KINDLE_PICTURES_MAX_COLUMNS).to_a
          ratio = group ? image_group_ratio(container['style'].to_s) : nil
          figures = rows.map do |row|
            rel = compose_picture_row(row.map(&:first), html_dir, ratio:)
            return false unless rel

            alt = CGI.escapeHTML(row.map(&:last).reject(&:empty?).join('・'))
            %(<figure style="margin: 0 0 0.5em 0;"><img src="#{rel}" alt="#{alt}" style="width: 100%; height: auto; margin: 0;" /></figure>)
          end
          container.children.each(&:remove)
          container.add_child(container.document.fragment(figures.join))
          true
        end

        # 画像の実体のパス。変換済みの画像は HTML の隣、原稿の画像はルートからの相対で探す。
        def resolve_picture_source(src, html_dir)
          path = decode_html_entities(src)
          [File.join(html_dir, path), path, File.join(Common::BUILD_HTML_DIR, path)].find { File.file?(it) }
        end

        # .image-group の 2 列の比（post_process が {width=40%} から書いた --image-group-col1/2）。
        def image_group_ratio(style)
          %w[col1 col2].map { style[/--image-group-#{it}:\s*([\d.]+)fr/, 1]&.to_f || 1.0 }
        end

        # 1 行を合成し、HTML から見た相対パスを返す。失敗したら nil。
        def compose_picture_row(sources, html_dir, ratio: nil)
          layout = picture_row_layout(sources, ratio:)
          return nil unless layout

          key = Digest::SHA256.hexdigest(
            (sources.map { [File.expand_path(it), File.mtime(it).to_i] } + [ratio, KINDLE_PICTURES_ROW_WIDTH]).inspect
          )[0, 16]
          rel = "#{Common.images_dir}/#{EPUB_ASSETS_REL_SUBDIR}/pictures-#{key}.jpg"
          dest = File.join(html_dir, rel)
          return rel if File.exist?(dest)

          FileUtils.mkdir_p(File.dirname(dest))
          cmd = ['magick', '-size', "#{KINDLE_PICTURES_ROW_WIDTH}x#{layout[:height]}", 'xc:white']
          layout[:cells].each do |cell|
            fit = if ratio
                    ['-resize', "#{cell[:width]}x"]
                  else
                    ['-resize', "#{cell[:width]}x#{layout[:height]}^", '-gravity', 'center',
                     '-extent', "#{cell[:width]}x#{layout[:height]}", '+gravity']
                  end
            cmd += ['(', cell[:source], '-auto-orient', '-background', 'white', '-flatten', *fit, ')',
                    '-geometry', "+#{cell[:x]}+0", '-composite']
          end
          cmd += ['-strip', '-quality', '90', dest]
          system(*cmd, out: File::NULL, err: File::NULL) && File.exist?(dest) ? rel : nil
        end

        # 1 行の各写真の幅と左端（px）と、行の高さ。
        # .pictures（ratio なし）は同じ幅で、高さはいちばん高い写真に合わせる。枚数が上限に
        # 満たない行も同じ幅のまま中央に置く。.image-group は比の幅で、高さは高いほう。
        def picture_row_layout(sources, ratio: nil)
          sizes = sources.map { Common.image_size(it) }
          return nil if sizes.any?(&:nil?)

          gap = (KINDLE_PICTURES_ROW_WIDTH * KINDLE_PICTURES_GAP_RATIO).round
          columns = ratio ? 2 : KINDLE_PICTURES_MAX_COLUMNS
          available = KINDLE_PICTURES_ROW_WIDTH - (gap * (columns - 1))
          widths = if ratio
                     ratio.first(sources.size).map { (available * it / ratio.sum).floor }
                   else
                     Array.new(sources.size, available / columns)
                   end
          height = sizes.zip(widths).map { |(w, h), cell| (cell * h.to_f / w).round }.max
          used = widths.sum + (gap * (widths.size - 1))
          x = (KINDLE_PICTURES_ROW_WIDTH - used) / 2
          cells = sources.zip(widths).map do |source, width|
            cell = { source:, width:, x: }
            x += width + gap
            cell
          end
          { height:, cells: }
        end

        # 枠の中の横並びを、float から 1 行の表へ組み替える。
        #
        # KFX は枠を中の float まで伸ばさないので、本文が画像より短いと画像が枠の下へはみ出す。
        # clearfix・実体の clear・overflow・inline-block・vw の min-height はどれも効かず、
        # 表のセルなら枠は画像の高さまで伸びる（Previewer の画面で確かめた。2026-11-01）。
        # 枠の外は回り込みのほうが紙面を使い切れるので float のままにする。
        #
        # @param container [Nokogiri::XML::Element] 横並びのコンテナ
        # @param image [Nokogiri::XML::Element] コンテナ直下の画像（img または figure）
        # @param rule [Hash] LAYOUT_IMAGE_RULES の 1 件
        def lay_out_in_table!(container, image, rule)
          apply_inline_image_constraint!(image, rule.merge(width: 100, float: 'none'))
          add_inline_style(image, 'max-height: none; margin: 0;')
          # KFX は表の中の画像をページの残りの高さまで縮める。page-break-inside は表にも枠にも
          # 効かず、min-width を付けると縮めずに表ごと次のページへ送る（Previewer で確かめた）。
          add_inline_style(image.at_css('img') || image, 'min-width: 100%;')

          doc = container.document
          left = rule[:float] == 'left'
          gap = left ? '0 1em 0 0' : '0 0 0 1em'
          image_cell = doc.create_element('td', style: "width: #{rule[:width]}%; border: none; padding: #{gap}; vertical-align: top;")
          body_cell = doc.create_element('td', style: 'border: none; padding: 0; vertical-align: top;')
          container.children.reject { it == image }.each { body_cell.add_child(it) }
          image_cell.add_child(image)

          row = doc.create_element('tr')
          (left ? [image_cell, body_cell] : [body_cell, image_cell]).each { row.add_child(it) }
          table = doc.create_element('table', style: 'width: 100%; border: none; margin: 0;')
          table.add_child(row)
          container.add_child(table)
        end

        # コンテナ直下の画像要素（figure 優先・無ければ img、無ければ子孫 img）を返す。
        def layout_image_target(container)
          direct = container.element_children.find { %w[figure img].include?(it.name) }
          direct || container.at_css('img')
        end

        # 画像要素（img/figure）へ幅・float を inline で付与する。figure の場合は内側 img も 100% に。
        def apply_inline_image_constraint!(node, rule)
          add_inline_style(node, "max-width: #{rule[:width]}%; width: #{rule[:width]}%; height: auto; float: #{rule[:float]};")
          return unless node.name == 'figure'

          inner = node.at_css('img')
          add_inline_style(inner, 'width: 100%; height: auto;') if inner
        end

        # 既存 style を保ったまま CSS 宣言を追記する。
        def add_inline_style(node, css)
          existing = node['style'].to_s.strip
          existing += ';' unless existing.empty? || existing.end_with?(';')
          node['style'] = "#{existing}#{css}"
        end

        # Kindle 用に、単純なインライン数式（img.vs-math-inline）を HTML テキストへ変換する。
        # KFX は画像を本文フォント相対サイズにできず、数式 SVG がフォントサイズ変更に追従しない
        # （KNOWN_ISSUES の 2 件）。alt に保存された元 LaTeX を MathTextRenderer のサブセットで
        # テキスト化できたものだけ <span class="vs-math vs-math-text"> へ置換し、以降フォントに
        # 100% 追従させる（kindle-inline-math-textify-spec.md §2・§4.2）。
        # ディスプレイ数式（figure.vs-math-display）は対象外——行占有で px 固定でも破綻しない。
        # 置換後は img.vs-math-inline が消えるため冪等。
        #
        # **落とし先は 3 段**（plain-math-notation-spec.md §3-2.3）:
        #   1. MathTextRenderer が通る      → HTML（変数が斜体・真の <sup>。いちばん綺麗）
        #   2. 通らない & 素の表記で書かれた → **著者の原文をテキストで**
        #   3. 通らない & LaTeX で書かれた   → SVG のまま（convert_math_units_for_epub! が px を効かせる）
        #
        # 2 が要るのは、変換器が起こした TeX を MathTextRenderer が受理しきれないため。
        # `sin(x)` は `\sin(x)` になるが `\sin` はあちらのホワイトリストに無い——そこで SVG へ
        # 落とすと、変換器を入れる前より Kindle が悪くなる（実測 34 種）。**素の表記はそのまま
        # 読める形で書かれている**ので、原文を出すのが最も素直で、かつ拒否が起きなくなる
        # （実測: 追従率 20% → 100%）。LaTeX で書かれた式（data-vs-tex が無い）に原文は使えない
        # ——`\sqrt{2}` と出てしまうため。
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def textify_simple_math_for_kindle!(html_files)
          html_files.each do |path|
            doc = PostProcessCommands::HtmlParser.parse_html_document(File.read(path, encoding: 'utf-8'))
            nodes = doc.css('img.vs-math-inline')
            next if nodes.empty?

            counts = Hash.new(0)
            nodes.each { |img| counts[textify_inline_math!(img, doc)] += 1 }
            next if counts[:html].zero? && counts[:plain].zero?

            PostProcessCommands::HtmlParser.save_html_document(path, doc)
            Common.log_info(
              "[EPUB] #{File.basename(path)} のインライン数式 #{counts[:html] + counts[:plain]} 件をテキスト化" \
              "（HTML #{counts[:html]} 件 / 原文 #{counts[:plain]} 件" \
              "#{counts[:svg].positive? ? " / SVG 維持 #{counts[:svg]} 件" : ''}）"
            )
          end
          html_files
        end

        # <img> 1 つの落とし先を決めて置換する。戻り値は :html / :plain / :svg。
        def textify_inline_math!(img, doc)
          # 素の表記から起こした式は data-vs-tex に TeX が入っている（alt は著者の原文のまま）。
          hint = img['data-vs-tex'].to_s
          source = strip_math_delimiters(img['alt'])
          latex = hint.empty? ? source : hint

          if (html = MathTextRenderer.render(latex))
            img.replace(math_text_span(doc, inner_html: html))
            :html
          elsif !hint.empty? && !source.empty?
            img.replace(math_text_span(doc, text: source))
            :plain
          else
            :svg
          end
        end

        # テキスト化した数式を包む span。text: で渡すと Nokogiri が HTML 予約文字を退避する。
        def math_text_span(doc, inner_html: nil, text: nil)
          span = Nokogiri::XML::Node.new('span', doc)
          span['class'] = text ? 'vs-math vs-math-text vs-math-plain' : 'vs-math vs-math-text'
          text ? span.content = text : span.inner_html = inner_html
          span
        end

        # ディスプレイ数式（figure.vs-math-display の <img>）を PNG へ差し替える。
        # Kindle 限定（plain-math-notation-spec.md §3-2.4）。
        #
        # なぜテキスト化でなくラスターか: ディスプレイ数式は `Σ` や `∫` を含む大きな式を
        # 独立行に組むための記法で、組版を保つことに意味がある。行を占有するので px 固定でも
        # 破綻しない。加えて KFX の SVG 対応は不確実（kindle-inline-math-textify-spec.md §1-4）
        # なので、PNG のほうが確実に運べる。日本語を含む式の `<text>` 問題もここで消える
        # ——ラスターはビルド機で焼くのでフォントが必ず在る。
        #
        # **クリーン EPUB はラスター化しない。** 数式 SVG はパスだけで安全であり、
        # Kobo・Apple では拡大に強いベクタの利点が残る（§3-2.2）。
        # rsvg-convert 不在・変換失敗時は SVG のまま残して警告する（ビルドは止めない）。
        def rasterize_display_math_for_kindle!(html_files)
          return html_files unless rsvg_available?

          html_files.each do |path|
            doc = PostProcessCommands::HtmlParser.parse_html_document(File.read(path, encoding: 'utf-8'))
            images = doc.css('figure.vs-math-display img')
            next if images.empty?

            replaced = images.count { rasterize_display_math_image!(it, path) }
            next if replaced.zero?

            PostProcessCommands::HtmlParser.save_html_document(path, doc)
            Common.log_info("[EPUB] #{File.basename(path)} のディスプレイ数式 #{replaced} 件を PNG へ差し替えました")
          end
          html_files
        end

        # <img> 1 つを PNG へ差し替える。差し替えたら true。
        def rasterize_display_math_image!(img, html_path)
          src = img['src'].to_s
          return false unless src.end_with?('.svg')

          svg_path = File.join(Common::BUILD_HTML_DIR, src)
          return false unless File.exist?(svg_path)

          png = "#{File.basename(src, '.svg')}.png"
          out_dir = File.dirname(svg_path)
          ok = PreProcessCommands::GeneratedAssetCache.fetch(DISPLAY_MATH_RASTER_KIND, [png], out_dir:) do |cache|
            write_display_math_png(svg_path, File.join(cache, png), img)
          end
          unless ok
            Common.log_warn(
              "[EPUB] ディスプレイ数式をラスター化できませんでした: #{src}",
              detail: "→ #{File.basename(html_path)} は SVG 参照のまま出力します（Kindle で表示されない可能性があります）"
            )
            return false
          end

          img['src'] = "#{File.dirname(src)}/#{png}"
          true
        end

        # SVG を PNG へ焼く。幅は <img> の style に写された ex 値から見積もる
        # （SVG 本体は viewBox だけで固有寸法を持たないため、指定しないと既定値で小さく焼ける）。
        def write_display_math_png(svg_path, png_path, img)
          ex = img['style'].to_s[/width:\s*([\d.]+)ex/, 1].to_f
          width = ((ex.positive? ? ex : DISPLAY_MATH_FALLBACK_EX) * DISPLAY_MATH_EX_PX * DISPLAY_MATH_SCALE).round
          width = width.clamp(DISPLAY_MATH_MIN_PX, DISPLAY_MATH_MAX_PX)
          png, status = Open3.capture2('rsvg-convert', '-w', width.to_s, '-f', 'png', svg_path, binmode: true)
          return false unless status.success? && !png.empty?

          File.binwrite(png_path, png)
          true
        rescue StandardError => e
          Common.log_debug("[EPUB] rsvg-convert に失敗しました: #{e.class}: #{e.message}")
          false
        end

        def rsvg_available?
          return @rsvg_available unless @rsvg_available.nil?

          @rsvg_available = system('rsvg-convert', '--version', out: File::NULL, err: File::NULL) || false
          Common.log_warn('[EPUB] rsvg-convert が無いため、ディスプレイ数式は SVG のまま出力します') unless @rsvg_available
          @rsvg_available
        end

        # 数式 alt から $…$ / \(…\) デリミタを剥いで LaTeX 本文を取り出す。
        def strip_math_delimiters(alt)
          s = alt.to_s.strip
          if s.start_with?('\\(') && s.end_with?('\\)')
            s[2...-2].to_s.strip
          elsif s.start_with?('$') && s.end_with?('$')
            s[1...-1].to_s.strip
          else
            s
          end
        end

        # inline 数式（img.vs-math-inline）・display 数式画像の inline style の ex 値を em へ変換し、
        # さらに px の width/height 属性をフォールバックとして付与する。
        # CSS を解す閲覧アプリは em（style）で本文連動、Kindle は em を無視して px 属性で本文相当に固定する。
        # 固有寸法のない数式 SVG は px 属性が無いと 300px 既定で巨大表示されるため（§3）。
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def convert_math_units_for_epub!(html_files)
          html_files.each do |path|
            html = File.read(path, encoding: 'utf-8')
            doc = PostProcessCommands::HtmlParser.parse_html_document(html)

            nodes = doc.css('img.vs-math-inline, figure.vs-math-display img')
            next if nodes.empty?

            nodes.each do |img|
              style = img['style']
              next if style.nil? || style.empty?

              converted = convert_math_style(style, in_table: math_in_table?(img))
              img['style'] = converted unless converted == style
              apply_math_px_fallback!(img, converted)
            end

            PostProcessCommands::HtmlParser.save_html_document(path, doc)
            Common.log_info("[EPUB] #{File.basename(path)} の数式寸法を em＋px 属性へ整えました")
          end
          html_files
        end

        # style の em 値から px を算出し、width/height の HTML 属性へ反映する（Kindle 用フォールバック）。
        def apply_math_px_fallback!(img, style)
          w = style[/width:\s*(-?\d*\.?\d+)em/, 1]&.to_f
          h = style[/height:\s*(-?\d*\.?\d+)em/, 1]&.to_f
          img['width'] = (w * EPUB_BASE_FONT_PX).round.to_s if w&.positive?
          img['height'] = (h * EPUB_BASE_FONT_PX).round.to_s if h&.positive?
        end

        # 数式画像が表セル（td/th）内にあるか。
        def math_in_table?(img) = img.ancestors('td, th').any?

        # 数式の画像だけのセルへ、ゼロ幅の空白を添える。
        #
        # KFX はセルの中身が画像だけだと、画像を列の幅いっぱいまで引き伸ばすことがある。
        # 同じ表でも `$\frac14$ 倍` のように文字が並ぶセルは指定の大きさで描かれ、文字さえ
        # あれば起きない。ただし字の種類を選ぶ——NBSP は空白として捨てられて効かず、
        # ゼロ幅の空白は残る（Previewer の画面で確かめた。2026-10-30）。
        # 字が既にあれば text が空にならないので、2 回通しても増えない。
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def keep_cell_math_inline_for_kindle!(html_files)
          html_files.each do |path|
            doc = PostProcessCommands::HtmlParser.parse_html_document(File.read(path, encoding: 'utf-8'))
            cells = doc.css('td, th').select { it.at_css('img.vs-math-inline') && it.text.strip.empty? }
            next if cells.empty?

            cells.each { it.css('img.vs-math-inline').last.add_next_sibling(Nokogiri::XML::Text.new(CELL_MATH_GLUE, doc)) }
            PostProcessCommands::HtmlParser.save_html_document(path, doc)
            Common.log_info("[EPUB] #{File.basename(path)} の数式だけのセル #{cells.size} 件に字を添えました")
          end
          html_files
        end

        # コードで始まるセルの頭へ、ゼロ幅の空白を添える。
        #
        # KFX は、等幅の字が `-` や `.` で始まるセルだけ、1 行目を左へずらす。`:recto` や
        # 地の文の `--plain`、段落や箇条書きの中ではずれない。padding・text-indent・white-space・
        # 折り返しの指定は効かず、前に字を置くと揃う（Previewer の画面で確かめた。2026-11-01）。
        # ずれる字を数え上げなくて済むよう、コードで始まるセルにはすべて添える。
        # 字が既にあれば先頭が code でなくなるので、2 回通しても増えない。
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def align_code_cells_for_kindle!(html_files)
          html_files.each do |path|
            doc = PostProcessCommands::HtmlParser.parse_html_document(File.read(path, encoding: 'utf-8'))
            codes = doc.css('td').filter_map { it.children.reject(&:blank?).first }.select { it.name == 'code' }
            next if codes.empty?

            codes.each { it.add_previous_sibling(Nokogiri::XML::Text.new(CELL_CODE_GLUE, doc)) }
            PostProcessCommands::HtmlParser.save_html_document(path, doc)
            Common.log_info("[EPUB] #{File.basename(path)} のコードで始まるセル #{codes.size} 件に字を添えました")
          end
          html_files
        end

        # 索引の語を、横に 2 つずつ並ぶ形へ組み替える（Kindle 限定）。
        #
        # KFX は `columns` を解さないので、PDF の 2 段組みは 1 列に潰れ、語とページ番号が別の行へ
        # 分かれて画面の右半分が空く。表にすれば 2 列に組めるが、KFX の表は一度拡大しないと
        # リンクをたどれず、索引の役目を果たさない。float は横に並ばなかった。
        # `inline-block` の幅なら文字のリンクのまま 2 列になる（Previewer の画面で確かめた）。
        #
        # 並びは行ごとに左・右とする。リフローではページの高さが読者の設定で変わるので、
        # 左の段を下まで埋めてから右の段へ移る組み方はできない。節の中だけ縦に並べると、
        # 節がページをまたいだときに語の順が飛ぶ。
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def layout_index_columns_for_kindle!(html_files)
          path = html_files.find { File.basename(it, '.html') == '_indexpage' }
          return html_files unless path

          doc = PostProcessCommands::HtmlParser.parse_html_document(File.read(path, encoding: 'utf-8'))
          lists = doc.css('div.index-section dl.index-list')
          return html_files if lists.empty?

          lists.each { it.replace(doc.fragment(index_items_html(it))) }
          PostProcessCommands::HtmlParser.save_html_document(path, doc)
          Common.log_info('[EPUB] 索引を 2 列に組み替えました')
          html_files
        end

        # `index-list` を残すのは、リンクの体裁（太字の主要参照など）の規則をそのまま使うため。
        # 語の間に空白を置かない——行頭に回った空白のぶん、語の先頭がずれる。
        def index_items_html(list)
          items = list.css('dt').map do |term|
            %(<span class="vs-index-item"><span class="vs-index-term">#{term.inner_html}</span> ) +
              %(<span class="vs-index-refs">#{term.next_element.inner_html}</span></span>)
          end
          %(<div class="index-list vs-index-items">#{items.join}</div>)
        end

        # style 文字列の `<数値>ex` を em へ換算する。基本は ×0.5。表セル内で換算後の
        # height が MIN_TABLE_MATH_EM 未満になる場合は、height がその値になるよう全寸法を
        # 等比拡大する（縦横比・ベースラインを保ったまま単位記号を読める大きさにする）。
        def convert_math_style(style, in_table:)
          factor = EX_TO_EM
          if in_table
            height_ex = style[/height:\s*(-?\d*\.?\d+)ex/, 1]&.to_f
            if height_ex&.positive? && height_ex * EX_TO_EM < MIN_TABLE_MATH_EM
              factor = MIN_TABLE_MATH_EM / height_ex
            end
          end

          style.gsub(/(-?\d*\.?\d+)ex\b/) do
            "#{(::Regexp.last_match(1).to_f * factor).round(4)}em"
          end
        end

        # tip / memo / column / notice / note（コラム・注記枠）に見出しラベル要素を実体注入する。
        # EPUB / Kindle の脚注へ番号を実テキストで注入する。
        #
        # リフローにはページ下部が無いので、PDF が脚注領域へ降ろしている aside は
        # 参照した段落の直後にそのまま残る。素のままだと番号も区切りも無く、本文と
        # 地続きの文字列にしか見えない（どこからが脚注か読者に分からない）。
        # 番号を実体で置き、CSS 側（components.css の body.vs-epub 規則）で
        # 一回り小さい注記ブロックとして見せる。
        #
        # ::before ではなく実テキストにするのは Kindle(KFX) が擬似要素を解さないため。
        # クリーン EPUB も同じ経路に揃えてフレーバ分岐を増やさない（vs-adm-label と同じ方式）。
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def decorate_footnotes_for_epub!(html_files)
          html_files.each do |path|
            doc = PostProcessCommands::HtmlParser.parse_html_document(File.read(path, encoding: 'utf-8'))

            changed = false
            doc.css('aside.page-footnote-print[data-footnote-number]').each do |aside|
              next if aside.at_css('.vs-fn-num') # 二重注入を防ぐ（冪等）

              span = Nokogiri::XML::Node.new('span', doc)
              span['class'] = 'vs-fn-num'
              span.content = "#{aside['data-footnote-number']}. "
              aside.prepend_child(span)
              changed = true
            end
            next unless changed

            PostProcessCommands::HtmlParser.save_html_document(path, doc)
            Common.log_info("[EPUB] #{File.basename(path)} の脚注に番号を注入しました")
          end
          html_files
        end

        # Kindle のコード行番号の桁数（実テキスト注入・nbsp で右詰め）。
        # 3 桁あれば実用上足り、番号 3 桁＋区切り 1 文字が CSS の番号欄幅（2.4em）と
        # 対応する。ブロックごとの最大桁に合わせると折返しのぶら下げ位置がブロック
        # ごとにずれるため、固定にしている（pdf-code-line-numbers-spec.md §3.3）。
        CODE_LINE_NUMBER_DIGITS = 3

        # PDF では ::before（position:absolute）でラベル帯を描くが、Kindle は absolute を無視して
        # ラベルが消える。実体の <p class="vs-adm-label"> を先頭に挿し、枠線は code/chapter CSS の
        # body.vs-kindle ルール（px 枠線）に委ねることで、Kindle でもラベル付きの囲み枠を保証する（§5）。
        # notice / note は PDF では ::before ラベルを持たないが、Kindle では囲み枠＋ラベルへ劣化させる。
        ADMONITION_LABELS = {
          'tip' => '【TIP】', 'memo' => '【MEMO】', 'column' => '【COLUMN】',
          'notice' => '【NOTICE】', 'note' => '【NOTE】',
          'output' => '【OUTPUT】', 'terminal' => '【TERMINAL】'
        }.freeze

        # 枠を描く囲み。中の横並びは表で組む（lay_out_in_table!）。
        FRAMED_BOX_SELECTOR = [*ADMONITION_LABELS.keys, 'diagram'].map { "div.#{it}" }.join(', ').freeze

        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def decorate_admonitions_for_epub!(html_files)
          html_files.each do |path|
            html = File.read(path, encoding: 'utf-8')
            doc = PostProcessCommands::HtmlParser.parse_html_document(html)

            changed = false
            ADMONITION_LABELS.each do |klass, label|
              doc.css("div.#{klass}").each do |box|
                # 二重注入を防ぐ。直下だけを見る（入れ子の囲みのラベルで外側を飛ばさない）
                next if box.element_children.any? { %w[vs-adm-label vs-adm-head].intersect?(it['class'].to_s.split) }

                node = Nokogiri::XML::Node.new('p', doc)
                node['class'] = 'vs-adm-label'
                node.content = label
                frame_admonition_for_kindle!(box, node)
                changed = true
              end
            end
            next unless changed

            PostProcessCommands::HtmlParser.save_html_document(path, doc)
            Common.log_info("[EPUB] #{File.basename(path)} のコラム枠にラベルを注入しました")
          end
          html_files
        end

        # ラベルを差し込み、囲みの中を次の形に組み直す。
        #
        #   <div class="tip">                         枠の左右と下の線（左右の余白は 0）
        #     <div class="vs-adm-head">               割らない包み。枠の上辺の線を描く
        #       <p class="vs-adm-label">【TIP】</p>   枠の上の余白
        #       <div class="vs-adm-body">最初の中身</div>
        #     </div>
        #     <div class="vs-adm-body">残りの中身</div>
        #   </div>
        #
        # KFX は page-break-after: avoid を守らず、ページの残りが少ないとラベルだけを前のページに
        # 残す。包みの page-break-inside: avoid は効くので、ラベルは最初の中身と同じページに組まれる
        # （最初の中身が 1 ページより長ければ、包みを次のページから始めて中で割る。実測）。
        # ただし効くのは線を持つ包みだけで、線のない div の avoid は捨てられた。
        # 枠の上辺は包みが描く。枠のほうに上辺があると、包みが次のページへ移ったとき、枠の上端
        # だけが前のページに残るため。上辺を枠の左右の線までつなぐため、左右の余白は枠でなく
        # ラベルと .vs-adm-body が持つ（負の余白は Previewer が浅く描き、余白の大きさで深さが変わった）。
        # 寸法と色は chapter-common.css の body.vs-kindle .vs-adm-head ほか。
        def frame_admonition_for_kindle!(box, label)
          doc = box.document
          first = box.element_children.first
          rest = first ? first.xpath('following-sibling::node()').to_a : []

          head = doc.create_element('div', class: 'vs-adm-head')
          box.prepend_child(head)
          head.add_child(label)
          return unless first

          head.add_child(admonition_body(doc, [first]))
          box.add_child(admonition_body(doc, rest)) if rest.any? { it.element? || !it.text.strip.empty? }
        end

        # 囲みの中身を、左右の余白を持つ div.vs-adm-body へ移す。
        def admonition_body(doc, nodes)
          body = doc.create_element('div', class: 'vs-adm-body')
          nodes.each { body.add_child(it) }
          body
        end

        # 小さな挿絵の吹き出しの色の変数と、Kindle で描く宣言（改善案 #157）。
        SPOT_BALLOON_PROPERTIES = { '--spot-balloon-border' => 'border-color',
                                    '--spot-balloon-bg' => 'background' }.freeze

        # 蛍光ペン `==字=={background=…}` の `style="--_mark-color: 値"` を `background-color: 値` にする
        # （Kindle のみ・inline-color-mark-spec.md §5.2）。KFX は style 属性の変数も linear-gradient() も
        # 読まないので、背の全体を著者の色で塗る。値は前処理が CSS の色の名前と #rrggbb に限っている
        # @param html_files [Array<String>]
        # @return [Array<String>] そのままの配列（パス変更なし）
        def literalize_mark_colors_for_kindle!(html_files)
          html_files.each do |path|
            html = File.read(path, encoding: 'utf-8')
            next unless html.include?('--_mark-color')

            File.write(path, html.gsub(/<mark\b[^>]*>/) { it.gsub('--_mark-color:', 'background-color:') })
          end
          html_files
        end

        # 囲み（またはその祖先）の style 属性に書いた --spot-balloon-* を、吹き出しの段落の
        # style へ具体的な色で書き込む（Kindle のみ）。
        #
        # KFX は var() を解さず、style 属性の変数も読まない。custom.css の :root で変えた色は
        # book-settings.css が色に直して書き出す（BookSettingsCss#kindle_custom_color_rules）が、
        # 原稿の HTML に書いた色はそこを通らず、Kindle では本の色のまま描かれていた。
        # 色に直すのも同じ kindle_literal_color で行い、var() は style 属性・custom.css・theme.css の
        # 順に引く。直せない値は書き込まず 🟡 で知らせる。
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def literalize_spot_balloon_colors_for_kindle!(html_files)
          bsc = PreProcessCommands::BookSettingsCss
          book_variables = bsc.root_variables(ThemeColor::THEME_CSS).merge(bsc.root_variables(bsc::CUSTOM_CSS))
          accent = ThemeColor.to_hex6(Common::CONFIG.theme.color)

          html_files.each do |path|
            html = File.read(path, encoding: 'utf-8')
            next unless html.include?('--spot-balloon-')

            doc = PostProcessCommands::HtmlParser.parse_html_document(html)
            changed = doc.css('div.spot-right, div.spot-left, div.spot-center').map do |box|
              literalize_spot_balloon!(box, book_variables, accent, path)
            end.any?
            next unless changed

            PostProcessCommands::HtmlParser.save_html_document(path, doc)
            Common.log_info("[EPUB] #{File.basename(path)} の吹き出しの色を Kindle 用に書き込みました")
          end
          html_files
        end

        # 吹き出し 1 つへ色を書き込む。吹き出しは囲みの一つ目の段落（layout-utils.css の
        # .spot-* > p:first-child と同じ）。外側の祖先から順に重ね、近い要素の値を勝たせる。
        # @return [Boolean] 書き込んだか
        def literalize_spot_balloon!(box, book_variables, accent, path)
          balloon = box.element_children.first
          return false unless balloon&.name == 'p'

          declared = [*box.ancestors.reverse, box].each_with_object({}) do |node, vars|
            next unless node.element? && node['style']

            vars.merge!(node['style'].scan(/(--[\w-]+)\s*:\s*([^;]+)/).to_h { |name, value| [name, value.strip] })
          end
          variables = book_variables.merge(declared)

          css = declared.slice(*SPOT_BALLOON_PROPERTIES.keys).filter_map do |name, value|
            color = PreProcessCommands::BookSettingsCss.kindle_literal_color(value, variables, accent)
            next "#{SPOT_BALLOON_PROPERTIES.fetch(name)}: #{color};" if color

            Common.log_warn("contents/#{File.basename(path, '.*')}.md の吹き出しの #{name}（#{value}）は Kindle 用の色に直せません",
                            detail: "Kindle では本の色で表示されます。同じ色にするときは、#{name}: #c9a24a のように色で書いてください")
            nil
          end
          return false if css.empty?

          add_inline_style(balloon, css.join(' '))
          true
        end

        # 会話文（.talk）を Kindle 向けに劣化させる（talk-display-options-spec.md §2.5）。
        #
        # KFX は flex・::before/::after・var()・丸抜き画像を解さないため、吹き出しを近似せず
        # **style=inline と同じ形（名前＋区切り＋発話の 1 段落）へ DOM ごと組み替える**。
        # 容器のクラスを talk-style-inline へ差し替えるので、以降は inline 用 CSS が
        # そのまま効き、Kindle 専用 CSS をほとんど持たずに済む。
        #
        # name=off が指定されていても Kindle では話者名を見せる（talk-name-off クラスを外す）。
        # アバターも左右振り分けも吹き出しも無い Kindle で名前まで落とすと、話者を判別する
        # 手がかりが皆無になるため。前処理は name=off でも .talk-name を DOM に残している。
        #
        # クリーン EPUB・PDF には適用しない（Kindle 専用フェーズからのみ呼ばれる）。
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def decorate_talk_for_kindle!(html_files)
          html_files.each do |path|
            html = File.read(path, encoding: 'utf-8')
            doc = PostProcessCommands::HtmlParser.parse_html_document(html)

            changed = doc.css('div.talk').map { flatten_talk_container_for_kindle!(doc, it) }.any?
            next unless changed

            PostProcessCommands::HtmlParser.save_html_document(path, doc)
            Common.log_info("[EPUB] #{File.basename(path)} の会話文を Kindle 表示へ変換しました")
          end
          html_files
        end

        # 会話文コンテナ 1 つを inline 形式へ組み替える。
        # 区切り文字は前処理が付けた data-talk-sep から取る（talk.yml を読み直さない）。
        def flatten_talk_container_for_kindle!(doc, container)
          separator = container['data-talk-sep'].to_s
          separator = '：' if separator.empty?
          changed = container.css('.talk-item').map { flatten_talk_item_for_kindle!(doc, it, separator) }.any?

          classes = container['class'].to_s.split
          if classes.delete('talk-style-chat')
            classes << 'talk-style-inline' unless classes.include?('talk-style-inline')
            container['class'] = classes.join(' ')
            changed = true
          end
          container.remove_attribute('data-talk-sep')
          changed
        end

        # 発話 1 つを「名前＋区切り＋発話」の 1 段落へ。既に inline の原稿は移動不要で、
        # 隠しクラスの除去と左右クラスの掃除だけを行う。
        def flatten_talk_item_for_kindle!(doc, item, separator)
          changed = item.css('img.talk-icon').map { it.remove }.any?
          changed |= strip_talk_side_classes!(item)

          name = item.at_css('.talk-name')
          return changed if name.nil?

          # name=off でも Kindle では見せる（隠しクラスを外す）
          changed |= remove_css_class!(name, 'talk-name-off')
          item.css('.talk-sep').each { changed |= remove_css_class!(it, 'talk-name-off') }

          target = item.at_css('.talk-body p') || item.at_css('p')
          if target && !name.ancestors.include?(target)
            sep_node = Nokogiri::XML::Node.new('span', doc)
            sep_node['class'] = 'talk-sep'
            sep_node.content = separator
            # prepend は先頭挿入なので「区切り → 名前」の順に入れると [名前, 区切り, 本文] になる
            target.prepend_child(sep_node)
            target.prepend_child(name)
            changed = true
          end

          item.css('.talk-speaker').each do |speaker|
            speaker.remove
            changed = true
          end
          changed
        end

        # 左右振り分けクラスを外す（inline では左右に振らない）。
        def strip_talk_side_classes!(item)
          classes = item['class'].to_s.split
          remaining = classes.reject { %w[talk-left talk-right].include?(it) }
          return false if remaining.size == classes.size

          item['class'] = remaining.join(' ')
          true
        end

        # 要素から class を 1 つ取り除く（取り除いたら true）。
        def remove_css_class!(node, klass)
          classes = node['class'].to_s.split
          return false unless classes.delete(klass)

          node['class'] = classes.join(' ')
          true
        end

        # ================================================================
        # 回転テーブル → 画像（Kindle 専用・kindle-rotate-table-image-spec.md）
        # ================================================================

        # `.rotate-table` の中身を、PDF で組まれた当該ページの画像へ差し替える。
        #
        # KFX は `transform` も `position: absolute` も解さないため、CSS による 90 度回転は
        # 宣言ごと無視されて素の表に戻る。列が詰まって折り返し、横長の表は見切れる。
        # PDF のページを切り出せば **PDF と寸分違わぬ見た目**が手に入る。
        #
        # 画像を用意するのは PDF 枝（`extract rotate table images`）で、ここでは待って使うだけ。
        # 枝が並列に走るため待たないと「まだ無い」を「PDF が無い」と誤認する。
        #
        # クリーン EPUB は対象外。あちらは回転が効いており、画像化すると拡大時に劣化する。
        def replace_rotate_tables_for_kindle!(html_files)
          RotateTableImages.wait_until_ready!
          targets = html_files.select { |path| File.read(path, encoding: 'utf-8').include?('rotate-table') }
          return html_files if targets.empty?

          replaced = targets.count { |path| replace_rotate_tables_in_file!(path) }
          Common.log_info("[EPUB] 回転テーブルを画像へ差し替えました（#{replaced} ファイル）") if replaced.positive?
          html_files
        end

        # 1 ファイル分の `.rotate-table` を画像へ差し替える。
        # 画像が無いラッパは素の表のまま残す（RotateTableImages が理由を 🟡 で案内済み）。
        def replace_rotate_tables_in_file!(path)
          doc = PostProcessCommands::HtmlParser.parse_html_document(File.read(path, encoding: 'utf-8'))
          wrappers = doc.css('div.rotate-table')
          return false if wrappers.empty?

          changed = wrappers.count { |wrapper| swap_rotate_table_with_image!(wrapper, path) }
          return false if changed.zero?

          PostProcessCommands::HtmlParser.save_html_document(path, doc)
          true
        end

        # ラッパ 1 つを `<img>` へ置き換える。差し替えたら true。
        def swap_rotate_table_with_image!(wrapper, html_path)
          anchor_id = wrapper['id'].to_s
          return false unless RotateTableImages.available?(anchor_id)

          staged = stage_rotate_table_image(anchor_id, File.dirname(html_path))
          return false unless staged

          alt = rotate_table_alt_text(wrapper)
          wrapper.children.unlink
          wrapper.add_child(%(<img src="#{staged}" alt="#{escape_html_attribute(alt)}" class="vs-rotate-table-image"/>))
          true
        end

        # 画像の alt に入れる表のプレーンテキスト（読み上げ・検索のフォールバック）。
        # 数式画像が alt に TeX を入れているのと同じ扱い。
        #
        # `wrapper.text` をそのまま使うとセルの境目が消えて「スキルレベルリモート勤務」と
        # 繋がってしまうため、セル・キャプション単位で拾って空白で継ぐ。
        def rotate_table_alt_text(wrapper)
          cells = wrapper.css('caption, th, td, p').map { it.text.gsub(/\s+/, ' ').strip }.reject(&:empty?)
          text = cells.empty? ? wrapper.text : cells.join(' ')
          text.gsub(/\s+/, ' ').strip
        end

        # 生成済み画像を消費者 dir の images/_epub_assets/ へ写し、HTML からの相対パスを返す。
        # 著者 dir を汚さないのは他の生成画像と同じ方針（P4 §5.3）。
        def stage_rotate_table_image(anchor_id, base_dir)
          source = RotateTableImages.image_path(anchor_id)
          rel = File.join('images', EPUB_ASSETS_REL_SUBDIR, "#{anchor_id}.png")
          destination = File.join(base_dir, rel)
          FileUtils.mkdir_p(File.dirname(destination))
          FileUtils.cp(source, destination)
          rel
        rescue StandardError => e
          Common.log_warn("[EPUB] 回転テーブル画像を配置できませんでした（#{anchor_id}）: #{e.message}")
          nil
        end

        # alt 属性へ埋める文字列のエスケープ（属性値として壊れないことだけを担保する）。
        def escape_html_attribute(text)
          text.gsub('&', '&amp;').gsub('"', '&quot;').gsub('<', '&lt;').gsub('>', '&gt;')
        end

        # fancy list / outline-list のマーカーを実体注入する（nested-list-notation-spec.md §6.1）。
        # Kindle(KFX) は ::before をルールごと破棄するため、括弧付きマーカー・複合番号が
        # 不可視になる。<ol type> 属性の KFX 挙動も未実測のため、安全側で全 fancy 様式＋
        # outline-list を単一の注入機構で統一する。クリーン EPUB・PDF には注入しない
        # （Kindle 専用フェーズからのみ呼ばれる）。
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def decorate_list_markers_for_epub!(html_files)
          html_files.each do |path|
            html = File.read(path, encoding: 'utf-8')
            doc = PostProcessCommands::HtmlParser.parse_html_document(html)

            changed = inject_fancy_list_markers!(doc)
            changed |= inject_outline_list_markers!(doc)
            changed |= textify_task_list_checkboxes!(doc)
            next unless changed

            PostProcessCommands::HtmlParser.save_html_document(path, doc)
            Common.log_info("[EPUB] #{File.basename(path)} のリストへ実体マーカーを注入しました")
          end
          html_files
        end

        # タスクリストのチェックボックスを文字へ落とす（Kindle 専用）。
        #
        # KFX は ::before も appearance も解さないので、CSS で描いた枠が消えて
        # 「印の無い箇条書き」になる。実体の文字へ差し替えて意味を残す。
        #
        # **☑ ☐ を使わない。** 同梱の本文書体 7 種のいずれにも無く（HackGen だけが
        # 持つ）、使うとコード書体か OS 書体へ落ちて Type 3 混入の経路になる
        # （type3-font-embedding-notes.md §8）。□ ■ は全書体にある。
        # 仕様: markdown-notation-collision-spec.md §4
        TASK_CHECKBOX_GLYPHS = { checked: '■', unchecked: '□' }.freeze

        def textify_task_list_checkboxes!(doc)
          changed = false
          doc.css('li.task-list-item > input[type="checkbox"]').each do |input|
            glyph = input['checked'] ? TASK_CHECKBOX_GLYPHS[:checked] : TASK_CHECKBOX_GLYPHS[:unchecked]
            span = doc.create_element('span')
            span['class'] = 'vs-task-mark'
            span.content = glyph
            input.replace(span)
            changed = true
          end
          changed
        end

        # 前処理が付与したクラス名（vs-list-<様式>[-paren|-paren2]）の解析パターン
        FANCY_LIST_CLASS_PATTERN =
          /\bvs-list-(decimal|lower-alpha|upper-alpha|lower-roman|upper-roman)(-paren2|-paren)?\b/

        # ol.vs-fancy-list の各直下 li 先頭へ様式どおりのマーカー文字列を注入する。
        # 開始値は start 属性（無ければ 1）から復元する。
        def inject_fancy_list_markers!(doc)
          changed = false
          doc.css('ol.vs-fancy-list').each do |ol|
            style, separator = fancy_style_from_class(ol['class'])
            next unless style

            number = (ol['start'] || 1).to_i
            ol.xpath('./li').each do |li|
              changed |= inject_li_marker!(doc, li, fancy_marker_text(style, separator, number))
              number += 1
            end
          end
          changed
        end

        # div.outline-list 内の ol ツリーへ複合番号を注入する（ul は素通し）。
        # 番号表記は PDF / クリーン EPUB の CSS `counters(vs-outline, ".") ". "` と揃える
        # （トップ「1. 」・ネスト「1.1. 」）。
        def inject_outline_list_markers!(doc)
          changed = false
          doc.css('div.outline-list').each do |container|
            container.xpath('.//ol[not(ancestor::ol) and not(ancestor::ul)]').each do |ol|
              changed |= inject_outline_numbers!(doc, ol, [])
            end
          end
          changed
        end

        # クラス名から fancy の様式・区切りを復元する（[様式 Symbol, 区切り Symbol] or nil）
        def fancy_style_from_class(class_attr)
          m = class_attr.to_s.match(FANCY_LIST_CLASS_PATTERN)
          return nil unless m

          separator = { '-paren' => :paren, '-paren2' => :paren2 }.fetch(m[2], :period)
          [m[1].tr('-', '_').to_sym, separator]
        end

        # マーカー文字列（`C. ` / `iv) ` / `(2) ` 等・末尾半角スペース込み）
        def fancy_marker_text(style, separator, number)
          digits = fancy_number_text(style, number)
          case separator
          when :paren2 then "(#{digits}) "
          when :paren  then "#{digits}) "
          else "#{digits}. "
          end
        end

        # 整数を様式の数字表現へ（英字は a..z の 26 個まで・範囲超過は数字のままフォールバック）
        def fancy_number_text(style, number)
          case style
          in :lower_alpha if number.between?(1, 26) then (96 + number).chr
          in :upper_alpha if number.between?(1, 26) then (64 + number).chr
          in :lower_roman if number.positive? then integer_to_roman(number).downcase
          in :upper_roman if number.positive? then integer_to_roman(number)
          else number.to_s
          end
        end

        # 整数→ローマ数字（大文字）。減算表記（IV / IX / XL …）対応。
        ROMAN_PAIRS = [[1000, 'M'], [900, 'CM'], [500, 'D'], [400, 'CD'], [100, 'C'], [90, 'XC'],
                       [50, 'L'], [40, 'XL'], [10, 'X'], [9, 'IX'], [5, 'V'], [4, 'IV'], [1, 'I']].freeze

        def integer_to_roman(number)
          result = +''
          remainder = number
          ROMAN_PAIRS.each do |value, letters|
            count, remainder = remainder.divmod(value)
            result << letters * count
          end
          result
        end

        # ol の各 li に複合番号（prefix + 連番）を注入し、直下の ol へ再帰する
        def inject_outline_numbers!(doc, ol, prefix)
          changed = false
          number = 1
          ol.xpath('./li').each do |li|
            path = prefix + [number]
            changed |= inject_li_marker!(doc, li, "#{path.join('.')}. ")
            li.xpath('./ol').each { changed |= inject_outline_numbers!(doc, it, path) }
            number += 1
          end
          changed
        end

        # li 先頭へ <span class="vs-li-marker"> を注入する。ルーズ形式（li 直下が <p>）は
        # 最初の <p> の内側へ入れ、マーカーが独立行にならないようにする。
        # 注入済みならスキップ（vs-adm-label の二重注入防止と同じ流儀・冪等）。
        def inject_li_marker!(doc, li, marker_text)
          return false if li.at_xpath("./span[@class='vs-li-marker'] | ./p/span[@class='vs-li-marker']")

          span = Nokogiri::XML::Node.new('span', doc)
          span['class'] = 'vs-li-marker'
          span.content = marker_text
          first_element = li.element_children.first
          target = first_element&.name == 'p' ? first_element : li
          target.prepend_child(span)
          true
        end

        # Prism の行番号付きコードブロックを、リフローで崩れない行ブロック構造へ変換する
        # （F 案・epub-code-line-numbers-spec §1）。1 論理行 = 1 ブロック要素とし、折返しは
        # ぶら下げインデント（code.css）で番号の右＝コード開始位置へ揃える。行番号はクリーン
        # EPUB では CSS カウンタ（::before）、Kindle では inject_code_line_numbers_for_kindle!
        # の実テキスト注入が担うため、ここでは番号を持たない構造だけを作る（両フレーバ共通）。
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def convert_code_blocks_for_epub!(html_files)
          html_files.each do |path|
            html = File.read(path, encoding: 'utf-8')
            doc = PostProcessCommands::HtmlParser.parse_html_document(html)

            targets = doc.css('pre.line-numbers')
            next if targets.empty?

            changed = false
            targets.each { |pre| changed |= convert_code_pre_to_lines!(pre, doc) }
            next unless changed

            PostProcessCommands::HtmlParser.save_html_document(path, doc)
            Common.log_info("[EPUB] #{File.basename(path)} のコードを行ブロック化しました")
          end
          html_files
        end

        # 1 つの pre.line-numbers を div.vs-code-epub（行ブロック容器）へ置換する。失敗時は変更せず false。
        def convert_code_pre_to_lines!(pre, doc)
          code = pre.at_css('code')
          return false unless code

          # 絶対配置ガター（.line-numbers-rows）は不要なので取り除く
          code.css('.line-numbers-rows').each(&:remove)

          lines = split_code_into_lines(code)
          return false if lines.empty?

          language_class = code['class'].to_s.split.find { it.start_with?('language-') }

          container = build_code_lines(doc, lines, language_class)
          # 範囲 include の開始行番号（code-include-line-number-spec）を容器へ引き継ぐ。
          # クリーン EPUB はインライン counter-reset がカウンタ開始値として消費し、
          # Kindle は注入時に data-start を採番開始値として消費する。
          if (start = pre['data-start']&.to_i) && start >= 1
            container['data-start'] = start.to_s
            container['style'] = "counter-reset: vs-code-ln #{start - 1}"
          end
          pre.replace(container)
          true
        rescue StandardError => e
          Common.log_warn("[EPUB] コードの行ブロック化に失敗（元のまま維持）: #{e.message}")
          false
        end

        # <code> の中身を論理行（\n 区切り）へ分割する。各行は Prism のトークン span を
        # 保持した HTML 断片。複数行に跨るトークンは行ごとに閉じ／開き直す（行スプリットの定石）。
        # 実装は CodeLineBlocks が正典で、PDF 側の行ブロック化と同じ意味論を共有する。
        #
        # @return [Array<String>] 各論理行の内部 HTML（末尾の空行は捨てる）
        def split_code_into_lines(code) = CodeLineBlocks.split(code)

        # 行配列から div.vs-code-epub（1 論理行 = 1 div.vs-code-line）を構築する。
        # language-* クラスは容器と各行 <code> の両方に付け、Prism トークン色 CSS と
        # 既存の [class*="language-"] 系セレクタの適用を保つ。
        def build_code_lines(doc, lines, language_class)
          container = Nokogiri::XML::Node.new('div', doc)
          container['class'] = ['vs-code-epub', language_class].compact.join(' ')

          lines.each do |line_html|
            line = Nokogiri::XML::Node.new('div', doc)
            line['class'] = 'vs-code-line'
            code = Nokogiri::XML::Node.new('code', doc)
            code['class'] = language_class if language_class
            # 空行は &nbsp; で 1 行ぶんの高さを保ち、行高を揃える（空ブロックの潰れ防止）。
            code.inner_html = line_html.strip.empty? ? "\u00A0" : line_html
            line.add_child(code)
            container.add_child(line)
          end
          container
        end

        # Kindle 向けに各コード行の先頭へ実テキストの行番号 span を注入する（F 案 §2.2）。
        # KFX は ::before と var() を解さないため、vs-adm-label と同じ実体注入パターンで
        # 番号を持たせる。番号は nbsp で最大桁数へ右詰めパディングし、等幅フォントで桁を
        # 揃える（CSS の幅指定に依存せず、nbsp＋数字には分割機会が無いため縦折返しも起きない）。
        # クリーン EPUB はこのフェーズを通らないため span は混入しない。
        #
        # @param html_files [Array<String>] HTML ファイルパスの配列
        # @return [Array<String>] そのままの配列（パス変更なし）
        def inject_code_line_numbers_for_kindle!(html_files)
          html_files.each do |path|
            html = File.read(path, encoding: 'utf-8')
            doc = PostProcessCommands::HtmlParser.parse_html_document(html)

            changed = false
            doc.css('div.vs-code-epub').each do |container|
              lines = container.css('> div.vs-code-line')
              next if lines.empty?

              start = (container['data-start'] || 1).to_i
              lines.each_with_index do |line, idx|
                next if line.at_css('.vs-code-ln') # 二重注入を防ぐ（冪等）

                span = Nokogiri::XML::Node.new('span', doc)
                span['class'] = 'vs-code-ln'
                # \u756A\u53F7\u306F 3 \u6841\u56FA\u5B9A\u3067\u53F3\u8A70\u3081\uFF08\uFF0B\u533A\u5207\u308A 1 \u6587\u5B57 \uFF1D \u8A08 4 \u6587\u5B57\uFF09\u3002\u7B49\u5E45\u306A\u3089\u3053\u308C\u304C
                # CSS \u306E padding-left\uFF082.4em\uFF09\u3068\u307B\u307C\u4E00\u81F4\u3057\u3001\u6298\u8FD4\u3057\u884C\u304C 1 \u884C\u76EE\u306E\u672C\u6587\u958B\u59CB
                # \u4F4D\u7F6E\u3078\u63C3\u3046\u3002\u30D6\u30ED\u30C3\u30AF\u3054\u3068\u306B\u6841\u6570\u3092\u5909\u3048\u308B\u3068\u3001\u3053\u306E\u5BFE\u5FDC\u304C\u30D6\u30ED\u30C3\u30AF\u3054\u3068\u306B\u305A\u308C\u308B\u3002
                # Kindle \u306F ::before \u3092\u89E3\u3055\u305A\u5B9F\u30C6\u30AD\u30B9\u30C8\u3067\u756A\u53F7\u3092\u51FA\u3059\u305F\u3081\u3001\u5E45\u306F CSS \u3067\u306F\u306A\u304F
                # \u6587\u5B57\u6570\u3067\u5408\u308F\u305B\u308B\u3057\u304B\u306A\u3044\uFF08PDF\u30FB\u30AF\u30EA\u30FC\u30F3 EPUB \u304C\u5E38\u306B 2.4em \u306E\u756A\u53F7\u6B04\u3092
                # \u78BA\u4FDD\u3059\u308B\u306E\u3068\u3082\u63C3\u3046\uFF09\u3002
                span.content = "#{(start + idx).to_s.rjust(CODE_LINE_NUMBER_DIGITS,"\u00A0")} "
                line.prepend_child(span)
                changed = true
              end
            end
            next unless changed

            PostProcessCommands::HtmlParser.save_html_document(path, doc)
            Common.log_info("[EPUB] #{File.basename(path)} のコード行番号を注入しました")
          end
          html_files
        end

        # ================================================================
        # 異体字の 1 字書体（Kindle 専用・kindle-ivs-font-spec.md）
        # ================================================================

        # 異体字の書体が字形を引く 1 面（書体名・太さ・実体・異体の表）。
        VariantFace = Data.define(:name, :weight, :path, :variants)

        # 書体を置く消費者 dir 内の場所と、CSS 上のファミリ名の接頭辞。
        # 接頭辞は sanitize_epub_css! が @font-face を残す目印も兼ねる（KEPT_FACE_PATTERN）。
        VARIANT_FONT_DIR = 'fonts'
        VARIANT_FAMILY_PREFIX = 'vs-variant-'

        # 異体字セレクタ付きの字を、親字に異体の字形を割り当てた書体で出す。
        #
        # KFX は異体字セレクタを読まず、`禰󠄀` は文字のまま組まれる場所で親字の示偏に戻る。
        # 原稿に出た組の字形だけを集めた書体を作り、本文はセレクタを外した親字を
        # `<span class="vs-variant-N">` で囲んでその書体を当てる。文字のままなので、
        # 文字の大きさの変更・ダークモード・検索に従う（画像では大きさに追従できない）。
        #
        # 書き換えるのはテキストノードだけ。id・alt・data-* と <title> のセレクタは残す
        # （アンカーの一致と読み上げを壊さないため）。組が無い本では書体を読みもしない。
        #
        # @param html_files [Array<String>] Kindle 消費者 dir の HTML
        # @param base_dir [String] Kindle 消費者 dir（book-settings.css の置き場）
        # @return [Array<String>] そのままの配列
        def apply_variant_glyph_fonts_for_kindle!(html_files, base_dir)
          # --- Phase: 原稿に出た組を集める ---
          docs = html_files.to_h do |path|
            [path, PostProcessCommands::HtmlParser.parse_html_document(File.read(path, encoding: 'utf-8'))]
          end
          occurrences = docs.flat_map do |path, doc|
            variant_text_nodes(doc).flat_map { variant_occurrences(it.content, path) }
          end
          return html_files if occurrences.empty?

          css_path = File.join(base_dir, EPUB_BOOK_SETTINGS_FILE)
          unless File.exist?(css_path)
            Common.log_warn("[Kindle] #{css_path} が無いため、異体字の書体を当てられません")
            return html_files
          end

          # --- Phase: 字形を引き、置き換える組と字形の無い組に分ける ---
          sources = variant_glyph_sources
          reference = sources[:body].first&.variants
          lookups = occurrences.to_h { [it[:pair], reference&.lookup(*it[:pair])] }
          warn_missing_variant_glyphs(occurrences.select { lookups[it[:pair]].nil? }, sources[:body].first)
          replaced = occurrences.map { it[:pair] }.select { lookups[it].is_a?(Integer) }
          return html_files if replaced.empty?

          # --- Phase: 書体と CSS を書き出す ---
          slots = VariantGlyphFont.assign(replaced)
          rules = write_variant_glyph_fonts!(slots, sources, base_dir)
          File.write(css_path, "\n/* 異体字の 1 字書体（kindle-ivs-font-spec.md） */\n#{rules.join("\n")}\n",
                     mode: 'a', encoding: 'utf-8')

          # --- Phase: 本文の字を親字＋span へ置き換える ---
          slot_of = slots.each_with_index.flat_map { |pairs, i| pairs.map { [it, i + 1] } }.to_h
          docs.each do |path, doc|
            count = variant_text_nodes(doc).sum { replace_variant_sequences!(it, doc, slot_of) }
            next if count.zero?

            PostProcessCommands::HtmlParser.save_html_document(path, doc)
            Common.log_info("[EPUB] #{File.basename(path)} の異体字 #{count} 字に専用の書体を当てました")
          end
          html_files
        end

        # 本文の中で、異体字セレクタを含みうるテキストノード。script・style の中は字ではない。
        def variant_text_nodes(doc)
          body = doc.at_css('body')
          return [] unless body

          body.xpath('.//text()').select do |node|
            node.content.match?(VariantGlyphFont::SEQUENCE) && node.ancestors.none? { %w[script style].include?(it.name) }
          end
        end

        # テキスト 1 つの中の組と、その前後（警告で出現箇所を示すため）。
        def variant_occurrences(text, path)
          text.to_enum(:scan, VariantGlyphFont::SEQUENCE).map do
            match = Regexp.last_match
            context = text[[match.begin(0) - 8, 0].max...(match.end(0) + 8)].gsub(/\s+/, ' ').strip
            { pair: [match[1].ord, match[2].ord], file: File.basename(path), context: }
          end
        end

        # 本文用・見出し用の字形の取り元。設定の書体が異体の表を持たなければ同梱の Noto へ寄せる
        # （Google Fonts の静的 TTF は表を持たないことがある・spec §2.3）。
        # @return [Hash{Symbol => Array<VariantFace>}] 役割 => 面（400 が先頭）。見つからなければ空
        def variant_glyph_sources
          embedder = PreProcessCommands::SvgFontEmbedder
          {
            body: [embedder.configured_body_font, embedder::DEFAULT_BODY_FONT],
            heading: [embedder.configured_heading_font, embedder::DEFAULT_FONT]
          }.transform_values do |names|
            names.uniq.lazy.map { variant_faces_of(it) }.find { |faces| faces.any? && !faces.first.variants.empty? } || []
          end
        end

        # 書体 1 つぶんの面。Regular と Bold が同じ実体なら 1 面だけ。
        def variant_faces_of(name)
          embedder = PreProcessCommands::SvgFontEmbedder
          regular = embedder.font_path(name, weight: :regular)
          return [] unless regular && File.file?(regular)

          bold = embedder.font_path(name, weight: :bold)
          paths = bold && bold != regular ? { 400 => regular, 700 => bold } : { 400 => regular }
          paths.map { |weight, path| VariantFace.new(name:, weight:, path:, variants: VariantGlyphFont.read(path)) }
        end

        # 割り振った組ごとに書体を書き出し、対応する CSS の規則を返す。
        #
        # 見出しの書体が本文と同じ実体なら見出し用は作らない。見出し用のファミリには本文用を
        # 後ろに並べる——見出しの書体にだけ字形が無い組でも、本文の字形で異体の形を保てる。
        # KFX は `:is()` を解さないので、見出しのセレクタは並べて書く。
        # @return [Array<String>] CSS の規則
        def write_variant_glyph_fonts!(slots, sources, base_dir)
          dir = File.join(base_dir, VARIANT_FONT_DIR)
          FileUtils.mkdir_p(dir)
          FileUtils.rm_f(Dir.glob(File.join(dir, "#{VARIANT_FAMILY_PREFIX}*.ttf")))
          roles = { body: '' }
          roles[:heading] = '-heading' unless sources[:heading].map(&:path) == sources[:body].map(&:path)

          slots.each_with_index.flat_map do |pairs, index|
            family = "#{VARIANT_FAMILY_PREFIX}#{index + 1}"
            faces = roles.flat_map do |role, suffix|
              sources[role].filter_map { write_variant_face(it, pairs, "#{family}#{suffix}", dir) }
            end
            faces << %(.#{family} { font-family: "#{family}"; })
            if roles.key?(:heading)
              selectors = (1..6).map { "h#{it} .#{family}" }.join(', ')
              faces << %(#{selectors} { font-family: "#{family}-heading", "#{family}"; })
            end
            faces
          end
        end

        # 1 面ぶんの TTF を書き、@font-face を返す。この面に字形が 1 つも無ければ nil。
        def write_variant_face(face, pairs, family, dir)
          glyphs = pairs.filter_map do |base, selector|
            glyph = face.variants.lookup(base, selector)
            [base, glyph] if glyph.is_a?(Integer)
          end.to_h
          return nil if glyphs.empty?

          file = "#{family}#{'-bold' if face.weight == 700}.ttf"
          internal_name = "VS Variant Glyphs #{family.delete_prefix(VARIANT_FAMILY_PREFIX).tr('-', ' ')}"
          File.binwrite(File.join(dir, file), VariantGlyphFont.encode(face.path, glyphs, family: internal_name))
          %(@font-face { font-family: "#{family}"; font-weight: #{face.weight}; src: url("#{VARIANT_FONT_DIR}/#{file}"); })
        end

        # テキストノード 1 つの中の、書体を割り振った組を親字＋span へ置き換える。
        # 既定の組・字形の無い組はセレクタごとそのまま残す。
        # @return [Integer] 置き換えた字数
        def replace_variant_sequences!(node, doc, slot_of)
          text = node.content
          pieces = []
          cursor = 0
          text.to_enum(:scan, VariantGlyphFont::SEQUENCE).each do
            match = Regexp.last_match
            slot = slot_of[[match[1].ord, match[2].ord]]
            next unless slot

            pieces << doc.create_text_node(text[cursor...match.begin(0)]) if match.begin(0) > cursor
            span = Nokogiri::XML::Node.new('span', doc)
            span['class'] = "#{VARIANT_FAMILY_PREFIX}#{slot}"
            span.content = match[1]
            pieces << span
            cursor = match.end(0)
          end
          return 0 if pieces.empty?

          pieces << doc.create_text_node(text[cursor..]) if cursor < text.length
          pieces.each { node.add_previous_sibling(it) }
          node.remove
          pieces.count { it.element? }
        end

        # 書体に字形が無い組を、出現箇所つきで 1 回だけ知らせる。
        def warn_missing_variant_glyphs(missing, source)
          return if missing.empty?

          groups = missing.group_by { it[:pair] }
          Common.log_warn("[Kindle] 異体字の字形が書体にないため、Kindle では親字の形で表示されます（#{groups.size} 組）")
          groups.each do |(base, selector), found|
            first = found.first
            others = found.size > 1 ? "ほか #{found.size - 1} か所" : ''
            Common.log_warn(format('    %<char>s（U+%<base>04X U+%<sel>04X）… %<file>s「%<context>s」%<others>s',
                                   char: [base, selector].pack('U*'), base:, sel: selector,
                                   file: first[:file], context: first[:context], others:))
          end
          if source
            Common.log_warn("    → 書体 #{source.name} がこの異体を持っていません。PDF でも親字の形になります。")
          else
            Common.log_warn('    → 異体の字形を引ける書体（同梱の Noto Serif JP など）が見つかりませんでした。')
          end
          Common.log_warn('      字形が要るなら、その字だけ画像にするか、この異体を持つ書体を typography.body.font に指定してください。')
        end

        # ================================================================
        # EPUB 用 CSS サニタイズ
        # ================================================================
        # PDF 用 CSS（ノンブル・柱の @page マージンボックス）をソースから消すと
        # PDF が壊れるため、生成後の EPUB パッケージ内 CSS でのみマージンボックスを
        # 物理的に除去して epubcheck の CSS-008 ERROR を解消する。
        # stabilize_epub_identifier! と同型の unzip → 修正 → zip 差し替え方式
        # （mimetype 無圧縮制約に触れず、追加依存も不要）。
        # ================================================================

        # 生成後 EPUB 内の CSS をサニタイズする。
        # - @page マージンボックス / @footnote（CSS-008）は常に除去する。
        # - `url(...webp)` を含む宣言は **kindle のみ**除去する（kindle は WebP 全除外による参照切れ回避。
        #   クリーン EPUB は WebP を同梱維持するため CSS の webp url() も残す・§4。WEBP_URL_PATTERN）。
        # - フォント非埋め込み時は @font-face も除去する（fonts/ 不同梱による RSC-007 回避）。
        #
        # @param epub_path [String] 対象 EPUB ファイルパス
        # @param flavor [Symbol] :epub（WebP 維持）/ :kindle（webp url() 除去）
        # @return [void]
        def sanitize_epub_css!(epub_path, flavor: :epub)
          abs_epub = File.expand_path(epub_path)
          patterns = [MARGIN_BOX_PATTERN]
          patterns += [WEBP_URL_PATTERN, DATA_URI_DECL_PATTERN] if flavor == :kindle
          patterns << FONT_IMPORT_PATTERN unless embed_fonts?

          Dir.mktmpdir('vs-epub-css') do |tmpdir|
            # unzip のグロブは '*' がパス区切りも跨ぐため EPUB/*.css で全 CSS を取り出す
            system('unzip', '-o', abs_epub, 'EPUB/*.css', '-d', tmpdir,
                   out: File::NULL, err: File::NULL)

            changed = Dir.glob(File.join(tmpdir, 'EPUB/**/*.css')).filter_map do |path|
              css = File.read(path, encoding: 'UTF-8')
              sanitized = patterns.inject(css) { |acc, pat| acc.gsub(pat, '') }
              sanitized = strip_unbundled_font_faces(sanitized) unless embed_fonts?
              next if sanitized == css

              File.write(path, sanitized)
              path.delete_prefix("#{tmpdir}/")
            end

            if changed.empty?
              Common.log_info('[EPUB] CSS に除去対象（マージンボックス/@font-face）はありませんでした')
              return
            end

            zip_into(abs_epub, changed, from: tmpdir)
            Common.log_info("[EPUB] CSS をサニタイズしました（#{changed.size} ファイル）")
          end
        rescue StandardError => e
          Common.log_warn("[EPUB] CSS サニタイズに失敗: #{e.message}")
        end

        # 展開先の tmpdir を基準に、指定したメンバーだけを EPUB へ差し替える。
        #
        # `Dir.chdir` は**プロセス全体**の cwd を動かすため使わない。EPUB 枝と PDF 枝を
        # 並列に走らせると、PDF 枝が起こす `npx vivliostyle` が一時ディレクトリを cwd と
        # して継いでしまい、ビルドが不定に壊れる（build-target-parallelization-spec.md §3）。
        # 子プロセスの cwd だけを変える spawn の `chdir:` なら親は動かない。
        def zip_into(archive, members, from:)
          system('zip', '-q', archive, *members, chdir: from, out: File::NULL, err: File::NULL)
        end

        # 非埋め込み時の @font-face 除去。実体を同梱する書体——keyfont（kbd キーキャップ描画）と
        # Kindle の異体字の 1 字書体——だけは対の @font-face を保持し、他はすべて除去する。
        # 異体字の書体の規則まで消すと、実体だけ残って置き換えた字が親字の形に戻る。
        def strip_unbundled_font_faces(css)
          css.gsub(FONT_FACE_PATTERN) { |block| block.match?(KEPT_FACE_PATTERN) ? block : '' }
        end

        # ================================================================
        # content.opf zip 手術（unzip → 書き換え → zip 差し替え）
        # ================================================================
        # 生成済み EPUB の content.opf を後段で修正する 2 種の手術。P2 で pipeline から移設。

        # EPUB の dc:identifier を書籍固有の決定的な UUID に置換する。
        # プロジェクト名（config.project.name）が同一である限り、バージョンが変わっても
        # UUID が変化しないため、電子書籍ストアでの差し替えが容易になる。
        def stabilize_epub_identifier!(epub_path)
          stable_id = stable_project_uuid
          return unless stable_id

          abs_epub = File.expand_path(epub_path)

          Dir.mktmpdir('vs-epub-id') do |tmpdir|
            system('unzip', '-o', abs_epub, 'EPUB/content.opf', '-d', tmpdir,
                   out: File::NULL, err: File::NULL)
            opf_path = File.join(tmpdir, 'EPUB', 'content.opf')
            return unless File.exist?(opf_path)

            content = File.read(opf_path, encoding: 'UTF-8')
            replaced = content.sub(
              %r{(<dc:identifier\s+id="bookid">)urn:uuid:[0-9a-f-]+(</dc:identifier>)},
              "\\1#{stable_id}\\2"
            )

            if replaced == content
              Common.log_info('[EPUB] identifier は既に安定化済みです')
              return
            end

            File.write(opf_path, replaced)

            zip_into(abs_epub, ['EPUB/content.opf'], from: tmpdir)

            Common.log_info("[EPUB] identifier を安定化しました: #{stable_id}")
          end
        rescue StandardError => e
          Common.log_warn("[EPUB] identifier 安定化に失敗: #{e.message}")
        end

        # content.opf の数字始まり id / idref に接頭辞を付与して NCName 違反を解消する。
        # vivliostyle CLI はファイル名（例: 00-preface）から manifest item の id を
        # 機械生成するため、数字始まりの id が XML の NCName 規則（先頭は英字または _）に
        # 違反し epubcheck の RSC-005 ERROR になる。spine の idref も同値を参照するため、
        # id と idref を同一規則（固定接頭辞 id-）で書き換えて整合を保つ。
        # stabilize_epub_identifier! と同型の unzip → 修正 → zip 差し替え方式。
        def sanitize_epub_opf_ids!(epub_path)
          abs_epub = File.expand_path(epub_path)

          Dir.mktmpdir('vs-epub-opf') do |tmpdir|
            system('unzip', '-o', abs_epub, 'EPUB/content.opf', '-d', tmpdir,
                   out: File::NULL, err: File::NULL)
            opf_path = File.join(tmpdir, 'EPUB', 'content.opf')
            return unless File.exist?(opf_path)

            content = File.read(opf_path, encoding: 'UTF-8')
            replaced = content.gsub(/\b(id|idref)="(\d[^"]*)"/) do
              %(#{::Regexp.last_match(1)}="id-#{::Regexp.last_match(2)}")
            end

            return if replaced == content

            File.write(opf_path, replaced)

            zip_into(abs_epub, ['EPUB/content.opf'], from: tmpdir)

            Common.log_info('[EPUB] content.opf の数字始まり id を NCName 準拠に修正しました')
          end
        rescue StandardError => e
          Common.log_warn("[EPUB] content.opf id 修正に失敗: #{e.message}")
        end

        # 目次の文書（nav）にある、自分自身を指すリンクへ飛び先の印を付ける（Kindle 専用）。
        #
        # EPUB 3 は目次の文書を必ず 1 つ持ち、Vivliostyle はそれを最初の文書（前書き）の中に
        # hidden で入れる。目次の最初の項目はその文書自身を指す `href="00-preface.xhtml"` になり、
        # Kindle の変換は自分自身を指すファイル名だけのリンクを解決できず、W14001・W14002 の注意を
        # 出す（ほかの文書を指すファイル名だけのリンクは解決できる）。章の参照と同じ
        # `#ch-<スラッグ>` の印を付ければ解決できる。クリーン EPUB の読書アプリは困らないので触らない。
        def anchor_nav_self_link!(epub_path)
          abs_epub = File.expand_path(epub_path)

          Dir.mktmpdir('vs-epub-nav') do |tmpdir|
            system('unzip', '-o', abs_epub, 'EPUB/content.opf', '-d', tmpdir, out: File::NULL, err: File::NULL)
            opf_path = File.join(tmpdir, 'EPUB', 'content.opf')
            return unless File.exist?(opf_path)

            nav_href = File.read(opf_path, encoding: 'UTF-8')[/<item\b[^>]*\bhref="([^"]+)"[^>]*\bproperties="[^"]*\bnav\b/, 1]
            return unless nav_href

            member = "EPUB/#{nav_href}"
            system('unzip', '-o', abs_epub, member, '-d', tmpdir, out: File::NULL, err: File::NULL)
            nav_path = File.join(tmpdir, member)
            return unless File.exist?(nav_path)

            xhtml = File.read(nav_path, encoding: 'UTF-8')
            anchor = xhtml[/<span id="(ch-[^"]+)" class="vs-sec-anchor"/, 1]
            return unless anchor

            self_link = %(href="#{File.basename(nav_href)}")
            replaced = xhtml.sub(%r{<nav\b[^>]*epub:type="toc".*?</nav>}m) do
              it.gsub(self_link, %(href="#{File.basename(nav_href)}##{anchor}"))
            end
            return if replaced == xhtml

            File.write(nav_path, replaced)
            zip_into(abs_epub, [member], from: tmpdir)
            Common.log_info("[EPUB] 目次の文書の自分自身へのリンクに ##{anchor} を付けました")
          end
        rescue StandardError => e
          Common.log_warn("[EPUB] 目次の文書のリンクの修正に失敗: #{e.message}")
        end

        # プロジェクト名から決定的に算出した UUID を urn:uuid: に載せて返す。
        # プロジェクト名が未設定の場合は book.main_title を fallback とし、
        # それでも空なら nil を返す。
        def stable_project_uuid
          book = Common::CONFIG.book

          # 著者が独自 ISBN を取得している場合は urn:isbn を dc:identifier に使う
          # （EPUB の標準作法。未設定ならプロジェクト名由来の安定 UUID を使用）
          isbn = book.isbn.to_s.delete('- ').strip
          return "urn:isbn:#{isbn}" unless isbn.empty?

          # 分冊の巻は巻ごとに違う識別子にする。同じだと、ストアや読書アプリが上巻と下巻を
          # 同じ本の版違いとして扱う（multivolume-spec.md §4.7）。区切りは出力ファイル名と同じ `_`
          # （巻ごとに project.name を変えていた回り道 `mybook_upper` と同じ識別子になる）
          project = Common::CONFIG.project
          raw     = project&.name.to_s.strip
          raw     = "#{raw}_#{Build::Volumes.current.id}" if !raw.empty? && Build::Volumes.current
          fallback = [book&.main_title, book&.subtitle].compact.join(' ').strip
          base = raw.empty? ? fallback : raw
          base = base.to_s.strip
          return if base.empty?

          normalized = base.downcase
          hex = Digest::SHA1.hexdigest(normalized)
          uuid = [
            hex[0, 8],
            hex[8, 4],
            hex[12, 4],
            hex[16, 4],
            hex[20, 12]
          ].join('-')
          "urn:uuid:#{uuid}"
        end

        # ================================================================
        # Kindle KPF 変換（§1-7）
        # ================================================================

        # Kindle Previewer 4 の CLI（kindlepreviewer）コマンド名。
        KINDLEPREVIEWER_COMMAND = 'kindlepreviewer'

        # 変換を試みる回数。Kindle Previewer 4 が変換の入口で落ちたときだけ、1 回やり直す
        # （kpf_converter_aborted?）。
        KPF_ATTEMPTS = 2

        # Kindle Previewer が落ちたときに macOS がクラッシュレポートを書く場所。
        KPF_CRASH_REPORT_DIR = File.expand_path('~/Library/Logs/DiagnosticReports')

        # `-locale` が受け付ける綴り（`kindlepreviewer -help` より）。
        # **これは本の言語ではなく、変換ログと Previewer UI の表示言語**である。
        KPF_LOCALES = %w[en de fr it es zh ja pt nl].freeze

        # 対応表に無い言語での既定。Previewer 自身の既定でもある。
        KPF_LOCALE_FALLBACK = 'en'

        # `-locale` を `book.language` から導出する。
        #
        # **専用のキーは設けない**（`config-key-criteria-guidelines.md` §2.2「重複した入口」）。
        # 本の言語と工具の表示言語は概念としては別だが、`book.yml` に言語らしきキーが
        # 2 つ並ぶと著者はどちらを設定すべきか毎回迷う。しかも実際に見える差は小さい——
        # 変換ログ CSV は一時ディレクトリごと捨てており、著者へはこちらが日本語で
        # 要約して見せる（`summarize_kpf_logs`）。残る効きどころは Previewer の UI だけ。
        #
        # `ja-JP` のような地域付きは主要部分（`ja`）で解決する。対応表に無ければ `en`。
        #
        # @return [String] `-locale` へ渡す綴り
        def kpf_locale
          primary = VivliostyleConfigWriter.resolve_language.split(/[-_]/).first.to_s.downcase
          KPF_LOCALES.include?(primary) ? primary : KPF_LOCALE_FALLBACK
        end

        # kindlepreviewer が PATH 上に存在するかを返す。テストでは本メソッドをスタブして
        # 「未導入時はスキップして継続」する経路を検証する（DI・§5-1）。
        #
        # @param command [String] チェックするコマンド名
        # @return [Boolean]
        def kindlepreviewer_available?(command = KINDLEPREVIEWER_COMMAND)
          Common.external_command_available?(command)
        end

        # kindlepreviewer が Kindle Previewer 3 か。KPF の変換には 4 を使うので、3 では変換しない。
        #
        # 3 のオプションは `-convert`、4 は `--convert` なので、`-help` の綴りで見分ける。
        # 版の番号を解析しないのは、4.1 以降で表記が変わっても綴りを直接見るほうが
        # 壊れにくいためである。ラッパーの向き先が無いときは綴りが出ないので false を返し、
        # 変換の失敗として報告する。
        #
        # @param command [String] kindlepreviewer コマンド名
        # @return [Boolean]
        def kindle_previewer_3?(command = KINDLEPREVIEWER_COMMAND)
          `#{command} -help 2>&1`.match?(/(?<!-)-convert/)
        rescue StandardError
          false
        end

        # Kindle 用中間 EPUB を kindlepreviewer で KPF へ変換し、kpf_path へ回収する（§1-7）。
        # 変換ログ（Summary_Log.csv / Logs/*_log.csv）の Error/Quality 件数を log_summary で要約する。
        # 未導入・変換失敗時は false を返し（中間 EPUB は残す）、ビルド全体は止めない。
        #
        # @param epub_path [String] 入力 Kindle EPUB（…-kindle.epub）
        # @param kpf_path [String] 出力 KPF（ルート直下）
        # @param locale [String] kindlepreviewer の -locale（既定は book.language 由来）
        # @param command [String] kindlepreviewer コマンド名（DI 用）
        # @return [Boolean] KPF を生成できたか
        def convert_epub_to_kpf!(epub_path, kpf_path, locale: kpf_locale, command: KINDLEPREVIEWER_COMMAND)
          return false unless File.exist?(epub_path)

          unless kindlepreviewer_available?(command)
            # 入れ方は、ビルドの終わりに Build::KindlePreviewerNotice が 1 度だけ 💡 で知らせる
            # （改善案.md #87）。ここで 🟡 を出すと、同じことを 2 度言うことになる
            Common.log_info("[KPF] #{command} が見つからないため、KPF への変換を飛ばしました（中間 EPUB: #{epub_path}）")
            return false
          end

          if kindle_previewer_3?(command)
            DoctorCommands.report_kindle_previewer_outdated
            Common.log_info("[KPF] Kindle Previewer 3 では変換しないため、KPF への変換を飛ばしました（中間 EPUB: #{epub_path}）")
            return false
          end

          Common.log_action("[KPF] #{File.basename(epub_path)} を KPF へ変換しています…")
          since = Time.now
          KPF_ATTEMPTS.times do |attempt|
            Dir.mktmpdir('vs-kpf') do |outdir|
              return true if run_kpf_conversion(epub_path, kpf_path, outdir, locale:, command:)

              # 本の変換ログすら残さずに終わったときだけやり直す。変換を終えて KPF が出なかった
              # （Mobi が出た・エラーがあった）ときは、やり直しても結果は変わらない。
              if kpf_converter_aborted?(outdir) && attempt + 1 < KPF_ATTEMPTS
                Common.log_warn('[KPF] Kindle Previewer が変換の途中で終了しました。もう一度変換します')
                next
              end

              report_missing_kpf(outdir, epub_path, since:)
              return false
            end
          end
        end

        # 変換を 1 回だけ走らせ、KPF ができたら kpf_path へ移す。
        # @return [Boolean] KPF を生成できたか
        def run_kpf_conversion(epub_path, kpf_path, outdir, locale:, command:)
          ok = system(command, File.expand_path(epub_path), '--convert', '--output', outdir,
                      '--locale', locale, out: File::NULL, err: File::NULL)
          summarize_kpf_logs(outdir)

          kpf = Dir.glob(File.join(outdir, '**', '*.kpf')).max_by { File.mtime(it) }
          return false unless ok && kpf

          FileUtils.rm_f(kpf_path)
          FileUtils.mv(kpf, kpf_path)
          Common.log_success("[KPF] KPF を生成しました: #{kpf_path}")
          true
        end

        # Kindle Previewer が本を変換する前に終わったか。
        #
        # **Kindle Previewer 4（4.0.3）は、ときどき変換の入口で落ちる。** 変換の本体（Java）を
        # 起動する `fork` の直後、子プロセスが「os_once_t is corrupt」で止まる。複数スレッドの
        # プロセスから fork したときに起きる macOS の競合で、起きるかどうかは巡り合わせ次第
        # （実測 2026-10-12: その日のおよそ 12 回の変換で 1 回）。vs からは防げないが、
        # やり直せば通る。
        #
        # 見分けは「本ごとの変換ログ（Logs/*_log.csv）が無い」こと。変換まで進めば、エラーで
        # KPF が出なかったときでもこのログは残る。落ちたときは Summary_Log.csv しか残らない。
        def kpf_converter_aborted?(outdir)
          Dir.glob(File.join(outdir, '**', '*.{kpf,mobi}')).empty? &&
            Dir.glob(File.join(outdir, 'Logs', '*.csv')).empty?
        end

        # KPF が出なかった理由を、次に何をすればよいか分かる形で伝える。
        #
        # 紛らわしいのは「変換は成功したのに Mobi が出た」形である。Kindle Previewer が
        # Enhanced Typesetting を無効と判定したときで、引き金は**同梱された SVG**
        # （`kindle-css-compatibility-notes.md` §5.5）。ツールが落ちたときと同じ文面で
        # 流すと、原因に辿り着けないまま中間 EPUB だけが残る。
        #
        # ツールが落ちていれば、macOS が残したクラッシュレポートを添える。vs の不具合と
        # 取り違えないよう、もう一度ビルドすればよいことをはっきり書く。
        def report_missing_kpf(outdir, epub_path, since: nil, report_dir: KPF_CRASH_REPORT_DIR)
          unless Dir.glob(File.join(outdir, '**', '*.mobi')).any?
            crash = since && kpf_crash_report(since, report_dir)
            detail = if crash
                       "→ Kindle Previewer が落ちました（vs の不具合ではありません）。もう一度 vs build してください。\n" \
                         "  クラッシュレポート: #{crash}"
                     end
            Common.log_error("[KPF] Kindle 変換に失敗しました。中間 EPUB を残します: #{epub_path}", detail:)
            return
          end

          Common.log_error(
            '[KPF] Enhanced Typesetting が無効と判定され、KPF ではなく Mobi が出ました',
            detail: '→ 同梱された SVG が引き金になることがあります（Kindle Previewer 4 は SVG が 1 枚でもあると ET を落とします）。' \
                    "次で中身を確かめてください: unzip -l #{epub_path} | grep '\\.svg'"
          )
        end

        # since 以降に書かれた Kindle Previewer のクラッシュレポート（無ければ nil）。
        def kpf_crash_report(since, report_dir = KPF_CRASH_REPORT_DIR)
          Dir.glob(File.join(report_dir, 'KindlePreviewer*.ips'))
             .select { File.mtime(it) >= since }
             .max_by { File.mtime(it) }
        end

        # ほかの行のまとめにすぎないコード。W14002「解決できないハイパーリンクがあります」は、
        # 個々のリンクを挙げる W14001 と同じことを言い直すだけなので並べない（件数には数える）。
        KPF_SUMMARY_CODES = %w[W14002].freeze

        # vs が意図して起こしていて、著者がすることのないコード。表示も件数もしない。
        # W14016「カバーが指定されていません」は、Kindle 用 EPUB に表紙を埋め込まない（embed:false 固定・
        # KDP では表紙を別にアップロードする・43 章）ために毎回出る。Kindle Previewer は表紙を EPUB に
        # 含めて納める出版社にも使われる道具なので、表紙の無い EPUB には一律に注意を出す
        KPF_EXPECTED_CODES = %w[W14016].freeze

        # kindlepreviewer の変換ログを、コードと説明文つきで要約表示する。
        #
        # 本ごとのログ（Logs/*_log.csv）は 1 行に 1 件、「種類, 説明, ソースファイル, 行番号,
        # 前のテキスト, 推奨される修正」の列を持ち、説明は `W14001: …` とコードで始まる。
        # 以前はコードの件数だけを出していて、`W14001×2` と言われても著者には分からなかった。
        # 説明は `--locale` の言語で書かれる。一時ディレクトリのパスは削り、EPUB の中の
        # ファイル名だけを残す。版差でファイル名が変わっても拾えるよう出力配下の全 CSV を走査し、
        # ヘッダ列名（"Error" 等の語）を数えないよう、コード（E#####/W#####）のある行だけを読む。
        # 想定どおりのコード（KPF_EXPECTED_CODES）しか無ければ何も出さない。
        def summarize_kpf_logs(outdir)
          csvs = Dir.glob(File.join(outdir, '**', '*.csv'))
          return if csvs.empty?

          rows = csvs.flat_map { kpf_log_rows(it) }.reject { KPF_EXPECTED_CODES.include?(it[:code]) }
          return if rows.empty?

          errors  = rows.count { it[:code].start_with?('E') }
          notices = rows.count { it[:code].start_with?('W') }
          headline = "[KPF] 変換ログ: エラー #{errors} 件・注意 #{notices} 件"
          headline += '（注意は出版を止めません）' if errors.zero? && notices.positive?
          lines = rows.reject { KPF_SUMMARY_CODES.include?(it[:code]) }.sort_by { it[:code] }.map { kpf_log_line(it) }
          Common.log_summary(headline, detail: lines.empty? ? nil : lines.join("\n"))
        rescue StandardError => e
          Common.log_warn("[KPF] 変換ログの解析に失敗: #{e.message}")
        end

        # 変換ログ 1 本から、コードのある行を { code:, text:, fix: } で返す。
        def kpf_log_rows(csv)
          File.foreach(csv, encoding: 'bom|utf-8').filter_map do |line|
            code = line[/\b([EW]\d{4,5})\b/, 1]
            next unless code

            fields = csv_fields(line.chomp)
            description = fields.find { it.include?(code) } || line
            text = description.sub(/\A.*?#{code}:?\s*/, '').gsub(%r{\S*/EPUB/}, '').squeeze(' ').strip
            { code:, text:, fix: fields[5].to_s.strip }
          end
        rescue StandardError
          []
        end

        # 表示する 1 行。Kindle Previewer の推奨される修正があれば添える
        def kpf_log_line(row)
          line = "#{row[:code]} #{row[:text]}"
          line += " → #{row[:fix]}" unless row[:fix].empty?
          line
        end

        # 引用符で囲んだ CSV の 1 行を列に分ける（"" は " に戻す）。csv gem は依存に入れていない
        def csv_fields(line)
          line.scan(/(?:\A|,)(?:"((?:[^"]|"")*)"|([^,]*))/).map { (it[0] || it[1]).to_s.gsub('""', '"') }
        end
      end
    end
  end
end
