# 縦書きの小説（縦書きの経路・テーマ `novel`・判型・記法・lint・雛形）

> 作成日: 2026-11-17
> ステータス: **実装済み**（段階 S8。S8-1・S8-2 は 2026-11-19、S8-3 は 2026-11-20、S8-4 は 2026-11-21 に完了。S8-5 は 2026-11-22 に実装し、2026-11-26 にユーザーが紙面を確認して完了（目次の点線とページ番号を直した）。S8-6 は 2026-11-26 に完了（ユーザーの判断 3 点を反映。§10.6）。S8-7 は 2026-11-28 に完了し、基準を r4 に上げて N1 を足した（§10.7）。実装記録は §10）
> 対象: 縦書きの小説を `pdf`・`print_pdf`・`epub`・`kindle` の四つで組むための、縦書きの経路・既定のテーマ `novel`・判型のプリセット・記法・小説の lint・雛形 `scaffolds/novel/`
> 出自: `v2-s8-novel-consultation.md` §4（2026-11-17・Fable）。段階の順と判断の線は `v2-plan-review-consultation.md` §4 で調整した（§2.5 の Kindle の論理方向）
> 組になる仕様書: `v2-architecture-spec.md`（種類と軸・`BookProfile`・記法の型）・`theme-contract-spec.md`（テーマの形・契約 HTML）・`css-layer-restructure-spec.md`（§6 の物理方向）・`v2-migration-plan.md`（段階の順・基準・判断の線）。S8 から分けた背表紙・くるみ表紙は `cover-spread-spec.md`（S8b）、`vs furigana` は `furigana-spec.md`（S8c）

---

## 0. 決定の一覧

| # | 問い | 決定 | 節 |
| :--- | :--- | :--- | :--- |
| 1 | 小段階 | S8-1〜S8-7 の 7 つ。S8-1・S8-2・S8-4・S8-5 は本書の出力を r3 と比べる | §8.1 |
| 2 | S8 から分けるもの | 背表紙・くるみ表紙（S8b）と `vs furigana`（S8c）は、S8 の後の独立した段階にする。互いに順不同。S11b の前に終える | §1.2 |
| 3 | S7 との順 | S7a（入口の実験）→ S8 → S7b（git と npm の経路・`bridge.css`） | §1.2 |
| 4 | テーマの名前 | `novel`。公式テーマを取り込んだものは `vivliostyle-<名前>`（`vivliostyle-bunko`） | §3.1 |
| 5 | テーマの中身 | `supports.writing_mode: [vertical]`。`features:` は空。オプションは最初は置かない | §3.2 |
| 6 | 部品 | 3 段に分ける。縦で保証する部品・横組みの箱として置く部品・縦書きでは使えない部品（🟡）。前書きの飾りは `standard` へ移す | §3.4 |
| 7 | ページの種類 | 奥付と権利ページは横組み、ほかは縦組み。縦書きでは索引と用語集を作らない（🟡） | §2.2 |
| 8 | 節の改ページ | `BookProfile` の `novel` に `page.section_pagebreak: false`・`page.chapter_pagebreak: any`。テーマの `tokens:` には書かない | §4.3 |
| 9 | `theme-epub3j` | 同梱しない | §3.5 |
| 10 | 判型 | 文庫（A6）・B6・新書・四六の 4 つを足す。既定は `bunko_standard`。版面の決め方は今の形のまま。行数と字数のキーは足さない | §4 |
| 11 | 縦中横の自動 | 半角の数字 1〜2 桁と、半角の `!?`・`?!`・`!!`・`??`。3 桁以上は包まず、lint が知らせる | §5.3 |
| 12 | 投稿サイトの記法 | 縦棒あり（半角・全角）・縦棒なし（読みが仮名だけのとき）・`《《…》》`・`|《` の打ち消しを受ける。括弧のルビは受けない | §5.4 |
| 13 | 字下げ | CSS が字下げする。投稿サイトの記法を読む前処理が、段落の頭の全角空白 1 つを落とす。括弧で始まる段落には vs が印を付け、テーマが字下げを 0 にする | §6.1 |
| 14 | 確かめ | 機械で見る条件 8 つと、目で見る 12 か所。小説の基準 N1 を S8 の完了で作る（r4） | §8.2・§8.3 |
| 15 | 書体の埋め込み | 2.0 の後へ回す | §9 |
| 16 | Kindle の論理方向 | 手で書き直す箇所が 20 以下なら `targets/kindle.css` に物理方向で書き、20 を超えたら `LiteralResolver` で書き直す（相談しない） | §2.5 |

---

## 1. 範囲と前提

### 1.1 すでに決まっていること（4 本の仕様書から）

- 小説も `pdf`・`print_pdf`・`epub`・`kindle` の四つで出す。目指す紙面は Vivliostyle の公式の縦書きの作例（「銀河鉄道の夜」）に、ときどき挿絵を入れた形（`v2-design-research-brief.md` §5）。
- 小説の既定のテーマは vs が `theme-contract-spec.md` §3.5 の範囲の CSS で書く。手本は `theme-bunko` と `theme-epub3j`（どちらも CC0-1.0）。挿絵の `figure` と余白の箱は `writing-mode: horizontal-tb`（`theme-contract-spec.md` §6.4）。
- `BookProfile` の `novel` の既定値は、`writing_mode: vertical`・`heading_numbering: none`・`index_glossary.enabled: false`・`lint.ruleset: novel`・`metrics.use: none`・`notation.web_novel: true`（`v2-architecture-spec.md` §2.2）。この仕様書で `theme.name`・`page.use`・改ページの 2 つを足す（§4.3）。
- コードは `book.type` を読まない。分岐は軸か機能のキーで書く（`v2-architecture-spec.md` §2.3）。縦中横の自動は「組方向が縦なら」で入れる。
- 2.0 に含める 5 件の型と入れる場所は `v2-architecture-spec.md` §7.1 の表のとおり。傍点 `[文字]{.sesame}`・縦中横 `[12]{.tcy}`（D 型の行内の属性）、縦中横の自動（L3 の後処理・`traits.vertical?`）、投稿サイトの記法（前処理 `transform_web_novel_marks!`。`vs import` にしない）、小説の lint（`lint.ruleset: novel`）、`vs furigana`、背表紙とくるみ表紙。
- クラス名 `tcy`・`sesame` は `vs-` を付けない（`theme-contract-spec.md` §2.5）。
- 物理方向の 72 か所は、縦書きの本が読む部品について論理方向へ直す。横書きでは結果が同じなので、本書の画素が変わらないことを確かめにする（`css-layer-restructure-spec.md` §6）。
- 雛形は `scaffolds/novel/`（それ自体が組める本）。`vs new mybook --type novel`（`v2-architecture-spec.md` §2.6）。
- 行内の属性の記法（D 型）は、S8-2 で `v2` に作る。1.1.0 は出さず、master には作らない（`v2-migration-plan.md` §6.3）。

### 1.2 S8 の範囲と、分けたもの

- S8 は、縦組みの本文（経路・テーマ・部品）と、5 件のうち 3 件（傍点と縦中横・投稿サイトの記法・小説の lint）を作る。
- **背表紙・くるみ表紙（S8b）と `vs furigana`（S8c）は分ける。** どちらも縦書きの経路にもテーマにも触れない。S8 の完了の条件（小説が四つの出力先で組める）に入れると、小説の基準を作る時期が遅れる。2.0 に含めることは変えない。S8 の完了の後から S11b の前までの間なら、どこに置いてもよい（`v2-migration-plan.md` §2.2）。
- **S7 との順。** S7a（`theme-bunko` を vs の契約 HTML に当てて縦に組む入口の実験）は S8 の前に行う。vs の部品が縦書きでどう崩れるかを最初に見せるので、§3.4 の「部品の 3 段」の表を確かめる材料になる。S7b（git と npm の経路・`bridge.css` の生成）は小説の出力に要らないので、S8 の後に回す。

---

## 2. 縦書きの経路

### 2.1 組方向を書く場所

- **組方向を書くのは vs で、テーマではない。** テーマは `supports:` で対応する組方向を宣言するだけにする。組方向は軸（`page.writing_mode`）で、テーマを替えても変わらない値だからである。
- **書く場所は `stylesheets/base/vertical.css`（base 層）で、`EntryWriter` が、`traits.vertical?` の本の「縦に組むページの種類」（§2.2）の入口にだけ入れる。** 中身は `:root { writing-mode: vertical-rl; }` と、EPUB 向けの接頭辞つきの同じ宣言（`-webkit-writing-mode`・`-epub-writing-mode`）である。
- 横組みの箱（§3.4）の規則は `stylesheets/parts/vertical.css` に置き、本文の部品を読む種類の入口の parts 層の最後で読む（S8-4 で決めた。§10.4 の「仕様に無かったので決めたこと」の 1）。
- `book-settings.css` に書かないのは、全部の種類が同じ 1 枚を読み、settings 層がページの CSS（pages 層）に勝つので、横に組むページで打ち消せないためである。入口は種類ごとに作っているので、入れる・入れないで分けるのがいちばん単純で、詳細度の取り合いが起きない。

### 2.2 ページの種類ごとの組方向

| ページの種類 | 縦書きの本での組方向 | 理由 |
| :--- | :--- | :--- |
| 章・付録・前書き・後書き・本扉・部扉・目次・全巻目次 | 縦 | |
| 奥付・権利ページ | 横 | URL・英数字・版の表記が中心で、縦書きの本でも横に組むのが普通である。今の CSS がそのまま使える |
| 索引・用語集 | 作らない | 縦書きの本の索引は、横組みにして巻末から逆向きに綴じる形が要り、2.0 では扱わない。`page.writing_mode: vertical` と `index_glossary.enabled: true` の組み合わせは、`TraitCombinationCheck` が 🟡 で「縦書きでは索引と用語集のページを作りません」と示し、段を止める（固定レイアウトの行と同じ形） |

- **確かめた（S8-4）。** 1 冊の中に縦の文書と横の文書（奥付・権利ページ）が混ざる形は、そのまま組める。材料の本で、権利ページが横に組まれ、ページは右から左へ進み（PDF の `Direction` は `R2L`）、奇数ページのノンブルが左に来た（§10.4）。

### 2.3 余白の箱

- `base/page.css` の余白の箱（柱とノンブル）の規則に `writing-mode: horizontal-tb` を足す。横書きでは何も変わらないので、条件を付けずに書く。
- ノンブルは算用数字のまま横に組む。漢数字にはしない。

### 2.4 EPUB と Kindle

- **OPF** は `v2-architecture-spec.md` §2.4 の表のとおり（`spine` の `page-progression-direction="rtl"`、Kindle は `primary-writing-mode` の `meta`）。
- **EPUB と Kindle 向けの接頭辞つきの書き方**（`-webkit-text-combine`・`-webkit-text-emphasis` など）は、`parts/inline.css` に、標準の書き方の前の行として手で書く。生成で足す仕組みは作らない（対象が 3 つのプロパティだけのため）。

### 2.5 Kindle の論理方向

Kindle が論理方向のプロパティを正しく解するかは、S8-1 と S8-4 の材料の本を KPF にして、中間生成物で見る（`css-layer-restructure-spec.md` §9 の論点 2）。

- 崩れた箇所を手で書き直す数が 20 以下なら、`novel` と `targets/kindle.css` に物理方向で書く。
- **20 を超えたら、`LiteralResolver` で論理方向を物理方向に書き直す（相談しない）。** 縦書きの本では、組方向から物理方向を決める表を `LiteralResolver` に持たせる。
- どちらを選んだかと数を、実装記録に書く。
- 出どころ: `v2-plan-review-consultation.md` §4.4 の 3。小説の答え（`v2-s8-novel-consultation.md` §4.4）は「20 を超えたら相談する」としていたが、後の答えが名指しで置き換えた（`v2-migration-plan.md` §4.1 の「答えの食い違い」の 1）。

---

## 3. 小説のテーマ `novel`

### 3.1 名前

`novel` にする。`bunko` は文庫という判型の名前で、このテーマは新書や四六判でも使う。公式テーマを取り込んだものとも区別がつく。公式テーマの側は、パッケージの名前 `@vivliostyle/theme-<x>` から `vivliostyle-<x>` を作る（`theme-contract-spec.md` §6.2）。

### 3.2 形

```yaml
# themes/novel/theme.yml
name: novel
title: 小説（縦書き）
version: 2.0.0
contract: 1
supports:
  writing_mode: [vertical]
  layout: [reflowable]
features: []
tokens:            # standard と違う値だけ（§3.3）
styles:
  - prose.css      # 段落・会話文・引用・区切り・挿絵
  - headings.css   # 章題・節題・本扉・目次の見た目
  - page.css       # 柱とノンブルの見た目
```

