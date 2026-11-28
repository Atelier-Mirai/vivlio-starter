# Kindle（KFX）CSS 対応状況と実装知見メモ

> 作成日: 2026-06-21
> ステータス: **知見メモ（恒久参照）**
> 対象: Kindle ターゲット（`target=kindle`）の EPUB→KPF 変換で得られた、Kindle 表示エンジンの CSS/画像対応状況と回避策。
> 関連: `epub-kindle-target-split-spec.md`（ターゲット分離）, `kindle-simple-header-svg-spec.md`（付録見出しの SVG 化・実装したが却下）, `epub-code-line-numbers-spec.md`（コード行番号）, `stylesheets/`（各 `body.vs-kindle` フォールバック）, `lib/vivlio_starter/cli/build/epub_builder.rb`

---

## 0. 背景と目的

Kindle 対応（クリーン EPUB と Kindle 用 KPF のターゲット分離）の実装過程で、**Kindle の表示エンジンが非常に古い CSS サブセットにしか対応していない**ことが繰り返し問題になった。`var()` / `position:absolute` / `::before`・`::after` / CSS Grid / WebP など、EPUB 3.3 で広く使われる機能の多くが解されず、ルールごと破棄されたり画像が参照切れになったりして、レイアウトが素テキストに崩れる。

本メモは、今後 Kindle 向けの CSS・画像処理を編集・拡張する開発者が**同じ落とし穴を踏まないよう**、判明した対応状況・原因・回避策・実装上の知見を一箇所に集約するものである。個々の機能仕様ではなく「Kindle という環境の癖」を記録する位置づけ。

---

## 1. Kindle の表示エンジンと前提

- Kindle の現行レンダリングは **KFX / Enhanced Typesetting**。KDP に EPUB（や本プロジェクトの KPF）をアップロードすると、Amazon 側で KFX へ再変換される。
- 本プロジェクトは中間 EPUB を生成し、**Kindle Previewer 同梱の `kindlepreviewer` CLI** で `.kpf` に変換する（`convert_epub_to_kpf!`）。実機・Previewer での表示が「正」であり、epubcheck が通っても Kindle で崩れることは普通にある。
- **検証は必ず Kindle Previewer／実機で行う。** epubcheck の合格は KFX での正しい表示を保証しない（別レイヤーの検証）。
- **版を読者に揃える。** Previewer 3 と 4 では判定が変わる（§5.5）。3 で KPF になっていた本が 4 では Mobi になるので、古い版で確かめても確かめたことにならない。
- KPF 変換ログのエラー/警告コード（`E####` / `W####`）は `summarize_kpf_logs` が説明文つきで表示する。`W14016`＝`embed:false`（Kindle は固定）による "Cover not specified" 通知は、毎回出る想定内のものなので `KPF_EXPECTED_CODES` で表示も件数もしない。

---

## 2. CSS 対応状況一覧

「Kindle」列は KFX / Enhanced Typesetting での挙動。「クリーン EPUB（Kobo/Apple Books）」では下記はいずれも問題なく解される。**下表は Kindle Previewer 4.0.1 で測り直したもの**（2026-09-23・測り方は §2.1）。3 から変わった行には印を付けた。

