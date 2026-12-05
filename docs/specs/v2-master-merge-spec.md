# master（1.1.0・改善案 #146〜#185）を v2 へ取り込む計画

> 出自: master のセッション（vivlio-starter-3b）からの提案（2026-11-28）。S8 の完了（基準 r4）の後、S7b・S9 に着手する前の区切りで、master の改善をまとめて `v2` へ取り込む。あわせて、#185 の見出しの折り返しを、作りごとの打ち消しでなく base で一度だけ決める（著者の要望）。取り込みの決まりは `v2-migration-plan.md` §6.2、判断の扱いは同 §4.1。
>
> 状態: 計画済み・着手（2026-11-28）。§5 の 1〜3 と 4 はユーザーが了承した（2026-11-28）。

---

## 0. 決定の一覧

| 項目 | 決めたこと | 節 |
| :--- | :--- | :--- |
| 範囲 | master の `d273911d`（v1.0.2・前回の取り込みの合流点）から `03d2f68c` までの 98 コミット（計画を書いた後に #186〜#188 の 5 件、SM-10 の後に #189〜#191 の 6 件が加わった。#189〜#191 は r5 の前に SM-11 として取り込む。2026-11-29 ユーザー決定）。続けて、1.1.0 の公開（`579aa0cc`・v1.1.0）までの 55 コミット（#192〜#226）を SM-12〜SM-17 として取り込む（2026-12-03 ユーザー指示）。r5 の後、1.1.1 の公開と #227〜#232（`21c2e923` まで・8 件）を SM-18 として取り込む（2026-12-06 ユーザー指示） | §1 |
| 進め方 | master の途中のコミットを 18 回に分けてマージする（SM-1〜SM-18）。1 回のマージで 92 件を入れない | §2 |
| 手で写すもの | 1.x の CSS 8 ファイルと `epub_builder.rb` の差分は、`v2` の対応するファイルへ手で写す | §3 |
| 見出しの折り返し | `base/elements.css` の見出しの規則で一度だけ決める。作りごとの打ち消しは写さず、`v2` に今ある打ち消しも外す。本文の章の h3〜h6 も文節で折り返す（2026-11-28 ユーザー了承） | §4 |
| 1.x に入れる修正の基準 | 2.0 の公開までは、master にも新しい記法と見た目の改善を入れてよい。基準は公開の後の 1.x の保守に当てる（2026-11-28 ユーザー了承。書き換えは SM-7） | §5 の 2・§7 |
| 段階の順 | SM を S7b・S9 より先に行う（2026-11-28 ユーザー了承） | §5 の 3 |
| 吹き出しの色の変数 | `--book-spot-balloon-border`・`--book-spot-balloon-bg`。1.x の名前は別名（2026-11-28 ユーザー了承。公式テーマの `--vs-*` を避けて内部を `--_*` にしたのと同じ、名前の決まりに沿わせる形） | §5 の 4 |
| 基準 | 取り込みの後に **r5** を作る。S9 以降の版の番号を一つずつ後ろへずらした（S9 → r6・S10 → r7・S11b → r8） | §6.3 |

---

## 1. 範囲

`git merge-base master v2` は `d273911d`（v1.0.2）である。そこから master に 92 コミットあり（計画を書いた時点では `97728000` までの 87 件）、中身は次のとおり。

| 分類 | 改善案 | 主なファイル |
| :--- | :--- | :--- |
| スペルチェックと lint | #146〜#148・#152〜#154・#158・#159・#170・#171・#179〜#184 | `lint/tokenizer.rb`・`lint/spell_checker.rb`・`lint/prose_checker.rb`・`lint.rb`・同梱の辞書（SCOWL size 40 に差し替え）・`spellcheck-tech-word.js`（同梱の規則に差し替え） |
| `vs upgrade` | #149・#150・#165、package.json の版の変化の表示（`50f6ba63`・`b2f904f6`） | `upgrade.rb`・`scaffold_lock.rb`・`doctor/tool_upgrader.rb` |
| 新しい記法 | #157・#168（spot）・#162（`.split`・`.keep`）・#163（`flip=`）・1.1.0 の色の記法（`inline-color-mark-spec.md`） | `spot_transformer.rb`（新規）・`inline_span_transformer.rb`・`image_trimmer.rb`・`layout-utils.css`・`chapter-common.css` |
| 紙面の直し | #155・#156・#160・#161・#172〜#176・#178・#185、囲みの字下げ（`30240ce9`）、Kindle の囲みの見出し（`536e78e4`） | `table.css`・`glossary.css`・`simple-header.css`・`preface.css`・`epub_builder.rb`・`post_process.rb`・`index/*` |
| 索引と用語集 | #172〜#175（用語集の 2 段・ふりがな） | `index/furigana.rb`（新規）・`index/data/`（SudachiDict 由来の読みの辞書 3.4MB・新規） |
| 道具 | #164（Vivliostyle CLI 11.6.0。`v2` は 11/26 に同じ版へ上げ済み）・#166（カナリア） | `package.json`・`canary_test.rb` |
| 原稿 | 14・20・22・23・31・33・41・43・46・51・90・95 章（ページを詰める直しと、新しい記法の説明） | `contents/` |
| その他 | #151・#167・#177・#178 | `cover/svg_cover.rb`・`masking.rb`・`chapter_names.rb`・`cross_reference_processor.rb` |
| 分冊と `vs upgrade`（計画の後に追加） | #186（巻ごとに扉絵と装飾画像を変える）・#187（`vs upgrade` が book.yml の誤ったコメントを直す） | `build/volumes.rb`・`guards/volume_definition_check.rb`・`book_comment_fixer.rb`（新規）・`upgrade.rb`・45 章・51 章 |

版は master で 1.1.0 に上がった（`81f910e5`）。`v2` の `version.rb` は 1.0.2 のままで衝突しないので、マージで 1.1.0 になる。2.0 の版は S11d で付ける。

取り込みの注意は、master のセッションが記憶に残した 2 件（色の記法の 10 点・#168〜#176）と、`inline-color-mark-spec.md` §8 にある。本書の §3 は、それらを `v2` の今のファイルに当てはめたものである。

---

## 2. 進め方

### 2.1 途中のコミットで分けてマージする

試しのマージ（作業用の別の作業ツリーで `git merge --no-commit master`）では、衝突は 36 か所あった。内訳は、中身の衝突が 27、`v2` で消したファイルへの master の変更が 9（1.x の CSS 8・`epub_builder.rb`）である。そのうえ、衝突しないファイルにも手で写すべき差分がある（`BookSettingsCss` の Kindle の規則など。§3.3）。全部を 1 回で入れると、どの差がどの改善案から来たかを、確かめの段で切り分けられない。

そこで、master の途中のコミットを古い順に 10 回マージする（計画の時点では 9 回。#186〜#188 を SM-10 として足した）。どの回も master の先頭からの連続した範囲なので、流れは master → `v2` の一方向のまま変わらない（`v2-migration-plan.md` §6.1）。回ごとに、マージのコミットの説明に「どの修正をどこへ写したか」を書く（同 §6.2）。