- **`supports.writing_mode` は `[vertical]` だけ。** CSS は論理方向で書くので横書きにも開けるが、2.0 では確かめる面を増やさない。横書きの小説は、`book.type: novel`・`page.writing_mode: horizontal`・`theme.name: standard`・`theme.style: simple` で組める（`v2-architecture-spec.md` §2.3 の「種類の既定値から軸を一つ変えた本」）。
- **`features:` は空。** 挿絵は CSS だけで組めるので、機能にしない。
- **`options:` は最初は置かない。** S8-5 で紙面を見て、著者が変えたくなる項目が出たら足す。候補は柱の中身（章題・書名・無し）だけである。色は `custom.css` と配色のテーマで変えられる。迷う項目は足さない（足すのは後からできるが、消すのは契約の変更になる）。足したら著者から見える名前なので、了承待ちの一覧に載せる（`v2-migration-plan.md` §4.1）。
- **出力先の CSS**（`epub.css`・`kindle.css`）は、要る規則が出たときに置く。
- **会話文の字下げ。** 手本の `theme-bunko` は `hanging-punctuation: first allow-end` で行っている。この書き方は EPUB と Kindle に届かないので、`novel` は使わず、括弧の段落の印（`p.vs-open-bracket`。§6.1）に `text-indent: 0` を当てる。開き括弧の字は左半分（縦では上半分）が空いているので、見た目は二分下げになり、三つの出力先で同じになる。行末の句読点のぶら下げ（`allow-end`）は PDF だけに `prose.css` で書いてよい（届かない出力先では、ぶら下がらないだけで崩れない）。

### 3.3 `tokens:`

`stylesheets/tokens.css` の中立の既定値は動かさない。`novel` は違う値だけを書く。値は S8-5 で紙面を見て決める（了承を後で得る）が、向きは次のとおりとする。

| 変数 | `novel` の向き |
| :--- | :--- |
| 見出しの書体 | 本文と同じ明朝（太さで区別する） |
| テーマ色と見出しの色 | 黒に近い色（飾りの色を使わない） |
| 行送り | 判型のプリセットの値をそのまま使う（テーマでは書かない） |
| 章リードの倍率・見出しの印 | 使わない（印は空の文字列） |

### 3.4 部品の 3 段

小説の本文の入口は、技術書と同じ部品の束を読む（読む部品を種類で減らさない。小説にコードを載せる著者を妨げない）。そのうえで、縦書きで何を保証するかを 3 段に分ける。

| 段 | 部品 | 扱い |
| :--- | :--- | :--- |
| 縦で保証する | 段落・見出し・ルビ・傍点・縦中横・強調・リンク・引用・区切り線・箇条書き・脚注・`@pagebreak`・相互参照の印・章リード・節リード | S8-1 で論理方向へ直し、S8-5 で `novel` の見た目を決める。§8.2 の目で見る箇所に入れる |
| 横組みの箱として置く | 図と挿絵・表・コード・数式（ブロック）・Mermaid の図・囲み（`.note` など）・出力例・左右に並べる記法（side-by-side。箱の中で上下に積む） | 箱に `writing-mode: horizontal-tb` を指定する（`stylesheets/parts/vertical.css` にまとめて書く）。保証は「箱の中が横組みで崩れずに読める」まで。箱の幅は版面の幅から前後の空きを引いた値に定める（幅を中身に合わせると、Vivliostyle が次のページへ送らない。§10.4）。著者が挿絵に幅を書けば、その幅になる。版面の高さを超える箱は下が切れる。行内のコードと行内の数式は、横倒しのまま（欧文と同じ扱い） |
| 縦書きでは使えない | book-card・表の回転 | 原稿に書いてあれば 🟡 で場所を示す（`Guards::VerticalPartsCheck`。原稿の場所を指す指摘）。組み上がりは保証しない。一覧は S8-4 の材料の本で確かめて確定した（判断の軸: 「崩れずに読める」か。左右に並べる記法は、横組みの箱の中で上下に積めば読めるので、横組みの箱の段へ移した（ユーザーの提案）。会話のアバター・行番号つきのコードの折り返しの印・サイドイメージ・画像と字を並べる記法は崩れずに読めたので、🟡 にしない。§10.4） |

- **脚注**は、Vivliostyle の `float: footnote` のまま使う。縦書きではページの左端（行の進む先の端）に組まれる。合印と注番号は縦中横にする（`theme-bunko` と同じ）。EPUB と Kindle は今の脚注の変換のまま。S8-4 の材料の本で、3 つの出力先の脚注を見る。
- **前書きの飾り（`parts/preface.css`）は `standard` へ移す**（S8-5。`theme-contract-spec.md` §10 の論点 5）。小説の前書きと後書きは本文と同じ見た目で組むので、部品に残すと `novel` が全部を打ち消すことになる。移すのは飾りの規則だけで、構造の規則（S2-4 でそろえた部分）は部品に残す。ほかの部品の飾りは、`novel` を書いて打ち消しが要ったものだけを移す。移した規則は、この節に表で記録する。移すたびに本書を基準と比べる。

  **移した規則（S8-5・2026-11-21）。** 前書きの見た目は、記法の規則と詳細度で競わせるために parts 層の最後に置いている（S2-4）。theme 層へ移すとこの競い方が崩れるので、テーマが parts 層の最後に CSS を足す `parts_styles:`（`theme-contract-spec.md` §3.1）を作り、そこへ移した。読む順と詳細度は移す前と同じである。

  | 移す前 | 移した先 | 規則 |
  | :--- | :--- | :--- |
  | `parts/preface.css` | `themes/standard/preface.css`（`parts_styles:` の `preface`・`postface`） | 見出し（h1〜h3 と h3 の印）・段落の間・箇条書き・リンク・強調の色・ルビ・水平線と改ページの線の打ち消し・節・引用・節リードの上の余白・章の部品の打ち消し（見出しの字間・項見出しの高さ・箇条書きの太さ・章リード・図の余白と枠・幅を指定した図） |
  | `targets/kindle-preface.css` | `themes/standard/kindle.css` | Kindle の前書きの見出しの下線・節見出しと引用の線・リンクの色。全部の種類の束に入るので、h1 の選択子に `body.preface`・`body.postface` を足した（前書きの h1 に当たるほかの target 層の規則は無く、勝ち負けは同じ） |
  | （残した）`parts/preface.css` | — | 表の行頭寄せ（`table { text-align: start }`）。前書きのページの組み方（`pages/preface.css` の body の両端揃え）に付く規則で、どのテーマにも要る |
- **目次**は縦に組み、ページ番号は算用数字を縦中横にする（3 桁まで 1 字分に収める。`text-combine-upright: all`）。相互参照が作る番号（「第 3 章」など）も同じにする。

### 3.5 `theme-epub3j` は同梱しない

電書協の様式は EPUB の作り全体（ファイルの分け方・OPF・クラスの体系）の決まりで、CSS を土台にしても「電書協の様式の EPUB」にはならない。vs が合わせるのはクラス名（`tcy`・`sesame`）までとする。要望が出たら、S7b の経路で `vs theme:add @vivliostyle/theme-epub3j` として取り込める。

---

## 4. 判型のプリセットと `BookProfile`

### 4.1 足す判型

`Common::PAGE_SIZES` に 4 つ足し、`config/page_presets.yml` に次のプリセットを足す。

| プリセット | 判型 | 寸法 | 目安（字数 × 行数。縦書き） |
| :--- | :--- | :--- | :--- |
| `bunko_standard`・`bunko_custom` | 文庫（A6 と同じ寸法） | 105 × 148 mm | 9pt・38 字 × 15〜16 行 |
| `b6_standard`・`b6_custom` | B6 | 128 × 182 mm | 9.5pt・42 字 × 17 行前後 |
| `shinsho_standard` | 新書 | 103 × 182 mm | 9pt・2 段にしない。44 字 × 15 行前後 |
| `shiroku_standard` | 四六 | 127 × 188 mm | 9.5pt・43 字 × 17 行前後 |

- `novel` の既定は `bunko_standard`。同人誌の小説でいちばん多い判型で、`v2-architecture-spec.md` §2.2 の仮の値のままである。
- 値（字の大きさ・行送り・四つの余白）は、S8-3 で Opus が上の目安から求め、S8-5 で `novel` を当てた紙面をユーザーが見て確定する。
  - 求め方は「天と地の余白の和 ＝ 紙の高さ − 字の大きさ × 字数」「ノドと小口の和 ≦ 紙の幅 − 行送り × 行数」で、版面が字の大きさの整数倍になるように余白を決める。組版（CSS）は、最後の行も含めて 1 行ごとに行送り 1 つ分の幅を取る（S8-3 では「行送り ×（行数 − 1）＋ 字の大きさ」で求めて 1 行ずつ足りず、S8-7 で小口を直した。§10.7）。
  - ノドは 13mm 以上にする（無線綴じで読める幅）。
- `airy`・`compact` は小説には置かない（行数を変えたい著者は `*_custom` を使う）。

### 4.2 版面の決め方は今の形のまま

行数と字数のキーは足さない。

- 紙の寸法が決まっていれば、「字数と行数」と「余白」は同じ値の二つの言い方である。両方をキーにすると、どちらが勝つかの決まりが要り、著者が片方だけを直して食い違う。
- 印刷所が確かめるのは余白（とくにノド）なので、正典は余白の側に置く。
- `theme-bunko` が行数と字数から求めるのは紙の寸法のほう（紙が版面にぴったりの大きさになる）で、vs の「紙の寸法は判型で決まる」とは向きが逆である。
- 代わりに、縦書きの本では、`vs build --log` と `vs preflight` が版面の字数と行数を 1 行で示す（💡「版面: 38 字 × 16 行」）。`*_custom` で余白を変えた著者が、結果を数で確かめられる。字数が整数にならないとき（端数が 0.2 字以上）は、同じ行で天地の余白の直し方を示す。
- 行数と字数で指定するキーは、要望が出たら足す（`PLANNED.md`）。

**余白の名前は変えない。** `margin_top`・`margin_bottom`・`margin_inner`・`margin_outer`（天・地・ノド・小口）は紙の上の位置の名前で、組方向に依らない（`css-layer-restructure-spec.md` §6 の表の 1 行目と同じ理由）。

### 4.3 `BookProfile` の `novel` に足す行

```ruby
%i[page use]                => 'bunko_standard',
%i[page section_pagebreak]  => false,
%i[page chapter_pagebreak]  => 'any',
%i[theme name]              => 'novel',
```

- 節の改ページは、テーマの `tokens:` ではなく種類の既定値で決める。`v2-s6-10-consultation.md` §4.3 の食い違い（著者が `true` と書いてもテーマの値が通る）が起きず、「書かない条件では宣言しない」の決まりも変えずに済む。`novel` の雛形の `book.yml` には `section_pagebreak: false` を書く（「載せると決めたキーは全部書く」）。
- `chapter_pagebreak: any` は、小説の章が改ページ（面を問わない）で始まるのが普通なためである。改丁にしたい著者は `recto` と書く。
- `page.use` と `theme.name` は S8-3・S8-5 で足す（その値の判型とテーマを同梱する小段階。`v2-architecture-spec.md` §2.2 の「そのテーマを同梱する段階で足す」）。

---

## 5. 記法

### 5.1 行内の属性・傍点・縦中横（手で指定）

D 型の前処理 `transform_inline_spans!`（`v2-architecture-spec.md` §7.1）。`[文字]{.class}` を `span` にする。傍点は `[文字]{.sesame}`、縦中横は `[12]{.tcy}`。CSS は `stylesheets/parts/inline.css`。CSS に無いクラスは 🟡。文字の色を変えるインライン記法も、この仕組みで受ける（`v2-migration-plan.md` §6.3）。

### 5.2 挿絵

新しい記法は 1 つだけ足す。

| 書き方 | 契約 HTML | 組み方 |
| :--- | :--- | :--- |
| `![題](images/x.png)`（今と同じ） | 今の `figure` | 横組みの箱として行の間に置く。幅の指定（`width=50%`）は箱の中の横幅として働く |
| `![題](images/x.png){.full-page}` | `figure.vs-full-page` | 1 ページを使う。前後で改ページし、版面の中央に、縦横比を保って収める（`object-fit: contain`）。キャプションは出さず、代替テキストにする |

- `figure.vs-full-page` は vs の部品（`parts/figure.css`）に置き、どのテーマでも働く。横書きの本でも使える。クラス名は S8-2 で確かめ、`full-page`・`vs-full-page` とも CSS・コード・原稿に使われていなかったので、この名前にした（了承待ちの一覧に載せた）。
- **組み方（S8-2 で決めた）。** VFM は `{.full-page}` を img の class にし、説明文があれば figure と figcaption で包み、無ければ段落に置く。後処理 `mark_full_page_figures!` が、どちらも `figure.vs-full-page > img` だけの形にする（figcaption を外し、著者の書いた幅を使わない）。字と並んだ行の中の画像は 1 ページを使えないので、そのままにする。CSS は寸法を物理方向の `100vw`・`100vh` で書き、`display: flex` で中央に置く（論理方向で書くと、縦書きで横長の画像の縦横比が崩れる）。版面より小さい画像は引き伸ばさない（`object-fit: contain` で拡大すると、解像度の足りない画像がぼやけるため。縮めるのは `max-width`・`max-height` で行う）。横書き・縦書きの見本の文書で、前後の改ページ・中央への配置・縦横比を確かめた。
- 塗り足しまで使う全面の挿絵（裁ち落とし）は 2.0 では作らない。絵本の固定レイアウト（S9）の領分である。