| CSS 機能 | Kindle(KFX) | 症状 | 本プロジェクトの回避策 |
|:---|:---:|:---|:---|
| `:is()` セレクタ | ❌ | **ルールごと丸ごと破棄**される | `body.vs-kindle` 用は明示セレクタへ展開（`a::before, b::before, …`） |
| `var()`（カスタムプロパティ） | ❌ | 値が解決されず無効化 | `body.vs-kindle` フォールバックは**具体値**で記述 |
| `calc()` / `clamp()` | ❌ | 無効化。**`calc()` は前処理が計算するが、描画側が捨てる**（§2.1） | 具体値で記述 |
| `color-mix()` | ❌ | 宣言ごと消える | `ThemeColor.mix_with_white` で事前計算 |
| `display: grid` / `display: flex` | ❌ | `block` に潰れる | `display: block` 等の素直なフローに縮退 |
| `::before` / `::after` の `content` | **✅ 4 で変わった** | **実体の `<span>` として本文へ注入される。`display:block`・`background-color`・`padding`・`color`・`font-weight` も効く** | 回避策は現状維持（§2.2） |
| `::after` の clearfix（`content: ""`） | ❌ | 枠は float まで伸びない。実体の `clear: both` の要素・`overflow`・`flow-root`・枠や子の `inline-block`・`flex`・`display: table`・`vw` の `min-height` でも同じ | 枠の中は実体の表で組む（`lay_out_in_table!`）。表の中の画像はページの残りの高さまで縮むので、画像に `min-width: 100%` を付ける。`page-break-inside: avoid` は表・行・セル・枠のどこに付けても効かない |
| `margin-inline: auto` | ❌ | 0 に解かれ、図が左へ寄る | `margin-left` / `margin-right` の `auto` で書く |
| `::before` の `position: absolute` | ❌ | 位置指定は効かない。**`content: ""` と枠線だけの疑似要素（吹き出しのしっぽ）も、透明な枠線の幅を持つ行内の `<span>` として行頭・行末に入る**。1 行目が字下げされたように見え、短い言葉も折り返す（2026-11-24） | 通常フローで組む。Kindle では `content: none` で止める（`.spot-*` の吹き出し） |
| `page-break-after: avoid` | ❌ | 守られない。囲みの見出し【OUTPUT】【TIP】などだけが前のページの最後に残る（見出しに線や地の色がなくても同じ・2026-11-24） | 見出しと最初の中身を `page-break-inside: avoid` の `div` で包む（`.vs-adm-head`・`EpubBuilder#frame_admonition_for_kindle!`）。中身が 1 ページより長ければ、包みを次のページから始めて中で割る |
| `page-break-inside: avoid` | △ | **枠線を持つ `div` にだけ効く**。線のない `div` では捨てられ、包みの中で割られる（端末の枠で実測・2026-11-24）。囲みの枠そのもの（中身が長い）に付けても効かない | 包みに上辺の線を持たせる。見せたくなければ地と同じ色で描く（`.terminal`） |
| `padding-inline` などの論理プロパティ | ❌ | 前処理が捨てる（計算値が 0 や既定のまま）。`.note` の左右の余白が 0 になり、`.tip` の `padding-inline: 6mm` も効かず `padding: 4mm` のままだった（2026-11-24） | `body.vs-kindle` の規則は `padding-left` / `padding-right` などの物理プロパティで書く |
| 左右の `padding` を持つ要素の枠線 | △ | 計算値の幅は正しいが、描画では線が左右の余白のぶん内側へ縮む（余白 4mm で両端が 7px ほど足りない）。負の `margin` で広げても浅く描かれ、深さが余白の大きさで変わる | 線は左右の余白を持たない要素に描かせ、余白は中の要素に持たせる（`.vs-adm-head` と `.vs-adm-body`） |
| `linear-gradient()` | ❌ | 宣言は前処理を通るが、描画されない | 単色 `background` / `border` で代替 |
| WebP 画像（`<img>` / CSS `url()`） | ❌ | 画像が破棄される（`W14012` / `W14015`）。**4 では Enhanced Typesetting ごと落ち、本が `.mobi` になる** | JPEG/PNG へトランスコード＋インライン WebP 宣言を除去 |
| SVG 画像 | ❌ | **同梱されているだけで Enhanced Typesetting が落ちる**（§5.5） | 参照ぶんはラスタ化し、参照の切れたものは同梱しない |
| MathML | ✅ | Previewer 内の MathJax が SVG へ描き起こす。ET は落ちない | （本プロジェクトは素の表記→SVG／テキスト化の経路を使う） |
| modern 改ページ `break-before: page` | △ | 効かないことがある | legacy `page-break-before: always` を**併記** |
| テーブルセルの `width` / `white-space:nowrap` | △ | 尊重されず、2桁行番号が縦に折れる等 | テーブル方式のレイアウトに依存しない（行番号は別仕様で検討） |
| `@media (max-width: …)` | ❌ | Previewer の Phone でも Tablet と同じ規則のまま（`40em`・`600px` とも。2026-11-07） | 画面の幅で組み方を変えない。写真の横並びは端末によらず同じ枚数 |
| `inline-block` の `min-width` | △ | 幅は守られるが、行に収まらなくても折り返さず画面からはみ出す（間に空白を置いても同じ） | 最小の幅で折り返させる組み方はしない |