| 回 | マージする master のコミット | 中身 | 手で写すもの | 技術書の出力 |
| :--- | :--- | :--- | :--- | :--- |
| SM-1 | `659c5e90` まで（9 件） | #146〜#151。スペルチェックの辞書・綴りの候補・`vs upgrade` の整理と同梱物・表紙の SVG の色の印 | `svg_cover.rb`・`upgrade.rb` の衝突 | 変わらない |
| SM-2 | `4c9c03a7` まで（2 件） | #152〜#156。lint の誤検出・端末の枠の `@hp`・並んだ絵文字の Type 3 | — | 変わらない（本書に該当する絵文字は無い。SM-10 の後の比べで確かめる） |
| SM-3 | `e390f680` まで（6 件） | #157・#158。spot 記法 `:::{.spot-right}`・`:::{.spot-left}` と 22 章 | `layout-utils.css` の spot → `parts/layout.css`、吹き出しの色の変数 → `tokens.css`・`tokens-legacy.css`・`pages/appendix.css`、`literalize_spot_balloon_colors_for_kindle!` → `transforms/kindle/` | **変わる**（22 章） |
| SM-4 | `82ddeea3` まで（11 件） | 囲みの中の段落の字下げ・Kindle の囲みの見出しの割れ・#159〜#161・23 章 | `chapter-common.css` の囲み → `parts/box.css`・`targets/kindle.css`、`frame_admonition_for_kindle!` → `transforms/kindle/decorate_admonitions.rb`、`table.css` → `parts/table.css`、`post_process.rb` の表の中のコード | **変わる** |
| SM-5 | `5c11b1be` まで（8 件） | 14・20・90・95 章を詰める（原稿だけ） | — | **変わる**（原稿） |
| SM-6 | `38db555e` まで（11 件） | #162〜#167。`.split`・`.keep`・Vivliostyle 11.6.0・`flip=`・〘`〙 のキー | `chapter-common.css` の分割の規則 → `parts/box.css`・`utilities/pagebreak.css` | **変わる**（コラムが割れる） |
| SM-7 | `b2f904f6` まで（10 件） | 1.1.0 の色の記法・`vs upgrade` の package.json の版の表示 | `inline_span_transformer.rb`（`v2` の版を土台にする）、色と蛍光ペンの CSS → `parts/inline.css`、`literalize_mark_colors_for_kindle!` → `transforms/kindle/`、`v2` の仕様書の書き換え（§7） | **変わる**（原稿に色の例が入る） |
| SM-8 | `83ad2319` まで（9 件） | #168〜#176。`.spot-center`・未知のクラス・`spellcheck-tech-word` の差し替え・ファイル名の綴り・索引のキー・custom.css・用語集の 2 段とふりがな・URL のうしろの索引の印 | `layout-utils.css` の `.spot-center` → `parts/layout.css`、`glossary.css` → `pages/glossary.css`・`targets/kindle-glossary.css`、`lint.rb` の `--rulesdir`（§3.5） | **変わる**（用語集が 2 段） |
| SM-9 | `97728000` まで（21 件） | #177〜#185 | `simple-header.css`・`preface.css`・`image-header.css` の打ち消しは写さない。§4 の形で `base/elements.css` を直す | **変わる**（§4） |
| SM-10 | `0d99b248` まで（5 件） | #186〜#188（#188 は巻を選んだ `vs preflight` が、ほかの巻の原稿を未登録と知らせる不具合の直し。`guards/orphan_file_check.rb` は `v2` で変えていないので衝突しない見込み） | `upgrade.rb` は `v2` の 1.x からの移行（S11a）と両方を残す。`BookCommentFixer` の古い文言が `v2` の雛形の book.yml にも当てはまるか（`v2` で直した・消したコメントか）を確かめる。`theme.frontispiece.*` の巻ごとの上書きは、`v2` のテーマの組み込みの機能（`theme-contract-spec.md` §3.4）で効くかを B4 で確かめる | B1 は変わらない。B4（分冊）は巻ごとの指定が無いので変わらない |
| SM-11 | `03d2f68c` まで（6 件） | #189〜#191（スペルチェックの辞書にキーの名前・mermaid の図を実寸で組む・見出しの `<br>`・`<wbr>` を参照の字に出さない）。SM-10 の後、§6.2 の確かめの途中で加わり、r5 の前に取り込む（2026-11-29 ユーザー決定） | `chapter-common.css` の mermaid の説明のコメント → `parts/figure.css` | **変わる**（mermaid の図の大きさ） |
| SM-12 | `04345149` まで（7 件） | #192〜#194（狭い列の URL の折り返し・#193 は見送りの記録だけ・EXIF の向き） | `layout-utils.css` の `a.vs-url` → `parts/layout.css`、後処理の `mark_url_links!` を段の表へ、`epub_builder.rb` の `-auto-orient` → `epub/workspace.rb`・`epub/images.rb`・`transforms/kindle/compose_pictures.rb` | 変わらない（本書の狭い列に URL のリンクと向き付きの写真が無い） |
| SM-13 | `ae3d704e` まで（7 件） | #195〜#198（lint の辞書と規則の誤検出・引用とリードを文の規則から外す・`no-mix-dearu-desumasu` を包む） | `lint.rb` は v2 の規則の組（`Lint::Rulesets`）と合わせる | 変わらない |
| SM-14 | `340cc697` まで（5 件） | #199・#200（書籍カードの書名と書誌を左にそろえる・前の段落と同じページに組む） | `components.css` の書籍カード → v2 の写した先 | **変わる**（書籍カード） |
| SM-15 | `71b7c734` まで（16 件） | #201〜#214（辞書・廃止したオプションの案内・catalog.yml の upgrade・HTML コメントの中の lint・lint の誤検出） | `upgrade.rb` は v2 の 1.x からの移行と両方を残す | 変わらない見込み |
| SM-16 | `f5dacaa6` まで（6 件） | #215〜#221（本扉の著者と副題・辞書・括弧の隣の空白・奥付の連絡先） | `titlepage.css` → v2 の扉の CSS、`TitlepageSubtitle` を v2 の扉の生成へ | **変わる**（本扉） |
| SM-17 | `579aa0cc` まで（14 件） | `vs open` の巻の id・#222〜#226（前書きの align・h3 の直後の表・用語集の †・`.small` の行送り・括弧の中の参照）・原稿の加筆と詰め・版 1.1.0・release | `chapter-common.css`・`preface.css`・`table.css`・`components.css` → v2 の写した先 | **変わる**（原稿と紙面） |
| SM-18 | `21c2e923` まで（8 件） | #227（数式の作り置きの作り直し・書体の maxp の検査）・版 1.1.1・release・#228〜#232（`vs build all` を巻の無い本で本全体に・`vs import` の番号・塗り足しの本の奥付前の白紙） | #232 の白紙の手続きを v2 の製本の白紙（`cover-spread-spec.md` §4.7）へも渡す | 変わる（14 章・24 章の原稿） |

- 切れ目は、改善案のまとまりと、雛形の同期のコミットの直後に置いた。同期のコミットの前で切ると、雛形が原稿より古い状態のマージができる。
- 回ごとに `lib/project_scaffold/` の衝突は、どちらの側でもよいので解いてから `ruby scripts/copy_to_scaffold.rb` で作り直す（`v2-migration-plan.md` §6.2）。`scaffolds/novel/` の共有部分は根への相対リンクなので、根の変更がそのまま届く。
- 原稿の変更（SM-3・SM-5・SM-7 など）は、§4.5 の「段階の中では原稿を直さない」に当たらない。master から来る原稿の取り込みは r4 でも行った（`v2-migration-plan.md` §3.2 の r4 の行）。ただし、取り込んだ原稿のうち 1.x の CSS のファイル名や変数の名前を書いた箇所は、`v2-migration-plan.md` §4.5 の表に足して S11b で直す（22 章の `--spot-balloon-*`・`layout-utils.css` など）。

### 2.2 回ごとに確かめること

1. `rake test` が緑。master から来たテストを含め、**定義したテストの数と実行された数が一致する**（クラスの外に落ちたテストを見逃さない）。
2. master から来たテストが 1.x のファイル（`stylesheets/chapter-common.css`・`EpubBuilder` のメソッド）を読んでいたら、`v2` の写した先を読むように直す。テストの主張（何を確かめるか）は変えない。
3. 出力が変わる回（表の「変わる」）は、その改善案が確かめた箇所を `v2` の `bin/vs` で組み、master の同じコミットで組んだものと比べる（PDF は該当ページの画素、Kindle は中間生成物の計算値）。差があれば、写し損ないか `v2` の作りの差かを切り分けて記録する。
4. コミットは回ごとに 1 つ（マージのコミット）。直しが要れば、マージの後に別のコミットにする。

---

## 3. 手で写すもの

### 3.1 1.x の CSS（`v2` では消したファイル）

| master のファイル | 変更 | `v2` の写す先 |
| :--- | :--- | :--- |
| `chapter-common.css` | h2・`.section-topic` の `clear: both`（spot の回り込みを解く） | `parts/heading.css` |
| 同 | 囲みの分割の既定（コラムは分割してよい）・`.split`・`.keep`・太字の題の `break-after` | `parts/box.css`（`.split`・`.keep` は `utilities/pagebreak.css` が候補。層の順で囲みの既定に勝つ側に置く） |
| 同 | `.tip p`・`.note p`・`.notice p` の `text-indent: 0` を外す | `parts/box.css` の 81・121・136 行 |
| 同 | `.output::after` の回り込みの解除 | `parts/box.css` |
| 同 | 文字の色と蛍光ペン | `parts/inline.css`（`--theme-accent` → `--book-color-accent`、`--accent-*` → `--book-accent-*`） |
| 同 | Kindle の囲みの枠（`body.vs-kindle .vs-adm-head` ほか） | `targets/kindle.css`（`var()` は `Css::LiteralResolver` が解くので、master で値を直書きした宣言は `v2` の変数のままでよいかを、中間生成物の比べで確かめる） |
| `layout-utils.css` | spot（#157・#168）・`.text-img` の幅（#160）・`.img-text3`・`.text3-img` の余白 | `parts/layout.css`（400 行の目安を超えるなら `parts/spot.css` に分ける） |
| `table.css` | 表の中のコードの折り返し（#161） | `parts/table.css`（自動のマージで衝突 1 か所） |
| `glossary.css` | 用語集の 2 段（`@media print`）・ふりがなの `ruby-align` | `pages/glossary.css`（自動でマージされた。中身を確かめる）・`targets/kindle-glossary.css` |
| `theme.css`・`appendix.css` | 吹き出しの色の変数 `--spot-balloon-border`・`--spot-balloon-bg` | `tokens.css`・`pages/appendix.css`（名前は §5 の 4） |
| `simple-header.css`・`preface.css` | #185 の打ち消し | 写さない（§4） |

### 3.2 `epub_builder.rb`（`v2` では分割済み）

| master のメソッド | `v2` の写す先 |
| :--- | :--- |
| `frame_admonition_for_kindle!`・`admonition_body`（囲みを「見出しの包み＋残り」に組み直す） | `transforms/kindle/decorate_admonitions.rb` |
| `literalize_spot_balloon_colors_for_kindle!`・`literalize_spot_balloon!`（style 属性の吹き出しの色を値にする） | `transforms/kindle/literalize_spot_balloons.rb`（新規） |
| `literalize_mark_colors_for_kindle!`（蛍光ペンの style 属性の変数を `background-color` にする） | `transforms/kindle/literalize_mark_colors.rb`（新規） |

後の 2 つは、`Css::LiteralResolver` では代わりにならない。LiteralResolver は CSS の `var()` を解くが、原稿の HTML の style 属性に書いた変数は解かないためである（色の記法の注意の 7）。

### 3.3 衝突しないが写し方を変えるもの

- **`BookSettingsCss` の Kindle 用の規則**（`kindle_inline_color_rules`・`MARK_*`・吹き出しの選択子）。`v2` では LiteralResolver が `var()`・`color-mix()`・`:is()` を値に解くので、入れない。代わりに、SM-3・SM-7 の確かめで、Kindle の中間生成物の計算値が master と同じになることを確かめる。Kindle が `:is()` の規則を丸ごと捨てる件（`.spot-center` の `clear: both`）は、LiteralResolver が `:is()` を開くので要らなくなるはずだが、同じく計算値で確かめる。
- **`ImageTrimmer::HINT_EXCLUDED_CONTAINERS`**・**`IndexMarkup::INLINE_ATTRIBUTE_AHEAD`**・**`prism_lines.rb` の `ALERT_COMMENT_PATTERN`**・**`Metrics::Analyzer#strip_markdown`** は master の版をそのまま受ける（色の記法の注意の 3・8・9）。

### 3.4 中身の衝突（Ruby）

