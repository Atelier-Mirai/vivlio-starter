# Vivliostyle / リフロー EPUB の CSS 落とし穴と実装知見メモ

> 作成日: 2026-07-12
> ステータス: **知見メモ（恒久参照）**
> 対象: PDF（Vivliostyle）とリフロー EPUB（クリーン/Kindle）のレイアウト実装で 2026-07-12 に実測特定した「CSS は正しいのに効かない」型の落とし穴、その原因・修正・切り分け手順。
> 関連: `kindle-css-compatibility-notes.md`（KFX 側の癖はあちらが正典。本メモは **Vivliostyle エンジンと両フレーバ共通基盤**の癖を扱う）, `epub-code-line-numbers-spec.md`, `stylesheets/parts/image-header.css`, `stylesheets/parts/epub-reflow.css`, `lib/vivlio_starter/cli/build/transforms/`, `lib/vivlio_starter/cli/build/heading_image_composer.rb`, `lib/vivlio_starter/cli/masking.rb`

> 2.0 の S2-2（2026-11-14）で `stylesheets/` のファイルを分けた。各論の本文の 1.x のファイル名（`chapter-common.css`・`components.css`・`layout-utils.css`・`base.css`）は当時のまま残し、早見表の修正先は今のファイル名にした。CSS のコメントにあった実測の記録は §2.19〜§2.23 へ移した。

---

## 0. 背景と目的

EPUB/Kindle/PDF の実機確認フィードバック（スクリーンショット 16 枚・§5 の対応表参照）を 1 日で 10 件超修正した過程で、原因が **CSS の書き方ではなくエンジン側・基盤側の癖**にあるケースが繰り返し出た。いずれも「修正 CSS を書く → ビルドしても 1px も変わらない」という迷路になりやすく、切り分けに時間を要した。本メモは症状から原因を即座に引けるよう、判明分を一箇所へ集約する。

各修正のコミット: `442dbf10`（行番号 F 案）→ `9f6a59ae`（keyfont・行番号二重・節絵サイズ）→ `a1388901`（Masking・はみ出し・折返し）→ `7e5ba9e3`（扉背景・扉分割）→ `78659c45`（PDF 節見出し折返し）。

---

## 1. 症状 → 原因 早見表

| 症状 | 真因 | 修正先 | 詳細 |
|---|---|---|---|
| PDF の扉背景が左上へ偏る（サイズは正しい） | Vivliostyle が `background-position` の **calc() 内 var() を宣言ごと破棄** → 初期値 0 0 | parts/image-header.css＋book-settings 生成 | §2.1 |
| 見出しがどう直しても折り返さない | `base.css` の見出し共通 **`word-break: keep-all`** が CJK 文字間の折返しを全面禁止 | parts/image-header.css（節題限定で解除） | §2.2 |
| Kindle でコード行番号が 2 列表示 | **Kindle の body は `vs-epub` と `vs-kindle` を両方持つ** → クリーン用 CSS カウンタが Kindle にも当たる | parts/code.css（`:not(.vs-kindle)`） | §2.3 |
| EPUB で扉絵が幅狭／節絵が後続を覆いページで割れる | **PDF 用 `body.vs-header-image …` の特異度が EPUB リセットに勝つ**（150px グリッド行・inline-size clamp が EPUB にも適用） | parts/epub-reflow.css（`body.vs-epub` 重ね） | §2.4 |
| EPUB で SVG 見出し画像がレイアウト箱からはみ出す | **svg ルートに width/height 属性（intrinsic size）が無い**とリーダーが縦横比を誤る | heading_image_composer.rb | §2.5 |
| 手書き book-card が全ターゲットで崩れる（`**` 生残り） | **Masking がフェンス終端の改行ごと退避** → 閉じ `:::` がプレースホルダと同一行に癒着 → コンテナ変換が閉じを見失う | masking.rb | §2.6 |
| flex 内のテキストが縮まず箱を突き抜ける | flex アイテムの **`min-width: auto`** ＋ inline-flex の**匿名 flex アイテム**は `min-inline-size: 0` を外から与えても縮まない | parts/image-header.css（タイトルをブロック化） | §2.7 |
| 太字を持たない書体を指定すると、リスト番号だけ Type 3 になる | **`font-synthesis-weight` が `::before` / `::after` の生成ボックスへ継承されない**（継承プロパティなのに届かない） | book_settings_css.rb（疑似要素まで明示） | §2.8 |
| 章見出し・本文の一部の語だけが斜体になる（全章ビルドのみ） | **UA 既定の `dfn { font-style: italic }`**。打ち消しを索引ページ専用の index.css に書いており、その要素が現れる本文・目次へ届いていなかった | base/elements.css（全ページが読む） | §2.9 |
| 収まるはずのコードブロックが丸ごと次ページへ送られ、前のページに大きな空き | Prism の既定の **`pre { overflow: auto }`**。スクロールする箱は Vivliostyle がページの途中から分けない（版面より高いときだけ、次のページの頭から分ける） | parts/prism.css（`overflow: visible`） | §2.11 |
| 写真グリッドが、前のページに収まる高さでも次ページへ送られる | **`display: grid` の囲み**を Vivliostyle が途中から置かない（flex なら置く） | parts/layout.css（`.pictures` を flex に） | §2.12 |
| ファイル名付きのコードだけが、版面に収まらないと丸ごと次ページへ送られる | ファイル名付きのコードは **`<figure>` に包まれ、図版用の `figure { break-inside: avoid }`** が掛かる | parts/code.css（コードの figure は `break-inside: auto`） | §2.13 |
| 二段組（`.text-2dan`）の箇条書きが左の段にだけ入り、右の段が空く | **`.text-2dan > * { break-inside: avoid }` がリスト全体に掛かり**、リストが段をまたげない | parts/layout.css（リストは auto・`li` を avoid） | §2.14 |
| 囲み（`.output` など）が、入る空きがあるのに次の見出しや段落ごと次ページへ送られる | **囲みの最後の子の `break-after: avoid` が囲みの外へ伝わる**（表示例の中の見本の見出し） | parts/box.css（`.output` の中の見出しは `auto`） | §2.15 |
| flex の中の画像が中央にそろわず、間が `gap` より広く空く | **全体の `figure` の規則の `margin-inline-end: auto`** が行の余りを吸う（コンテナ側の `margin: 0` より特異度が高い） | parts/layout.css（`.pictures` の figure の余白を打ち消す） | §2.16 |
| 長さが同じはずの `calc(32em)` に書き換えただけで、両端揃えの字の位置がわずかにずれる（改行は同じ） | **`calc()` の中の `em`** が素の `em` と別の経路で解かれ、箱の幅が約 1/16 px 違う | book_settings_css.rb（必要なときだけリテラルを書き出す） | §2.18 |
| 索引の段の最後が大きく空く | **段より高い塊に `break-inside: avoid`** を掛け、塊が丸ごと次の段・次のページへ送られた | pages/index.css（節は流し込み、見出しだけ `break-after: avoid`） | §2.19 |
| 表のキャプションだけがページ末尾に残る | Vivliostyle は**段落を後ろの表と一緒に送らない**（見出しは送る） | parts/table.css（キャプションに `break-after: avoid`） | §2.20・§2.21 |
| 脚注が参照の次のページに出る・脚注の番号が二重に並ぶ | **`float: footnote` の錨は脚注の要素を置いた位置**／`::footnote-call`・`::footnote-marker` が自動で付く | parts/footnote.css（参照の直後の span を錨に・自動の番号を消す） | §2.22 |
| EPUBCheck が RSC-020 で落ちる・CSS の背景の SVG が壊れる | **`data:` の SVG の生の `<` と空白** | parts/list.css（パーセント符号化） | §2.23 |