| リンク（`<a>`）の `color` | △ | 指定なしと、`#000`・`#111` の黒に近い色は、Kindle のリンクの青（`#0000ff` 前後）で描かれる。`#222` から先と、灰色・色・親から継いだ色は指定どおりに描かれる。本の中へのリンクも外へのリンクも同じ。中間生成物の `style` には、どの色も指定どおりに出る（2026-11-15・Previewer 4.0.4・Tablet） | 黒に近いリンクにしたいときは `#222` 以上で書く。vs の既定（`--book-color-link: #000`）は、Kindle では青のリンクになる |
| CSS の入れ子（`&`・`&` を書かない子孫・入れ子の `@media`） | ❌ | 入れ子の中の宣言が全部捨てられる（`.a { & { … } }`・`.a { & .b { … } }`・`.a { .b { … } }`・`.a { @media screen { … } }` の 4 形とも）。入れ子と同じ規則に書いた素の宣言（`.a { color: …; & .b { … } }` の `color`）は残る。中間生成物で判定（Previewer 4.0.4・2026-11-18・`scripts/kfx_probe.rb` の `nest-*`）。中間生成物の要素に書き戻された宣言に無いので、描画にも届かない（画面は見ていない） | Kindle 用の CSS では入れ子を開いて渡す（`Css::Flattener`）。`theme-base` は `basic.css` の 14 の規則（`h1`〜`h6` など）を入れ子で書いている |
| リンクの `text-decoration: none` | ❌ | 下線が消えない。Kindle はリンクに必ず下線を引く（同上） | 下線の有無でリンクを見分ける組み方はしない |
| 論理方向のプロパティ（`margin-inline-start`・`margin-block-start`・`padding-inline-start`・`border-inline-start`・`inline-size`・`text-align: end`。CSS の規則と `style` 属性の両方） | ✅ | 中間生成物で物理方向の値（`margin-left` など）に解かれている（横書きの EPUB・Previewer 4.0.4・2026-11-19・`scripts/kfx_probe.rb` の `logical-*`・`text-align-end`）。`auto` だけは別で、上の `margin-inline: auto` の行のとおり 0 に解かれる。縦書きの本での解き方は、`novel-vertical-spec.md` の S8-4 で本を組んで見る | 論理方向で書いてよい（`auto` を除く） |
| `float: inline-start`・`inline-end` | ❌ | 宣言が落ちる（同上の `float-inline`） | `@supports not (float: inline-start)` で `float: left` などの予備を書く（`utilities/align.css`・`parts/layout.css` の形） |

> ❌＝非対応（解されない）、△＝不安定（端末/状況で挙動が変わる）。

### 2.1 測り方と、間違えやすい観測点

`kindlepreviewer` の CLI は描画結果を書き出せない。観測できるのは 3 つだけである。

1. **Enhanced Typesetting の判定**（`Summary_Log.csv`。Supported なら `.kpf`、でなければ `.mobi`）
2. **変換ログのコード**（`W14012` など）
3. **変換の中間生成物**。走行中の `cTemp/conv_temp/preprocessed/*.xhtml` に、KFXGen が解決した CSS が `style` と `computedstyle` として書き戻される

検査は `scripts/kfx_probe.rb` が行う。機能ごとに目印を入れた小さな EPUB を組み、変換し、中間生成物を採取して判定する。Previewer は終了時に作業ディレクトリを消すので、**走行中に写し取る**必要がある。

**中間生成物だけで判断してはいけない。** ここが今回いちばん間違えやすかった点である。前処理は Chromium（同梱の phantomjs）でページを組むため、`calc(2mm + 2mm)` は `padding-left:15.118px` と正しく計算され、`linear-gradient()` も宣言のまま残る。**それでも KFX の描画側は両方とも捨てる。** 中間生成物は「変換器が値を保った」ことしか示さない。**最終判定は Previewer の画面で行うこと。**

**ただし `var()` を含む宣言は、前処理の段で捨てられる**（2026-11-15・2.0 の S3-3a）。本書の `:root { font-size: var(--base-font-size); line-height: var(--base-line-height) }` は、中間生成物で本文が既定の 16px・行送り `normal` だった。同じ宣言を値に解いた CSS を渡すと、14px（10.5pt）・22.39px に変わった。つまり、`var()` の宣言が届いているかは中間生成物の `computedstyle` と `style` で分かる。部品の `var()` を値に解くと、Kindle の見た目が広く変わる。S3-4 では本文の字の大きさと行送りだけを端末の既定に置き換えて全部の層を解き、変わったのは見出し・コード・コラムの書体、リンク・図の枠・引用の線の色などだった（`css-layer-restructure-spec.md` §4.4 の「解く層」・§10.10）。

**Location は CSS で変わる。** 本文の文字が同じ EPUB でも、CSS を変えると同じ頁が別の Location に出る（S3-4 では第 1 章の扉が 130 から 148 に、`vs upgrade` の競合を説明する段落が 7789 から 8171 に動いた）。前後の画面は、同じ Location で撮って比べてはいけない。撮った頁を文字認識し、本文の中の位置から目的の頁へ寄せて撮る。

### 2.2 `::before` は効くようになったが、置き換えは急がない

**実体の印と `::before` を両方持つ要素は、`body.vs-kindle` で `content: none` にすること。** 止めないと二重に出る（2026-11-01 に `(1) (1) 項目` で実測）。差し込まれた内容は、中間生成物の `[amzn-isaddedcontent]` を集計すると本全体で洗い出せる。