| ファイル | 衝突 | 解き方 |
| :--- | :--- | :--- |
| `pre_process/inline_span_transformer.rb`（両方で新規） | 8 | `v2` の版を土台に、master で足した `KEYS`（`color`・`background`）・`MARK_PATTERN`・色の名前の表・`parse_attributes`・`render`・`Span` の `pairs`・`attributes` を写す。`PATTERN` の組の名前は `classes` → `attributes`。傍点・縦中横のクラス（`v2`）はそのまま残す |
| `guards/container_class_check.rb` | 5 | master の版（読めない色・知らないキー・重ね書き・コードの `[!]{…}`・#169 の選択子）を受け、`v2` の `css_paths`（選ばれたテーマの CSS も読む。`8ef04aef`）を残す |
| `pre_process/markdown_preprocessor.rb` | 3 | `normalize_html_block_boundaries!` の `</span>` の直し（master）を受ける。`v2` の行内の属性の段の位置は保つ |
| `lint.rb` | 3 | §3.5 |
| `pre_process/book_settings_css.rb` | 2 | §3.3 のとおり master の Kindle 用の規則は入れない |
| `upgrade.rb` | 2 | 両方を残す（master の同梱物の扱いと版の表示、`v2` の 1.x からの移行）。`upgrade_commands_test.rb` で食い違いを見る |
| `index_markup.rb`・`index/unified_page_builder.rb` | 各 2 | 両方を残す。`unified_page_builder.rb` の custom.css の読み込み（#174）は、`v2` の入口の CSS（`EntryWriter`）の形に合わせる |
| `post_process.rb`・`lint/notation_guard.rb`・`cover/svg_cover.rb` | 各 1 | 両方を残す |

### 3.5 `spellcheck-tech-word` と小説の lint

master は #170 で `spellcheck-tech-word` を同梱の JS の規則（`lint/textlint_rules/`）に替え、`--rulesdir` で読み込むようにした。master の記録では、**`--rulesdir` で読んだ規則は設定の `false` で切れない**。一方 `v2` の小説の組（`Lint::Rulesets` の `novel`）は、この規則を切っている（S8-6・ユーザー判断）。取り込みでは、`novel` の組のときは `--rulesdir` を渡さない形にし、小説の本で `spellcheck-tech-word` の指摘が 0 件のままであることを、`scaffolds/novel/` の `vs lint` で確かめる。規則のフォルダの `{"type":"commonjs"}` の package.json も一緒に入れる（本体の package.json が `type: module` のため）。

### 3.6 そのほか

- `Gemfile.lock`: 版は 1.1.0、`v2` で足した依存（crass など）は残す。
- `docs/specs/STATUS.md`・`PLANNED.md`・`改善案.md`: 両方の行を残す。master の `inline-color-mark-spec.md` は、SM-7 で入る。`v2` では §7 の書き換えを済ませたら、実装済みとして `docs/archives/` へ送る。
- 同梱の辞書が大きくなる（英語の辞書 0.5MB・読みの辞書 3.4MB）。gem の大きさを SM-10 の後に測る（r4 の時点で 57.2MB、上限は 1.0.2 の 2 倍）。
- `THIRD-PARTY-LICENSES.md` に SCOWL・SudachiDict（Apache-2.0）が入る。gem のファイルは `git ls-files -z bin lib` で集めるので、`index/data/` と `textlint_rules/` はマージのコミットで gem に入る。`gem build` の後、`gem contents` の一覧で確かめる。

---

## 4. 見出しの折り返し（#185 を base で一度だけ決める）

### 4.1 今の形

`base/elements.css` の h1〜h6 は `text-wrap: balance`・`line-break: strict`・`word-break: keep-all` を持つ。`keep-all` は和文の字と字のあいだの改行を禁じるので、句読点も空白も無い日本語の題は、版面の幅を超えても 1 行のまま組まれる。master では #185 で、作りごとに打ち消しを足して直した。

| 打ち消しの場所 | master | `v2` の今 |
| :--- | :--- | :--- |
| 扉絵の見出しの章題・節題 | `image-header.css`（#185 の前からある） | `themes/standard/image-header.css` 94〜99 行・225〜234 行（同じもの） |
| simple の見出しの章題・節題 | `simple-header.css`（flex・grid のアイテムなので `min-inline-size: 0` も） | 無し |
| 前書き・後書きの h1〜h6 | `preface.css` | 無し |
| 本文の章の h3〜h6 | 無し（`keep-all` のまま） | 無し（`keep-all` のまま） |

### 4.2 直す形

- `base/elements.css` の見出しの規則で、`word-break: keep-all` を `word-break: normal; word-break: auto-phrase;` の 2 段に替える。`auto-phrase` は日本語を文節で割る（Chromium 119 以上）。読めない環境は前の `normal` を使う。`text-wrap: balance` と `line-break: strict` は残す。
- `themes/standard/image-header.css` の `word-break` の打ち消し（2 か所）を外す。`min-inline-size: 0` は残す。
- simple の見出しの章題（flex のアイテム）・節題（grid のアイテム）には、`themes/standard/simple-header.css` で `min-inline-size: 0` だけを足す。文節より長い英字の語（URL や長い識別子）があると、アイテムが中身の幅より縮まず版面を突き抜けるためである。これは折り返しの決まりでなく箱の大きさの決まりなので、作りの側に置く。
- 前書き・後書きの打ち消しは、base が決めるので要らない。
- 縦書きの本（`base/vertical.css` を読む本）も同じ規則を受ける。`auto-phrase` は縦書きでも文節で割る。N1 の章題・節題で確かめる。

### 4.3 出力への影響

master の #185 と比べ、`v2` では本文の章の h3〜h6 も文節で折り返すようになる。版面の幅を超える h3〜h6 がある本だけが変わる。今は 1 行のまま版面の外で切れているので、変わるのは「はみ出していた見出しが収まる」方向である。ただし、`keep-all` のもとで空白の位置で 2 行に割れていた見出しは、割れる位置が変わりうる。

SM-9 の後に、B1〜B5・N1 で h1〜h6 の行の数と割れる位置を master の 0d99b248 と比べ、変わった見出しを全部挙げる。変わった見出しは `v2-migration-plan.md` §5.4 の「2.0 で見た目が変わる箇所」に 1 行足す（1.x と 2.0 で紙面が変わるため）。

---

## 5. 決めること

`v2-migration-plan.md` §4.1 の判断の線で分けた。

| # | 決めること | 扱い | Opus の勧め |
| :--- | :--- | :--- | :--- |
| 1 | §4 の形で、本文の章の h3〜h6 も文節で折り返す（1.x の紙面と変わりうる） | **止めて選んでもらう**（本書の出力が変わる）→ 2026-11-28 了承 | §4 の形にする。著者の要望（一度だけ決める）に合い、変わるのは、はみ出しが無くなる方向だけである。SM-9 の後に、変わった見出しの前後の画面を見せる |
| 2 | `v2-migration-plan.md` §6.3 の「1.x に入れる修正の基準」（入れないのは見た目の改善・新しい記法・新しいキー）と、実際の master（spot・`flip=`・`.split`/`.keep`・色の記法が入った）が食い違っている | **止めて選んでもらう**（計画の決定を書き換える）→ 2026-11-28 了承 | 「2.0 の公開までは、master にも新しい記法と見た目の改善を入れてよい。`v2` へ取り込む」に書き換える。色の記法は 11/26 のユーザー決定で例外にした（`inline-color-mark-spec.md` §8.3）。ほかの 3 つも同じ扱いだったと記録する。基準は 2.0 の公開の後の 1.x の保守に当てる |
| 3 | 取り込みを S7b・S9 より先に行う。段階の名前を SM とし、`v2-migration-plan.md` §2.1 の表の S8 の後に 1 行足す | **止めて選んでもらう**（段階の順を変える）→ 2026-11-28 了承 | 先に行う（11/28 にユーザーが計画づくりを指示）。S7b・S9 の間は master との差が開く一方で、S9 の絵本は囲み・画像の部品を使う |
| 4 | 吹き出しの色の変数の名前。master の `--spot-balloon-border`・`--spot-balloon-bg` を `v2` では `--book-spot-balloon-border`・`--book-spot-balloon-bg` にし、1.x の名前を `tokens-legacy.css` の別名と `vs upgrade` の名前の置き換えの表（`css-layer-restructure-spec.md` §7.2）に載せる | 決めて進め、了承は後で得る（著者に見える名前）→ 2026-11-28 了承 | 左のとおり。公開する変数は `--book-*`（`theme-contract-spec.md` §5.1）。1.1.0 は RubyGems に出していない。ただし、原稿の HTML の style 属性に 1.x の名前を書いた本（22 章の例の形）は、別名では効かない（部品は新しい名前を読む）。`vs upgrade` で原稿の style 属性も置き換えるか、`transforms` で読み替えるかは SM-3 で決めて記録する |
| 5 | `.split`・`.keep`・`.spot-*`・`vs-color`・`vs-text-theme`・`mark` を契約 HTML の保証するクラス（`theme-contract-spec.md` §2.5）に足す | 決めて進め、了承は後で得る | 足す（`inline-color-mark-spec.md` §8.3 の指示のとおり） |
| 6 | 基準の番号。取り込みの後の基準を r5 にし、S9 の後を r6、S10 の後を r7、S11b の後を r8 にずらす | 決めて記録する（著者に見えない） | 左のとおり。`v2-migration-plan.md` §2.1・§3.2 と `picture-book-spec.md` の r5（§0 の表・S9-7 の行・§9.4）を直す |
| 7 | 手で写す先のファイル名（`literalize_spot_balloons.rb`・`literalize_mark_colors.rb`・`parts/spot.css` を分けるか） | 決めて記録する | §3 のとおり |
| 8 | 用語集のふりがな（#175 の `Index::Furigana` と読みの辞書）と、S8c の `vs furigana`（`furigana-spec.md`）の関係 | 決めて記録する | 取り込みでは #175 をそのまま受ける。S8c の最初に、読みの辞書を `vs furigana` でも使えるかを `furigana-spec.md` に書く |

---

## 6. 確かめ方

### 6.1 回ごと

§2.2 のとおり。

### 6.2 SM-10 の後（全体）

1. `rake test`・`rake test:standard`・`rake test:layout` が緑。
2. `scaffolds/novel/` の本で `vs lint`・`vs build`（§3.5 の小説の lint・§4.2 の縦書きの見出し）。
3. **master の 0d99b248 と `v2` の比べ。** master を別の作業ツリーで取り出し、B1 を組む。取り込んだ `v2` で組んだ B1 と比べ、PDF の画素の差が `v2-migration-plan.md` §5.4 の「2.0 で見た目が変わる箇所」の表の行（前書きの章リードなど）と §4.3 の見出しだけであることを確かめる。Kindle は中間生成物の計算値を比べ、§3.3 で値の書き方を変えた箇所（spot・囲みの枠・色）が master と同じ値であることを確かめる。手で写したものが写し損ないなく働くことを、この比べで見る。
4. `scripts/v1_rehearsal.rb` の 1.x の側を master の 0d99b248 にして通す（手を入れていない雛形の本に 2.0 の `vs upgrade` を掛け、1.x で組んだものと全ページを比べる）。
5. `gem build` の大きさ（§3.6）。
6. `rake test:release` の 7 段。