### 5.3 縦中横の自動

L3 の後処理の一段。条件は `traits.vertical?`。

| 対象 | 扱い |
| :--- | :--- |
| 半角の数字 1〜2 桁（前後が半角の英数字・小数点・桁区切りでない） | `span.tcy` で包む |
| 半角の `!?`・`?!`・`!!`・`??`（ちょうど 2 字） | `span.tcy` で包む |
| 半角の数字 3 桁以上 | 包まない（横倒しのまま組まれる）。lint が全角か漢数字への書き換えを勧める（§6.2 の規則 5） |
| 全角の数字・全角の「！」「？」 | 触らない（もともと 1 字ずつ立つ） |
| 半角の英字 | 触らない（欧文として横倒しに組む。1〜2 字の略語を立てたいときは、手で `[AI]{.tcy}` と書く） |

- 対象にしない場所: コード・数式・ルビの読み（`rt`）・`span.tcy` の中・`a` の中の URL の文字・横組みの箱として置く部品（§3.4）の中・奥付と権利ページ。
- 見出しと目次の中も対象にする。
- 入り切りのキーは置かない。包みたくない箇所は全角で書けば済む。

### 5.4 投稿サイトの記法

前処理 `transform_web_novel_marks!`。条件は `features.web_novel`（`notation.web_novel`）。

| 書き方 | 置き換え先 | 条件 |
| :--- | :--- | :--- |
| `|漢字《かんじ》`・`｜漢字《かんじ》` | `{漢字|かんじ}` | 縦棒から `《` までが親文字。親文字と読みの字の種類は問わない |
| `漢字《かんじ》`（縦棒なし） | `{漢字|かんじ}` | 親文字は `《` の直前の漢字の並び（`々`・`〆`・`ヶ` を含む）。**読みが平仮名・片仮名・長音だけのとき**に限る（小説家になろうの自動のルビと同じ条件） |
| `《《文字》》` | `[文字]{.sesame}` | カクヨムの傍点 |
| `|《` ・`｜《` | `《`（ルビにしない） | 投稿サイトの打ち消しの書き方 |
| 段落の頭の全角空白 1 つ | 落とす | 字下げは CSS が行う（§6.1） |
| 空行を挟まずに続く地の文の行 | 1 行を 1 段落にする（行の間に空行を足す） | 投稿サイトでは 1 行が 1 段落で、段落の間に空行を入れない原稿が多い。行をまたぐ Markdown の形（箇条書き・表・引用・脚注の定義・HTML）・囲みの中・行末の明示の改行は分けない（S8-6 で足した。§10.6） |

- 受けないもの: 括弧のルビ（`漢字(かんじ)`・`漢字（かんじ）`）。地の文の括弧と区別できず、誤って変わる箇所が多い。なろうの「ルビに `・` を並べる傍点」は、特別に扱わない（ルビとして組まれ、見た目は傍点に近い）。
- コードの中は置き換えない（`Masking`）。vs のルビ `{漢字|かんじ}` と索引の `[用語]` には触れない（縦棒の形は、`{` の中にある縦棒を親文字の始まりと読まない）。
- 地の文に `《` を書いて、前が漢字で中が仮名だけのときは、ルビになる。投稿サイトでも同じに読まれるので、「投稿サイトと同じに読む」を決まりにし、避けるには `|《` と書く、と文書に書く。
- 置き換えは原稿を書き換えない（ビルドの中だけ）。`vs lint` も、置き換えた後の文で見る。

---

## 6. 小説の lint と字下げ

### 6.1 字下げ

字下げは CSS が行う。原稿の書き方は 2 通りを認め、どちらも同じ組み上がりにする。

| 原稿 | 扱い |
| :--- | :--- |
| 段落の頭に全角空白を書かない（Markdown の書き方） | そのまま。CSS が 1 字下げる |
| 段落の頭に全角空白を書く（投稿サイトの書き方） | `notation.web_novel` が有効なら、前処理が 1 つ落とす。無効なら 2 字下がるので、規則 4 が知らせる |
| 開き括弧（`「`・`『`・`（`・`〈`・`《`・`【`・`〔`）で始まる段落 | L3 の後処理が `p` に `vs-open-bracket` を付け（条件は `traits.vertical?`。縦中横の自動と同じ段）、`novel` が `text-indent: 0` にする |

- 括弧の段落の印を縦書きの本に限るのは、本書の契約 HTML を変えないためである。横書きの本にも要ると分かったら、条件を外して契約の表を直す（足すだけの変更）。`theme-contract-spec.md` §2.5 の表に `p.vs-open-bracket`（付く条件: 縦書き）がある。

### 6.2 規則の組 `novel`

`minimal` の規則に、次の 6 つを足す。どれも原稿の場所を指すので 🟡。id は S8-6 で案のまま確定した（著者が `lint.disabled_rules` に書く名前なので、了承待ちの一覧に載せた）。あわせて、技術書の用語の辞書（`spellcheck-tech-word`）を切り、同梱のひらく漢字・閉じる漢字の辞書（`prh_open_close.yml`）を `prh` から外す（2026-11-26 ユーザー判断。§10.6）。

| # | id（案） | 知らせるもの | 知らせないもの |
| :--- | :--- | :--- | :--- |
| 1 | `novel-ellipsis-pair` | 「…」の並びが奇数個。「・・・」「。。。」（三点リーダーの代わり） | 偶数個の並び |
| 2 | `novel-dash-pair` | 「―」「—」が 1 つだけ | 2 つ以上の並び。数字や英字にはさまれたもの（範囲の表記） |
| 3 | `novel-space-after-mark` | 全角の「！」「？」「⁉」「‼」の直後に全角空白が無い | 直後が閉じ括弧（`」`・`』`・`）` など）・別の「！」「？」・「…」「―」・行末のとき |
| 3b | `novel-period-before-bracket` | 閉じ括弧の前の句点（「。」」「。』」）。1 つの章の中で、句点を付けずに閉じた括弧より少ないときだけ（S8-6 で条件を見直した。§10.6） | 丸括弧の前の句点（「。）」。地の文の補足では普通に使う）。「。」」で書きそろえた章 |
| 4 | `novel-paragraph-indent` | `notation.web_novel` が無効: 段落の頭の全角空白（2 字下がる）。有効: 1 つの章の中で、頭に全角空白のある段落と無い段落（括弧で始まる段落を除く）が混ざっているとき、少ない側 | 括弧で始まる段落。全部がそろっている章 |
| 5 | `novel-halfwidth-digits` | 縦書きの本で、半角の数字が 3 桁以上並ぶ（横倒しに組まれる） | コード・数式・URL・横組みの箱の中。横書きの本 |

- 規則 4 の「有効のとき」は、投稿サイトへ出す原稿の字下げの書き忘れを見つけるためのものである。本の組み上がりは変わらないので、要らない著者は `lint.disabled_rules` で外せる。
- 規則 5 は組方向を読む（`Common.traits.vertical?`）。`book.type` は読まない。
- 誤検出の確かめは §8.1 の S8-6 のとおり。指摘の数が多すぎる規則（1 作品で 50 件を超える）は、条件を見直してから入れる（「見逃すより検出」だが、常に出る指摘は読まれなくなる）。

---

## 7. 雛形 `scaffolds/novel/`

- **原稿。** 青空文庫の著作権の切れた短い作品を 1 つと、記法の見本の章を 1 つ置く。
  - 作品は宮沢賢治「注文の多い料理店」を候補にする。短く（約 6 千字）、会話文・地の文・ルビの要る字がそろい、挿絵を入れる場面を選びやすい。目指す紙面の作例（「銀河鉄道の夜」）と同じ作者で、見比べやすい。底本と入力者の表記は、青空文庫のファイルと同じく作品の終わりに地付きで載せる（権利ページは「■免責」「■商標」の決まった見出しで組み、載せる場所が無い。2026-11-28 ユーザー了承。§10.7）。
  - **作品の選び方は、S8-7 の前にユーザーが確かめる**（雛形は `vs new` で著者の手元に写るので、別の作品や架空の原稿がよければ替える）。2026-11-27 にユーザーが「注文の多い料理店」に決めた。
- 記法の見本の章には、ルビ・傍点・縦中横（手と自動）・投稿サイトの記法・行の間の挿絵・全面の挿絵・脚注・`@pagebreak` を載せる。前書きと後書きも置く。
- 挿絵は、vs で作った簡単な図（著作権の問題が無いもの）を 2 枚置く。
- `book.yml` は小説で意味のあるキーだけを載せる（`v2-architecture-spec.md` §2.6）。

---

## 8. 段階ごとの完了の条件と確かめ方

### 8.1 S8 の小段階

着手は S7a の後（`v2-migration-plan.md` §2.1）。太字の確かめは、本書の出力を r3 と比べる小段階である。

| 小段階 | 作るもの | 確かめ |
| :--- | :--- | :--- |
| S8-1 物理方向を論理方向へ | `css-layer-restructure-spec.md` §6 の表のとおり、§3.4 の「縦で保証する部品」「横組みの箱として置く部品」が読む CSS の物理方向を論理方向へ直す。`:nth()` で奇数・偶数を書いた規則があれば `:recto`・`:verso` へ。使えない部品の CSS は直さない | **本書を r3 と比べる（全部の比べ）。** PDF は全ページの画素が一致。EPUB は計算値が差 0（Chromium は論理方向を物理方向の計算値に直すので、比べられる）。Kindle は中間生成物が差 0。差が出た宣言は §2.5 のとおり扱う。直した数と、Kindle で書き直した数を記録する |
| S8-2 行内の属性・傍点・縦中横（手で指定）・括弧の段落の印 | D 型の前処理 `transform_inline_spans!`。`stylesheets/parts/inline.css`（`.tcy`・`.sesame`）。`HtmlContract` に `tcy`・`sesame`。`notation-implementation-guide.md` に D 型と E 型の節。`figure.vs-full-page`（§5.2）。`vs upgrade` の原稿の走査の 🟡 の文面（`v2-migration-plan.md` §5.2） | **本書を r3 と比べる。** 本書の原稿に `]{.` の並びが無いことを先に確かめる。本書の契約 HTML が前後でバイト単位で同じ。見本の原稿（横書き）で `span.sesame`・`span.tcy` が出る。CSS に無いクラスで 🟡 |
| S8-3 判型のプリセットと `BookProfile` | **先に `cover-size-independence-spec.md` §6 の 1・2**（表紙の寸法の窓口。今の表紙のコードは A4・B5・A5 のほかを黙って B5 として組む）。`Common::PAGE_SIZES` と `config/page_presets.yml` に §4.1 の判型。表紙のひな形と下敷き（同 §6 の 3〜5）。`BookProfile` の `novel` に `page.use`・`section_pagebreak`・`chapter_pagebreak`。`ConfigKeys` の `page.use` の値の一覧 | 本書の `Common::CONFIG` と `book-settings.css` が前後で同じ（本書の出力は組み直さない）。`book_profile_test.rb` の (1)。各プリセットで 1 章だけの本を組み、`pdfinfo` の寸法が合う |
| S8-4 縦書きの経路 | §2 の全部。`stylesheets/base/vertical.css`・`EntryWriter` がページの種類で入れる・余白の箱の `writing-mode`・OPF の `page-progression-direction` と `primary-writing-mode`・EPUB 向けの接頭辞つきの書き方・縦中横の自動と括弧の段落の印（L3 の後処理の一段）・縦書きで使えない部品と索引の 🟡（`TraitCombinationCheck` と原稿の検査）・版面の字数と行数の 💡（§4.2） | **本書を r3 と比べる。** 余白の箱の `writing-mode: horizontal-tb` は横書きでは変わらないはずなので、B1 の `pdf` の画素と、入口の CSS の差（1 行）を見る。縦書きは、S5 のテストの材料のテーマ（`supports.writing_mode: [horizontal, vertical]`）で 3 章の本を組み、§8.2 の機械の条件の 1〜5 を見る |
| S8-5 テーマ `novel` | `themes/novel/`（§3）。`BookProfile` の `novel` に `theme.name: novel`。`parts/preface.css` の飾りを `themes/standard/` へ移す。`vs theme:check novel` | **本書を r3 と比べる。** 前書きの飾りを移すので、B1 の `pdf`・`epub`・`kindle` と B4 の `pdf`（前書きに囲みがある）を組み、PDF の画素・EPUB の計算値・Kindle の中間生成物・`InversionCheck` の要素ごとの判定を見る（S6-4 と同じ比べ）。`novel` は `vs theme:check` で 🟡 0。プリセットの値と `novel` の紙面を、ユーザーが見て確定する |
| S8-6 投稿サイトの記法と小説の lint | `transform_web_novel_marks!`（§5.4）。`Lint::RULESETS` の `novel` に §6.2 の規則 | 本書に触れない（`features.web_novel` が無効・`lint.ruleset` が `technical`）ことを、段の一覧と `vs lint` の全指摘の前後の突き合わせで確かめる。記法と規則ごとのテスト。誤検出の確かめは、青空文庫の作品 3 つと、投稿サイトの書き方の見本の原稿に `vs lint` を掛け、指摘を全部読む |
| S8-7 雛形と完了の確かめ | `scaffolds/novel/`（§7）・`copy_to_scaffold.rb` の種類ごとの複製・`vs new --type novel`・`book_profile_test.rb` の (2) | §8.2 の機械の条件と、目で見る 12 か所。`rake test`・`rake test:layout`・`rake test:standard`・`rake test:release`。`gem build` の大きさを記録する（`v2-migration-plan.md` §2.4 の 11）。その後、基準を r4 に上げ、N1 を足す（§8.3） |