---

## 2. 各論

### 2.1 `background-position` の calc()+var() は Vivliostyle が宣言ごと破棄する

- **症状**: `@page :nth(1)` の扉背景が左上（0 0）へ偏る。`background-size` は `calc()`+`var()` でも正しく効くため「サイズだけ正しく位置だけ壊れる」紛らわしい見た目になる（`pdf_chapter5.png`）。
- **実測**: `calc(50% + var(--x))` ＝落ちる／`calc(50% + 2mm)`（リテラル）＝効く／`center center` ＝効く。
- **修正の型**: 静的 CSS（image-header.css）には **var 不使用の既定値**（`center center`）を書き、可変値（綴じオフセット）は **book-settings.css 生成時にリテラルの `@page` 上書きとして焼き込む**（`BookSettingsCss.frontispiece_position_rule`）。`@page { size }` が var 不可でリテラル生成している前例と同型。

### 2.2 `base.css` の見出し共通 `word-break: keep-all` が CJK 折返しを全面禁止する

- **症状**: 長い節見出しが飾り帯と版面を突き抜ける（`pdf_section3-2.png`）。`white-space`・flex の縮小・幅上限をすべて正しく直しても**折り返されない**。
- **原因**: `base.css` の `h1..h6 { word-break: keep-all }`。keep-all は「単語を分割しない」ではなく **CJK 文字間の行分割機会も全部消す**。日本語見出しは実質折返し不能になる。
- **教訓**: 最小再現（素の Chromium／Vivliostyle 単体）に base.css を含め忘れると、「単体では折れるのにビルドでは折れない」という偽のエンジン差に見える。**折返し系の不具合ではまず `word-break` / `line-break` / `white-space` の継承を疑う**。
- **修正**: 折り返したい要素に限定して `word-break: normal` を戻す（`.section-topic h2 .section-title`）。`text-wrap: balance`（base.css 由来）は継承で生き、2 行時の行長が自動で揃う副産物がある。

### 2.3 EPUB の body は `vs-epub` と `vs-kindle` が同居する

- **症状**: Kindle でコード行番号が二重表示（`kindle_code.png`）。クリーン EPUB 用の CSS カウンタ（`body.vs-epub … ::before`）と Kindle 用の実テキスト注入が両方描かれる。
- **原因**: `vs-epub` は**両フレーバ共通の基底マーカー**で、Kindle の body にも付く（`mark_body_for_epub!` → `mark_body_for_kindle!` の追い掛け）。「vs-epub ＝クリーン限定」ではない。
- **修正の型**: クリーン限定にしたい規則は `body.vs-epub:not(.vs-kindle)` で書く。`:not()` を解さない KFX では規則ごと落ちるだけなので安全（Kindle 側は実体注入が担う）。

### 2.4 PDF 用 `body.vs-header-image …` は特異度で EPUB リセットに勝つ

- **症状**: クリーン EPUB で h1 扉絵が異常に幅狭（`epub_h1.png`）、節絵が 150px 固定グリッド行からはみ出して後続を覆い、ページ跨ぎで上下に割れる（`epub_h2_a/b.png`）、`h2::before` の背景飾りが合成 SVG と二重描画。
- **原因**: components.css の EPUB リセット（`h1.vs-image-heading-epub` 等）は特異度 (0,1,1) 程度で、PDF 用の `body.vs-header-image h1`（0,1,2）や `body.vs-header-image .section-topic h2`（0,2,2）に**負ける**。import 順では解決しない（特異度が先に効く）。
- **修正の型**: EPUB 上書きには **`body.vs-epub` を重ねて特異度を確保**する（`body.vs-epub .section-topic h2.vs-image-heading-epub` 等）。PDF には `vs-epub` が付かないため不発で無害。