### 6.3 基準 r5

6.2 が済んだら r5 を作る（B1〜B5・N1・B1 の二度組み・画面）。`VERSIONS.md` の「r4 から変わったもの」に、SM-3〜SM-10 の「変わる」の回の中身と §4.3 の見出しを書く。r4 との差は、全部この一覧で説明がつくことを確かめる。

---

## 7. 仕様書の書き換え（SM-7 で行う）

`inline-color-mark-spec.md` §8.3 の指示による。

- `v2-migration-plan.md` §6.3: 11/17 の「文字の色を変えるインライン記法は、1.1.0 を出さず、S8-2 で `v2` に作って 2.0 で出す」の箇条を、「文字の色・コメントの `[!]` の色・蛍光ペンの記法は 1.1.0 で master に作った（2026-11-26 ユーザー決定で 11/17 の決定を改めた）。master は `v2` の `inline_span_transformer.rb` の形を写して作り、取り込みでは `v2` の版を土台に master で足した分を写した」の趣旨へ。「`v2` の変更を master へ戻さない」はコミットの流れの決まりとして残す。§5 の 2 の答えもここに書く。
- `novel-vertical-spec.md` §5.1・`v2-architecture-spec.md` §7.1: 「`{…}` はクラスだけ」を「クラスと `color=`・`background=`」へ。`==…==` を D 型の記法として足す。
- `theme-contract-spec.md` §2.5: §5 の 5 のクラスを足す。
- `base/vertical.css`: 縦書きの蛍光ペンを字の左半分にする `linear-gradient` の向きの上書き（`inline-color-mark-spec.md` §8.2）。N1 に蛍光ペンの例は無いので、確かめの本は scratchpad で作る。

---

## 8. 実装記録

### 8.0 回をまたぐ決まり（実装中に分かったこと）

- **root の `images/` は追跡していない**（master の `.git/info/exclude` の `/images/`。作業ツリーごとの手元の写し）。master が雛形の画像（`lib/project_scaffold/images/`）を足しても、`v2` の root の `images/` には入らない。そのまま `copy_to_scaffold.rb` を走らせると、マージで入った雛形の画像が消える（SM-3 で spot の 2 枚が消え、22 章が「No Image」で組まれた）。**マージの後、`copy_to_scaffold.rb` の前に、その回で master が変えた雛形の画像を root の `images/` へ写す。** 該当するのは SM-3 の 2 枚（`22-extensions/spot-*.webp`）と SM-6 の `23-figures/haruka.webp` だけ（`git diff --name-only d273911d 915bcaa4 -- lib/project_scaffold/images`）。
- 後ろで `rake test` を走らせている間は git の操作をしない（テストが走らせる git と `index.lock` でぶつかった）。
- Kindle の比べは `scripts/kindle_box_probe.rb`（master と `v2` の `kindle-record/` の、囲み・包み・ラベル・吹き出しの計算値だけを比べる）。master と `v2` は Kindle の作りがもともと違い、`kindle_record_diff.rb` の全体の比べは差が多すぎて写し損ないが見えないため。写すものが増えたら、道具の `XPATH` と `PROPERTIES` に足す（SM-7 の `mark` など）。

### 8.1 SM-1（2026-11-28・`61fba7c9`）

衝突 2 か所（`svg_cover.rb`・`upgrade.rb`）。`v2` の `:remove`（テーマのファイル）と master の整理（#149・辞書のファイル）は対象が重ならない。`rake test` 4624 件緑。

### 8.2 SM-2（2026-11-28）

衝突なし。`rake test` 4635 件緑。

### 8.3 SM-3（2026-11-28）

- spot の CSS は `parts/spot.css` に分けた（`parts/layout.css` に入れると 432 行で 400 行の目安を超える）。`EntryWriter::BODY_PARTS` の `parts/side-by-side.css` の後（1.x の `layout-utils.css` と同じ位置）。h2・`.section-topic` の `clear` は `parts/heading.css`、`.output::after` は `parts/box.css`。Kindle の規則は `targets/kindle.css` の `parts/spot.css` の節に、色を `var()` のまま書いた（`LiteralResolver` が本の色・付録の色に解く）。
- master の `BookSettingsCss` の吹き出しの Kindle 用の規則（`spot_balloon_selector`・`SPOT_BALLOON_MIX`）とそのテストは入れなかった（`book_settings_css.rb` とテストは `v2` の版のまま）。
- 変数は `--book-spot-balloon-border`・`--book-spot-balloon-bg`（`tokens.css`・`pages/appendix.css`）。`LegacyTokens::MAP` に 1.x の名前を足し、`tokens-legacy.css` を書き出し直した。
- **仕様に無かったので決めたこと: 原稿の style 属性の読み替え。** 22 章の例は `<div class="spot-right" style="--spot-balloon-border: #c9a24a">` と要素の上で 1.x の名前に値を入れる。`:root` の別名は要素の上の値を受け取れない（`var()` は別名を定義した `:root` で解かれる）。前処理に `rename_legacy_style_tokens!`（端末の枠をフェンスにした後・コードは退避）を足し、`Css::LegacyTokens.rename_style_attributes` で style 属性の中の 1.x の名前を新しい名前へ読み替える。著者の原稿は書き換えない。`css-layer-restructure-spec.md` §7.2 の表に 1 行足した。
- `css_layer_test.rb` の `ALLOWED_INVERSIONS` に 2 行（spot と横並べを同じ箱に付ける形・spot を `.text-*` の中に置く形）。どちらも実際の原稿では組み合わせない。後者は PDF だけ `.text-*` が勝つ（1.x と EPUB は吹き出しが行頭）。
- 契約 HTML の表（`HtmlContract`・`theme-contract-spec.md` §2）の並べ方に `spot-right`・`spot-left`。
- 22 章・46 章の 1.x の変数の名前は、`v2-migration-plan.md` §4.5 の 5 として S11b へ送った。
- 確かめ: 22 章の PDF を master（`e390f680`）と `v2` で組み、28 ページとも画素が一致。`rake test` 4644 件緑。Kindle は SM-4 の後に SM-3 と合わせて比べる。

### 8.4 SM-4（2026-11-28）

- 囲みの中の段落の字下げ（`30240ce9`）: `parts/box.css` の `.tip p`・`.note p`・`.notice p` の `text-indent: 0` を外した。寄せた囲みの段落（`parts/layout.css`）も 5 種とも 1 字下げ。
- `.text-img` の列幅・`.img-text3`・`.text3-img` の上下の余白（#160）→ `parts/layout.css`。
- 表の中のコード（#161）: `parts/table.css` は自動でマージされたが、master の `body:not(.vs-epub) table code.vs-one-line` は `v2` の決まり（PDF だけの規則は部品に対象を絞らずに置き、EPUB の値は `targets/epub.css` で戻す。`css-layer-restructure-spec.md` の S3-2 の記録）に合わせて書き直した。`targets/epub.css` に `white-space: pre-wrap` と `wbr { display: inline }`。後処理は `post_process.rb` の段の表に `fit_table_codes` を足した（`mark_inline_image_blocks` の後・`<wbr>` を足す段の前。master と同じ位置）。印 `vs-one-line`・`vs-break-anywhere` は契約 HTML の保証（CSS が選ぶ）。
- Kindle の囲みの枠（`536e78e4`）: `frame_admonition_for_kindle!` を `Transforms::Kindle::DecorateAdmonitions#frame!` へ写した（二重の注入の判定も直下だけを見る形に）。CSS は `targets/kindle.css` の `parts/box.css` の節へ。枠の色は `v2` の変数のまま（master の `#888` と book-settings.css の焼き込みは、LiteralResolver が代わる）。`vs-adm-head`・`vs-adm-body` を契約 HTML の `:target` に足した。
- 吹き出しの Kindle の色（`literalize_spot_balloon_colors_for_kindle!`）→ 新しい段 `Transforms::Kindle::LiteralizeSpotBalloons`（`ComposePictures` の後。master と同じ位置）。値は囲みと祖先の style 属性の変数と、本の `:root`（`tokens.css`・`book-settings.css`・`custom.css`）で `LiteralResolver.literal_value` に解く。解いた値が色の形でなければ書かずに 🟡（LiteralResolver は `calc(1px)` も `1px` に解くため、形を見る）。
- **仕様に無かったので決めたこと: 要素ごとの変数から外す変数。** `Css::Bundle#kindle_scope` は、HTML の style 属性で定義された変数を「要素ごとに値が違う」として解かず、それを読む宣言を束の全部のページで落とす。CSS の束は変換の段より前に作られる（`epub_flow.rb`）ので、22 章の例が 1 つあるだけで、章のページの全部の吹き出しが Kindle で色を失う。`Css::Bundle::LITERALIZED_IN_HTML` に吹き出しの 2 つの変数を置き、要素ごとの変数から外した。宣言は本の色に解け、style 属性で変えた吹き出しには変換の段が書き込む style が勝つ。SM-7 の蛍光ペン（`--_mark-color`）も同じ形になる。
- `lint.rb`（#159）: master は `trim_long_vowel_dictionaries!` を `trim_dictionaries!`（長音の辞書と `--fix` の `fix: false` の項目）に替えた。`v2` の `drop_ruleset_dictionaries!`（小説の組が外す辞書）は残し、その後に `trim_dictionaries!` を呼ぶ。
- master のテスト 3 件が `EpubBuilder` と 1.x の CSS を読んでいたので、確かめる中身は変えずに `v2` の写した先（変換の段・`targets/kindle.css`・`--book-spot-balloon-*`）を読むように直した。`output_target_test.rb` の Kindle の段の数を 27 → 28。
- 確かめ（SM-3 の Kindle を含む）: 本書の全体を master（`82ddeea3`）と `v2` で組んだ（PDF・EPUB・Kindle・変換の記録）。PDF は 286 ページのうち違うのが 2 ページで、どちらも取り込みの前からある `v2` の差（p4 は前書きの章リード（§5.4）で r4 の B1 と画素が一致、p217 は `v2` で直した 46 章の変数の表）。Kindle は作りの違い（S3-4 など）で全体の差が大きいので、写したものに絞って比べた。囲み 5 種・端末・表示例・包み・中身の箱・ラベル・吹き出しの 807 要素の計算値（線・色・余白・改ページ・字下げ・幅）が master と全部一致。22 章の金色の吹き出しは、Kindle 用の EPUB に master と同じ `border-color: #c9a24a; background: #fefbf9;` で書き込まれた。`rake test` 緑。