Previewer 4 は `::before` の `content` を実体の `<span amzn-isaddedcontent="true" amzn-selector="before">` として本文へ注入する。囲みボックスに近い形で測ったところ、ラベルは独立した行に出て、帯（背景色＋余白）も描かれた。**Enhanced Typesetting が落ちた Mobi 経路でも同じ span が注入される**ので、出力形式には依存しない。

つまり `ADMONITION_LABELS` の実体ラベル注入と、`body.vs-kindle` 側の `content: none` は、**どちらも畳める**。ラベルの文言と装飾が CSS の一箇所に集まり、囲みボックスを増やすときの手順が 3 つから 1 つに減る。

**ただし現状維持でいる。** いまの方式は実体の要素なので、変換器の挙動に依存しない。擬似要素に頼ると、Previewer 5 で方針が戻ったときに気づきにくい。畳むなら、**畳んだ状態を Previewer の画面で確かめる手順**を併せて決めること。

### 補足: なぜ `:is()` が一番危険か

`:is()` は **マッチしない・無効化される**のではなく、**そのCSSルール全体がパース時に捨てられる**。つまり `body.vs-kindle :is(.tip,.memo,.column) { … }` と書くと、Kindle ではその枠線・余白指定が丸ごと消え、装飾なしの素の段落になる。共通CSS（クリーン EPUB/PDF 用）で `:is()` を使うのは構わないが、**Kindle 専用フォールバックでは絶対に使わない**。明示セレクタへ展開すること。

---

## 3. 画像形式（WebP 非対応）の扱い

Kindle は WebP を表示できない。`vs build` の画像最適化は WebP を生成するため、Kindle フレーバでは二段構えで対処する。

**Previewer 4 では、失うものが「画像 1 枚」では済まなくなった。** WebP が 1 枚でも混じると、その画像が破棄される（`W14012` / `W14015`）だけでなく、**Enhanced Typesetting ごと落ちて本が `.mobi` になる**（実測 2026-09-23。同じ絵を JPEG に替えた対照では `Supported` になるので、画像の中身ではなく形式が効いている）。除外は「画質のため」ではなく「KPF を作るため」の必須処理である。

1. **実体のトランスコード**（`transcode_webp_images_for_epub!`）: `<img>` が参照する WebP を JPEG/PNG に変換し、参照を貼り替える。
2. **インライン CSS 宣言の除去**（`strip_webp_inline_styles_for_kindle!`）: techbook テーマが `<head>` に注入する `<style>` 内の `--book-marker-h3: url(...webp)` 系を削除。
   - パターンは `INLINE_WEBP_DECL_PATTERN = /[\w-]+\s*:\s*[^;{}]*url\([^)]*\.webp[^)]*\)[^;}]*;?/i`。
   - **教訓**: カスタムプロパティ名は `[\w-]+` で**丸ごと**拾うこと。`[a-zA-Z-]+` だと `--h3-marker`（2.0 の `--book-marker-h3`）の `-marker` だけ消えて `--h3` 断片が残り、別の CSS エラー（CSS-008）を誘発した。
   - **教訓**: 正規表現リテラルは `%r{...}` ではなく `/.../` を使う。宣言値の `[^;{}]` に含まれる `{}` が `%r{}` の区切りと衝突する。
3. **同梱からの除外**（`localized_stylesheet?(rel, flavor)` / `Css::TargetFilter`）: Kindle フレーバのときのみ `images/**/*.webp`・`stylesheets/**/*.webp` を除外し、CSS の WebP `url()` を含む宣言も除去する。2.0 の S3-1 からは、組み上がった EPUB を開いて書き換えるのでなく、平らな CSS を作る段で落とす（`css-layer-restructure-spec.md` §4.2 の 4）。
   - **教訓**: これは**フレーバ依存**にすること。当初 WebP を常時除外したらクリーン EPUB（WebP 同梱が正）で参照切れが起きた。クリーン EPUB は WebP を**残す**。

---

## 4. 個別に踏んだ不具合と対処（実例）

実装デバッグで実際に遭遇したものを、再発防止のため記録する（詳細経緯は CHANGELOG / 当時のデバッグメモ参照）。