### 2.5 合成 SVG を `<img>` で使うなら svg ルートに intrinsic size 必須

- **症状**: viewBox しか持たない SVG を `<img width:100%>` で置くと、一部リーダーがレイアウト箱と描画サイズを取り違え、はみ出し・ページ割れを誘発。
- **修正**: `svg_wrapper` が常に `width`/`height` 属性（=viewBox と同値）を出す。viewBox の `min-y` 指定で原画座標のまま帯を切り出せる（扉絵の上下分割 `FRONTISPIECE_SPLIT`）。

### 2.6 Masking のコード退避はフェンス終端の改行をプレースホルダの外に残す（修正済み）

- **症状**: `:::{.output}`（中身が ```フェンス）の**直後にある** `:::{.book-card}` が変換されず、`**タイトル**` が生のまま全ターゲットに出る（`epub_bookcard.png` / `kindle_bookcard.png`）。QueryStream 展開由来のカードは正常、という非対称も特徴。
- **原因**: 旧 `Masking.replace_fenced_blocks` がフェンス終端行の改行ごと退避し、退避中テキストで後続行が `__VS_CODE_SPAN__13__:::` のように**同一行へ癒着**。行頭 `:::` を前提とするコンテナ変換が `.output` の閉じを見失い、次の `:::` 行（= book-card の閉じ）までを中身として飲み込んで素通しした。
- **現在の保証**: 改行はプレースホルダの外に残る（往復同一性は不変）。**行頭アンカーの処理を退避中テキストに書くときはこの前提に依存してよい**（`masking_test.rb` の回帰テストで固定）。

### 2.7 flex のテキストは既定では縮まない（`min-width: auto`）

- **症状**: flex コンテナ内の長いテキストが折り返されず箱を突き抜ける。
- **原因**: flex アイテムの既定 `min-width: auto` は内容の最小幅より縮ませない。さらに **inline-flex の中のテキストは匿名 flex アイテム**になり、外から `min-inline-size: 0` を与える対象が存在しない。
- **修正の型**: テキストを折り返したい flex 子は `display: block` に戻して通常の行組へ＋`min-inline-size: 0`。箱側にも幅上限（`inline-size/max-inline-size: 100%` + `border-box`）を明示する（無上限だと箱自体が max-content 幅で版面を超える）。

---

### 2.8 `font-synthesis-weight` は疑似要素の生成ボックスへ継承されない

- **症状**: 太字を持たない書体（Google Fonts の日本語 55 書体中 31）を指定すると、本文は無事なのに**リスト番号だけ Type 3 フォント**になる。入稿用 PDF で不可。
- **原因**: `font-synthesis-weight` は継承プロパティなので `body` に一度書けば足りるはずだが、**Vivliostyle では `::before` / `::after` の生成ボックスに届かない**。`.outline-list ol > li::before` は `content: counters(…)` を `font-weight: 700` で描くため、そこだけ faux-bold が合成される。
- **切り分け**: Type 3 フォントの `ToUnicode` を読むと描かれた文字が分かる。数字＋ピリオドならリスト番号・カウンタ系を疑う。
  ```ruby
  page.objects.deref(font[:ToUnicode]).unfiltered_data   # <B8> <002E> のような対応表
  ```
- **修正の型**: 継承に頼らず疑似要素まで明示する。
  ```css
  body, body *, body *::before, body *::after { font-synthesis-weight: none; }
  ```
- 生成 SVG（showcase / mermaid）は**独立文書なので本文の指定がそもそも届かない**。SVG 自身の `<style>` にも同じ規則を出すこと（`type3-font-embedding-notes.md` §5.2）。

### 2.9 UA 既定スタイルの打ち消しは「要素が現れるページ」の CSS に置く

- **症状**: 章扉「執筆**ワークフロー**とクイックスタート」の一語だけが斜体で細く組まれる。前書きの `EPUB` `CSS` `トンボ`、著者紹介の `HTML` `Ruby` も同様。**単章ビルドでは正常で、全章ビルドでのみ再現**する（`vs build 11` と `vs build` で見た目が違う、という報告の形になる）。
- **原因**: 索引語の初出は `IndexMatchScanner` が `<dfn>` で包む。`dfn` はブラウザ既定（UA スタイルシート）で `font-style: italic` を持つ要素で、打ち消しの `dfn.index-term { font-style: normal }` は書いてあったが、置き場が**索引ページ専用の `index.css`** だった。索引ページに `<dfn>` は出ないので、規則は一度も当たっていない。全章ビルドだけで出るのは、`<dfn>` を付ける Step 4（索引スキャン）が単章ビルドでは走らないため。
- **一般化**: 打ち消しの置き場を要素の**出自**（索引機能だから index.css）で決めると、要素が**現れる**範囲とズレる。UA 既定の打ち消しは「その要素が出うるすべてのページが読む CSS」＝ **`base.css`** に置く。本プロジェクトの @import グラフでは chapter / appendix / preface / glossary / index / toc / part-title / colophon / legalpage が `base.css` を直接読み、`postface.css` は `preface.css` 経由で読む——つまり base.css だけが全ページに届く。`chapter-common.css` は章と付録にしか届かないので、本文専用の見た目でなければここではない。
- **和文特有の実害**: 和文書体に斜体の字面は無いので、`italic` は合成斜体になる。§2.8・`type3-font-embedding-notes.md` が潰してきた疑似太字と**同じ Type 3 混入経路**であり、見た目の問題では済まない。
- **切り分け**: 「打ち消し CSS は書いてあるのに効かない」ときは、値や特異度（§2.4）を疑う前に **そのファイルを当該ページが読んでいるか**を @import グラフで確かめる。読んでいなければ特異度も継承も関係ない。
- **修正**: `base.css` に `dfn { font-style: inherit; font-weight: inherit; }`。索引語は本文に埋まる透明なアンカーなので、地の文と同じ姿で組まれる必要がある。

### 2.10 `<pre>` を `pre-wrap` にしても、中の `<code>` が `white-space: pre` だと折り返さない

- **症状**: `:::{.output}` の中の長い行が、枠の右端で**黙って切り落とされる**（31 章の lint の出力例で、行末の「…になりま」の「す」が紙面から消えた）。PDF の本文テキストにも残らないので、読者は欠けたことにすら気づけない。
- **原因**: `prism.css`（上流のハイライト用 CSS）は `pre[class*="language-"]` だけでなく、**中の `code[class*="language-"]` にも `white-space: pre` と `word-wrap: normal`** を指定する。`code.css` は `pre` 側を `pre-wrap` に直していたが、`white-space` は子が自分で宣言していれば継承されないので、`<code>` は折り返さないまま。はみ出した分は `pre` の `overflow: auto` で切れる。行番号付きのコードブロックは `figure` と行ブロック（`.vs-code-line`）で組まれるのでこの経路を通らず、**出力例の枠の中の素の `<pre><code>` だけ**が引っかかっていた。
- **切り分け**: 「`pre` に `pre-wrap` を当てたのに折り返さない」ときは、**折り返しを止めているのが子要素ではないか**を見る。`--no-clean` でビルドすると `.cache/vs/build/pdf/*.html` が残るので、実際の入れ子（`<div class="output"><pre class="language-text"><code class="language-text">`）を確かめてから、その各段に効いている宣言を追う。
- **修正**: `chapter-common.css` で `.output pre[class*="language-"]` に `white-space: pre-wrap; overflow-wrap: anywhere; overflow: visible;`、`> code` に `white-space: inherit; overflow-wrap: inherit;`（特異度 (0,2,2) で prism の (0,1,1) に勝つ）。`.terminal`・`.diagram` は導入時から `pre-wrap` だったので、`.output` だけが付け忘れていた形。`pre-wrap` は連続空白を保ち、はみ出すときだけ折り返すので、収まっている行の桁揃えは変わらない（44 章のビルド時間の表で確認）。

### 2.11 `overflow: auto` の `<pre>` は、ページの途中から分割されない

- **症状**: 版面に収まらない長さのコードブロックが、前のページに十分な空きがあっても丸ごと次のページへ送られ、前のページの下に 2 割から 7 割の空きが残る（23 章の SVG の雛形）。次のページの頭からは普通に分かれて続くので、「分割できない」のではなく「途中から始めない」。
- **原因**: Prism の上流 CSS が `pre[class*="language-"] { overflow: auto }` を指定している。スクロールする箱を、Vivliostyle は残りの高さに入らなければ送る。行ブロック（`.vs-code-line`）や `position: relative` は無関係だった（どちらも外して試し、変わらなかった）。
- **切り分け**: 試験用の `.md` を `vs build t.md` で組み、埋め草の段落の後に 45 行のコードを置く。素の `<pre>`（クラスなし）は 2 ページ目の途中から分かれ、`language-*` の付いた `<pre>` は 3 ページ目の頭から始まった。差はクラスに付く CSS だけ。
- **修正**: `prism.css` で `overflow: visible`。長い行は `code.css` の `pre-wrap` で折り返すので、横にははみ出さない。行ごとに別のブロックなので段落の `orphans`・`widows` は効かず、`.vs-code-line:first-child` と `:nth-last-child(2)` に `break-after: avoid` を付けて、ページの端に 1 行だけ残らないようにした。本書は 331 → 329 ページ。
- **短いコードは分けない（2026-11-03）**: 6 行以下のコードは、最後の行を除く全行に `break-after: avoid` を付けて丸ごと同じページに組む（「最初の行が最後から 6 行以内」＝ `:first-child:nth-last-child(-n+6)` で選ぶ）。7 行以上は上の規則のとおり、両側に 2 行以上残る位置で分かれる。表も同じ（table.css。見出しの行・本体の 1 行目・最後から 2 行目の後で改ページしない。本体 6 行以下は分けない）。
- **上限の決め方**: 全章を上限 3・4・5・6・8・10 行で組み比べた。3〜6 行はページ数（316）も 8 行以上空いたページ（54）も同じで、6 行にすると 3〜5 行で 4/2 に分かれていた 6 行のコード 2 件が分かれなくなる。8 行以上は 317 ページ・56 ページに増える（短い表やコードが丸ごと送られた空き）。集計は、行番号の数字（高さ約 10.7pt）が前のページの最後と次のページの最初で連続しているかで、分かれたコードを数えた。

### 2.12 `display: grid` の囲みは、収まる高さでも次のページへ送られる

- **症状**: `:::{.pictures}`（写真 3 枚）がページの 4 割ほどの高さなのに、7 割空いたページに置かれず次のページへ送られた。
- **原因**: Vivliostyle が grid の囲みを途中から置かない。画像の `height: 100%` を `auto` にしても変わらず、`display: flex` にすると置かれた。
- **修正**: `.pictures` を `display: flex; flex-wrap: wrap` にし、`> figure { flex: 1 1 12em }` で `repeat(auto-fit, minmax(12em, 1fr))` と同じ見え方にした。`.img-text` などほかの grid の囲みは小さく、送られても空きが小さいので変えていない。大きな grid の囲みを足すときは、同じことが起きないか紙面で確かめる。

### 2.13 ファイル名付きのコードは、図版と同じく分割されない

- **症状**: 付録F の 39 行のコード（`brownian_motion.rb`）が、前のページに 7 割の空きを残して次のページへ送られた。ファイル名のないコードは途中から分かれる。
- **原因**: ` ```ruby:file.rb ` は `<figure class="language-ruby">` に `<figcaption>` と `<pre>` を入れた形になる。layout-utils.css の図版のための `figure { break-inside: avoid }` がそのまま掛かっていた。
- **修正**: code.css の `figure[class^="language-"]` に `break-inside: auto` を足し（特異度で勝つ）、`> figcaption` に `break-after: avoid` を足して、ファイル名だけがページの下に残らないようにした。

### 2.14 段組の中の要素を分けない規則は、リスト全体を 1 つの段に閉じ込める

- **症状**: `:::{.text-2dan}` の中の年表（箇条書き 13 項目）が左の段にだけ入り、右の段が空いた。
- **原因**: `.text-2dan > * { break-inside: avoid }` は段落や図を段の途中で分けないための規則だが、リストは `<ul>` 1 つなので、リスト全体が分けられなくなる。
- **修正**: `.text-2dan > :is(ul, ol) { break-inside: auto }` と `.text-2dan li { break-inside: avoid }` にし、分けない単位を項目にした。子要素に「分けない」を掛けるときは、子がリストや表のように中身を持つ要素でないかを確かめる。

### 2.15 囲みの最後の子の `break-after: avoid` は、囲みの外へ伝わる

- **症状**: 22 章の `.text-right` の表示例（左右に並べた囲み）が、前のページに十分な空きがあるのに、次の節とともに次のページへ送られ、前のページの下に約 17 行の空きが残った。
- **原因**: 表示例の最後に見本の見出し（`#### 右寄せの見出し {.text-right}`）があり、本の見出しの `h2〜h6 { break-after: avoid }` が掛かっていた。最後の子の `break-after` は親の終わりへ伝わる（CSS Fragmentation）ので、囲みの後ろでも改ページできなくなり、囲み・次の見出し・段落が一かたまりになった。右側を見出しの無いコードに替えると送られなかった。
- **修正**: chapter-common.css で `.output :is(h2, h3, h4, h5, h6) { break-after: auto }`。表示例の中の見出しは見本なので、本の見出しの改ページ規則は要らない。1 行だけのコードの `break-after` が `pre` の外へ伝わった件（prism.css の `:not(:last-child)`）と同じ構図で、**囲みが送られたら、空きの量より先に、囲みの最後の子に付いた `break-*` を疑う**。
- **関連**: `.side-by-side { break-before: avoid }` は前置きの段落と例を離さないためのものだが、直前が書き方の見本のコード（10 行）だと見本ごと送られ、13 行の空きが残った。`p + .side-by-side` に限った。

### 2.16 flex の中の `figure` は、全体の規則の `margin-inline-end: auto` で行の余りを吸う

- **症状**: 写真グリッド（`.pictures`）の画像を伸ばさない組み方にしたところ、`justify-content: center` も `gap` も効かず、画像の間が指定より広く空き、行が左に寄った。
- **原因**: chapter-common.css の `figure:not(.align-center):not(.align-right) { margin-inline-end: auto }`（図版を左寄せにする規則）が、コンテナ側の `.pictures figure { margin: 0 }` より特異度が高く、勝っていた。flex アイテムの auto の余白は、`justify-content` より先に行の余りを全部受け取る。伸ばす組み方（`flex-grow: 1`）では余りが無いので表に出なかった。Vivliostyle 固有ではなく、Chrome でも同じ（`chrome-headless-shell --dump-dom` で各 figure の寸法を測って特定した）。
- **修正**: layout-utils.css で `.pictures > figure:not(.align-center):not(.align-right) { margin-inline: 0 }`。**flex や grid の中に `figure` を置いて余白が合わないときは、全体の `figure` の規則が付ける auto の余白を疑う。**

### 2.17 「、「」のように約物が続く段落では `text-wrap: pretty` が効かない

- **症状**: base.css の `text-wrap: pretty` で段落の最終行が「す。」の 2 字だけにならないようにしたが、25 章の 1 段落で「す。」が残った（2026-11-04）。
- **切り分け**: 同じ文字列の段落を `text-wrap: wrap` と `pretty` で並べ、前に置く字数を 1 字ずつ変えて「wrap では『す。』が残る長さ」を作り、pretty が直すかを数えた。和文だけ・インラインコード・太字・リンク・半角英字・`@`・ハイフンを入れても pretty は効いた（「ます。」以上にする）。**「、「」を含む段落だけ 3 例中 3 例とも効かず**、同じ段落に `text-spacing: none` を付けると 6 例中 6 例とも効いた。「。「」の段落では効いた。
- **原因**: Vivliostyle の text-spacing（`text-spacing: auto` の約物の詰め・trim-adjacent）。約物を `<viv-ts-open class="viv-ts-trim">` などの要素で包んで間を詰める処理と、Chromium の pretty の行分割が両立していない。内部の経路までは追っていない。
- **対処**: 未対応。text-spacing を切るのは和文の組版を崩すので採らない。目立つ段落は文を書き換えて避ける（25 章は節を書き直して解消）。**pretty が効かない段落を見つけたら、まず「、「」「、（」など約物の連続を探す。**

### 2.18 `calc()` の中の `em` は、素の `em` と同じ長さにならない

- **症状**: 字間（`letter_spacing`）を節リードの幅に足すため、chapter-common.css の `.section-lead { inline-size: 32em }` を `calc(32em + 32 * var(--letter-spacing))` に変えた。字間 `0em` なら数式の上では `32em` のままなので紙面は変わらないはずが、全章ビルドの画素の比較で 55 ページが違った（2026-11-06）。違いは節リードの字の縁の数画素で、改行の位置は同じだった。
- **切り分け**: 1 章を書き方だけ変えて組み、節リードの 1 行目の位置を `pdftotext -bbox` で読んだ。

  | 書き方 | 1 行目の左端（pt） | 素の `32em` と |
  | :--- | :---: | :---: |
  | `32em` | 134.4492 | — |
  | `448px`（10.5pt＝14px なので同じ長さ） | 134.4492 | 同じ |
  | `calc(448px)` | 134.4492 | 同じ |
  | `calc(32em)` | 134.4727 | 違う |
  | `calc(32em + 0em)` | 134.4727 | 違う |
  | `calc(32em + 32 * var(--letter-spacing))` | 134.4727 | 違う |

  `var()` を外しても、`calc()` で包んでも中が `px` なら変わらない。違うのは **`calc()` の中に `em` があるときだけ**。左端は 0.0234pt（CSS の 1/32 px）右へ動いた。節リードは `margin-inline: auto` で中央に置くので、箱が約 1/16 px 狭くなり、左右が半分ずつ寄ったことになる。両端揃えの行は余りの空きを字の間に配り直すので、箱の幅がわずかに変わると行の中の字が少しずつ動き、字の縁のにじみの色が変わる。
- **原因（推定）**: 長さを解く経路の違い。Vivliostyle はスタイルシートを自分で読んでカスケードを計算してから Chromium に組ませる。素の `em` は Vivliostyle が px の数値に直し（`448px` と同じ結果になる）、`em` を含む `calc()` は Chromium が要素の文字サイズで解く。Chromium は長さを 1/64 px 単位で持つので、pt から px への換算と丸めの差が出る、という見立て。Vivliostyle のソースは確かめていない。
- **対処**: CSS には素の `32em` を残し、字間を広げたときだけ BookSettingsCss が book-settings.css にリテラルの幅を書き出す（`section_lead_width_rule`。`0.05em` なら `body .section-lead { inline-size: 33.6em; }`）。字間 `0em` では何も出さないので、変更前と全ページの画素が一致した。**既定の紙面を変えたくない既存の宣言に、数式の上で等しいからといって `calc()` や `var()` を足さない。** 必要な場合だけリテラルを書き出す（§3 のリテラル焼き込みと同じ考え方）。確かめるときは、変更前と後を全ページの画素で比べる（§4 の 3）。
- **字の大きさの倍率も同じ（2026-11-17・`theme-contract-spec.md` §11.10）。** 章リードの `font-size: larger` を、公開する変数の値 `1.2em`（`var()` 経由）に替えると、章扉と付録の扉の章リードの 1 行で字の位置がずれた（B1 で 9 ページ）。1 章だけのビルドで比べると、`larger`・`var()` の中の `larger`・`120%` は前と画素が同じで、`1.2em` だけが違った。**字の大きさの倍率は百分率で書く**（`BookSettingsCss.format_percent`・`Theme::Values` の型 `ratio`）。

### 2.19 段より高い塊に `break-inside: avoid` を掛けると、塊が丸ごと押し出される

- **症状**: 索引の五十音の節（`.index-section`）に `break-inside: avoid`（と `avoid-column`）を掛けていたころ、索引 8 ページのうち 4 ページで、最終段の 6 割が空いた。
- **原因**: 1 行ぶんの項目は段の高さを容易に超える。分けられない塊が段に入りきらないと、塊は丸ごと次の段へ送られ、段が尽きれば次のページへ送られる。
- **修正**: 節は流し込み、見出しの孤立だけを `break-after: avoid` で防ぐ（`pages/index.css`）。表のキャプションを包む `div`（`.cross-ref-table`・`.cross-ref-list`）に `break-inside: avoid` を掛けないのも同じ理由（`parts/table.css`）。**中身の高さが版面を超えうる塊には、分けない指定を掛けず、前後の孤立だけを防ぐ。**

### 2.20 Vivliostyle は、見出しを次の内容と一緒に送る（`break-after: avoid` が無くても）

- **実測**（2026-08-10）: 本文の `h2`〜`h6` に `break-after: avoid` を足す前と後で、PDF は変わらなかった。「見出しは収まるが続く 1 行が収まらない」高さを、B5 の判型で埋め草（spacer）を 176〜196mm の 1mm 刻みで変えて探しても、見出しだけがページ末尾に残る組み合わせは無かった。
- **扱い**: 宣言は EPUB と Kindle のために置く（組むのは読み手の側のエンジンなので、同じ保証が無い）。KFX は modern な `break-*` を解さないので `page-break-after` を併記する（`parts/heading.css`）。

### 2.21 Vivliostyle は、段落（`<p>`）を後ろの表と一緒には送らない

- **実測**（2026-08-10）: B5 で「キャプションは収まるが、表の 1 行目は収まらない」高さに組むと、キャプション（`p.table-caption`）だけがページ末尾に残った。見出しと違い（§2.20）、段落は次の内容と結びつけられない。
- **修正**: `.table-caption`・`.code-caption` に `break-after: avoid`（と `page-break-after: avoid`）。Re:VIEW Starter の `caption_needspace` に当たる（`parts/table.css`）。`figcaption` は `figure` の `break-inside: avoid` に含まれるので要らない。

### 2.22 `float: footnote` の錨は、脚注の要素を置いた位置になる

- **症状**: 段落の直後に置いた `aside.page-footnote` を `float: footnote` にすると、段落がページ末尾に掛かったとき、2 つ目以降の脚注が次のページへ送られた（参照は p.83・脚注の本体は p.84）。参照の形式とインラインの形式を入れ替えても、同じ位置の 2 つ目が送られた。
- **原因**: 錨は脚注の要素の位置（段落の末尾）で、参照の位置ではない。
- **修正**: 参照の直後に置いた `span#fnN` を `float: footnote` にする（`parts/footnote.css`・`footnote-same-page-anchoring-spec.md`）。入りきらないときは参照のある行ごと次のページへ送られるので、参照と脚注は必ず同じページに揃う。
- **番号の二重**: Vivliostyle は `float: footnote` の要素に `::footnote-call` と `::footnote-marker` を自動で付ける。本文の参照番号（`<a class="footnote-ref"><sup>N</sup></a>`）と脚注の番号（`::before`）を自前で描くなら、両方を `content: none` にする。消さないと「11」「22」と二重に並ぶ。

### 2.23 `data:` の SVG は、パーセント符号化しないと EPUB で壊れる

- **実測**（2026-08-23）: タスクリストの鉤の背景画像（`data:image/svg+xml,…`）に生の `<` を書くと、EPUBCheck が RSC-020（URL として不正）で落とした。生の空白は途中で詰められ、`viewBox='0 0 16 16'` が `001616` に潰れて SVG が壊れた。
- **修正**: `<`・`>`・空白を `%3C`・`%3E`・`%20` に符号化する。`;utf8` は標準でない（正しくは `;charset=utf-8`）ので書かない（`parts/list.css`）。

---

### 2.24 `break-before` は `var()` で書いても働く（層をまたいでも）

使える書き方の記録（2026-11-17・Vivliostyle cli 11.3.3・core 2.45.1。`v2-s6-10-consultation.md` §4.2）。tokens 層の `:root` に既定値、theme 層に `body.x h2 { break-before: var(--book-section-break-before); }`、settings 層の `:root` に値を置いた 1 枚の HTML で、`page`・`auto`・`recto`・`verso` のどれも改ページに使われた（白紙を挟む `recto`・偶数ページの `verso` も）。テーマに改ページを値で書かせず、公開する変数で読ませる形（`theme-contract-spec.md` §3.5）はこれに拠る。クリーン EPUB の Apple Books（WebKit）でも、節見出しの `break-before: var(…)` が `auto`・`page` のどちらでも働いた（S6-9b・`theme-contract-spec.md` §11.14）。

### 2.25 縦書きの流れの中の横組みの箱は、幅を中身に合わせると次のページへ送られない

- **症状**（2026-11-21・Vivliostyle cli 11.3.3。S8-4 の材料の本）: `writing-mode: vertical-rl` の本文の中で、表・コード・囲みを `writing-mode: horizontal-tb` の箱にし、幅を `inline-size: fit-content; max-inline-size: 100%` にすると、ページの残りに入らない箱が次のページへ送られず、紙の左の外へはみ出した。続く段落と数式の図は紙の外へ出て消えた。
- **切り分け**: 最小の文書（段落 9 行の後に横組みの箱 1 つ）で再現した。箱の `display` を `inline-block`・`flow-root`・`table`・`flex`・`grid` に変えても、`break-inside: avoid` を足しても同じ。幅を `98mm` や `100%` に定めると正しく送られた。幅が中身で決まる箱（`fit-content`・`max-inline-size` で縮めた幅・表の自動の幅・`img` の自然な幅で決まる `figure`）だけが誤る。
- **扱い**: 縦書きの本の横組みの箱は、幅を `calc(100% - 2em)`（版面の幅から前後の空きを引いた値）に定める（`parts/vertical.css`）。小さな表や短いコードも版面の幅を 1 つ使うので、ページは増える。挿絵に著者が幅を書いたとき（`{width=50%}` が `style` 属性になる）はその幅に従い、正しく送られる。
- **もう一つの性質**: 横組みの箱は、縦書きの流れでは行の向き（縦）に分けられない。版面の高さを超える箱（長いコード・行の多い表）は下が切れる。
- **見つけ方**: `pdftotext -bbox` で、紙の端から 5pt 以内に掛かる語を数える（ページ数ではなく、はみ出しを直接数える）。

### 2.26 文書の最初のページの名前は `html` の `page` で決まる・`revert-layer` は効かない

- **症状**（2026-12-04・Vivliostyle cli 11.6.0。S7b の小説の写しに `theme-bunko` を当てた本）: `theme-base` が章と目次の `:is(html, body)` に `page: chapter-document`・`page: toc-document` を `theme` 層で書くので、vs の `body.chapter-first { page: body-start }`・`body.toc { page: front }`（`pages` 層）が負け、本文のノンブルが前付けから続いた。
- **切り分け**: 同じ `theme` 層に `body.toc { page: front }` を書き直すと、目次の 2 ページ目からは `@page front` が効いたが、1 ページ目は効かなかった。`html:has(> body.toc) { page: front }` も書くと 1 ページ目も効いた。文書の最初のページの名前は `body` でなく `html` の `page` から決まる。`page: revert-layer`（下の層の値へ戻す）は何も変えなかった。
- **もう一つ**: `@page :nth(1)` に `counter-reset` を書く規則が上の層にあると、vs の `@page body-start:nth(1) { counter-reset: page 0 }` は負ける。`theme-base` の規則は値を `var(--vs-document-first-page-counter-reset,)` で読むので、`@page body-start:nth(1)` にその変数を書いて渡した。
- **扱い**: 取り込みで作る `bridge.css` が、`html` と `body` の両方にページの名前を書き直す（`theme-contract-spec.md` §11.17 の「仕様に無かったので決めたこと」の 2）。
- **見つけ方**: `pdftotext -bbox -f N -l N` で、上の余白の箱の語（ノンブル）の座標と字を拾う。

## 3. 今回確立した実装パターン

| パターン | 実装箇所 | 用途 |
|---|---|---|
| **リテラル焼き込み @page 上書き** | `BookSettingsCss.frontispiece_position_rule` | var/calc を解さない @page 系プロパティへ設定値を渡す（size の前例と同型） |
| **必要なときだけのリテラル書き出し** | `BookSettingsCss.section_lead_width_rule` | 既定では CSS の値を残し、設定が既定から外れたときだけ上書きを出す（既定の紙面を画素単位で保つ・§2.18） |
| **扉絵の上下分割**（`FRONTISPIECE_SPLIT = 0.62`） | `HeadingImageComposer` + `inject_frontispiece_tail!` | EPUB で「見出し → リード文 → 裾飾り」の PDF と同じ読み順を再現。裾は文字なしで全章 1 枚を共用 |
| **節絵の均一サイズ＋2 行折返し**（`ORNAMENT_FONT_RATIO = 0.14` / `ORNAMENT_MAX_LINES = 2`） | `HeadingImageComposer.ornament_layout` | 節題の長短でフォントが暴れない。表示幅は半角 0.55 換算、Latin 語は空白で折る（`split_by_display_width`） |
| **keyfont の選択同梱** | `Epub::Workspace.keyfont_asset?` + `strip_font_faces_except_keyfont` | フォント非埋め込み既定の中で、リーダーに代替が無い 1 書体だけ実体（TTF）＋対の @font-face を運ぶ |
| **Kindle 実体注入 ＋ クリーン CSS カウンタ** | `inject_code_line_numbers_for_kindle!` + `body.vs-epub:not(.vs-kindle)` | 同一 DOM 構造で両フレーバの行番号を排他に出す（§2.3 とセット） |

---

## 4. レイアウト不具合の切り分け手順（推奨ワークフロー）

1. **3 段比較**で層を特定する:
   (a) 素の Chromium（最小 HTML+CSS）→ (b) Vivliostyle 単体（`node_modules/.bin/vivliostyle build 最小.html`・約 10 秒）→ (c) 実ビルド（`vs build <章>`・約 25 秒）。
   - (a)=(b)≠(c) なら**他 CSS の干渉**（特に base.css の継承・特異度）。最小再現に base.css 相当を含めたか確認。
   - (a)≠(b) なら **Vivliostyle エンジンの癖**（§2.1 型）。プロパティを 1 個ずつリテラル化して犯人を特定。
2. **箱の可視化**: 対象要素に `outline: 1px solid red`（レイアウト不変）を一時注入してビルドすると、箱とはみ出しの実態が一目で分かる（`.section-topic h2` の全幅超え max-content 箱はこれで発見）。
3. **紙面の計測**: `pdftoppm -png -r 40 -f N -l N` でページをラスタ化し、修正前後を `magick compare -metric AE` でピクセル比較。「変わったはず」を思い込みで済ませない（リテラル焼き込みの等価性検証は AE=0 で確認した）。
4. **EPUB の中身確認**: `unzip` して XHTML/CSS を直接 grep する。リーダーの見た目より先にマークアップと同梱物を事実確認する。

---

## 5. 報告スクリーンショット対応表（確認用の作業ファイル・リポジトリ非同梱）

実機確認時のスクリーンショット名と症状・修正コミットの対応。画像自体は確認後に削除済みで、
症状の再現・詳細は各コミットメッセージと本メモ §2 を参照する。

| ファイル | 症状 | 修正コミット |
|---|---|---|
| `keyfont.png` | kbd キーキャップが素の等幅に落ちる | 9f6a59ae |
| `kindle_code.png` | Kindle コード行番号の二重表示 | 9f6a59ae |
| `kindle_h2_a/b.png` | 節絵見出しの大きさ不揃い（第 1 報） | 9f6a59ae |
| `kindle_h2_c/d/e.png` | c=極小 / d=過大 / e=ちょうどよい（基準 0.14h の根拠） | a1388901 |
| `epub_h2_a/b.png` | 節絵の後続覆い・ページ跨ぎ割れ・サイズ不揃い | a1388901 |
| `epub_bookcard.png` / `kindle_bookcard.png` | 手書き book-card 崩れ（`kindle_bookcard_physics.png` は正常な QueryStream 側） | a1388901 |
| `epub_h1.png` | h1 扉絵・リード文の幅狭 | a1388901 |
| `epub_chapter5.png` / `pdf_chapter5.png` | EPUB の読み順（リードがページ末尾へ）／PDF 扉背景の左上偏り | 7e5ba9e3 |
| `pdf_section3-2.png` | PDF 長節題の帯突き抜け | 78659c45 |