### 8.5 SM-5（2026-11-28）

原稿だけ（14・20・41・51・90・95 章を詰める直し）。衝突なし。`copy_to_scaffold.rb` で差は出なかった。`rake test` 4659 件緑。紙面の比べは SM-10 の後の全体の比べに含める（原稿の差は master と同じ字面なので、master と `v2` の PDF の比べでは差にならない）。

### 8.6 SM-6（2026-11-28）

- 囲みの分割（#162）: コラムを `break-inside: avoid` の組から外し（`parts/box.css`）、分割する囲みの太字の題の規則も `parts/box.css` に置いた。著者が選ぶ `.split`・`.keep` は `utilities/pagebreak.css`（utilities 層）に置いた。1.x は `chapter-common.css` の中で囲みの既定より後ろに書いて勝たせていたが、`v2` では層の順で勝つ。master のテスト（`CssBoxBreakTest`）は、ファイルの中の順の代わりに層の順と読み込みの表を確かめる形に直した。`split`・`keep` を契約 HTML の保証に足した。
- 表の見出しの `box-sizing: content-box`（#164）は `parts/table.css` へ。master の同じ所の Kindle の規則（`td` の余白・`thead tr` の地）は、`v2` では `targets/kindle.css` に既にある。
- 前処理の段（#163・#167）: `validate_image_flips!`・`escape_keycap_backticks!` を STEPS に足した。**`escape_keycap_backticks!` は SM-3 で足した `rename_legacy_style_tokens!` より前に置く。** 読み替えの段はコードを退避してから読むので、キーの 〘`〙 が残っていると、バッククォートの対を取り違える。
- 雛形の画像: master が足した `23-figures/haruka.webp`（反転の例）を root の `images/` へ写してから `copy_to_scaffold.rb`（§8.0）。
- Vivliostyle CLI 11.6.0 の `package.json` は `v2` が先に上げていたので差は無かった。
- 確かめ: `rake test` 4684 件緑。本書の全体を master（`38db555e`）と `v2` で組み、PDF は 283 ページのうち違うのが SM-4 と同じ 2 ページ（取り込みの前からある p4・p217）だけ。コラムの分割・画像の反転（23 章）・表の見出しは master と画素で一致。Kindle の囲みと吹き出しの 804 要素の計算値も master と一致。

### 8.7 SM-7（2026-11-29）

- 衝突 17 ファイル。`inline_span_transformer.rb` とテストは master の版を受けた（master は v2 の版を写して足したので、v2 の傍点・縦中横・索引語の入れ子を含む）。説明の 1.x のファイル名だけを直した。master のテスト 1 件が前処理の `run` の本体を読んでいたので、v2 の `STEPS` の並びを読む形に直した（確かめる中身は同じ）。
- `container_class_check.rb` は master の版を受け、v2 の `css_paths`（選ばれたテーマの CSS も読む）は衝突の外で残った。`index_markup.rb` は master の `INLINE_ATTRIBUTE_AHEAD`（`{color=`・`{background=` も見る）に置き換え、v2 の古い定義を消した。テストは両方の主張を残した。`markdown_preprocessor.rb` は v2 の `STEPS` と小説の投稿サイトの段を残し、`normalize_html_block_boundaries!` の `</span>` の直し（master）は自動で入った。`upgrade.rb` は `require` の両方を残した。
- `BookSettingsCss` とそのテストは v2 の版のまま（§3.3）。master の `kindle_inline_color_rules`・`MARK_*` とその 6 件のテストは入れなかった。
- CSS: 文字の色と蛍光ペンは `parts/inline.css`。Kindle の規則は `targets/kindle.css` の `parts/inline.css` の節に、master と同じ選択子（`span.red`・`mark.red`）で、色を `var()`・`color-mix()` のまま書いた。蛍光ペンの style 属性の色は `Transforms::Kindle::LiteralizeMarkColors`（`LiteralizeSpotBalloons` の後。Kindle の段は 28 → 29）。`kindle_box_probe.rb` に `mark` と色の字を足した。
- **計画と変えたこと: `--_mark-color` を `Css::Bundle::LITERALIZED_IN_HTML` に足さなかった**（§8.4 の見込み）。この変数は CSS の `mark` と色のクラスの上で定義するので、LiteralResolver は style 属性に関わらず要素ごとの変数として扱い、それを読む宣言（線形のグラデーション）は Kindle でいつも落ちる。Kindle の塗りは値で書いた規則だけで決まり、足しても変わらない。落ちる宣言は `css_layer_test.rb` の `ALLOWED_KINDLE_DROPS` に理由つきで 1 行足した。
- 縦書きの蛍光ペン（§7）: `base/vertical.css` でなく `parts/vertical.css` に置いた（base 層は parts 層の `mark` に負ける）。横組みの箱の中の mark は横書きの向きに戻す。`scaffolds/novel/` の写しに例を足して組み、縦の行は字の左半分、コラムの中は字の下半分が塗られ、`==12日==` の 12 は塗りの中で縦中横になることを見た。
- 仕様書の書き換え（§7）: `v2-migration-plan.md` §6.3（1.x の基準を公開の後の保守に当てる・色の記法の 11/17 の決定を改めた）・`novel-vertical-spec.md` の S8-2 の決めたことの 2・`v2-architecture-spec.md` §7.1・`theme-contract-spec.md` §2.4・§2.5。契約 HTML（`HtmlContract`）に `vs-color`・`vs-text-theme` と色の 13 個を足した（§5 の 5。`split`・`keep`・`spot-*` は SM-3・SM-6 で足し済み）。`inline-color-mark-spec.md` は §12.1 に取り込みの記録を足して `docs/archives/` へ送った。
- 雛形の画像の変更は無かった。
- 確かめ: `rake test` 4701 件緑（SM-6 から +17 は、master から来たテストの定義の差と一致）。本書の全体を master（`b2f904f6`）と v2 で組み、PDF は 287 ページのうち違うのが SM-4 からある 2 ページ（p4 の前書きの章リード・p220 の 46 章の表。22 章が 3 ページ増えて p217 からずれた）だけ。22 章の色と蛍光ペンの例は master と画素で一致。Kindle の囲み・吹き出し・蛍光ペン・色の字の 839 要素の計算値も master と全部一致（SM-6 の 804 から蛍光ペンと色の字の 35 が増えた）。ビルドの 🔴・🟡 は両方とも 0。

### 8.8 SM-8（2026-11-29）

- 衝突 11 ファイル（消したファイル 3・中身 8）。`.spot-center`（#168）は `parts/spot.css` に、Kindle の規則（左右の `auto`・`clear`・吹き出しの字の中央寄せ）は `targets/kindle.css` の `parts/spot.css` の節に写した。master の Kindle の規則は `:is()` の規則を KFX が捨てるので `clear` を自前で持つ。v2 は LiteralResolver が `:is()` を開くので要らないが、値を master と同じに保つため残した。`Transforms::Kindle::LiteralizeSpotBalloons` と `HtmlContract`（`spot-center`）・`theme-contract-spec.md` §2.4 の表にも足した。`BookSettingsCss` とそのテストは v2 の版のまま（§3.3）。
- `css_layer_test.rb` の `ALLOWED_INVERSIONS` の spot の 2 行（SM-3）を `.spot-center` にも広げた（理由は同じ）。
- `container_class_check.rb`（#169）は master の選択子の読み方に、v2 の `css_paths`（選ばれたテーマの CSS も読む）を合わせた。テストは両方を残した。
- **計画と変えたこと: 索引・用語集の custom.css の link（#174）は入れなかった。** v2 の索引と用語集のページは入口の CSS（`EntryWriter`）を 1 つ読み、入口がどのページでも custom.css を層の外の最後に読む。master のテストは、ページが入口の CSS だけを読み、入口の最後の `@import` が custom.css であることを確かめる形に直した。
- `lint.rb`（#170・§3.5）: master の `own_rule_args`（`--rulesdir` で同梱の規則を読む）を受けた。`disabled_rules` は v2 では規則の組の切る規則を含むので、小説の組では読み込まない。上流の規則は実行時の textlintrc から、どの組でも外す。v2 のテスト 2 件（組が切る規則・小説の組）は、`spellcheck-tech-word` を `false` にする形から、外して `own_rule_args` が決める形に直した。master のテストに小説の組の場合を足した。`textlint_rules/package.json`（`{"type":"commonjs"}`）はマージで入った。
- 用語集の 2 段（#173）とふりがなの `ruby-align`（#175）は、自動で `pages/glossary.css` に入った。Kindle は 1 段のまま（master と同じく `@media print` の中）。
- 原稿: 33 章の「`stylesheets/glossary.css` で調整でき」を `v2-migration-plan.md` §4.5 の 6 として S11b へ送った。
- 比べの道具 `kindle_box_probe.rb` に、小さな挿絵の箱（`.spot-*`）・中央の絵の吹き出しと、`margin-left`・`margin-right`・`text-align`・`clear`・`float` を足した。
- 雛形の画像の変更は無かった。
- 確かめ: `rake test` 4730 件緑（SM-7 から +29 は、master から来たテストの定義の差と一致）。本書の全体を master（`83ad2319`）と v2 で組み、PDF は 284 ページ（用語集が 2 段になり 3 ページ減）のうち違うのが既知の 2 ページ（p4 の前書きの章リード・p221 の 46 章の表）だけ。用語集と 22 章の中央の絵は master と画素で一致。Kindle の 847 要素の計算値も master と全部一致（中央の絵は左右の余白が等しく、吹き出しの字は中央）。ビルドの 🔴・🟡 は両方とも 0。`vs lint` は、本書の全章で両方とも指摘 0、綴りの誤りを書いた試しの章で両方とも同じ指摘（同梱の `spellcheck-tech-word` が働き、`ruby.wasm` は指摘しない）。`scaffolds/novel/` の写しの `vs lint` で `spellcheck-tech-word` の指摘は 0。