| 症状（Kindle） | 原因 | 対処 |
|:---|:---|:---|
| TIP/MEMO/COLUMN の枠線が出ず「TIP」ラベルが重複 | `:is()` でルール破棄＋`::before` ラベルが効かない | `body.vs-kindle` で明示セレクタ展開・`::before` 抑止・実体ラベル注入・具体色枠線（`targets/kindle.css`） |
| 節（節絵）がページ途中から始まる | modern `break-before` 非対応 | `article.vs-section-topic-epub` に `page-break-before: always` 併記（`parts/epub-reflow.css`） |
| 付録（simple スタイル）の見出しが素テキスト化 | `var()`/`grid`/`clamp()`/`::before` 多用 | `simple-header.css` に `body.vs-kindle` 具体値フォールバック（SVG 画像化を試したが却下・2026-07-20 revert）。枠色は下記のテーマ色リテラル焼き込みでテーマ追従化 |
| 本文アクセント（strong 太字・強調下線・見出しマーカー・コラム/注記枠）がテーマ色にならない | すべて `var(--theme-accent)`/`color-mix()` 依存。KFX で解決されず、strong 等は**黒**、枠は静的フォールバックの**グレー #888**、付録見出しは**くすんだ金 #b8860b** に劣化 | **テーマ色をリテラル hex へ解決し、最後に読まれる `book-settings.css` に `body.vs-kindle` 規則として焼き込む**（`ThemeColor`＋`BookSettingsCss#kindle_accent_rules`）。静的フォールバックを後勝ちで上書き。`theme.color` に追従（`kindle-theme-color-literalize-spec.md`） |
| 用語集・後書き・索引の h1 下線が消える | テーマ装飾が var()/擬似要素依存 | `glossary.css`/`index.css`/`preface.css` に具体色の下線フォールバック |
| 回り込みの画像に余白が無く、上限も効かない | `layout-utils.css`（今の `targets/kindle.css` の `parts/layout.css` の節）の `body.vs-kindle` の 7 規則が `:is()` を使っていて、丸ごと捨てられていた | 明示セレクタへ展開。`epub_kindle_layout_test` が `stylesheets/` の実物を調べて再発を防ぐ |
| 本文 → 画像の順の `.sideimage-right` で、画像が本文の下へ落ちる | float は後ろの本文にしか回り込まない | `constrain_layout_images_for_epub!` が画像を先頭へ動かす |
| h3 の `♣`・h4 の `♦` が消えて字下げだけ残る | Techbook が印を WebP の背景で描き、Kindle には WebP も `var()` も届かない。h4 は `content: "" !important` で空にされている | h3 は `restore_h3_markers_for_kindle!` が文字へ戻す。h4 は `book-settings.css` に文字を `!important` で焼く |
| 表の `--cover` や `.aki` のセルが左へずれる | KFX は等幅の字が `-` や `.` で始まるセルの 1 行目をずらす。`padding`・`text-indent`・`white-space` は効かない | `align_code_cells_for_kindle!` がコードで始まるセルの頭にゼロ幅の空白を添える |
| book-card がグリッド崩れ | `display:grid` 非対応 | `body.vs-kindle .book-card { display:block }`（`targets/kindle.css`） |
| 写真の横並び（`.pictures`・`.image-group`）が 1 枚ずつ全幅になり、1 ページに 1 枚ずつ並ぶ | flex・grid 非対応。1 行の表に組み替えると、写真がページの高さまで広がって同じく 1 ページに 1 枚になる。`inline-block` の箱に幅の % を付けると横に並ぶが、**行の左の箱がおよそ 1 字分狭く組まれる**（2 枚で左が右の 86〜91%。字下げなし・先頭の幅 0 の箱・負の左余白でも直らない）。幅を img に付けると Tablet ではそろうが Phone では守られず縦に並ぶ | 1 行の写真を 1 枚の画像に合成して差し替える（`compose_pictures_for_kindle!`・1 行 2 枚まで・`.image-group` は列の比のまま）。どの行も同じ幅のキャンバスに焼き、本文の幅いっぱいに表示する |
| コードブロックが特定幅でクリップ消失（Apple Books） | リフロー文脈での折り返し未指定 | **クリーン EPUB 側**の `body.vs-epub pre[class*="language-"]{ white-space:pre-wrap; overflow:visible }`（`code.css`）。Kindle ではなく EPUB 共通マーカー側の対処 |
| 数式が極大表示／表内数式が崩れる／フォント変更に非追従 | 画像を本文フォント相対にできない KFX の本質的制約 | **単純式は `textify_simple_math_for_kindle!`（`MathTextRenderer`）で HTML テキスト化**し 100% 追従させる（Kindle 限定・`convert_math_units_for_epub!` の直前）。テキスト化不可の複雑式のみ従来の px フォールバックで巨大化を防ぐ（`kindle-inline-math-textify-spec.md`） |
| 表の中の数式が本文の 10 倍近くに膨らむ（`1/4 倍` のように文字が並ぶセルは正常） | セルの中身が画像だけだと、KFX が画像を列の幅まで引き伸ばす。`padding` が `clamp()` で捨てられて 0 になると起きやすい。**実物の CSS でないと再現しない**（素の表では起きない）。NBSP は空白として捨てられて効かない | 数式だけのセルへゼロ幅の空白 U+200B を添え（`keep_cell_math_inline_for_kindle!`）、`body.vs-kindle td` に具体値の余白を書く（`table.css`） |
| 表の見出しの数式の周りだけ背景が白く抜ける | KFX は透過 PNG を行（`tr`）の背景色で塗りつぶす。`th` だけに背景があると白で塗られる。同じ画像を別の場所で使うと、塗った色が持ち越されることがある | `body.vs-kindle thead tr` にも背景色を書く（`table.css`） |
| 索引が 1 列に潰れ、語とページ番号が別の行に分かれる | `columns` 非対応。**表で 2 列にすると、一度拡大しないとリンクをたどれない**（表の下に拡大の印が付く）。`float` は横に並ばず、行ごとに崩れる | 語を `display: inline-block; width: 49%` で並べる（`layout_index_columns_for_kindle!`）。語の間に空白を置かない（行頭に回ると字下げに見える）。ページの高さが読者の設定で変わるので、左の段を埋めてから右へ移る組み方はできない |