S8 の中の決まり:

1. **どの小段階も、完了のコミットは「本書の出力が r3 と同じ」ものだけにする。** S8-3・S8-6 は出力を組み直さず、設定と段の一覧で確かめる。S8-7 の最後に、全部の比べを 1 回行う。
2. **S8-1 は、S8 の中でいちばん本書に触れる小段階である。** 直す箇所を部品のファイルごとにコミットを分けてよい（差が出たときに原因のファイルが分かる）。比べは最後のコミットで 1 回でよいが、差が出たらファイルごとに戻して探す。
3. **`vs-vertical` の付いた本の確かめに、S8-4 では `novel` を使わない。** 経路の不具合とテーマの不具合を分けるためである。
4. ビルドなしで HTML を比べる道具（S8 の前に `scripts/` へ移す。`v2-migration-plan.md` §3.6）を、S8-4 の縦中横の自動と括弧の段落の印の確かめに使う。

### 8.2 S8 の完了の条件（紙面の条件）

`scaffolds/novel/` の本で見る。

機械で見るもの:

1. 四つの出力先が終了コード 0 で組め、🔴 と 🟡 が 0。
2. PDF の紙の寸法がプリセットの値（`pdfinfo`）。
3. ページが右から左へ進む（PDF の `ViewerPreferences` の `Direction`・OPF の `page-progression-direction`）。奇数ページのノンブルが左の小口の側にある（`pdftotext -bbox`）。隠しノンブルがノドにある。
4. 本文が縦に組まれている（`pdftotext -bbox` で、1 段落の字の x が同じで y が増える）。
5. 本文だけのページの字数と行数が、プリセットの目安と合う（§4.2 の 💡 と同じ計算）。
6. 契約 HTML に `span.tcy`・`span.sesame`・`ruby`・`p.vs-open-bracket`・`figure.vs-full-page` があり、`HtmlContract` の検査が通る。
7. EPUBCheck が致命・エラー・警告とも 0。
8. KPF ができ、Enhanced Typesetting が Supported・エラー 0。

目で見るもの（PDF・Apple Books・Kindle Previewer のそれぞれで。撮った画面を基準に残す）: 本扉・目次・章の始まり・地の文と会話文の続く段落・ルビ・傍点・縦中横・行の間の挿絵・全面の挿絵・脚注・後書き・奥付の 12 か所。PDF では、目指す紙面の作例と並べて、字の大きさ・行送り・余白の釣り合いをユーザーが見て了承する（プリセットの値の確定を兼ねる）。

### 8.3 小説の基準と、本書を守る確かめ

- **小説の基準。** S8-7 の完了のコミットで、基準を r4 に上げ、`N1`（`scaffolds/novel/` の本の四つの出力先・Kindle の記録・画面）を足す。決まり（`v2-migration-plan.md` §3.2）のとおり B1〜B5 も組み直す。S9 以降は、N1 も B1 と同じ道具（PDF の画素・`epub_diff.rb`・`kindle_record_diff.rb`）で守る。
- **本書を守る確かめ。** §8.1 の表の太字のとおり、S8-1・S8-2・S8-4・S8-5 で r3 と比べ、S8-7 で全部の比べを行う。

---

## 9. 論点（未決）

| # | 点 | 決める時点 | 判断の軸と扱い（`v2-migration-plan.md` §4.1） |
| :--- | :--- | :--- | :--- |
| 1 | 縦の文書と横の文書（奥付）が 1 冊に混ざって組めるか | S8-4（済み） | 混ざってもそのまま組めた（§2.2・§10.4） |
| 2 | Kindle の論理方向 | S8-1・S8-4（済み） | Kindle は論理方向を縦書きの向きで正しく解く。手で書き直したのは 1 規則（`targets/kindle.css`。§10.4 の決めたことの 8） |
| 3 | 縦書きで使えない部品の一覧 | S7a と S8-4（済み） | book-card・表の回転の 2 つ。side-by-side は上下に積む（§3.4・§10.4 の決めたことの 4） |
| 4 | プリセットの値 | S8-3 で求め、S8-5 でユーザーが確定 | §4.1 の目安とノド 13mm |
| 5 | `novel` のオプション | S8-5 | 迷う項目は足さない（§3.2）。足したら了承待ちの一覧へ |
| 6 | `figure.vs-full-page` のクラス名 | S8-2（済み） | 衝突しないことを確かめて `vs-full-page` にした（§5.2）。了承待ちの一覧へ載せた |
| 7 | 雛形の作品 | S8-7 の前にユーザーが確かめる | §7 |
| 8 | 書体の埋め込みのオプション | 2.0 の後（`PLANNED.md`） | PDF は今も書体を埋め込む。EPUB と Kindle は読者が書体を選ぶので、`novel` は総称の明朝で組む。EPUB に書体を埋め込む要望が出たら、書体のライセンスの扱いと一緒に決める |
| 9 | 行数と字数で版面を指定するキー | 要望が出たら（`PLANNED.md`） | §4.2 |
| 10 | 横書きに対応した `novel` | 2.0 の後（`PLANNED.md`） | `supports.writing_mode` に足すだけで済むよう、CSS を論理方向で書いておく |
| 11 | 縦書きの本の索引と用語集 | 2.0 の後（`PLANNED.md`。2026-11-21 ユーザー判断） | 巻末から逆向きの横組みか、縦組みの段組か。縦書きのノンフィクションの要望が出たら決める |

---

## 10. 実装記録

### 10.1 S8-1 物理方向を論理方向へ（2026-11-19）

記録は `css-layer-restructure-spec.md` §10.12。

### 10.2 S8-2 行内の属性・傍点・縦中横・全面の挿絵（2026-11-19）

#### 作ったもの

- `pre_process/inline_span_transformer.rb`（`InlineSpanTransformer`）と前処理の段 `transform_inline_spans!`。`[文字]{.class}` を `<span class="class">文字</span>` にする（§5.1）。受ける形と段の位置の理由は `notation-implementation-guide.md` §10。
- `IndexMarkup::INLINE_ATTRIBUTE_AHEAD`: 索引の 3 つのパターンが、`]` の直後の `{.` を索引の印から外す。
- `ContainerClassCheck`: 行内の属性のクラスも、`:::{.class}` と同じ許可リストで照合して 🟡（場所・候補・`custom.css` への導線）。
- `stylesheets/parts/inline.css`（`.tcy`・`.sesame`。EPUB 向けの接頭辞つきの書き方を前の行に）。本文のページと目次の入口が読む（`EntryWriter`）。
- 全面の挿絵: 後処理 `mark_full_page_figures!` と `parts/figure.css` の `figure.vs-full-page`（§5.2 の「組み方」）。`HtmlContract` に `vs-full-page`（`tcy`・`sesame` は S6 で表にあった）。
- `vs upgrade` の原稿の走査（`V1Migration.inline_attribute_hits`）を `InlineSpanTransformer.each_span` に替え、🟡 の文面を確定した（`v2-migration-plan.md` §5.2）。
- `notation-implementation-guide.md` §10（D 型）・§11（E 型）。
- テスト 12 件（`inline_span_transformer_test.rb` 6・`full_page_figure_test.rb` 4・`index_markup_test.rb` 1・`container_class_check_test.rb` 1）と、`upgrade_commands_test.rb` の文面の期待値。

#### 仕様に無かったので決めたこと