### 8.9 SM-9（2026-11-29）

- 衝突は `lint/notation_guard.rb` とそのテストの 2 ファイル（消したファイルへの変更 4 つを除く）。修正の経路で、master のデータ展開の行（#180）の退避と、v2 の投稿サイトの記法の退避を両方残した（データ展開の行を先に退避する）。テストも両方を残した。
- 見出しの折り返し（#185）は §4.2 の形にした。`base/elements.css` の `word-break: keep-all` を `normal` と `auto-phrase` の 2 段に替えた。`themes/standard/image-header.css` の `word-break` の打ち消し 2 か所を外した（どちらも見出しの中の span で、見出しから受け継ぐ）。`themes/standard/simple-header.css` の章題と節題には `min-inline-size: 0` だけを足した。master の `simple-header.css`・`preface.css` の打ち消しは写していない（v2 では 1.x のファイルを消してある）。
- 雛形の画像の変更は無かった。
- 確かめ: `rake test` 4746 件緑（SM-8 から +16 は、master から来たテストの定義の差と一致）。本書の全体を master（`97728000`）と v2 で組み、PDF は 284 ページのうち違うのが既知の 2 ページ（p4・p221）だけ。本書には、版面の幅を超える h3〜h6 と、`keep-all` のもとで空白の位置で割れていた見出しが無く、見出しの割れ方は master と同じだった。Kindle の 847 要素の計算値も master と一致。Kindle の中間生成物の見出し（925 要素）には、master と v2 のどちらも `word-break` の計算値が無く（KFX が受け取らない）、Kindle の見出しは変わらない。クリーン EPUB の CSS から `keep-all` が無くなった。ビルドの 🔴・🟡 は両方とも 0。
- §4.3 の B1〜B5・N1 の見出しの比べ（相手は master の `0d99b248`）と縦書きの章題・節題（§4.2 の最後）は、SM-10 の後の §6.2 の全体の比べで行う。変わった見出しはそのとき `v2-migration-plan.md` §5.4 に 1 行足す。

### 8.10 SM-10（2026-11-29）

- 衝突なし（`upgrade.rb`・`upgrade_commands_test.rb`・`改善案.md` は自動でマージされた）。
- `upgrade.rb`: master の book.yml の説明コメントの直し（#187）は、v2 の 1.x からの移行（S11a）と同じ「著者データの整理」の段に並び、整理の計画（`TidyPlan`）を作る箇所は 1 つだけだった。`BookCommentFixer` の直す 3 つの文言は、v2 の雛形の book.yml でも直した後の文言（`stylesheets/images/ の独自画像も指定可` など）なので、そのまま当てはまる。
- 巻ごとの章扉と節絵（#186）: B4 の写し（r4 の `src/ai_web_starter` に作業ツリーの `stylesheets/`・`themes/` を重ねたもの）の上巻に `theme: { frontispiece: ajisai, ornament: { image: ajisai }, color: red }` を書いて v2 で組んだ。上巻の `book-settings.css` の `--book-frontispiece-image`・`--book-ornament-image` が `ajisai` になり、紙面の章扉と節の飾りも紫陽花になった（r4 は桜）。巻に書けない `color` は `vs preflight upper` が 🟡 で知らせ、紙面の色は本の色のまま。v2 のテーマの組み込みの機能（`theme-contract-spec.md` §3.4）は、巻を重ねた後の設定を読むので、手を入れずに効いた。
- `#188`（`orphan_file_check.rb`）は v2 で変えていないファイルで、衝突しなかった。
- 雛形の画像の変更は無かった。
- 確かめ: `rake test` 4750 件緑（SM-9 から +4 は、master から来たテストの定義の差と一致）。本書の比べは §6.2 で行う。

### 8.11 SM-11（2026-11-29）

- SM-10 の後、§6.2 の確かめの途中で master に #189〜#191 が加わった。r5 の前に SM-11 として取り込むよう、ユーザーが決めた（2026-11-29）。§2.1 の表に行を足した。
- 衝突は v2 で消した `chapter-common.css`（本と雛形）だけ。master の直しは mermaid の図の説明のコメントで、v2 の同じ説明（`parts/figure.css`）を直した。`mermaid_transformer.rb`（#190）・`cross_reference_processor.rb`（#191）・同梱の辞書（#189）は自動でマージされた。
- 雛形の画像の変更は無かった。
- 確かめ: `rake test` 4752 件緑（SM-10 から +2 は、master から来たテストの定義の差と一致）。本書の全体を master（`03d2f68c`）と v2 で組み、PDF は 284 ページのうち違うのが既知の 2 ページ（p4・p221）だけ。Kindle の 847 要素の計算値も master と一致。ビルドの 🔴・🟡 は両方とも 0。SM-10 の時点の v2 と比べると 7 ページが変わり、どれも #191 の分（21 章に足された段落で p47〜p49 の行が送られ、p62・p134・p147・p148 の参照の字から `<wbr>` の跡が消えた）。本書の mermaid の図はもとから寸法が viewBox と同じで、紙面は変わらない。

### 8.12 §6.2 の全体の確かめ（2026-11-29）

B1〜B5 の比べと移行の予行は SM-10 の後（master `0d99b248`）に行い、SM-11 の後に B1 の比べと `test:release` の 7 段を行い直した。

1. **テスト**: SM-11 の後に `rake test:release` の 7 段を 1 段ずつ（Ruby 4.0.10）。`test`・`test:standard` 4752 件、`test:layout` 7 件、`test:targets` 19 件、`test:notation` 7 件、`test:manual` 14 件、`test:package` 4 件。すべて緑。
   - **`test:layout` が `v2` のコードを試していなかったのを直した（`549bf511`）。** 判型のテストは PATH の `vs`（入っている gem）で組んでいた。1.x の開発では入っている gem が作業ツリーを `rake reinstall` したものなので同じだったが、`v2` は `rake reinstall` しない（`v2-migration-plan.md` §6.1）ので、1.x の gem（1.1.0）が `v2` の作業ツリーの本を組んでいた（扉絵を `stylesheets/images/bundled/` で探して 🟡 が出ていた）。ほかの実ビルドの段と同じく作業ツリーのソースで組む形（`VsBuilder.repo_vs_command`）にした。S8-7 の記録（`novel-vertical-spec.md` の `test:release` の 7 段）の `test:layout` の 7 件も、1.x の gem での結果だったことになる。直した後の 7 件は緑で、扉絵の 🟡 も出ない。
   - 1 回目の `test:layout` は 1 件が SIGTERM で止まり、`test:package` はセッションの終わりで止まった。どちらもコードの不具合ではない。SM-11 の後に `test:sweep` で前の残りを片づけてから、7 段を流し直した。
2. **N1**: `scaffolds/novel/` を組み、SM の直前の `v2`（`5e00968d`）で組んだものと 30 ページすべて画素が一致した。縦書きの章題・節題も、見出しの折り返し（§4）で変わらない。r4 の N1 とは 11 ページが違うが、どれも SM の前の `0d81a3fc`（引用の線と Twemoji のクレジットを外した直し。r4 の後）の分である。`vs lint` は SM-8 で確かめた（§8.8）。
3. **master との比べ**（master `0d99b248`）: ビルドの 🔴・🟡 はどの本も両方 0（B4 は 🔴 0）。
   - B1: PDF 284 ページのうち p4（前書きの章リード）・p221（`v2` で直した 46 章の変数の表）だけ。Kindle の 847 要素の計算値は全部一致。SM-11 の後（master `03d2f68c`）も同じ（§8.11）。
   - B2（simple の見出し）: p4 と、46 章の表の p217・p218。
   - B3（B5 判・改ページ）: p4〜p7（前書きの章リードで前書きの中の行が送られる。r4 の記録の通り）と、46 章の表の p342・p343。
   - B4（分冊の上巻。master の側は master の `stylesheets/` を、`v2` の側は作業ツリーの `stylesheets/`・`themes/` を重ねた）: p4（章リード）・p7〜p9（前書きの囲み。S2-4）・p310（奥付のクレジットの行）。
   - B5（プラグインを切った PDF）: B1 と同じ 2 ページ。
   - どの差も `v2-migration-plan.md` §5.4 の表の行と、`v2` で直した 46 章の表で説明がつく。**見出しの割れ方は 5 冊とも master と同じ**で、§4.3 の「変わった見出し」は無かった。基準の本には版面の幅を超える見出しも、`keep-all` のもとで空白の位置で割れていた見出しも無い。2.0 で長い h3〜h6 の組み方が変わること自体は、`v2-migration-plan.md` §5.4 に 1 行足した。
4. **移行の予行**: 1.0.0 のタグの `vs new` で作った雛形の本（`scripts/v1_samples.rb` の plain）を、`scripts/v1_rehearsal.rb --v1-upgrade` で比べた。1.x の側は master `0d99b248` を `git archive` で取り出した木（入っている 1.1.0 の gem は master の先頭で `0d99b248` より新しかったので、台本に `--v1-dir` を足した。`549bf511`）。432 ページのうち違うのは p4〜p7 だけで、前書きの章リードが `lead_size` の大きさになった分（§5.4 の表の行）。移行と両方の組みの 🔴 は 0。
5. **gem の大きさ**: 56.0 MB（r4 の時点は 57.2 MB）。`index/data/`（読みの辞書・ライセンス）と `lint/textlint_rules/` が gem に入ることを、gem の `metadata` の一覧で確かめた。
6. 1 に含めた。

### 8.13 SM-12（2026-12-03）