---

## 5. 実装アーキテクチャ上の知見

### 5.1 フレーバ分離と body マーカー

- `generate_epub_entries!(base_dir, entries, flavor:)` が `:epub` / `:kindle` を受け取り、共通フェーズ＋Kindle 限定フェーズを切り替える。
- **body マーカーで CSS を出し分ける**のが基本設計:
  - `mark_body_for_epub!` → `vs-epub`（**両フレーバ**に付く。EPUB リフロー文脈の印）
  - `mark_body_for_kindle!` → `vs-kindle`（**Kindle のみ**。劣化変換を施した印）
- **PDF には付かない**ため、`body.vs-epub` / `body.vs-kindle` の CSS は PDF 出力に一切影響しない。安全に追記できる。
- CSS 編集時の原則:
  - クリーン EPUB/PDF 向けの装飾は従来どおり（`:is()`/`var()` 等を使ってよい）。
  - Kindle 向け調整は **`body.vs-kindle` セレクタ配下に**追記する。`var()`・`calc()`（単位のそろったもの）・`color-mix(in srgb …)`・`:is()`・`:where()` は、2.0 の S3-3 から Kindle 用の CSS を作るときに `Css::LiteralResolver` が値と並べた選択子に解くので、書いてよい。解けないもの（要素の上で定義した変数・単位の混ざった `calc()`・`:has()`）は宣言や選択子ごと落ちる。`display: grid` など §2 のほかの機能は今までどおり避ける。
- **置き場（2.0 の S3-2 から）**: `body.vs-epub`・`body.vs-kindle` の規則は `stylesheets/targets/` に置き、target 層（settings 層の上）で読む。本文のページの規則は `targets/epub.css`・`targets/kindle.css`、前書き・索引・用語集・奥付だけの規則は `targets/kindle-{preface,index,glossary,colophon}.css`。ファイルの中は、移す前の部品の名前の見出し（`/* --- parts/box.css --- */`）で区切る。どのページの種類がどれを読むかは `Css::EntryWriter::TARGET_IMPORTS`。PDF は target 層を読まない（`css-layer-restructure-spec.md` §5）。
- **テーマ色は変数で書く（2.0 の S3-3 から）**: テーマ色は book.yml 依存でビルドごとに変わるため、`body.vs-kindle` の規則に固定色を直書きすると**テーマに追従しない**（実際 `#b8860b`/`#888` がこの罠だった）。1.x は `BookSettingsCss#kindle_accent_rules` がテーマ色をリテラルにした規則を後から書いて上書きしていた。2.0 では `targets/kindle*.css` の規則を部品と同じ変数（`--book-color-heading`・`--book-color-mark` など）で書き、Kindle 用の平らな CSS を作るときに `Css::LiteralResolver` がページの種類ごとの変数の表で値に解く（付録は付録の色になる）。`color-mix(in srgb …)` も計算する。custom.css の `:root` で変えた色も、平らな CSS の後ろで定義が勝つので、そのまま届く。
- **部品の値も届く（2.0 の S3-4 から）**: `Css::LiteralResolver` はどの層の規則も解くので、部品（`parts/*.css`）の `var()` で書いた色・枠・書体は、Kindle の規則に書き直さなくても届く。`targets/kindle*.css` には、Kindle で変えたいところだけを書く。本文の字の大きさと行送りは、Kindle のどの束も最初に読む `targets/kindle-tokens.css` が `body.vs-kindle` で端末の既定（`1em`・`normal`）に置き換える。見出しなどの紙の寸法は `calc()` の外の `clamp()` で書いてあり、解かずに残るので Kindle には届かない（`css-layer-restructure-spec.md` §4.4 の「解く層」）。