1. **行末の、段落に付けるクラスは行内の属性として読まない。** 1.x は段落の末尾の `{.text-right}` などの寄せ（`transform_text_right_inlines!`）と、`{.aki}`・`{.aki2}`・`{.small}`・`{.references}`（後処理の `ReplacementRules`）を段落のクラスとして読み、`…[用語]{.aki}` の `[用語]` は索引語のまま残る。行の途中の `[語]{.aki}` だけを span にする。1.x の原稿の組まれ方を変えないためである（`vs upgrade` の走査も数えない）。最初は寄せの 4 つだけを除いていて、ユーザーの質問（1.x で `[用語]{.x}` を紹介しているか）を受けて 1.x の記法を洗い直し、残りの 4 つを足した。
2. **`{…}` の中はクラスだけを受ける。** `#id`・`key=value` は読まない（広げるのは後からできる）。→ 段階 SM の SM-7（2026-11-29）で、色の記法（`inline-color-mark-spec.md`）の `color=`・`background=` の 2 つのキーを受けるよう広げた。ほかのキーと `#id` は今も読まない。
3. **段の位置は会話（`transform_talk!`）の前。** 中を Kramdown で HTML にする段より前でないと、会話・寄せ・fancy list の中で `{.class}` が字のまま出る。
4. **`vs upgrade` の 🟡 は場所だけを示し、直し方は添えない（ユーザーの判断・11/19）。** 1.x は `[用語]{.x}` の書き方を紹介していない（master の原稿を探して 0 件。`]{` は 14 章の Re:VIEW の表と 31 章の正規表現だけ）。1.x の原稿でこの形になるのは段落の末尾に付けるクラスで、それは 1.x と同じに組む（上の 1）。残るのは Pandoc に慣れた著者が行内の属性のつもりで書いた箇所なので、1.x の組み方へ戻す案内（最初は「`{` の前に `\` を書く」を添えていた）は要らない。1.x では `[文字]` が索引の印になり（索引の無い本では角かっこを外し）、`{.class}` は字のまま紙面に出ていた（VFM で確かめた）。§5.2 の案（`]` と `{` の間に空白を入れる）も採らない。
5. **全面の挿絵は、版面より小さい画像を引き伸ばさない**（§5.2 の「組み方」）。`object-fit: contain` で拡大すると、解像度の足りない画像がぼやける。
6. **全面の挿絵には既定の枠を付けない。** `border=on` を書けば付く。

#### 確かめた結果

比べる相手は S8-1 と同じく、直す前のコミット（`993c007c`）で組んだ B1。

- 本書の原稿に `[文字]{.class}` の形は 0 か所（`InlineSpanTransformer.each_span` で数えた。`]{.` の並びも 0）。
- 契約 HTML（`.cache/vs/build/html`）: HTML はバイト単位で同じ。違ったのは showcase の SVG 2 枚だけで、埋め込んだ書体の部分が組むたびに変わるもの（S8-1 の前後の 4 回の組でも 4 通りだった）。
- PDF: 閲覧用（283 ページ）・印刷用（281 ページ）とも、違うページ 0。
- EPUB・Kindle 用 EPUB: 違いは平らな CSS の 4 ファイル（`inline.css` と全面の挿絵の規則が増えた）だけ。計算値（117 文書・312 組）は差 0。EPUBCheck は 0。Kindle の中間生成物は要素 26,409 で差 0。変換は Supported・Success。
- 見本の本（横書き・1 章）: `span.sesame`・`span.tcy`・`figure.vs-full-page` が契約 HTML と EPUB に出た。未知のクラス `.sesami` で 🟡（候補 `.sesame`）。行末の `[用語]{.text-right}` は段落の寄せと索引語のまま（`{.aki}`・`{.small}` などはテストで確かめた）。PDF で傍点が字の上に付き、全面の挿絵は前後で改ページして版面の中央に縦横比を保って収まった。EPUBCheck は 0。
- `rake test` 4,537 件が通った。

#### S8-4 へ渡すこと

- 全面の挿絵の Kindle の見え方（`100vh`・`flex` を解さないときの寄り）は、S8-4 の縦書きの材料の本で Kindle の記録を取って見る。
- 縦中横・傍点の Kindle の解し方（接頭辞つきの書き方）も同じ。

### 10.3 S8-3 判型のプリセットと `BookProfile`（2026-11-20）

表紙の寸法の窓口と比の扱い（`cover-size-independence-spec.md` §6 の 1・2）を先に済ませた。記録は同 §8。

#### 作ったもの

- `Common::PAGE_SIZES` に `BUNKO`（105×148。A6 と同じ寸法）・`B6`（128×182。B5 と同じく JIS）・`SHINSHO`（103×182）・`SHIROKU`（127×188）。各行に文面の名前（`label:`。`文庫`・`B6`・`新書`・`四六`）。生成物のファイル名の判型の部分は `bunko`・`b6`・`shinsho`・`shiroku`。
- `config/page_presets.yml` に `bunko_standard`・`bunko_custom`・`b6_standard`・`b6_custom`・`shinsho_standard`・`shiroku_standard`（§4.1）。
- `Epub::Config.resolve_page_size`: 足した 4 判型は寸法で Vivliostyle へ渡す（`VIVLIOSTYLE_SIZE_NAMES` は今の 4 つだけ）。
- `BookProfile` の `novel` に `page.use: bunko_standard`・`section_pagebreak: false`・`chapter_pagebreak: any`（§4.3）。
- テスト: `cover_size_test.rb`（判型のプリセットを全部回す。窓口が寸法を返す・名前の字・本文と表紙が同じ寸法・小説の 4 判型の寸法と名前・字数と行数とノド 13mm）・`book_profile_test.rb` 1・`page_layout_test.rb` 1。

#### プリセットの値（S8-5 でユーザーが紙面を見て確定する）

§4.1 の求め方で、天地の余白を版面の高さが字の大きさのちょうど整数倍になるように決め、行数はノドと小口の間に余り 0.5mm 以下で収まるようにした。

| プリセット | 字・行送り | 天・地 | ノド・小口 | 字数 × 行数 |
| :--- | :--- | :--- | :--- | :--- |
| `bunko_standard` | 9pt・1.65（14.85pt） | 15・12.35mm | 13・8mm（S8-7 で 10 から） | 38 × 16 |
| `b6_standard` | 9.5pt・1.7（16.15pt） | 22・19.24mm | 17・14mm（S8-7 で 16 から） | 42 × 17 |
| `shinsho_standard` | 9pt・1.7（15.3pt） | 23・19.3mm | 14・8mm（S8-7 で 10 から） | 44 × 15 |
| `shiroku_standard` | 9.5pt・1.7（16.15pt） | 23・20.89mm | 17・13mm（S8-7 で 15 から） | 43 × 17 |

#### 仕様に無かったので決めたこと

1. **「`ConfigKeys` の `page.use` の値の一覧」は作らない。** `ConfigKeys` はキーごとの既定値・著者が埋めるキー・廃止キーだけを持ち、値の一覧を持つ仕組みが無い。種類ごとに選べるプリセットは、その種類の雛形の `book.yml` が `# use:` の行で並べる（技術書は今の並び。小説は S8-7 の `scaffolds/novel/config/book.yml`）。
2. **Vivliostyle へ名前で渡す判型は今の 4 つ（`A4`・`A5`・`B5`・`JIS-B5`）だけ。** 新書・四六は Vivliostyle が知らず、Vivliostyle の `B6` は ISO の 125×176mm で vs の B6 と違う。`A6` は ISO と同じ寸法だが、足した判型は一律に寸法で渡す。vs の表に無い名前（`Letter` など）は今までどおりそのまま渡す。
3. **`*_custom` は、今の `a5_custom` などと同じく全部の行を書き出す**（YAML の `<<:` で写さない）。著者がそこを直して使うため。

#### 確かめた結果

- 本書の `Common::CONFIG`（4,852 バイト）と `BookSettingsCss.render` の出力（4,861 バイト）が、直す前（`c0fd6419`）のコードと同じ。
- 6 つのプリセットで 1 章だけの本（`vs new` の雛形から、技術書のまま `page.use` だけを替えた）を組み、`pdfinfo` の紙の寸法が 105×148・128×182・103×182・127×188 mm。🟡 は扉絵の字数（`theme.frontispiece.heading_chars`・`lead_chars` が小さい版面に収まらない）で、技術書の既定のテーマを小さい判型に当てたため。S8-5 の `novel` で扱う。
- `rake test` は手順 5 の後でまとめて走らせる。

#### 気づいたこと（11/21 に直した）

- **知らない `page.use` を書くと、本文は黙って B5 で組まれる。** `apply_page_preset` はプリセットが無ければ何もせず、`Common.resolve_page_size` は表に無い `size:` を B5 として読む。確かめの最初の 1 回で、雛形の `page_presets.yml`（まだ同期していない）に無い `a6_standard`（今の `bunko_standard`）を選んだ本が、🔴 を表紙の 1 つだけ出して、本文を B5 で組んだ。`cover-size-independence-spec.md` §2.3 は「本文のビルドでも設定の検査が先に止めるはず」としていたが、その検査は無い。1.x の本を 2.0 の `vs` で組み、`book.yml` に小説の判型を書いて `page_presets.yml` を更新していない著者が踏む。
  - 直し（11/21・ユーザーの判断「組めない旨を示して止める」）: `RootCommand#stop_unknown_page_preset!` が、本を読むコマンドを 🔴 で止める（`stop_unmigrated_book!` の次）。判定は `Common.find_unknown_page_preset`（`book.yml` をその場で読み直し、`page.use` か本の種類の既定のプリセットが `page_presets.yml` に無いか）。gem の雛形にある名前なら「`vs upgrade` で `config/page_presets.yml` を新しくすると、この判型で組めます」、無い名前なら選べる名前を並べる。`vs upgrade` と `vs doctor` は止めない（doctor は同じ文面を 🟡）。
  - 11/21: 文庫判のプリセットを `a6_*` から `bunko_standard`・`bunko_custom` へ、判型の表の名前を `A6` から `BUNKO`（文面は「文庫」・生成物と下敷きは `bunko`）へ改めた（ユーザーの判断。小説を書く人は「A6」でなく「文庫」と呼ぶ。`shinsho`・`shiroku` と同じく日本語の呼び方の名前にそろえる）。`A6` の名前は残さない（1.x に無く、まだ公開していない）。
  - 1.x の `vs` は A4・B5・A5 だけに対応のまま（ユーザーの判断）。小説の判型を 1.x へ戻して入れない。
  - 11/21（ユーザーの判断「途中で止まるより、最初の vs preflight・build で止める」）: プリセットを当てた後の `size:` が判型の表に無く、`page.width`・`page.height` も無い本も、同じ入口で 🔴 で止める（`Common.find_unknown_page_size`・`page_size_notice`。入口は `RootCommand#stop_unknown_page_size!`）。`size:` が `book.yml` か、どのプリセットから来たかを示す。
  - 同じ日に、S8-3 で入れた違いを直した: `page:` を書いていない本（`size:` が無い）は、本文が B5 で組まれるのに、表紙の寸法の窓口が nil を返して表紙だけ 🔴 で止まっていた。窓口も本文の `resolve_page_size` と同じく B5 にした（S8-3 の前の表紙も B5）。

### 10.4 S8-4 縦書きの経路（2026-11-21）

#### 作ったもの

- `stylesheets/base/vertical.css`（`:root` の `writing-mode: vertical-rl` と接頭辞つきの書き方）。`EntryWriter` が、縦書きの本の章・付録・前書き・後書き・目次・本扉・部扉の入口の base 層の最後に足す（`VERTICAL_KINDS`）。奥付・権利ページ・索引・用語集は足さない。
- `stylesheets/parts/vertical.css`（横組みの箱。§3.4 の 2 段目）。本文の部品を読む種類（章・付録・前書き・後書き）の入口の parts 層の最後に足す。
- 余白の箱: `base/page.css` の、中身のある 6 つの箱（ノンブルと柱）に `writing-mode: horizontal-tb`。
- body のクラス `vs-vertical`（`BodyClassInjector.trait_classes`。目次の生成も読む）。奥付と権利ページにも付ける（本の軸なので）。
- OPF: EPUB の設定の `readingProgression` を `traits.binding` から書く（Vivliostyle が `spine` の `page-progression-direction` に書く。今までは `ltr` の決め打ち）。Kindle 用の EPUB にだけ `<meta name="primary-writing-mode" content="vertical-rl"/>` を足す（`Epub::Opf.mark_primary_writing_mode!`）。
- 後処理の段 `mark_vertical_text`（`PostProcessCommands::VerticalText`。条件は `traits.vertical?`）: 縦中横の自動（§5.3）と括弧の段落の印 `p.vs-open-bracket`（§6.1）。目次の生成（`TocCommands`）も縦中横の自動をかける。`HtmlContract` に `vs-open-bracket`。
- 索引: `Common.index_enabled?` が縦書きの本では偽を返す（索引の段・ページ・dedup が止まる）。`TraitCombinationCheck` が 🟡「縦書きの本では、索引と用語集のページを作りません」。
- `Guards::VerticalPartsCheck`（原稿の検査。build と preflight）: 縦書きの本の原稿の `:::{.book-card}`・`:::{.rotate-table}` を 🟡 で場所とともに示す。
- `Build::TextGridNotice`: 縦書きの本で、`vs build --log` と `vs preflight` の終わりに 💡「版面: 42 字 × 17 行」。字数の端数が 0.2 字以上なら、天地の余白の直し方を同じ行に添える（§4.2）。
- 落とし穴の記録: `vivliostyle-css-pitfalls-notes.md` §2.25。
- テスト 11 件（`entry_writer_test.rb` 1・`epub_builder_sanitize_test.rb` 1・`vertical_text_test.rb` 4・`vertical_parts_check_test.rb` 3・`body_class_injector_test.rb` 1・`trait_combination_check_test.rb` 1）と、既存の 4 件の期待値（縦書きの本の索引の 🟡・原稿の検査の並び）。

#### 仕様に無かったので決めたこと

1. **横組みの箱の規則は `parts/vertical.css` に置く**（§2.1 は `base/vertical.css` にまとめるとしていた）。箱の幅と前後の空きは、部品（parts 層）の `inline-size: 100%`・`margin-inline: auto` などに勝つ必要があり、base 層では負ける。`!important` は著者の `custom.css` にも勝ってしまうので使わない。`base/vertical.css` には本の組方向だけを残した。
2. **横組みの箱の幅は `calc(100% - 2em)` に定める。** 幅を中身に合わせる（`fit-content`）と、Vivliostyle 11.3 は、ページの残りに入らない箱を次のページへ送らず、紙の外へはみ出させた（材料の本で、段落と数式の図が紙の外へ出て消えた。最小の文書で再現し、`display` を変えても直らず、幅を定めると直った。`vivliostyle-css-pitfalls-notes.md` §2.25）。小さな表や短いコードも版面の幅を 1 つ使うので、ページは増える。著者が挿絵に `{width=50%}` と書けばその幅になり、正しく送られる。前後の行との空きは 1em。
3. **番号つきのキャプションごと包む箱は、`div:has(> :is(.table-caption, .code-caption))` で選ぶ。** 包む `div` のクラス（`.cross-ref-table`・`.cross-ref-list`）は契約 HTML の内部のクラスで、vs の CSS も選ばない決まり（`html_contract_test.rb`）。
4. **縦書きでは使えない部品は、book-card・表の回転の 2 つ**（§3.4 の表を直した）。材料の本で、左右に並べたままの side-by-side は箱が紙の外へはみ出した。ユーザーの提案（11/21）で、side-by-side は並べる箱全体を横組みの箱 1 つにし、中で 2 つを上下に積む形にした（`parts/vertical.css`。EPUB と Kindle は前から上下に積んでいる。`targets/epub.css`）。記法に書いた順に上から読め、紙の外へはみ出さない。book-card は画像と字が縦の流れに並び、カードの形にならなかった。表の回転は、横書きの版面のために表を回す記法で、縦書きでは向きが合わない。会話のアバター（吹き出しが縦に組まれ、アバターが下に付く）・行番号つきのコードの折り返しの印（横組みの箱の中で横書きと同じに出る）・サイドイメージ・画像と字を並べる記法・表と本文を並べる記法は、崩れずに読めたので 🟡 にしない。
5. **縦中横の自動の対象外**には、仕様の表に加えて `kbd`・`samp`・`svg`・`math` と、横組みの箱（`parts/vertical.css` と同じ並び）を入れた。URL を字にしたリンクは、リンクの字が `http://`・`https://`・`www.` で始まるものとした。段落の頭の全角空白の後の開き括弧には、括弧の段落の印を付けない（投稿サイトの記法を読む前処理が空白を落とすのは S8-6）。
6. **`vs build` の 💡 は `--log` のときだけ**（§4.2 のとおり）。`vs preflight` は常に出す。横書きの本には出さない。
7. **縦書きの本で索引を止める場所は `Common.index_enabled?`** にした。前処理・索引の段・ページの並び・dedup が同じ述語を読むので、1 か所で全部が止まる。`vs index:*` も、縦書きの本では索引が無効の扱いになる。
8. **Kindle の横組みの箱の前後の空きは、`targets/kindle.css` に物理方向で書いた**（§2.5 の数え方で、手で書き直した箇所は 1 規則・宣言 2 つ）。Kindle は論理方向のプロパティを縦書きの向きで正しく解いた（箇条書きの `padding-inline-start` が `padding-top`、引用の `border-inline-start` が `border-top` に）。崩れたのは、`targets/kindle.css` が横書きを前提に物理方向で書いた囲みの `margin-top`・`margin-bottom` で、縦の流れの前後（左右）の空きが 0 になっていた。`body.vs-kindle.vs-vertical section > :is(pre, table, …)` に `margin-left`・`margin-right` を足した。`figure` は、写真を並べる記法の `figure` の規則と、平らな CSS で勝ち負けが入れ替わる（`css_layer_test.rb`）ので外した。
9. **`Css::Cascade` の論理方向と物理方向の組（横書きの前提）は、S8-4 では変えない。** 使うのはテーマの検査（`InversionCheck`）と著者の CSS の優先の処理で、縦書きの本の判定が要るのは、縦書きのテーマを検査する S8-5（`vs theme:check novel`）である。そこで組方向で表を切り替えるかを決める。

#### 確かめた結果

本書を守る確かめは、直す前のコミット（`e22f1321`）と作業ツリーで、同じ素材から B1 を組んで比べた（`scripts/build_copy.rb`・4 つの出力先・`--no-clean`）。

- PDF: 閲覧用（283 ページ）・印刷用（281 ページ）とも、違うページ 0。
- 入口の CSS（`.cache/vs/entry-*.css`）: 差 0（横書きの本は `vertical.css` を読まない）。
- 契約 HTML: 違ったのは showcase の SVG だけ（組むたびに変わる。§10.2 と同じ）。
- EPUB・Kindle 用 EPUB: 違いは画像の名前（showcase の SVG と、写真を並べる記法で合成した画像。合成した画像はバイト単位で同じ）と更新日時だけ。CSS は同じ。`spine` は `ltr` のまま。Kindle の記録は、EPUB の中身が同じなので取らなかった。
- `targets/kindle.css` の規則は、Kindle の確かめの後に足した。縦書きの本の `body` にしか当たらない（`vs-vertical`）。

縦書きは、S5 の材料のテーマ（`standard` を継いで `supports.writing_mode: [horizontal, vertical]` を足した `vtest`・`theme.style: simple`・`b6_standard`）で、前書き・4 章・付録（雛形の見本の章）・後書きの本を組んだ（§8.1 の決まり 3 のとおり `novel` は使わない）。§8.2 の機械の条件の 1〜5:

1. 4 つの出力先とも終了コード 0、🔴 は 0。🟡 は、縦書きで使えない部品の 3 件（狙いどおり。side-by-side を上下に積む形にした後は 2 件）・材料の原稿の参照の誤り 3 件・扉絵の字数 1 件（S8-3 で見た、小さい判型と技術書のテーマの組み合わせ。`style: simple` で扉絵を使わない本でも出る。S8-5 で扱う）。EPUBCheck は EPUB・Kindle 用 EPUB とも 0。Kindle の変換は Supported・Success・エラー 0（注意は `box-shadow` と表紙の W14016 だけ）。
2. 紙の寸法は 128 × 182mm（`pdfinfo` で 362.8 × 515.9pt）。
3. PDF の `ViewerPreferences` の `Direction` は `R2L`。OPF の `spine` は EPUB・Kindle 用 EPUB とも `rtl`。Kindle 用 EPUB には `primary-writing-mode` の meta がある。奇数ページのノンブルが左（`pdftotext -bbox`）。印刷用 PDF の隠しノンブルは、奇数ページ（左）で右端、偶数ページ（右）で左端＝ノド。
4. 本文・前書き・後書き・目次・本扉・部扉が縦に組まれ、権利ページは横に組まれた（§2.2 の論点 1。混ざっても、ページの進む向きと奇数ページの側は前後の文書と同じ）。柱とノンブルは横に組まれた。
5. 1 行の字数は 42 字（💡「版面: 42 字 × 17 行」と同じ）。行の間隔は 16pt で、行送り 16.15pt と合う。材料の本は段落の間に空きがあり、17 行がそろったページは無かった（小説のテーマでは段落の間の空きを 0 にする。S8-5）。

ほかに見たもの:

- 縦中横の自動は、契約 HTML で数字 1〜2 桁と `!?` を包んだ（`3.5`・`2026`・`100`・コードの中は包まない）。目次の生成も同じ。括弧で始まる段落に `vs-open-bracket` が付いた。Kindle は縦中横（`text-combine-upright: all`）と傍点（`-webkit-text-emphasis-style`）を読んだ。PDF で、ルビ・傍点・縦中横・脚注（版面の左端）が正しく組まれた。
- 縦書きで使えない部品の見極め（決めたことの 4）と、横組みの箱が紙の外へはみ出す件（決めたことの 2）は、材料の本の全ページを画像にして見た。直した後、紙の端に掛かる字は、左右に並べたままの side-by-side の 1 か所と付録の 1 か所だけになった。side-by-side は上下に積む形にして、はみ出しが無くなった。
- `rake test` 4,565 件が通った。

#### S8-5 へ渡すこと

- 括弧の段落の字下げ 0（`p.vs-open-bracket`）・段落の間の空き 0・見出しの形は `novel` で決める（材料の本では `standard` の見た目のまま）。
- 節見出しの番号（`1-1`）は、数字ごとに縦中横になる。小説の既定は `heading_numbering: none` なので、番号のある縦書きの本で要るかは後で見る。
- `vs theme:check novel` で、`Css::Cascade` の組を組方向で切り替えるか（決めたことの 9）。
- Kindle Previewer の画面で、全面の挿絵（中間生成物の `figure.vs-full-page` に前後の改ページが無い）と、横組みの箱の幅（Kindle は `calc(100% - 2em)` を落とす）を見る。S8-7 の目で見る 12 か所に入る。
- `style: simple`（扉絵を使わない）の本で、扉絵の字数の 🟡 が出る。

### 10.5 S8-5 テーマ `novel`（2026-11-22）

#### 作ったもの

- **前書きの見た目を `standard` へ移した**（§3.4 の「移した規則」の表）。移す先として、テーマが parts 層の最後に CSS を足す `parts_styles:` を `theme.yml` に足した（`Theme::Manifest`・`Theme::Resolved#parts_style_files`・`Css::EntryWriter.theme_hrefs`。`theme-contract-spec.md` §3.1）。縦書きの本の横組みの箱（`parts/vertical.css`）は `parts_styles:` の後に読む。`targets/kindle-preface.css` は消し、規則を `themes/standard/kindle.css` へ移した。
- **`themes/novel/`**: `theme.yml`（`supports.writing_mode: [vertical]`・`features: []`・`tokens:`・オプション無し）・`prose.css`（会話文の字下げ 0・行末のぶら下げ・強調は太字だけ・区切りは線を引かず 1 行空ける）・`headings.css`（章題は天から 3 字下げ・後ろを 2 行空ける・1.6 倍。節題は 5 字下げ・1.2 倍）・`page.css`（柱を明朝に）。`tokens:` は飾りの色を `#222` に、見出しの印を空に、章リードを本文と同じ大きさに。
- `BookProfile` の `novel` に `theme.name: novel` と `typography.heading.font: Noto Serif JP`。
- `Css::Cascade` が、規則の列に `base/vertical.css` があれば論理方向を縦書き（vertical-rl）の向きで物理方向へ読む（§10.4 の決めたことの 9 の答え）。`InversionCheck`（`vs theme:check` の 💡 と `--log=debug` の要素ごとの判定）と `AuthorPriority`（著者の `custom.css` を平らな CSS でも勝たせる。style 属性の読み方も）が同じ表を使う。
- `vs theme:check` は、テーマが本の組方向に対応していなければ、テーマの対応する組方向で束を組んで判定する（縦書きだけの `novel` を技術書の本で検査しても、縦に組むページとして判定する）。
- 直したこと: 扉絵の字数の 🟡 を、扉絵の機能が有効なときだけ出す（`style: simple`・小さい判型。§10.4 の持ち越し）。`theme.name` を書いていない小説の本で、`theme:` 節に `standard` のオプションの既定値が入り、「テーマ novel には無い設定です」の 🟡 が 8 件出ていた（`Common.load_config` が種類の既定のテーマの宣言を読むようにした）。`vs upgrade` は、`theme.name` を書いていない本に種類の既定のテーマ（小説は `novel`）を入れる（`BookProfile.default_for`）。
- マージの持ち込み: master の `ImageGenerator.discard_outdated_variants!`（#140）を `ThemeImageResolver` が読まずに呼んでいた（全体のテストでは隠れ、単独のテストで落ちた）。ほかの呼び出しと同じく直前で読む。master も同じ形だが、本番は loader が全部を読むので 1.x の利用者には出ない。
- テスト 9 件（`theme_test.rb` 2・`theme_commands_test.rb` 1・`author_priority_test.rb` 1・`book_profile_test.rb` 2・`upgrade_commands_test.rb` 1・`book_settings_css_test.rb` の追記 1・`trait_combination_check_test.rb` の書き直し 1）と、既存の期待値（同梱のテーマの一覧に `novel`・前書きの Kindle の規則の選択子・層の検査の許可表の置き場・`standard` の `vs theme:check` の 🟡）。

#### 仕様に無かったので決めたこと

1. **前書きの見た目は theme 層でなく parts 層の最後へ入れる（`parts_styles:`）。** theme 層へ移すと、素の `p` などが `.tip p`・`.talk-body p` などの記法の規則に層で勝ち、S2-4 でそろえた前書きの記法が崩れる（`css-layer-restructure-spec.md` §10.4 の「仕様と違えたこと」の 2 の予告どおり）。キーの名前はテーマを作る人から見えるので、了承待ちの一覧に載せた。最初は層の名前にそろえて `parts:` としたが、テーマを作る人に伝わりやすいよう、2026-11-26 にユーザーの決定で `parts_styles:` へ改めた（`styles:` と対になる名前）。
2. **部品に残したのは表の行頭寄せだけ。** 「章の部品の打ち消し」（箇条書き・図・章リード・見出しの字間）も、1.x の前書きの見た目を保つ `standard` の選択なので移した。`novel` の前書きは章と同じ見た目になる。
3. **`standard` の `vs theme:check` に 🟡 が 2 件出る。** 前書きの見出しの地のぼかし（`linear-gradient`）と下線（oklab の `color-mix`）が Kindle に届かない。前は vs の部品の規則で、層の検査の許可表に載せていた。直すと Kindle の見た目が変わる（下線が出る）ので段階の中では直さず、テストに 2 件を書いた。直すかは段階の外でユーザーが決める（`v2-migration-plan.md` §4.1 の「段階の間に、見た目を変える変更を入れる決まり」）。
4. **`novel` の規則は本文のページの body（`body:is(.chapter, .appendix, .preface, .postface)`）で絞る。** `styles:` は全部の種類の入口に入り、最初の材料では章題の規則が権利ページの見出しと本扉の書名に当たり、区切りの規則で奥付が 2 ページに割れた。
5. **見出しの書体は `tokens:` でなく種類の既定値（`typography.heading.font`）で決める。** 書体の変数は settings 層の `book-settings.css` が book.yml の `typography` から必ず書き、tokens 層のテーマの値に勝つ（§3.3 の表の「見出しの書体」は `tokens:` の向きとしていた）。前書きの色（`pages/preface.css` の `:root` の付け替え）は、`novel` の前書きにはリンクと強調しか効かないので、打ち消さずに置いた。
6. **縦書きの読み替えの判定は、規則の列に `base/vertical.css` があるか。** 縦書きの本でも奥付・権利ページは横に組む。組方向を決めるのはそのページの入口が `base/vertical.css` を読むかなので、同じ材料から判定し、呼び出し側に組方向を渡させない。
7. **`vs new` は雛形の `themes/` を全部写すので、技術書の新しい本にも `themes/novel/` が入る。** 種類ごとの雛形（S8-7 の `vs new --type novel`・`copy_to_scaffold.rb` の種類ごとの複製）で、本が使うテーマだけを写す形にする（S8-7 へ持ち越し）。

#### 確かめた結果

本書を守る確かめは、マージのコミット（`ef8d5964`）の作業ツリーと移した後の作業ツリーで、同じ素材から B1（4 つの出力先・`--no-clean --kindle-record --log=debug`）と B4（`pdf`・`epub`。r3 の写しに各ツリーの `stylesheets/`・`themes/` を重ねた）を組んで比べた。

- PDF: B1 の閲覧用（283 ページ）・印刷用（281 ページ）・B4（317 ページ）とも違うページ 0。
- EPUB: 違いは平らな CSS だけ（B1 の EPUB は前書き・後書きの 2 ファイルで、表の行頭寄せの位置が `themes/standard/preface.css` の前へ動いた。Kindle 用 EPUB は 8 ファイルで、前書きの Kindle の規則が全部の種類の束に入った）。EPUBCheck は 3 本とも 0。計算値（`css_computed_diff.rb --before ef8d5964`）は 117 文書・312 組で差 0、章の HTML を前書きに付け替えた 12 文書・36 組も差 0。
- Kindle: 中間生成物は 26,415 要素で `computedstyle`・`style` とも差 0。変換は Supported・Success。
- 要素ごとの判定（`--log=debug` の「層を外すと勝ち負けが変わる組」）は、B1・B4 の 23 行が前後で同じ。
- 前書きを移した後の `lib/` の変更（`Cascade` の読み替え・扉絵の字数の 🟡・`novel` の既定値）は、横書きの本では結果を変えない（読み替えは `base/vertical.css` を読むページだけ。🟡 は文面だけ）。

`novel` は、自作の短い小説（前書き・3 章・後書き・行の間の挿絵・全面の挿絵・脚注・ルビ・傍点・縦中横）を、`book.type: novel` だけを書いた book.yml で組んで確かめた（材料の本は scratchpad の `nbook`。消える）。

- 4 つの出力先とも終了コード 0。`vs preflight` は 🟡 0 で、💡「版面: 38 字 × 16 行」（`bunko_standard` の目安どおり）。PDF は 105 × 148mm・17 ページ。EPUBCheck は EPUB・Kindle 用 EPUB とも 0。Kindle の変換は Supported・Success・エラー 0。
- `vs theme:check novel` は 🔴・🟡 とも 0（💡 の組の論理方向は縦の向きで読まれる。`theme_commands_test.rb`）。
- 紙面: 章題・前書き・後書きの題は明朝の太字で天から 3 字下がり、会話文の段落は字下げ 0、地の文は 1 字下げ。権利ページ・奥付は横組みのまま、本扉と目次は vs の見た目のまま縦に組まれた。

#### 紙面の確認（2026-11-26 ユーザー）

- 材料の本の PDF を見て、プリセットの値（§10.3 の表）・章題の大きさと下げ・柱・目次の項目の太さ（太字のまま）を了承した。直すよう指摘されたのは目次の 2 点だけだった。
  1. 点線が行の中央でなく、字の左に寄る。`leader(dotted)` の半角の点が、縦の行では横倒しのまま組まれていた。
  2. ページ番号（`i`・`1`・`12`）が横倒し。§3.4 の「目次のページ番号は縦中横」が、まだ作られていなかった。
- **直し方**（`stylesheets/pages/toc.css` の末尾。条件は `body.vs-vertical` なので、横書きの本の目次は変わらない）: 点線は三点リーダー（`leader("…")`）で引き、行の中央に置いた。ページ番号には縦中横（`text-combine-upright: all`）を掛けた。縦中横を数字だけに掛けるため、点線は `.toc-label::after`、ページ番号は `.toc-title::after` と、別の疑似要素に分けた。
- **確かめて分かったこと:**
  - 1 つの疑似要素のまま `text-orientation: upright` にすると、`12` は縦に積まれた。`text-combine-upright: digits 2` は Vivliostyle が読まなかった。
  - 疑似要素を分けると、`leader()` は後ろに続く疑似要素の分を空けずに行の終わりまで伸び、ページ番号が次の行へ送られた。そこで、項目の行末を `padding-inline-end: 1.5em` で空け、ページ番号を `position: absolute`（縦書きの行頭＝右・行末＝下）でその空きに置いた。
  - 入れ子の節は、行末が章より 1.5em 上がった。入れ子の `ul` の `margin-inline-end: -1.5em` で、章とそろえた。
  - 節を目次に載せた写し（`toc_depth: 2` で節 2 つ）でも、章と節のページ番号が下端でそろうことを確かめた。
- `toc-label` は、vs の CSS が選ぶようになったので、契約 HTML の表で内部から保証へ移した（`html_contract.rb`。`theme-contract-spec.md` §11 の 5 で内部とした 16 種の 1 つ）。
- EPUB と Kindle 用 EPUB は目次のページを持たない（目次は nav）ので、この直しは PDF だけに効く。
- `novel` のオプション（§3.2。候補は柱の中身）は、紙面を見て要ると決まったら足す。今は置いていない。
- Kindle Previewer の画面（§10.4 の持ち越し）は S8-7 の目で見る 12 か所で撮る。

### 10.6 S8-6 投稿サイトの記法と小説の lint（2026-11-26）

#### 作ったもの

- `pre_process/web_novel_mark_transformer.rb`（`WebNovelMarkTransformer`）と前処理の段 `transform_web_novel_marks!`（条件は `plan.features.web_novel`。§5.4 の表の 5 つ）。段は行内の属性の段（`transform_inline_spans!`）の直前に置いた。傍点を `[文字]{.sesame}` にして、行内の属性の段に span にさせるため。
- `Common.web_novel?`（`notation.web_novel`）。`BuildPlan` と `vs lint` が同じ述語を読む。
- `vs lint` の読み替え: `Lint::NotationGuard.strip_notation` が、投稿サイトの記法を読む本では先に同じ読み替えを通す（ルビの親文字は見せず、傍点は字だけ、行頭の全角空白は残す）。`--fix` の修正パス（`mask_for_fix`）は投稿サイトの記法を記法ごと退避する。
- `lint/novel_checker.rb`（`Lint::NovelChecker`）: §6.2 の 6 規則。`ProseChecker.check` が、記法を読み替えた行を渡して呼ぶ。`vs lint` は `web_novel:`・`vertical:` を渡す。
- `Lint::Rulesets`: `technical`・`minimal` は小説の 6 規則を切り、`novel` は `minimal` から小説の規則だけを戻した組にした。
- テスト 25 件（`web_novel_mark_transformer_test.rb` 9・`novel_checker_test.rb` 12・`notation_guard_test.rb` 2・`rulesets_test.rb` 1・`lint_commands_test.rb` 1）と、`rulesets_test.rb` の書き直し 3（technical は小説の規則を切る・novel は minimal に小説の規則を足して技術書の用語の辞書を切ったもの・切る名前は textlint の設定の規則でもよい）。

#### 仕様に無かったので決めたこと

1. **規則の id は §6.2 の案のまま**（`novel-ellipsis-pair`・`novel-dash-pair`・`novel-space-after-mark`・`novel-period-before-bracket`・`novel-paragraph-indent`・`novel-halfwidth-digits`）。著者が `lint.disabled_rules` に書く名前なので、了承待ちの一覧に載せた。
2. **縦棒のルビの親文字は、空白・縦棒・波括弧をまたがない。** 表の区切り（`| 漢字《かんじ》 |`）を親文字の始まりと読まないため。親文字と読みの字数の上限は置かない（投稿サイトの上限は場所ごとに違い、上限を超えた書き方は投稿サイトでもルビにならないだけで、vs で読んでも崩れない）。
3. **vs のルビ `{漢字|かんじ}` は読み替えの前に退避する**（§5.4 の「`{` の中にある縦棒を親文字の始まりと読まない」）。
4. **行頭の全角空白は、段落の頭に限らず、どの行の頭でも 1 つ落とす。** Markdown では続く行も同じ段落になり、その行の頭の全角空白は段落の途中の空白になるため。
5. **小説の規則は読者が見る字で見る。** 行内のコード・URL・強調・リンク・脚注の合印・HTML・角かっこを外した後の字に当てる（`[えっ！]{.sesame}言った` の「！」の後ろは「言」）。
6. **規則 1 の中黒・句点は 3 つ以上の並びから。** 2 つの並びは区切りや打ち誤りの形が多い。
7. **規則 3 の「直後が閉じ括弧」には、`」』）〉》】〕］｝”’)]` を入れた。** 行末（行末の空白を除いた後）の「！」「？」は示さない。
8. **規則 3b の条件を見直した**（§6.2 の「1 作品で 50 件を超える規則は、条件を見直してから入れる」）。最初の条件（「。」」を全部示す）では、注文の多い料理店で 62 件、走れメロスで 55 件になった。どちらも「。」」で書きそろえた作品で、著者の選んだ表記である。1 つの章の中で、句点を付けずに閉じた括弧（前が句読点・約物・空白でない「」」）より「。」」が少ないときだけ示す形にした。句点を付けない書き方に混ざった「。」」だけが直す箇所だからである。句点を足す向きには示さない。
9. **規則 4 の「少ない側」が同数なら、全角空白の無い側を示す。** 投稿サイトの記法を読む本は、投稿サイトの書き方（全角空白で字下げ）で書く本だからである。数えるのは段落の行（箇条書き・表・見出し・引用・画像・改ページ・区切り線・HTML・囲みのマーカーを除く）。
10. **規則 5 の「横組みの箱の中」は、`parts/vertical.css` と同じ囲み**（`memo`・`tip`・`note`・`notice`・`column`・`output`・`terminal`・`diagram`・`side-by-side`・`long-table`）と表・画像の行・前付けとした。
11. **`technical` の組も小説の 6 規則を切る**（今までは何も切らない組だった）。小説の規則の名前は textlint の設定にも書き込まれるが、textlint は知らない名前を黙って無視する（本書の `vs lint` で確かめた）。

#### 確かめた結果

- **本書に触れない。** 本書は `notation.web_novel` が無効なので、段の表の条件で `transform_web_novel_marks!` は走らない（`plan_test.rb` が本書の `web_novel` を偽と確かめている）。`lint.ruleset` は `technical` で、小説の規則は切られる。`vs lint` の全指摘を、直す前（`99471788`）の写しの `bin/vs` と今の `bin/vs` で比べ、出力が同じ（どちらも指摘 0 件）。
- **誤検出の確かめ。** 青空文庫の 3 作品（宮沢賢治「注文の多い料理店」・芥川龍之介「羅生門」・太宰治「走れメロス」。ルビ付きの本文から、題名と底本の表記・入力者注を落とし、1 行を 1 段落にした）と、自作の投稿サイトの書き方の見本の章（`|`・`｜`・縦棒なしのルビ・`《《》》`・`|《`・行頭の全角空白・「！　」・「……」・「――」）を、`book.type: novel` の本で `vs lint` に掛け、指摘を全部読んだ。小説の規則の指摘は、規則 3b の見直しの後で次のとおり。
  - 注文の多い料理店: `novel-paragraph-indent` 9 件。看板の字（`RESTAURANT`・`山猫軒`）と、看板を写した後の「と書いてありました。」の 7 行。原文では前の段落の続きで、字下げしない行である。vs で組むと字下げが付くので、示すのは正しい（直すのは著者）。
  - 羅生門: `novel-period-before-bracket` 7 件（「。」」7・句点の無い「」」8 で混ざっている）。
  - 走れメロス: 0 件。見本の章: `novel-halfwidth-digits` 1 件（「120」。狙いどおり）。
  - 規則 1・2・3 は 4 章とも 0 件（青空文庫は「……」「――」と書き、「！」の後は閉じ括弧か全角空白）。
- 組み上がり（`pdf`・`epub`）: EPUB の章で、ルビは注文の多い料理店 106・羅生門 126・走れメロス 88・見本 6（見出しの中も）。縦棒は 0、行頭の全角空白は 0。見本の `《《古い》》` は `span.sesame`、`|《禁書》` は字の `《禁書》` になった。羅生門に残った `《》` 3 つは青空文庫の外字（`※`）の後で、親文字が漢字でないのでルビにしない（正しい）。

#### ユーザーの判断（2026-11-26）

実装の後、材料の指摘を読んで分かった 3 点を、ユーザーに選んでもらった。3 点ともおすすめの案に決まった。

1. **`novel` の組は `spellcheck-tech-word` を切る**（§6.2 の「`minimal` に 6 つを足す」を変えた）。技術書の用語の辞書（WEB+DB PRESS）で、小説の書き方と逆の向きに直させていた。「。」」→「」」を作品ごとに 62・7・47 件（規則 3b の見直しが効かない）、「――」→「──」（罫線の字）を 9 件、「！？」→「!?」と「！␣？」を 1 件ずつ。
2. **`novel` の組は、同梱の `prh_open_close.yml`（ひらく漢字・閉じる漢字）を `prh` から外す。** 「出来る→できる」「事→こと」「下さい→ください」「何故→なぜ」など、`prh` の指摘 106 件（3 作品で 6・37・63 件）は全部この辞書の語だった（外した後に 0 件）。小説では漢字とかなの選び方は著者の表記である。`prh` の指摘はどれも規則の名前が `prh` で、`lint.disabled_rules` では辞書ごとに切れない（`prh` を切ると、著者の `textlint_rewrite.yml` と誤字の辞書まで止まる）。そこで規則の組が外す辞書の表（`Lint::Rulesets::DICTIONARY_TABLE`）を作り、`vs lint` が実行時の textlint の設定の `prh.rulePaths` から除く（`LintRunner#drop_ruleset_dictionaries!`）。外すのは同梱の辞書だけで、著者の辞書は同じファイル名でも残す。
3. **投稿サイトの記法を読む本では、空行を挟まずに続く地の文の行を 1 行 1 段落にする**（§5.4 の表に行を足した）。投稿サイトの原稿は段落の間に空行を入れないことが多い。Markdown のままでは続く行が 1 つの段落になり（行は `<br />` でつながる）、2 行目からの行頭の全角空白を落とすので、字下げが消え、会話の行に括弧の段落の印も付かなかった（見本で確かめた）。前処理が行の間に空行を足す（`WebNovelMarkTransformer.split_paragraph_lines`）。囲みの中・HTML のかたまりの中・コードの中・前付けと、行をまたぐ Markdown の形（箇条書きと続きの字下げ・表・引用・脚注の定義・定義の説明・setext 見出しの下線）と、行末の明示の改行（空白 2 つか `\`）の後は分けない。足した行の分だけ後ろの行番号はずれるが、後の段の指摘は原稿から行番号を引き直す（`warn_math_errors`・`warn_missing_glyphs!`）。`vs lint` の読み替えでは分けない（行番号を原稿と同じに保つ）。

反映した後の確かめ:

- 材料の本の `vs lint` は、日本語校正の指摘が 371 件から 18 件になった（小説の規則 17・`kansuji-counter-suffix` 1）。残りはスペルチェックの 2 件（`WILDCAT`・`Sentimentalisme`。原文の欧文）。
- 空行を入れない見本（5 行が続く章）を組み、EPUB の章で 5 つの `p` に分かれ、会話の 2 行に `vs-open-bracket` が付いた。
- 本書の `vs lint` の出力は、直す前（`99471788`）と同じ（指摘 0 件）。`rake test` 4,606 件が通った。

### 10.7 S8-7 雛形と完了の確かめ（2026-11-27〜）

#### 作ったもの

- `scaffolds/novel/`（小説の雛形の本の正典）: `config/book.yml`（小説で意味のあるキーだけ）・`catalog.yml`・`spellcheck_user_dictionary.yml`、原稿 4 つ（前書き「この本について」・宮沢賢治「注文の多い料理店」・付録「記法の見本」・後書き）、挿絵 2 枚（字の無い SVG。森の中の山猫軒・かぎ穴から青い眼玉がのぞく扉）。共通の部分（`stylesheets/`・`themes/`・`templates/`・`covers/`・`package.json`・`node_modules`・`config/` の設定ファイル）は直下への相対のリンクで持ち、`cd scaffolds/novel && ../../bin/vs build` で組める（`v2-architecture-spec.md` §2.6）。
- `lib/project_scaffold_types/novel/`（配る差分）と `scripts/copy_to_scaffold.rb` の種類ごとの複製。リンクは写さない。`book.yml` は vs new が置換する値（書名・副題・著者・発行者・プロジェクト名）を `{{…}}` にする。表紙の下敷きは、小説の判型（文庫・B6・新書・四六）のぶんを差分に入れる（A4・A5・B5 は共通の雛形にある）。
- `ScaffoldTypes`（`scaffold_types.rb`）: 種類の雛形を一か所で解く。共通の雛形に種類の差分を重ね、差分を持つ種類には共通の雛形の著者のデータの見本（`contents/`・`images/`・`codes/`・`data/`）を写さない。テーマは種類の既定のテーマだけを写す（技術書の新しい本に `themes/novel` が入らなくなった。§10.5 の決めたことの 7）。`book.type` を読むので `book_type_usage_test.rb` の許可に足した。
- `vs new --type <種類>`（既定 `techbook`）。雛形の無い種類は、作れる種類を示して止まる。
- `vs upgrade` が `book.yml` に足す新しいキーと、lock の `book_keys` は、本の種類の雛形の `book.yml` から取る（`v2-migration-plan.md` §5.1）。小説の本に技術書の索引の節などを足さない。
- 小説の既定値（`BookProfile`）に `legal.disclaimer`（「この物語はフィクションです。…」）と `legal.trademark`（空）。権利ページは文の空いた節を載せない（`CreateCommands#execute_legalpage`。技術書は両方書いてあるので、生成する文は前とバイト単位で同じ）。
- `scripts/build_copy.rb` は、リンクをたどって中身を写す（`cp -RL`）。
- テスト 13 件（`new_commands_test.rb` 3・`scaffold_types_test.rb` 4・`legalpage_sections_test.rb` 2・`book_profile_test.rb` の (2) 1・`novel_checker_test.rb` 1・`vertical_parts_check_test.rb` の追記 1・`cover_size_test.rb` の式の直し 1）。

#### 仕様に無かったので決めたこと

1. **種類の差分は、著者のデータの領域と `book.yml`・`catalog.yml` と表紙の下敷きだけ。** 共通の雛形は 108MB（`stylesheets/` が 92MB）あり、種類ごとに丸ごと持てない。`vs upgrade` は著者のデータの領域に触れず、テーマは本が使うものだけを足すので、`vs upgrade` が種類を知る必要があるのは新しいキーの手本だけになる。
2. **差分の置き場は、共通の雛形と同じ階層の `project_scaffold_types/<種類>/`。** 共通の雛形の場所から引くので、テストが作る仮の雛形では差分が無く、技術書として扱われる。
3. **差分の小説の表紙の下敷きは `vs upgrade` で更新しない。** lock は共通の雛形のファイルだけを記録する。下敷きは著者が画像を描く手本で、更新が要ることはまれである。
4. **作品の原稿は、青空文庫の本文の書き方（`｜`・`《》` のルビ・行頭の全角空白）のまま置く。** 雛形の `notation.web_novel: true` で読む。字下げの囲み（扉や看板の字）は引用 `>` にした。囲みの後に続く行（原文では前の段落の続き）には、ほかの段落にそろえて行頭に全角空白を足した。底本の表記は作品の終わりに `:::{.text-right}`（縦書きでは地付き）で置き、年月日は漢数字にした（半角の数字が横に倒れないよう）。
5. **付録「記法の見本」は、原稿の書き方を行内のコードで示す。** 縦書きの本ではコードの囲みが横組みの箱になり、1 行のコードでも 1 ページを使う（§10.4 の決めたことの 2）。囲みで示した最初の版は付録が 18 ページ、本全体が 44 ページになり、行内のコードにして 4 ページ・30 ページになった。
6. **`novel-paragraph-indent` は、囲みの中の行と脚注の定義を数えない**（§10.6 の決めたことの 9 を広げた）。雛形の底本の表記（地付きの囲み）と付録の脚注で誤検出した。
7. **雛形の本は自分の `spellcheck_user_dictionary.yml` を持つ**（`noriko`・`saito`・`wildcat`。原文の看板の字と校正者の名前）。リンクのままだと、本書の辞書に小説の語が入る。
8. **Apple Books の縦書きの本の挿絵の幅（2026-11-28）。** Apple Books は見開きで組むと、`100vw` と `%` の幅を 2 ページ分を基準に解く。雛形の本で、全面の挿絵（扉の絵）がページの境目で割れ、その章の 2 ページ分の本文と行の間の挿絵が画面から消えていた。`{width=70%}` の家の絵も境目で割れた。`targets/epub.css` で、クリーン EPUB の全面の挿絵の幅を `auto` にし（縦書きでは画像の幅、横書きでは 1 ページの幅）、縦書きのクリーン EPUB の行の間の図の幅の上限を `40vw` にした（ユーザー判断。1 ページずつ組む画面では、著者の書いた幅より小さく出る）。PDF は `100vw` のまま（Vivliostyle では版面の幅）。Kindle は 1 ページずつ組むので崩れず、変えない（`:not(.vs-kindle)`。中間生成物は差 0）。
9. **紙面の確認で直した 2 点（2026-11-28 ユーザー判断）。** (1) 引用の線を引かない。縦書きでは `parts/prose.css` の `border-inline-start` が字の上の灰色の線になる。テーマ `novel` の `prose.css` で外し、字下げだけで地の文と分ける（PDF は N1 の 10 ページ・Kindle は 14 か所の引用）。(2) 権利ページに絵文字のクレジットを載せない。テーマ `novel` は見出しの印（Twemoji から作る画像）を出さず、小説の本は Twemoji を使わない。小説の既定値に `legal.twemoji: ""` を足した（空の節は載せない。商標の文と同じ扱い）。原稿に絵文字を書いた小説は Twemoji の画像になるので、そのときは `legal.twemoji` にクレジットを書く（雛形の `book.yml` の注記）。

#### 小説の判型の行数を直した（2026-11-27 ユーザー判断）

雛形の本の PDF の行を数えると、文庫は 1 ページ 15 行で、目安の 16 行より 1 行少なかった。B6・新書・四六も 1 行ずつ少なかった（字数は目安どおり）。S8-3 は余白を「行送り ×（行数 − 1）＋ 字の大きさ」で求めたが、組版（CSS）は最後の行も含めて 1 行ごとに行送り 1 つ分の幅を取る。文庫の版面の幅 232.4pt に、16 行（16 × 14.85pt ＝ 237.6pt）は入らない。

- ユーザーの判断で、小口を約 2mm 狭めて目安の行数にした（文庫 10→8mm・B6 16→14mm・新書 10→8mm・四六 15→13mm。`*_custom` も同じ）。ノドは変えない（13mm 以上）。
- 版面の 💡（`Build::TextGridNotice`）の行数を ⌊版面の幅 ÷ 行送り⌋ に直した。前の式では、小口 10mm の文庫で 16 行と示していた。
- 確かめ: 「羅生門」（引用の無い地の文）を 4 つの判型で組み、1 ページの行数が文庫 16・B6 17・新書 15・四六 17 になった。1 行の字数は目安どおり（行末の句読点のぶら下がりで 1 字多い行がある）。

#### 確かめた結果（§8.2）

小口を直した後の `scaffolds/novel/` の本を、4 つの出力先で組んだ（`scripts/build_copy.rb --kindle-record`）。

機械で見るもの:

1. 4 つの出力先とも終了コード 0。ビルド・`vs preflight`・`vs lint` の 🔴・🟡 は 0。
2. PDF の紙の寸法は 297.6 × 419.5pt（105 × 148mm）。
3. PDF の `Direction` は `R2L`。OPF の `page-progression-direction` は EPUB・Kindle 用 EPUB とも `rtl`、Kindle 用 EPUB に `primary-writing-mode` の meta がある。奇数ページのノンブルは左。印刷用 PDF の隠しノンブルは、奇数ページで右端・偶数ページで左端（どちらもノド）。
4. 本文は縦に組まれた（1 行の字の x がそろい、y が増える）。
5. 本文だけのページで 38 字 × 16 行（💡「版面: 38 字 × 16 行」と同じ）。
6. EPUB の章に `span.tcy`（17）・`span.sesame`（2）・`ruby`（109）・`p.vs-open-bracket`（78）・`figure.vs-full-page`（1）がある。
7. EPUBCheck は EPUB・Kindle 用 EPUB とも致命・エラー・警告 0。
8. KPF ができ、Enhanced Typesetting は Supported・変換は Success・エラー 0。

目で見るもの（PDF の全 30 ページ・Kindle Previewer の全 17 画面・Apple Books の見開き 13 画面と 1 ページの表示 22 画面を撮った）: 本扉・目次・章の始まり・地の文と会話文・ルビ・傍点・縦中横・行の間の挿絵・全面の挿絵・脚注・後書き・奥付。EPUB と Kindle は本扉と目次のページを持たない（目次は nav）。全面の挿絵は Kindle でも 1 ページに 1 枚で組まれた。Apple Books では挿絵が割れ、本文が消えたので直した（上の決めたことの 8）。Apple Books は、書名を `vs-test` で始めた写しで撮り（基準の `VERSIONS.md` の「Apple Books」の手順）、撮った後にユーザーがライブラリから消した（直す試しの写しを含めて 6 冊）。

#### テストと gem の大きさ

- `rake test:release` の 7 段（2026-11-28）: `test` と `test:standard` は 4617 件、`test:layout` 7 件・`test:targets` 19 件・`test:notation` 7 件・`test:manual` 14 件・`test:package` 4 件で、すべて緑。最初の `test` と `test:standard` で落ちた 5 件（堅牢性のテストが `expand_scaffold` を 3 つの引数で呼ぶ）は、種類の既定値を持たせて直した（`abfaf971`）。
- 走らせ直した `test` で、種 21972 のとき既定値のテストが 1 件落ちた。小説の本を読むテスト（`book_profile_test.rb` の 6 つと `legalpage_sections_test.rb`）が、`load_config` の覚えたテーマの宣言（`Common` の `@theme_specs`。小説は `novel`）を戻していなかった。テストの側で戻した（`9dac0fb4`）。種 21972 で走らせ直して緑。
- `gem build` の大きさは 57.2MB（1.0.2 は 56.6MB。1% 増え、`v2-migration-plan.md` §2.4 の 11 の上限（2 倍）の内）。

#### 基準 r4

`cf1adf93`（挿絵の直しの後）で B1〜B5 と N1 を組んだ。r3 との差と、二度組んだ確かめは、基準の `VERSIONS.md` の「r4」に書いた。r3 との差は、どれも説明がつく（S11a の前書きの章リード・master から取り込んだ原稿の 22・44・93 章と改善案 #138〜#140・#143・S8 で足した CSS・道具の版）。