- 技術書典の出品（12/3）の後、1.1.0 の公開（`579aa0cc`）までの 55 コミットを、SM-12〜SM-17 の 6 回に分けて取り込むことにした（ユーザーの指示）。§0・§2.1 の表に行を足した。
- 衝突は `PLANNED.md`（両方の項目を残した）・`post_process.rb`（v2 の段の表のまま）と、v2 で消した `layout-utils.css`（本と雛形）・`epub_builder.rb`。
- 狭い列の URL（#192）: 規則は `parts/layout.css` の最後に置いた（並べ方の部品の後ろ。横並べ・表の横の本文の列も同じ規則に並べる）。後処理の `mark_url_links!` は段の表の `split_kbd_combinations` の後（master と同じ位置）。`a.vs-url` を契約 HTML の保証に足した（`HtmlContract`・`theme-contract-spec.md` §2.4 の「行内」の行）。
- EXIF の向き（#194）: `derived_image.rb`・`common.rb`・`resize.rb` は自動でマージされた。master が `epub_builder.rb` の 4 か所に足した `-auto-orient` は、v2 の `epub/workspace.rb`（運ぶ画像の縮小）・`epub/images.rb`（WebP と Kindle の変換）・`transforms/kindle/compose_pictures.rb`（並べた絵の合成）へ写した。
- 雛形の画像の変更は無かった。
- 確かめ: `rake test` 4757 件緑（SM-11 から +5 は、master から来たテストの定義の差と一致）。本書の全体を master（`04345149`）と v2 で組み、PDF は 284 ページのうち違うのが既知の 2 ページ（p4・p221）だけ。SM-11 の v2 と比べても、違うのはビルドの日付（p88）だけ。本書は `a.vs-url` が 22 本あるが、どれも全幅の本文の中で、狭い列には無い。Kindle の 847 要素の計算値も master と一致。ビルドの 🔴・🟡 は両方とも 0。

### 8.14 SM-13（2026-12-03）

- 衝突は `lint.rb`・`lint/notation_guard.rb`・`lint/prose_checker.rb`・`lint_commands_test.rb` の 4 ファイル。`notation_guard.rb` の `strip_notation` は、v2 の `web_novel:`（投稿サイトの記法の読み替え）と master の `keep_sources:`（スペルチェックだけが出典の中を見る）の両方を受ける形にした。`prose_checker.rb` は、master の「文体の規則は出典の囲みを見ない」（`prose`）と、v2 の小説の規則を両方残した。
- **仕様に無かったので決めたこと: 規則の組が切ったときの `no-mix-dearu-desumasu`。** master の #196 は、上流の `no-mix-dearu-desumasu` を切り、包んだ同梱の規則を `--rulesdir` で読み込む。読み込むかどうかは `.textlintrc.yml` のプリセットと `lint.disabled_rules` を見る。v2 の規則の組 minimal と novel はプリセット `preset-ja-technical-writing` ごと切るが、`--rulesdir` の規則は設定の外で読まれるので、そのままでは同梱の規則だけが働き続ける（§3.5 の `spellcheck-tech-word` と同じ形）。`no_mix_setting` で、切る規則にプリセットの名前があれば読み込まないようにした。master のテストに、組が minimal と novel のときの 2 件を足した。
- 雛形の画像の変更は無かった。
- 確かめ: `rake test` 4771 件緑（SM-12 から +14 は、master から来たテストの定義の差と一致）。本書の全体を master（`ae3d704e`）と v2 で組み、PDF は 284 ページのうち違うのが既知の 2 ページ（p4・p221）だけ。Kindle の 847 要素の計算値も master と一致。ビルドの 🔴・🟡 は両方とも 0。`vs lint` は、本書の全章で両方とも指摘 0。文体の混ざり・カギかっこの中の文・数のあとの「日目」・「命令を実行」・顔文字・出典の囲みを書いた試しの章では、master と v2 の指摘が同じだった（`no-mix-dearu-desumasu` が地の文の混ざりを 1 件指摘し、カギかっこの中と出典は指摘しない）。v2 の写しの組を minimal・novel にすると、`no-mix-dearu-desumasu` の指摘は出なかった。

### 8.15 SM-14（2026-12-03）

- 衝突は v2 で消した `components.css`（本と雛形）だけ。書籍カードの直し（#199・#200）を `parts/book-card.css` へ写した。書名と書誌の `text-align: start`、カードの前の要素の `break-after: avoid`（`:not(.book-card):has(+ .book-card)`）、段落のすぐ後ろのカードの上の 3mm。master の「詳細度を上げると custom.css の .book-title より強くなる」の説明は写さなかった（v2 の custom.css は層の外で、詳細度によらず勝つ）。
- `css_layer_test.rb` の `ALLOWED_KINDLE_DROPS` に 1 行足した。Kindle 用の CSS は `:has()` の規則を落とす（KFX が解さない。§8.7 と同じ扱い）ので、カードの前の改ページを避ける規則は Kindle に届かない。Kindle は読む人の画面で組むので、カードの前で改ページしてもよい。
- 雛形の画像の変更は無かった。
- 確かめ: `rake test` 4771 件緑（master から来たテストは無い）。本書の全体を master（`340cc697`）と v2 で組み、PDF は 284 ページのうち違うのが既知の 2 ページ（p4・p221）だけ。SM-11 の v2 と比べると、p250（付録 E の書籍カード。2 行に折れた書名の 1 行目の字間が詰まった）・p141（SM-13 で入った 31 章の原稿の直し）・p88（ビルドの日付）の 3 ページが変わった。Kindle の 847 要素の計算値も master と一致。ビルドの 🔴・🟡 は両方とも 0。

### 8.16 SM-15（2026-12-03）

- 衝突は `lint/notation_guard.rb`（master の行の中の数式の代わりの字 `MATH_STAND_IN` と v2 の投稿サイトの記法の説明）・`lint/prose_checker.rb`（v2 の `web_novel:`・`vertical:` の引数と、master の複数行の HTML コメントを見ない読み込み）・`upgrade.rb`・`notation_guard_test.rb`（両方のテストを残した）。
- `upgrade.rb`: 計画の表示で、master の「同じファイルに整理と名前の書き換えが重なれば両方の行を見せる」（catalog.yml の古い `--volume` の説明・#202）を、v2 の 1.x からの移行の行（`retire_details`）にも同じ形で広げた。
- 雛形の `catalog.yml` の【巻ごとに章扉・節絵を変える】（#203）は自動で入った。v2 も巻に `color` を書けず（§8.10）、画像の置き場の説明も v2 の book.yml と同じなので、文はそのまま当てはまる。
- 廃止したオプションの案内（#202・`startup.rb`）は自動で入った。master のテスト（`help_behavior_test.rb`）が v2 の `vs` の解析の前で通ることで確かめた。
- 雛形の画像の変更は無かった。
- 確かめ: `rake test` 4787 件緑（SM-14 から +16 は、master から来たテストの定義の差と一致）。本書の全体を master（`71b7c734`）と v2 で組み、PDF は 284 ページのうち違うのが既知の 2 ページ（p4・p221）だけ。SM-14 の v2 とは全ページ一致。Kindle の 847 要素の計算値も master と一致。ビルドの 🔴・🟡 は両方とも 0。`vs lint` は、本書の全章で両方とも指摘 0。「付き従って」・時期の「初めに」・「手当たり次第に」・「予想どおりである」・角度の「1度」・行の中の数式・複数行の HTML コメントを書いた試しの章で、master と v2 の指摘が同じだった。

### 8.17 SM-16（2026-12-04）

- 衝突は `create.rb` だけ（奥付の、値のある項目だけを並べる `info_list`（#221）と、v2 の `role="doc-colophon"` の包み。両方残した）。本扉の CSS（#216・#217）は、Git が v2 で `stylesheets/titlepage.css` を `pages/titlepage.css` へ移したものと読み、自動で当てた。副題の字の大きさの下限は、1.x の `--base-font-size` を v2 の `--book-font-size` に直した（`tokens-legacy.css` の別名に頼らない）。`TitlepageSubtitle`（新規）・`Common::AUTHOR_MARK`（#215）・`svg_cover.rb` は自動で入った。
- 契約 HTML の表の扉の部品に `subtitle--two-lines`・`subtitle-line` を足した（`HtmlContract`。`html_contract_test` が CSS の選ぶクラスとして見つけた）。
- **仕様に無かったので決めたこと: 縦書きの扉の副題の行の長さ。** master の `TitlepageSubtitle#subtitle_width_mm` は、二行に分けるかを用紙の幅からのどと小口の余白を引いた長さで決める。縦書きの本（v2 の小説）は行が天から地へ進み、CSS の `cqi` も扉の行の向き（高さ）を指すので、用紙の高さから天と地の余白を引いた長さで決めるようにした。横組みの幅で測ると、縦の一行に収まる副題まで二行に分けてしまう。テストを 1 件足した。
- 雛形の画像の変更は無かった。
- 確かめ: `rake test` 4800 件緑（SM-15 から +13 は、master から来たテストの 12 件と縦書きの 1 件）。本書の全体を master（`f5dacaa6`）と v2 で組み、PDF は 284 ページのうち違うのが既知の 2 ページ（p4・p221）だけ。SM-15 の v2 と比べると p2（本扉の著者が「名前 [著]」の並びになった）だけが変わった。長い副題（`--set book.subtitle=…`）を書いた写しを master と v2 で組むと、二行に分けた本扉も含めて画素が一致した（違うのは既知の 2 ページ）。`scaffolds/novel/` の写しに長い副題を書くと二行（一行目を天、二行目を地に寄せる）、一行に収まる副題は天から地までの一行に組まれた。Kindle の 847 要素の計算値も master と一致。ビルドの 🔴・🟡 は両方とも 0。

### 8.18 SM-17（2026-12-04）