### 5.2 「CSS で無理なら画像」戦略

Kindle で CSS による装飾が信頼できない箇所は、**合成画像に焼き込んで `<img>` 注入**するのが最も確実。

- 扉絵（h1）・節絵（h2）は `HeadingImageComposer` で「飾り画像＋見出し文字」を1枚に合成する。
  - クリーン EPUB: `HeadingImageComposer.compose`（**SVG**。Kobo/Apple は SVG を解すので高品質・検索可）
  - Kindle: `HeadingImageComposer.render`（**JPEG ラスタライズ**。CSS 非依存で確実）
  - 出し分けは `heading_image_src(..., flavor:)`。ハッシュ鍵に `flavor` を含めキャッシュを分離。
- 付録など simple スタイル見出しは CSS フォールバック（`simple-header.css` の `body.vs-kindle` 具体値）で表示する。同方式の SVG→JPEG 化を 2026-07-19 に一度実装したが「PDF ほど美しくならない」と判断され 2026-07-20 に revert（`kindle-simple-header-svg-spec.md`・再実装しない）。

### 5.3 クリーン EPUB を汚染しない（方式B）

- パイプライン（`pipeline.rb`）は、章 HTML を**スナップショット**してから `:epub` フレーバでビルドし、**スナップショットを復元**してから `:kindle` フレーバでビルドする。
- これにより Kindle 用の破壊的変換（WebP トランスコード・マーカー付与・装飾置換）がクリーン EPUB に混入しない。
- クリーン EPUB は WebP・SVG をそのまま活かした高品質版、Kindle は確実表示優先の劣化版、という役割分担を崩さない。

### 5.4 KPF 変換まわり

- `kindlepreviewer_available?`（`which` で存在確認）が false なら、中間 EPUB を残して変換をスキップし警告（ビルド自体は止めない）。
- `vs doctor` は `kindlepreviewer` を**任意ツールとして診断**する（導入済みは `✅`、未導入は 🟡 案内でハードエラーにはしない）。macOS では `vs doctor --fix` が Homebrew cask `kindle-previewer` を導入し、アプリ内 CLI を呼ぶラッパーを Homebrew の bin へ作成して PATH を通す。
- 表紙は `kindle.embed: false`（既定）。Kindle は本文に表紙を埋めると KDP 側表紙と二重化するため、表紙は KDP 管理画面でアップロードする運用。
- `vs doctor` は導入の有無に加えて、**版と実行環境**も見る。
  - **Previewer 3 のままなら 4 への更新を促す。** §5.5 のとおり版で判定が変わるので、読者と違う版で確かめても意味がない。更新すると 3 の実行ファイルが消えてラッパーが宙に浮くため、`vs doctor --fix` の再実行も併せて案内する。
  - **Apple Silicon で Rosetta 2 が無ければ導入を促す。** Previewer は外側だけが arm64 で、変換の実体は Intel のまま（4.0.1 実測: 実行ファイル 122 本中 114 本が x86_64 専用。`Server_KRF4`・同梱 JRE・`kindlegen`・`phantomjs`）。無いと `bad CPU type in executable` で KPF 変換だけが落ちる。導入は管理者権限を要するので `--fix` でも自動実行せず、コマンドだけ示す。

### 5.5 Kindle Previewer 4 は SVG を 1 枚でも許さない

**Previewer 4.0.1 は、同梱された SVG があると Enhanced Typesetting（ET）を無効にし、`.kpf` ではなく `.mobi` を出す。** 本文が参照しているかは問わない——`content.opf` の manifest に載っているだけで落ちる。

同一ファイルで版をまたいで測った結果（2026-09-22）。入力は 6 月に作った KPF から取り出した `book.epub` で、1 バイトも違わない。

| | Previewer 3（2026-06-18） | Previewer 4.0.1（2026-09-22） |
|---|---|---|
| Enhanced Typesetting | Supported | **Not Supported** |
| 出力 | `.kpf` | `.mobi` |

変換器に `com/amazon/language/resources/yjsvgtokvg/`（SVG → KVG＝Kindle Vector Graphics）が入っており、`SVG_PATH_PARSE_ERROR` などのエラー定義を持つ。ベクタのまま KFX へ持ち込む新機能で躓いたものが ET から外れる、という筋に見える（**変換ログには何も出ないので、ここは推測**）。

切り分けの実測値。spine を 1 章に固定し、要素を外しながら測った。

| 変えたこと | 結果 |
|---|---|
| CSS を全部外す / 埋め込みフォントを外す | Mobi |
| ラスタ画像だけ外す（SVG は残す） | Mobi |
| **SVG だけ外す（ラスタは残す）** | **KPF** |
| SVG を QR コード 1 枚だけにする | Mobi |

**ベクタで届いたことは一度もない。** Previewer 3 が作った KPF の中身は、SVG 82 枚を含む本でもリソース 57 件すべて JPEG だった。だからラスタ化しても読者が受け取るものは変わらない。変わるのは、焼く解像度を Previewer に委ねるか、こちらで決めるかだけである。

対処は 2 つに分かれる（`sweep_unreferenced_svg!` と `stage_author_svg_for_epub!`）。

- **参照されていない SVG を同梱しない。** 数式はディスプレイが PNG・インラインがテキストへ移った後も、SVG がパッケージに残っていた。実測で 102 枚中 **98 枚が孤児**（数式 58・twemoji 25・絵文字 13・その他 2）。落としても見た目は一切変わらない。
- **参照されている SVG は焼く。** 文字を持たない図（ロゴ・QR）は `DerivedSvg` が派生を作らないため素通りしていた。Kindle では原本をラスタ化する。

**空ディレクトリを残すと、変換そのものが失敗する。** SVG を外した跡に空のディレクトリが残ると、Previewer 4 は 1 秒で `Book Conversion failed` を返し、ログも出さない。epubcheck は `PKG-014` の**警告**で通してしまうので、検証を足しても気づけない（`prune_empty_dirs!`）。

**素の EPUB（表紙あり）は Previewer 4 で変換が止まる。** ET 経路に入ったあと 24 分間まったく進まず CPU も 0% だった。Kindle 経路には関わらないため未解明のまま。

---

## 6. 今後の開発ガイドライン（チェックリスト）

Kindle 向けに CSS / 画像処理を追加・変更するときは:

- [ ] その装飾は **`body.vs-kindle` 配下**に書いたか（クリーン EPUB/PDF を巻き込んでいないか）。
- [ ] `:is()` / `var()` / `calc()` / `clamp()` / `grid` / `linear-gradient` / `::before(position:absolute)` を**使っていない**か。
- [ ] `margin-inline: auto` に頼っていないか（`margin-left` / `margin-right` で書く）。
- [ ] 実体の印を足した要素の `::before` を `content: none` で止めたか（§2.2）。
- [ ] 改ページは `page-break-before: always` を**併記**したか。
- [ ] 新規画像が WebP のまま Kindle に渡っていないか（トランスコード／除外の対象になっているか）。
- [ ] CSS で確実性が出ないなら、**画像化（合成 SVG→JPEG）**を検討したか。
- [ ] WebP を扱う正規表現は `/.../` リテラル・`[\w-]+`（プロパティ名を丸ごと）になっているか。
- [ ] フレーバ依存の除外/サニタイズは `flavor:` 引数で分岐し、クリーン EPUB を壊していないか。
- [ ] **Kindle パッケージに SVG を 1 枚も残していない**か（§5.5。参照の有無を問わず ET を失う）。
- [ ] Previewer で見る前に**アプリを終了して開き直した**か。同じパスの KPF を `open` しても、開いている本は読み直されない（2026-11-01 に古い本を見て 1 度取り違えた）。
- [ ] **Kindle Previewer／実機**で表示確認したか（epubcheck 合格だけで判断しない。空ディレクトリのように、epubcheck が警告で通すのに Previewer が落ちる例がある）。

---

## 7. 参考

- `scripts/kfx_probe.rb` — §2 の対応表を測り直す検査スクリプト。Previewer の版が上がったら回す。
- `lib/vivlio_starter/cli/build/epub_builder.rb` — フレーバ分離・WebP 処理・マーカー・KPF 変換の実装本体。
- `lib/vivlio_starter/cli/build/heading_image_composer.rb` — 見出し合成画像（`compose`=SVG / `render`=JPEG）。
- `lib/vivlio_starter/cli/build/pipeline.rb` — スナップショット方式（方式B）とステップ登録。
- `stylesheets/parts/`（`box.css`・`list.css`・`prose.css`・`figure.css`・`book-card.css`・`math.css`・`epub-reflow.css`・`footnote.css`・`layout.css`・`side-by-side.css`・`sideimage.css`・`simple-header.css`・`code.css`・`table.css`・`talk.css`）/ `pages/`（`glossary.css`・`index.css`・`preface.css`・`colophon.css`） — `body.vs-kindle` / `body.vs-epub` フォールバック。
- `epub-kindle-target-split-spec.md` — ターゲット分離の全体設計。
- `kindle-simple-header-svg-spec.md` — 付録見出しの SVG 画像化（実装したが却下）。
- `epub-code-line-numbers-spec.md` — コード行番号と Kindle テーブルの不具合（実装済み）。