- 衝突は v2 で消した `chapter-common.css`・`components.css`・`preface.css`（本と雛形）だけ。`table.css` の #223 は、Git が v2 の `parts/table.css` へ自動で当てた。`vs open` の巻の id（`317fd91b`・`pdf.rb`）・用語集の印の WORD JOINER（#224・`Common::GLOSSARY_GLUE`）・括弧の中の参照の印付け（#226・`cross_reference_processor.rb`）・原稿の加筆と詰め・book.yml の `project.version: "1.1.0"`・release の記録は自動で入った。
- 手で写したもの: `.small`・`.references` の行送りを字と同じ 0.88 倍に（#225）→ `parts/box.css`（変数は v2 の `--book-line-height`。master の Kindle 用の `margin-block: 1lh` の併記は要らない。Kindle の行送りは端末の既定）。括弧の中の参照のページ番号を括弧で包まない（#226）→ `parts/reference.css`。`in-parens` を契約 HTML の保証に足した（`HtmlContract`・`theme-contract-spec.md` §2.4 の「参照」の行）。
- 前書き・後書きの図の配置（#222）: master は前書き・後書きが `chapter-common.css` を読まないため、配置の規則を `preface.css` に写した。v2 の前書き・後書きは本文と同じ部品（`parts/figure.css`）を読むので、寄せた図はもとから本文の章と同じ位置に置かれる。ただし、v2 のテーマの `themes/standard/preface.css` には、1.x の前書きに合わせて幅を指定した図の画像を行の中に置く打ち消し（`display: inline`）があり、画像の下に行の空き（約 1.3mm）が残っていた。master は #222 でこの画像もブロックにしたので、打ち消しを外した。前書きに寄せた図 3 枚を書いた写しを master と v2 で組み、前書きの PDF の画素が一致した（違うのは章リードの p1 だけ）。本書の前書きの幅を指定した図 4 枚は横並べの箱の中にあり、もとからブロックで組まれるので、本書の紙面は変わらない。
- `css_layer_test.rb` の `ALLOWED_KINDLE_DROPS` に 2 行（#223 の `h3:has(+ table, + .long-table)`・#225 の行送りの `calc()`）。どちらも master の Kindle でも効かない。
- 用語集の印の WORD JOINER（#224）: master のセッションの知らせのとおり、太字の中の印の字が本文の太字の書体に無いため、Chrome が代わりの書体 `OTS-derived-font` を 1 つ埋め込む。v2 の PDF でも同じで、埋め込んだ書体の並び（41 書体）は master と同じ、Type 3 は両方とも 0。
- 雛形の画像の変更は無かった。
- 確かめ: `rake test` 4808 件緑（SM-16 から +8 は、master から来たテストの定義の差（+9・−1）と一致）。本書の全体を master（`579aa0cc`）と v2 で組み、PDF は 280 ページ（原稿の詰めで 284 から 4 ページ減。出力のファイル名は `vivlio_starter_v1.1.0.pdf`）のうち違うのが既知の 2 ページ（p4 の前書きの章リード・p218 の 46 章の表）だけ。括弧の中の参照と、詰めた章・付録 A は master と画素で一致。Kindle の 847 要素の計算値も master と一致。ビルドの 🔴・🟡 は両方とも 0。

### 8.19 SM-17 の後の全体の確かめ（2026-12-04）

§6.2 と同じ形で、相手を master の `579aa0cc`（v1.1.0）にして行った。

1. **テスト**: `rake test` 4808 件緑（SM-17 の最後の直しの後）。続けて `rake test:release` の残りの 6 段を 1 段ずつ（Ruby 4.0.10）。`test:standard` 4808 件、`test:layout` 7 件、`test:targets` 19 件、`test:notation` 7 件、`test:manual` 14 件、`test:package` 4 件。すべて緑。
2. **master との比べ**（ビルドの 🔴 はどの本も両方 0）:
   - B1: §8.18 のとおり。280 ページのうち p4（前書きの章リード）・p218（46 章の表）だけ。Kindle の 847 要素の計算値は一致。
   - B2（simple の見出し）: p4 と、46 章の表の p216・p217。
   - B3（B5 判・改ページ）: p4〜p7（前書きの章リード）と、46 章の表の p342（§8.12 の p342・p343 から、原稿の詰めで 1 ページになった）。452 ページで両方同じ。
   - B4（分冊の上巻。重ね方は §8.12 と同じ）: p4・p7〜p9・p310。§8.12 と同じ行。
   - B5（プラグインを切った PDF）: B1 と同じ 2 ページ。
   - どの差も `v2-migration-plan.md` §5.4 の表の行と、v2 で直した 46 章の表で説明がつく。
3. **N1**: r4 の N1 と 12 ページが違う。p1 は本扉の著者の並び（#215。「著 宮沢賢治」→「宮沢賢治 著」）。残りの 11 ページ（p2・p9〜p18）は、§8.12 と同じ SM の前の `0d81a3fc` の分。ビルドの 🔴・🟡 は 0。
4. **移行の予行**: 1.0.0 のタグの `vs new` で作った雛形の本（plain。一時置き場の掃除で中身が消えていたので `scripts/v1_samples.rb` で作り直した）を、`scripts/v1_rehearsal.rb --v1-upgrade` で比べた。1.x の側は master `579aa0cc` を `git archive` で取り出した木（`--v1-dir`）。432 ページのうち違うのは p4〜p7 だけで、前書きの章リードの分（§8.12 と同じ）。移行と両方の組みの 🔴 は 0。
5. **gem の大きさ**: 56.0 MB（§8.12 と同じ）。

### 8.20 基準 r5（2026-12-04）

§6.3 の r5 を `a33a41fc` で組んだ（B1〜B5・N1・B1 の二度組み。r4 と同じ作り方）。中身と比べた結果は基準の置き場の `VERSIONS.md` の「r5」に書いた。

- 7 本とも終了コード 0。🔴 は 0、🟡 は B4 の 7 件だけ（r4 と同じ）。Kindle の変換は B1・N1 とも Supported・Success・エラー 0・品質の問題 0。
- 二度組み: PDF（閲覧用 280 ページ・印刷用 278 ページ）・EPUB・Kindle 用 EPUB・Kindle の中間生成物（27,570 要素）とも差 0。
- r4 との差は、master の原稿の加筆と詰めでページが送られた分が大半で、画素の比べではページごとに説明をつけられない。そこで「r5 は master の 1.1.0 と既知の行だけが違う」ことで説明した。B1〜B5 の master との差は §8.19 と同じページだけ、Kindle の 847 要素の計算値は一致。r4 との差の中身（Kindle の中間生成物の `style` の差と EPUB の差）は、どれも SM の各回の変更と `0d81a3fc` で説明がつく。
- 道具の版は Node.js だけが上がった（26.13.1 → 26.14.0）。
- 画面（同日の午後）: B1 の Kindle Previewer 10 枚・Apple Books 10 枚、N1 の PDF 30 ページ・Kindle 21 画面・Apple Books の見開き 13 画面と 1 ページの表示 22 画面。r4 の画面との違いは、どれも上の変更（#224 の WORD JOINER・SM-4 の Kindle の囲みの角・SM-8 の用語集の線・原稿の増えた分のページのずれ・`0d81a3fc` の貼り紙の線）で説明がつく。N1 の Kindle は r4 を撮ったときと窓の大きさが違い、区切りが 17 → 21 画面に変わった。r4 の KPF を同じ窓で撮ると r5 と同じ 21 画面になることで切り分けた。

### 8.21 SM-18（2026-12-06・`183d28e5`）

r5 と S8b の後に、master の 1.1.1 の公開と改善案 #227〜#232（`21c2e923` まで・8 件）を 1 回で取り込んだ（ユーザーの指示）。件数が少なく、v2 の作りに写すものが #232 の 1 つだけなので、回を分けなかった。

- 衝突は 6 か所。`Gemfile.lock`（1.1.1 と v2 の依存 crass の両方）・`math_transformer.rb`（Git がバイナリと読む。master の版に v2 で直したコメントの 1 行を当てた）・`pdf_merger.rb` と `print_pdf_builder.rb`（下の #232）・`pipeline_steps_test.rb`（v2 の `build cover spread` と master の `check font maxp` の両方）・`build_command_test.rb`（master の #230 のテストと補助に、v2 の `copy_standard_theme` を足した。字下げの外れていた v2 の補助もそろえた）。
- **#232 を v2 の製本の白紙へも当てた。** master は奥付前の白紙を作る手続き（`blank_page:`）を `insert_blank_page_before_colophon` に渡す形にし、塗り足しごと組んだ入稿用 PDF ではトンボと仕上がり線を持つ同じ大きさの白紙を使う。v2 の `PdfMerger.pad_for_bookbinding`（S8b-1）も同じ `blank_page:` を受け、同じ白紙を足すようにした。S8b-1 の記録（`cover-spread-spec.md` §8.1 の「気づいたこと」）の不具合はこれで直る。テストを 1 件足した（`print_blank_page_test.rb`）。
- 自動で入ったもの: #227 の `BrokenSubsetCache`・`Build::FontMaxpCheck`（段 `check font maxp`）・数式の作り置きの作り直し、#230・#231（`vs build all`・`ChapterNames.reserved_chapters`・`vs import` の番号）、14 章・24 章と雛形の写し、版 1.1.1。雛形の画像の変更は無く、`copy_to_scaffold.rb` の差分も無かった。
- 確かめ:
  - `rake test` 4,912 件緑。S8b の後の 4,869 件 ＋ master の定義の差（＋43・−1）＋ 足した 1 件と一致。
  - 本書を master（`21c2e923`）と v2 で組み、閲覧用 PDF 280 ページ・入稿用 PDF 278 ページとも、違うのは既知の 2 ページ（前書きの章リード・46 章の表）だけ。ビルドの 🔴 は両方とも 0。
  - 塗り足しごと組む（`full_bleed: true`）中綴じの写しの本（本文 46 ページ）: 製本の白紙 2 枚と奥付前の白紙が、ほかのページと同じ 606.6 × 819.2pt になった（取り込みの前は白紙だけ 515.9 × 728.5pt）。
- 落とし穴: master の木（`git archive`）に master の作業ツリーの `node_modules`（Vivliostyle CLI 11.6.0）を繋いで組むと、v2 の `node_modules`（11.3.3。基準 r1〜r5 と同じ）で組んだ v2 と 243 ページが違った。master の木には `node_modules` を置かず、`build_copy.rb` に v2 のものを使わせる（SM-17 までと同じ）。この後、v2 の `node_modules` も 11.6.0 に上げ、基準 r5.1 を作った（`v2-migration-plan.md` §8.23）。

#### 気づいたこと（直していない）

- **#232 の白紙の仕上がり線（TrimBox）は、本文のページより 0.87pt（0.3mm）下にある。** 本文のページの TrimBox は Vivliostyle が書き、天と地で 0.87pt 違う（下 46.22pt・上 44.48pt）。#232 の白紙は塗り足しとトンボ代から計算するので、天地の中央（45.35pt）に置かれる。大きさは同じで、白紙のページなので刷られる中身は無い。master の作りそのままなので、直すなら master で直して取り込む。
