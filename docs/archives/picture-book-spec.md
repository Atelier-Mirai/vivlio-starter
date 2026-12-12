# 絵本（固定レイアウトの経路・原稿の形・テーマ `picture-book`・雛形）

> 作成日: 2026-11-17
> ステータス: **実装済み**（段階 S9。S9-0〜S9-7 と KDP の確かめは 2026-12-11 までに完了・了承。KDP の結果は `v2-feasibility-notes.md` §4.2。リンクの箱を押せるかは S10 の初めに確かめる（`video-spec.md` §0 の表の「Kindle の固定レイアウト」）。実装記録は §11）
> 対象: 絵本を固定レイアウトで `pdf`・`print_pdf`・`epub`・`kindle` の四つに組むための、原稿の形・契約 HTML・寸法と見開き・出力先・段の表・既定のテーマ `picture-book`・雛形 `scaffolds/picture_book/`
> 出自: `v2-s9-picture-book-consultation.md` §4（2026-11-17・Fable）。確かめの点（§0 の末尾）は同日にユーザーが「勧めのとおり」と答えた。段階の順と判断の線は `v2-plan-review-consultation.md` §4
> 組になる仕様書: `v2-architecture-spec.md`（§3.5 の固定レイアウトの経路・§4 の出力先）・`theme-contract-spec.md`（§2.7 の固定レイアウトの契約 HTML）・`video-spec.md`（動画。S10）・`v2-migration-plan.md`（段階の順・基準・判断の線）

---

## 0. 決定の一覧

| # | 問い | 決定 | 節 |
| :--- | :--- | :--- | :--- |
| 1 | 小段階 | S9-0（入口の確かめ）と S9-1〜S9-7。本書と小説の出力を組んで比べるのは S9-1 と S9-7 | §9.2 |
| 2 | 入口の確かめ | 手で作る 2 つの EPUB（A: 実体の文字を重ねる・B: ページを画像にする）を、ユーザーが KDP のプレビューで見る。製品のコードは書かない | §9.1 |
| 3 | S8b・S8c との順 | 入れ替えは自由のまま。`vs furigana`（S8c）を S9 の前提にしない。雛形の絵本の振り仮名は手で書く | §1.2 |
| 4 | 原稿の形 | 1 ファイルに複数ページ。ページは `@page`・`@spread` の行で区切る。`catalog.yml` は `CHAPTERS:` だけを使う | §2.1 |
| 5 | ページの記法 | 絵は `@page` の属性、文字は `:::{.text}` の箱。位置は名前（`.top`・`.bottom` など）か、ページに対する割合（`x=`・`y=`・`w=`） | §2.2 |
| 6 | ページで使える記法 | 段落と行内の記法だけ（ルビ・強調・傍点・縦中横・改行）。ほかは 🟡 | §2.3 |
| 7 | 重ねる文字 | PDF とクリーン EPUB は実体の文字。**Kindle は、閲覧用 PDF のページを画像にして並べる** | §2.4 |
| 8 | 寸法 | 判型は `page.use` のまま。`viewport` は判型を 96dpi の px に直した値。絵本の既定は今ある `b5_standard`（縦）。横長と正方形のプリセットを 3 つ足す | §4.1 |
| 9 | 画像の大きさ | クリーン EPUB は今の上限（長辺 2048px・WebP）。Kindle のページの画像は長辺 1920px の JPEG。大きさは出力の一覧に示し、100 MB を超えたクリーン EPUB は 🟡 | §4.2 |
| 10 | 見開き | 1 枚の絵を左右のページが半分ずつ見せる。どの出力先でも同じ作り。縦書きの絵本は S9-6 で扱う | §4.3 |
| 11 | 出力先の宣言 | §5.1 の表。`css_form` に `:none`、`packager` に `:fixed_epub`・`:fixed_epub_images` を足す | §5.1 |
| 12 | 入稿用 PDF | 組み直し。絵は塗り足しまで拡大して流用する（表紙の `cover_bleed: scale` と同じ）。本文の画像の CMYK 化は 2.0 では行わない | §5.3 |
| 13 | 表紙 | 今の `covers/` の仕組みのまま。ページの並びに表紙を入れない | §5.4 |
| 14 | テーマ | 名前は `picture-book`。位置と寸法は vs の CSS、見た目だけをテーマが書く。オプションは最初は置かない | §7 |
| 15 | 確かめ | 機械で見る条件 9 つと、目で見る 8 か所。絵本の基準 P1 を S9 の完了で作る（r6） | §9.3・§9.4 |
| 16 | 動画 | どの種類の本でも使える。仕様は `video-spec.md`（S10） | `video-spec.md` |
| 17 | 読み上げ・音声・色の管理・絵本の分冊 | 2.0 の後へ回す。固定レイアウトの分冊は 🔴 で止める | §1.3 |

**ユーザーの確かめ（2026-11-17・「勧めのとおり」）。** (2) 絵本の既定の判型を B5 の縦にする。(3) Kindle の絵本を「ページの画像」で作り、Kindle では文字の検索と読み上げができない。(4) 雛形の絵を、スクリプトで作る単純な図形の絵にする。(5) 縦書きの絵本は、遅れた場合に 2.0 の後へ回してよい。(1) の S9-0 の KDP のプレビューは、ユーザーが行う（§9.1）。

---

## 1. 範囲と前提

### 1.1 すでに決まっていること（4 本の仕様書から）

- 絵本も動く絵本も `pdf`・`print_pdf`・`epub`・`kindle` の四つで出す（`v2-design-research-brief.md` §5）。動く絵本は種類にしない。`picture_book` に動画の記法を使った本である（`v2-architecture-spec.md` §2.1）。
- 固定レイアウトの経路（`v2-architecture-spec.md` §3.5）: L1 は「ページの並び」を返す。L2・L3 は `build page spreads` の段で、ページごとに寸法の決まった 1 枚の HTML を作る。契約 HTML は、`body` に `vs-fixed` とページの種類のクラス、`head` にページの寸法の `viewport`（`theme-contract-spec.md` §2.7）。L4 は同じ仕組みで、変換の並びが固定レイアウト用。L5 の PDF は Vivliostyle（判型＝ページの寸法）、EPUB は vs が自分で梱包する。章の番号の範囲（`00`・`01–89`・`90–98`・`99`）は固定レイアウトに持ち込まない。
- 固定レイアウトの EPUB は Kindle Previewer で KPF にできない（4 版とも Mobi になる。Enhanced Typesetting はリフロー型だけ）。KDP は固定レイアウトの本を EPUB で受け付ける。`kindle` は KPF にせず EPUB を出す（`<名前>-kindle.epub`。KDP へはこの EPUB を出す）。
- 動画の実験（`v2-feasibility-notes.md` §5）: Kindle Previewer は `<video>` をエラーにする。Apple Books は H.264 と HEVC を再生する。Kobo は iOS と Android のアプリだけ。
- Web 出力（PWA）は 2.0 では作らない（`v2-architecture-spec.md` §4.6）。
- 絵本の既定のテーマは vs が `theme-contract-spec.md` §3.5 の範囲の CSS で書く（同 §6.4）。
- `book.type`・`page.layout` は本全体で一つで、分冊の巻ごとには変えない（`v2-architecture-spec.md` §5.4）。

### 1.2 段階の順

- 着手は S8 の後（`v2-migration-plan.md` §2.1）。S9-0（KDP の確かめ）は製品のコードに触れないので、S8 の間に行ってよい。答えが早いほど、S9-5 の作り方が早く決まる。
- S8b・S8c との入れ替えは自由。`vs furigana`（S8c）を S9 の前提にしない。雛形の絵本の振り仮名は手で書く。

### 1.3 2.0 で扱わないもの

- 読み上げ（EPUB の Media Overlays）・音声・絵の色の管理（CMYK）・塗り足しつきの絵・自動再生・ページごとの字数の表示（`PLANNED.md`）。
- 固定レイアウトの分冊。S9-1 で 🔴 にする（確かめる面を増やさないため）。

---

## 2. 原稿の形

### 2.1 1 ファイルに複数ページ

絵本は 16〜32 ページで、1 ページの文字は数行である。1 ファイル 1 ページにすると、文字を通して読み直すことも、ページを入れ替えることも手間になる。ファイルを分けるのは自由で、`catalog.yml` の `CHAPTERS:` に並べた順につなぐ（場面ごとに分ける使い方）。`PREFACE:` などのほかの区分は固定レイアウトでは使えず、書いてあれば 🔴。ファイル名の番号の範囲（`00`・`90`〜`99`）にも意味を持たせない。

### 2.2 ページの区切りと文字の箱

行頭の `@page` と `@spread` で区切る。今の `@pagebreak` と同じ「行の指示」の形で、ページが原稿の単位であることが一目で分かる。

```markdown
@page image=images/p01.jpg alt="森の入り口に立つ、まるくん"

むかし むかし、{森|もり}の おくに……

@spread image=images/p02-03.jpg alt="夜の森"

:::{.text .left .bottom}
まるくんは あるきました。
:::

:::{.text .right x=55% y=10% w=35%}
「だれか いますか」
:::

@page

えの ない、もじだけの ページです。

@page colophon
```

| 書き方 | 意味 |
| :--- | :--- |
| `@page image=… alt=…` | 1 ページ。絵はページいっぱいに敷く。`fit=contain` で、切らずに収める（既定は、ページを覆うように切る） |
| `@spread image=… alt=…` | 見開きの 2 ページ。1 枚の絵を左右に半分ずつ見せる |
| `@page`（属性なし） | 絵の無い、文字だけのページ |
| `@page colophon` | 奥付。vs が、今の奥付と同じ中身を作る。**置いた場所にだけ作る**（置かなければ奥付は無い） |
| `@page blank` | 白いページ |
| `title="…"` | そのページを、EPUB の目次（`nav`）と PDF のしおりに載せる題。付けたページだけが載る |
| 区切りの後の、箱に入れない段落 | テーマの決めた既定の位置の箱に入る |
| `:::{.text 位置}` … `:::` | 文字の箱。位置は名前（`.top`・`.bottom`・`.center`・`.left`・`.right` と、その組み合わせ）か、`x=`・`y=`・`w=`（箱の左上と幅。ページに対する割合）。見開きでは `.left`・`.right` でページを選び、割合はそのページに対するもの |

- 位置を割合で書くのは、PDF（mm）と EPUB（px）で同じ値が使え、判型を変えても釣り合いが保たれるためである。名前の位置は、割合を考えなくても書けるようにするためのものである。細かい見た目（箱の地の色など）は、箱にクラスを足して `custom.css` で書ける（`:::{.text .bottom .mybox}`）。
- 本扉と権利ページは、vs が作らない。絵本の本扉は絵であり、著者が 1 ページとして書く。奥付だけを vs が作るのは、書誌（`book.yml`）から組める定型の中身だからである。
- 記法の型は、`notation-implementation-guide.md` に「ページの単位（固定レイアウト）」の節を足して載せる。型の記号は、S8 で足す D 型・E 型の次にする。
- **絵に `alt` が無ければ 🟡**（原稿の行を指す）。絵本は絵が中身なので、読み上げと Kindle の画像のページ（§2.4）の代わりの文になる。
- 記法の名前（`@page`・`@spread`・`colophon`・`blank`・`fit=`・`title=`・`.text` と位置のクラス）は著者から見える名前で、S9-2 で確定したら了承待ちの一覧に載せる（`v2-migration-plan.md` §4.1）。

### 2.3 ページで使える記法と、通し方

段落と、行内の記法（ルビ・強調・太字・傍点・縦中横・行内の属性・行末の改行）だけとする。見出し・箇条書き・表・コード・数式・脚注・相互参照・索引の印・囲みは、固定レイアウトの本では 🟡 で「絵本のページでは使えません」と示し、文字として組まない（落とす）。理由は、ページの中の文字は位置の決まった小さな箱で、あふれても次のページへ送れないからである。

- 通し方: ファイルごとに、`@page`・`@spread`・`:::{.text}` を入れ物の HTML に置き換えてから、今の前処理 → VFM → 後処理のうち行内の記法に関わる段だけを通し、最後にページごとの HTML に分ける。**段の選び方（S5-4 の `STEPS` に「固定レイアウトでも走る」の印を足すか、固定レイアウト用の短い並びを別に持つか）は S9-2 で Opus が決める。** 軸は「走る段が 10 以下なら別の並び」。どちらでも、記法の実装を二重に持たない。
- 文字が箱からあふれたかは、PDF を組んだ後で見る（S9-3。箱の高さと、中の文字の最後の行の位置を `pdftotext -bbox` で比べ、あふれたページを 🟡 で示す）。難しければ、あふれの検出は 2.0 の後へ回してよい（Opus が決めて記録する）。

### 2.4 重ねる文字

PDF とクリーン EPUB は実体の文字で組む。検索・読み上げ・文字の選択ができ、`vs furigana` の結果もそのまま使える。**Kindle は、閲覧用 PDF のページを 1 枚ずつ画像にして並べる。** 理由は三つある。

1. Kindle の固定レイアウトで、重ねた文字が PDF と同じ位置・同じ書体で出るかは、端末の種類（電子ペーパー・タブレット・スマートフォン）ごとに確かめる手段が無い。画像なら、紙面が PDF と同じになることが作りで決まる。
2. 道具がすでにある（`vs pdf:pages` の PDF → JPEG）。`kindle-fixed-layout-ideas.md` の実装の素描がそのまま使える。
3. 動画のポスター画像（S10）も、PDF で置き換えた後の紙面がそのまま Kindle に届く。

失うのは、Kindle での文字の検索と読み上げ、文字の拡大（Amazon の指針の `RegionMagnification`）である。絵本の文字は大きく組むものなので、2.0 では受け入れる（2026-11-17 ユーザー了承）。画像の `alt` には、そのページの絵の `alt` と文字をつないだものを入れる。S9-0 で A が通れば、2.0 の後で実体の文字に替える余地が残る。

---

## 3. 契約 HTML（固定レイアウト）

1 ページが 1 枚の HTML。保証する要素とクラスの表は `theme-contract-spec.md` §2.7（契約 HTML の正典）にある。

- 位置を `style` の変数で渡すのは、vs の CSS（`base/fixed.css`）が 1 つの規則で読め、Kindle 用の CSS の制約（`var()` を解く）に触れないためである（Kindle は画像なので CSS を持たない。クリーン EPUB と PDF は `var()` を解する）。
- 足すだけなので、契約の版は上げない（`theme-contract-spec.md` §2.7）。`HtmlContract` に、`theme-contract-spec.md` §2.7 の表のクラスを足す（S9-2）。

---

## 4. 寸法・画像・見開き

### 4.1 判型と `viewport`

- **判型は `page.use` のプリセットで決める（今と同じ）。** 固定レイアウトで読むのは紙の大きさと、基準の字の大きさだけで、余白と行送りは読まない。
- **`viewport` は、判型を 96dpi の px に直した値にする**（B5 は 688 × 971）。CSS の 1mm は 96/25.4 px なので、同じ HTML と CSS が、Vivliostyle の PDF（`@page` の大きさ＝判型）と EPUB（`viewport`）の両方でそのまま同じ釣り合いに組まれる。寸法を二つ持たない。
- **絵本の既定の判型は、今ある `b5_standard`（B5 の縦）にする**（2026-11-17 ユーザー了承）。同人誌の印刷所は A5 と B5 の縦が標準で、横長と正方形は特別な扱いになることが多い。電子では、縦のページを 2 枚並べた見開きが、横向きのタブレットの画面にそのまま合う。
- **足すプリセットは 3 つ**: `b5l_standard`（B5 の横・257 × 182）・`a4l_standard`（A4 の横）・`sq210_standard`（210mm の正方形）。`Common::PAGE_SIZES` と `config/page_presets.yml` に、S8-3 と同じ足し方で入れる（S9-1）。値（基準の字の大きさ）は S9-6 でテーマと一緒に決め、ユーザーが紙面を見て了承する。

### 4.2 画像の大きさ

著者は印刷の解像度の絵を 1 枚だけ用意する。出力先ごとに vs が縮める。

| 出力先 | 絵の大きさ |
| :--- | :--- |
| `pdf` | 今の画像の最適化のまま |
| `print_pdf` | 元の絵のまま（縮めない） |
| `epub` | 今の上限（長辺 2048px）で WebP。見開きの絵は、2 ページぶんなので長辺 4096px まで |
| `kindle` | ページの画像は長辺 1920px の JPEG（品質 85）。定数とする |

- **大きさの知らせ。** 出力の一覧に、EPUB と Kindle 用の EPUB の大きさを示す。クリーン EPUB が 100 MB（Kobo の上限）を超えたら 🟡（`v2-architecture-spec.md` §4.5 の決めを、動画の無い絵本にも当てる）。
- Kindle の 1920px と品質 85 は、雛形の本の大きさを S9-5 で測って、1 ページ 400 KB を大きく超えるようなら下げる（Opus が決めて記録する）。

### 4.3 見開きと綴じの向き

- **見開きは、1 枚の絵を左右のページが半分ずつ見せる。** 2 ページぶんの 1 枚の HTML にはしない。PDF（単ページ）・入稿用 PDF（単ページ）・EPUB（`page-spread-left`・`page-spread-right`）・Kindle の画像のページが、どれも同じ作りになるためである。リーダーによっては左右のページの間に細い線が見えるが、受け入れる。
  - `@spread` が偶数ページ（左綴じなら左のページ）から始まらないときは 🔴 で、「前に 1 ページ足すか、`@page blank` を入れてください」と示す。表紙はページに数えないので、本文の 1 ページ目は奇数ページ（1 枚だけで見える側）である。
  - 文字の箱は、左右どちらかのページに置く。ノドをまたぐ箱は書けない。
- **綴じの向きは `traits.binding` を読む。** 右綴じ（縦書き）では、見開きの絵の右半分を先のページが見せる。
- **閲覧用 PDF** は単ページのまま出し、見開きで開くよう `PageLayout`（左綴じは `TwoPageRight`、右綴じは `Direction` と合わせる）を書く。qpdf で 1 か所書けば済むなら入れ、手間が大きければ入れない（Opus が決めて記録する）。

---

## 5. 出力先

### 5.1 宣言

`OutputTarget.for(id, traits)` が、`traits.fixed?` のときに次を返す。

| 出力先 | `transforms` | `css_form` | `finalizers` | `assets` | `packager` |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `pdf` | なし | `:layered` | なし | 画像はそのまま | `:vivliostyle_pdf` |
| `print_pdf` | なし | `:layered` | なし | 画像はそのまま（縮めない） | `:print_pdf`（組み直しだけ。導出しない） |
| `epub` | 固定レイアウト用（S9 では `MarkBody` に当たる 1 段だけ。動画の段は S10） | `:flat` | `AuthorPriority` → `InversionReport` | WebP・`<video>` | `:fixed_epub` |
| `kindle` | なし（HTML を使わない） | `:none`（新しい値。CSS を持たない） | なし | JPEG | `:fixed_epub_images` |

- `body_classes` は `vs-fixed`（どの出力先でも契約 HTML に付いている）に、`epub` では `vs-epub` を足す。
- クリーン EPUB に平らな CSS を渡すのは、リフローと同じ理由（層を外した CSS はどのリーダーでも同じに読まれる）。`custom.css` を勝たせる段もそのまま使える。
- `kindle` は閲覧用 PDF を材料にするので、`output.targets` に `pdf` が無くても、閲覧用 PDF を組む（`BuildPlan#viewing_pdf?`。入稿用だけを選んだ本が閲覧用を組むのと同じ扱い）。

### 5.2 vs が作る固定レイアウトの EPUB

`build/epub/fixed_package.rb`。`epub` と `kindle` で同じ梱包を使い、ページの中身（XHTML と CSS か、画像 1 枚か）だけが違う。

| 項目 | 中身 |
| :--- | :--- |
| OPF | `rendition:layout` は `pre-paginated`、`rendition:spread` は `landscape`、`rendition:orientation` は `auto`。`spine` の `page-progression-direction`（`traits.binding`）と、各 `itemref` の `page-spread-left`・`page-spread-right`。書誌と識別子は今の EPUB と同じ出どころ（`Epub::Opf` の識別子の安定化を使う） |
| Kindle だけ | Amazon の固定レイアウトの指針のメタデータ（`fixed-layout`・`original-resolution`・`orientation-lock`・`primary-writing-mode`・`book-type`）。**どれを書くかは S9-0 で通った版に合わせる** |
| `nav` | `title=` の付いたページだけを目次に載せる。1 つも無ければ、最初のページだけを載せる（`nav` は必須のため）。`landmarks` に表紙と本文の始まり |
| 表紙 | 今の表紙の画像（`covers/`。`output.epub.embed`・`output.kindle.embed` の決めも今のまま） |
| ページ（`epub`） | 1 ページ 1 枚の XHTML・平らな CSS 1 枚・WebP の絵・書体 |
| ページ（`kindle`） | 1 ページ 1 枚の XHTML で、中は画像 1 枚（と、S10 のリンクの箱） |
| 書体（`epub`） | **文字の箱で使う書体を同梱する。** 固定レイアウトでは、読者の端末の書体で組むと箱から字があふれる。`VariantGlyphFont` と同じ ttfunk の部分集合で、使った字だけにする。部分集合を作れない書体（TTF でないもの）は丸ごと同梱し、大きさを出力の一覧に示す。書体の利用の条件は著者が確かめるもので、マニュアルに書く（`v2-migration-plan.md` §2.4 の 14） |
| 梱包 | `mimetype` を無圧縮で先頭に置く zip。素材は、種類（MIME）つきの一覧で受ける形にしておく（S10 で動画がそのまま入る） |

- 合わせる指針は、クリーン EPUB は EPUB 3 の規格と Apple Books の Asset Guide、Kindle は Amazon の指針とする。Kobo は規格どおりの固定レイアウトを読むので、別の作りを持たない。

### 5.3 入稿用 PDF

固定レイアウトの本は、閲覧用 PDF から導出せず、組み直す（今の `full_bleed` の経路。`output.print_pdf.full_bleed` の値に関わらず）。

- **塗り足しは、vs が絵を塗り足しの端まで拡大して作る。** 表紙の `cover_bleed: scale` と同じ考え方で、著者は判型どおりの絵を用意すれば済む。B5 で 3mm の塗り足しなら、絵は 3% ほど大きく刷られる。文字の箱の位置は変わらない。
- 塗り足しを含めた絵を著者が用意する形（表紙の `_bleed` の画像に当たるもの）は、2.0 では作らない。要望が出たら足す（`PLANNED.md`）。
- 本文の画像の CMYK 化は 2.0 では行わない（今の技術書と同じく RGB のまま）。`PLANNED.md` に「本文の画像の CMYK 化（絵本ではとくに要る）」の項を足した。
- 印刷に出す本でページ数が 4 の倍数でないときは、💡 で知らせる（中綴じでは 4 の倍数が要る。止めはしない）。

### 5.4 表紙

今の `covers/` の仕組みのまま使う。絵本の表紙は絵なので、著者が画像を置く形（`book.cover` に自分の画像の名前）が中心になる。ページの並びの 1 枚目を表紙にする形は取らない。理由は、表紙が本文と別のファイルで入稿される今の流れ・EPUB の表紙の扱い・S8b のくるみ表紙（`cover-spread-spec.md`）が、どれも `covers/` を前提にしているためである。

---

## 6. 段の表と、ほかのコマンド

| 段 | 固定レイアウトの本で |
| :--- | :--- |
| `optimize images`・`book-settings.css` の生成・`prepare cover assets` | 走る |
| **`build page spreads`**（新） | 走る。`preprocess sections`・`convert sections html`・後処理に替わる |
| `techbook post-process` | 走る（ページの HTML に当てる。PDF の書体の対策は種類に依らない） |
| `build overall pdf`・表紙との結合・圧縮・改名 | 走る |
| しおり（`outline`） | `title=` の付いたページがあれば作る |
| `print pdf` | 走る（組み直し） |
| `generate epub` | 走る（中身は固定レイアウトの梱包） |
| `preprocess sections`・`convert sections html`・`index scan and build`・`generate part title pages`・`generate toc html`・前付（本扉・権利ページ）の生成・`backlink dedup`・`check chapter leads`・`prepare theme images`・回転した表の画像 | 載らない |

- `vs build` の単章のビルド（`vs build 21`）は、固定レイアウトでは「そのファイルのページだけを PDF に組む」とする。
- `vs preflight` は、`build page spreads` の検査（§2）を走らせる。
- `vs lint` は、`contents/` のファイルの文字に掛ける。`@page`・`@spread` の行と `:::{.text …}` の行は、校正の対象から外す（`NotationGuard` に足す）。規則の組は種類の既定の `minimal`。
- `vs metrics` は `metrics.use: none` なので、字数と漢字の水準だけを示す。ページごとの字数を示すかは、2.0 の後で考える。
- `vs create`・`vs rename` などの章の番号を扱うコマンドは、固定レイアウトの本でもファイルの単位で働く。番号の範囲の意味（前書き・付録）だけが無い。食い違いが出たら、そのコマンドを固定レイアウトで 🔴 にして 2.0 の後へ回してよい（Opus が決めて記録する）。

---

## 7. テーマ `picture-book`

- **名前は `picture-book`。** `novel` と同じく、本の種類の名前にする（`theme-contract-spec.md` §10 の論点 1）。
- **分担。** 位置と寸法は vs の CSS、見た目はテーマが書く。

  | 置き場 | 書くもの |
  | :--- | :--- |
  | `stylesheets/base/fixed.css`（vs。base 層。固定レイアウトの本の入口にだけ入れる） | `@page` の余白を 0 に・`body.vs-fixed` の大きさ・`vs-page-art` と絵の敷き方（覆う・収める・見開きの半分）・`vs-text` の位置（名前のクラスと `--vs-x` など）・入稿用の塗り足しへの拡大。`vs-text` と `figure.vs-video` に同じ位置の規則を当てる |
  | `themes/picture-book/`（テーマ） | 文字の箱の書体・字の大きさ・行送り・字の色・箱の地（白い板・影・なし）・既定の位置（箱に入れない段落の置き場）・文字だけのページと奥付の組み方 |

- **`theme.yml`**: `supports.layout: [fixed]`・`supports.writing_mode: [horizontal, vertical]`（縦書きを S9-6 で作らなかった場合は `[horizontal]`）・`supports.targets` は四つ・`features:` は空・`options:` は最初は置かない（`novel` と同じく、迷う項目は足さない）。`tokens:` に、文字の箱の値（字の大きさ・色・地の色）を公開する変数として置く。名前は `--book-*` の決まりに従い、S9-6 で決める（了承待ちの一覧に載せる）。
- 字の大きさは、ページの幅に対する割合ではなく pt で書く（判型のプリセットの基準の字の大きさから求める）。`viewport` が判型と同じ釣り合いなので、EPUB でも同じ見た目になる。
- **リフローのテーマ（`standard`・`novel`）を固定レイアウトの本で選ぶと、`supports.layout` の検査が 🔴 で止め、固定レイアウトに対応するテーマの名前を示す**（S6-3 で作った検査が、S9 で 🔴 を外すと働く）。逆に、`picture-book` をリフローの本で選んでも同じ検査で止まる。

---

## 8. 雛形 `scaffolds/picture_book/`

12 ページの短い絵本。

- 絵は、**リポジトリの中のスクリプトで作る、単純な図形の絵**にする（丸・三角・四角の登場人物。2026-11-17 ユーザー了承）。著作権の問題が無く、作り直せて、判型を変えても作り直せる。用意できる絵があれば、S9-7 の前にユーザーが替えてよい（雛形は `vs new` で著者の手元に写る）。スクリプトは `scripts/` に置く。
- 中身: 絵と文字のページ・見開き 2 組・文字だけのページ・ルビ（手で書く）・`title=` の付いたページ 2 つ・`@page colophon`・表紙（`covers/` に絵）。
- `book.yml` は絵本で意味のあるキーだけを載せる。
- `gem build` の大きさを S9-7 で記録する。1.0.1 の 2 倍を超えたら、雛形の絵の画素数を下げる（`v2-migration-plan.md` §2.4 の 11）。

---

## 9. 段階ごとの完了の条件と確かめ方

### 9.1 S9-0 入口の確かめ

KDP が受け付けるかは Kindle の出力だけの危険で、クリーン EPUB の梱包はどちらにしても要る。そこで、確かめのために製品のコードを先に書くことはしない。`v2-feasibility-notes.md` §7 の作り直しの手順で、スクラッチに次の 2 つの EPUB を作る（どちらも 8 ページ・B5 縦・表紙つき・見開き 1 組・EPUBCheck がエラーと警告 0）。

| 版 | 中身 | 見る理由 |
| :--- | :--- | :--- |
| A | 絵の上に実体の文字を `position: absolute` で重ねる。ルビつき。リンクを 1 つ | クリーン EPUB と同じ作りが Kindle で通るか |
| B | ページ全体を 1 枚の画像にする（文字は絵に焼いてある）。画像の上に、透明な `<a>` の箱を 1 つ重ねる | §2.4 の決定（Kindle は画像のページ）が通るか。動画のリンク（S10）が置けるか |

ユーザーが KDP に下書きとして上げ（出版はしない）、プレビューで次を見る。(1) 受け付けられる。(2) ページの順と、見開きの左右。(3) 絵がページいっぱいに出る。(4) A の文字の位置とルビ。(5) B のリンクを押せる。(6) 表紙。結果は `v2-feasibility-notes.md` §4 に追記する。

| 結果 | 手 |
| :--- | :--- |
| B が通る | 計画どおり。Kindle は画像のページで作る。A の結果は記録だけする（2.0 の後で、実体の文字に替えるかを考える材料） |
| B の表示は通るがリンクが効かない | Kindle は画像のページで作る。動画のリンクは、S10 で、ポスターの下に URL を字で焼く形にする |
| A だけが通る | Kindle もクリーン EPUB と同じ梱包にする（S9-5 が小さくなる） |
| どちらも通らない | **ユーザーが選ぶ**: (ア) 絵本の `kindle` を 2.0 の対象から外す（`TraitCombinationCheck` が 🔴 で止め、Kindle Create で作る手順をマニュアルに書く。`v2-migration-plan.md` §4.4 の「い」）。(イ) 原因を調べる期間を置く（Amazon の指針のメタデータを変えた版を 2 回まで）。勧めは (イ) を 1 回行ってから (ア) |

- KDP への登録はリポジトリの外に出る作業なので、ユーザーが行う（`v2-migration-plan.md` §4.1 の「止めて選んでもらう」）。Opus は 2 つの EPUB と見る点の一覧を用意する。

### 9.2 S9 の小段階

| 小段階 | 作るもの | 確かめ |
| :--- | :--- | :--- |
| S9-1 軸を開く | `OutputTarget.for(id, traits)`（固定レイアウトの宣言は中身が空の枠でよい）。段の表の `!traits.fixed?` の条件（`v2-architecture-spec.md` §3.3）。`BuildPlan#derive_print?` に `!traits.fixed?`、`#viewing_pdf?` に「固定レイアウトで `kindle`」を足す。判型のプリセット 3 つ（§4.1）。表紙は `cover-size-independence-spec.md` の窓口を通す（横長・正方形では同梱のひな形が 🔴 になる。同 §4.4・§6 の 3・5）。`BookProfile` の `picture_book` に `theme.name`・`page.use`。固定レイアウトの分冊と、`CHAPTERS:` のほかの区分の 🔴。固定レイアウトを止める 🔴 はまだ外さない | **本書と小説を、その時点の基準と比べる。** `Common::CONFIG` の書き出しと、段の並び（S5-3 と同じ 25 通りに N1 の設定を足す）が前後で同じ。B1 の `pdf`・`epub`・`kindle` を組み、PDF の画素・EPUB・Kindle 用 EPUB が同じ（`EpubFlow` が宣言の引き方を変えるため） |
| S9-2 ページの原稿と契約 HTML | 原稿をページに分ける読み込み（§2）・`build page spreads` の段・`stylesheets/base/fixed.css`（§7）・`HtmlContract` に `theme-contract-spec.md` §2.7 のクラス・原稿の検査（見開きの偶奇・絵の縦横比・`alt`・使えない記法） | 本書に触れない（新しい段は固定レイアウトの本でだけ載る）ことを段の並びで見る。材料のテーマ（`supports.layout: [fixed]`）と 6 ページの材料の本で、ページごとの HTML が出て、`HtmlContract` の検査が通る。検査ごとのテスト |
| S9-3 PDF と入稿用 PDF | ページの HTML から `vivliostyle.config.js` を作る・表紙との結合・入稿用の組み直しと塗り足し（§5.3）・`techbook post-process` をページの HTML に当てる・固定レイアウトを止める 🔴 を `pdf`・`print_pdf` について外す | 材料の本で、`pdfinfo` の寸法とページ数、入稿用の TrimBox・BleedBox、文字の箱の位置（`pdftotext -bbox`）、Type 3 の書体が 0 |
| S9-4 クリーン EPUB | `build/epub/fixed_package.rb`（§5.2）・書体の同梱・`nav`・`epub` について 🔴 を外す | EPUBCheck が致命・エラー・警告とも 0。OPF の `rendition:*`・`page-spread-*`・`viewport`。Apple Books で §9.3 の 8 か所 |
| S9-5 Kindle（画像のページ） | 閲覧用 PDF のページを画像にして梱包する（`:fixed_epub_images`）・`<名前>-kindle.epub`・`kindle` について 🔴 を外す | EPUBCheck。Kindle Previewer で開いて 8 か所（変換の記録は Success・エラー 0。Enhanced Typesetting は Not Supported が正しい） |
| S9-6 テーマ `picture-book` と、縦書きの絵本 | `themes/picture-book/`（§7）・`vs theme:check`。`page.writing_mode: vertical` の固定レイアウト（文字の箱の `writing-mode`・右綴じでの見開きの左右） | `vs theme:check picture-book` が 🟡 0。縦書きの材料の本で、ページが右から左へ進み、見開きの左右が合う。プリセットの値と `picture-book` の紙面を、ユーザーが見て了承する |
| S9-7 雛形と完了の確かめ | `scaffolds/picture_book/`（§8）・`vs new --type picture_book`・`vs lint` と `vs preflight` の扱い（§6）・`book_profile_test.rb` の (2) | §9.3 の機械の条件と目で見る 8 か所。**全部の比べ**（B1〜B5・N1）。`rake test`・`rake test:layout`・`rake test:standard`・`rake test:release`。ユーザーが、雛形の Kindle 用の EPUB を KDP のプレビューで見る。その後、基準を r6 に上げて P1 を足す |

S9 の中の決まり:

1. **固定レイアウトを止める 🔴 は、出力先ごとに外す。** S9-3 で PDF、S9-4 で EPUB、S9-5 で Kindle。途中の版で、作っていない出力先を選んだ本が壊れた出力を出さないためである。
2. **S9-2〜S9-6 は、本書と小説の出力を組み直さない。** 触るのは固定レイアウトの本でだけ走るコードである。段の並びが前後で同じことと `rake test` で足りる。共通の部分（`EpubFlow`・`OutputTarget`・段の表）に手を入れることになったら、その小段階で B1 と N1 を組んで比べる。
3. **縦書きの絵本（S9-6 の後半）は、S9-1〜S9-5 が計画どおりに進んだときに作る。** 遅れていれば、`page.writing_mode: vertical` と `page.layout: fixed` の組み合わせを 🔴 で止めて 2.0 の後へ回す（2026-11-17 ユーザー了承。遅れたと判断した時点で、ユーザーに知らせる）。作りは小さい（文字の箱の組方向と、見開きの左右の入れ替え）ので、勧めは「作る」である。
4. **S10 のために、S9 のうちに作っておくこと**（作り直しを避けるため）。(1) 固定レイアウトの EPUB の梱包は、素材を種類（MIME）つきの一覧で受ける（§5.2）。(2) ページの中の箱の位置の決め方は、文字の箱に限らない書き方にする（§7）。(3) `BuildPlan#derive_print?` は、固定レイアウトでは常に偽にする（S9-1）。(4) Kindle の固定レイアウトを画像のページで作るので、動画の置き換えを Kindle の固定レイアウト用に別に書かなくて済む。

### 9.3 S9 の完了の条件

`scaffolds/picture_book/` の本で見る。

機械で見るもの:

1. 四つの出力先が終了コード 0 で組め、🔴 と 🟡 が 0。
2. PDF の紙の寸法がプリセットの値で、ページ数が原稿のページ数（＋表紙）と合う（`pdfinfo`）。
3. 入稿用 PDF の TrimBox と BleedBox が合い、絵が BleedBox の端まである（ページの端の画素が白でない）。
4. 文字の箱の位置が、原稿の割合と合う（`pdftotext -bbox`。許す差は 1mm）。
5. Type 3 の書体が 0。
6. 契約 HTML に `theme-contract-spec.md` §2.7 のクラスがあり、`HtmlContract` の検査が通る。
7. クリーン EPUB と Kindle 用の EPUB の EPUBCheck が、致命・エラー・警告とも 0。OPF の `rendition:layout`・`page-progression-direction`・`page-spread-*` が合う。
8. Kindle Previewer が Kindle 用の EPUB を開ける（変換の記録が Success・エラー 0）。
9. クリーン EPUB が 100 MB 未満。Kindle 用の EPUB の大きさを記録する。

目で見るもの（PDF・Apple Books・Kindle Previewer のそれぞれで。撮った画面を基準に残す）: 表紙・最初のページ・見開き（左右がつながる）・絵に重ねた文字とルビ・文字だけのページ・`title=` からの目次・奥付・ページをめくる向きの 8 か所。Apple Books では、文字の箱が PDF と同じ位置にあり、書体が同梱したものであることを見る。**KDP のプレビューは、S9-7 でユーザーが雛形の Kindle 用の EPUB を上げて見る**（S9-0 と同じ 6 点）。

### 9.4 絵本の基準

S9-7 の完了のコミットで、基準を r6 に上げ、`P1`（`scaffolds/picture_book/` の本の四つの出力先・画面）を足す。決まり（`v2-migration-plan.md` §3.2）のとおり B1〜B5 と N1 も組み直す。S10 以降は、P1 を PDF の画素と `epub_diff.rb` で守る（Kindle の中間生成物の比べは、固定レイアウトでは使わない。Kindle 用の EPUB を `epub_diff.rb` で比べる）。

---

## 10. 論点（未決）

| # | 点 | 決める時点 | 判断の軸・結果ごとの手（扱いは `v2-migration-plan.md` §4.1） |
| :--- | :--- | :--- | :--- |
| 1 | KDP が受け付けるか | S9-0（ユーザー） | §9.1 の表 |
| 2 | Vivliostyle が、ページごとの HTML（`@page` の余白 0・絵をページいっぱいに・`object-fit`・見開きの半分）を寸法どおりに組めるか | S9-2 の最初（材料の本を 1 回組む） | 見開きの半分が `object-fit` と `object-position` で組めなければ、絵を前もって左右に切った 2 枚にする（`build page spreads` が切る）。位置の変数が効かなければ、`style` に直接 `left`・`top`・`width` を書く。Opus が決めて記録する |
| 3 | Apple Books が、同梱した書体と重ねた文字を PDF と同じ位置に出すか | S9-4 | 位置がずれるなら、原因が書体（同梱が効いていない）か単位かを分ける。直せないときは、クリーン EPUB も画像のページにして `alt` に文字を入れる（実体の文字を失う。ユーザーに見せて了承を得る＝止めて選んでもらう） |
| 4 | Kindle のメタデータの組 | S9-0 で通った版に合わせる | |
| 5 | Kindle のページの画像の大きさ（1920px・品質 85） | S9-5 | 雛形の本で 1 ページ 400 KB を大きく超えたら下げる。Opus が決めて記録する |
| 6 | 固定レイアウトでも走る前処理の段の選び方 | S9-2 | 走る段が 10 以下なら別の並び（§2.3）。Opus が決めて記録する |
| 7 | 縦書きの絵本を 2.0 に含めるか | S9-5 の後 | §9.2 の決まり 3（遅れていれば 2.0 の後へ。ユーザー了承済み）。**S9-6 で作った**（§11.7） |
| 8 | 文字のあふれの検出 | S9-3 | 難しければ 2.0 の後（Opus が決めて記録する） |
| 9 | 足すプリセットの値・テーマの `tokens:` の名前と値 | S9-6。値はユーザーが紙面を見て了承 | §11.7 で決めた（2026-12-10 ユーザー了承） |
| 10 | 雛形の絵の出どころ | S9-7 の前（スクリプトの図形の絵で了承済み。替えるならユーザー） | §8 |
| 11 | 読み上げ（EPUB の Media Overlays）・音声・絵の色の管理（CMYK）・塗り足しつきの絵・自動再生・ページごとの字数の表示 | 2.0 の後 | `PLANNED.md` |
| 12 | 固定レイアウトの分冊 | 2.0 の後 | S9-1 で 🔴 にする |
| 13 | 4 本目の答えの「う」（絵本と動画を 2.1 へ） | §10 の 2・3 などの危険が二つ以上当たったとき | `v2-migration-plan.md` §4.4。ユーザーに示す |

---

## 11. 実装記録

### 11.1 S9-0 入口の確かめ（2026-12-06〜12-11）

- 2 つの EPUB は、リポジトリの外の `../vivlio-starter-v2-baseline/s9-0/` に作った（作り直しは `ruby make_s9_0.rb`、KDP での手順と見る 6 点は同じ場所の `README.md`）。8 ページ・B5 縦（viewport 688 × 971）・左綴じ・見開きは 4–5 ページ・表紙つき。EPUBCheck は A・B とも致命・エラー・警告 0。Kindle Previewer 4.0.5 の変換は A・B とも Success・エラー 0（Enhanced Typesetting は Not Supported・Mobi）。
- A の文字の箱は、位置を `style` の `left`・`top`・`width`（割合）で直接書いた（§3 の `--vs-x` などの変数ではない）。KDP で崩れたときに、原因が変数か重ねる作りそのものかを分けるためである。A だけが通って Kindle を A の作りにするなら、`var()` を値に解く段が要る。
- B のページの画像は、A と同じページの HTML を Vivliostyle で PDF に組み、`pdftoppm` で長辺 1920px・品質 85 の JPEG にした（§2.4・§4.2 の作り方）。§10 の論点 2 の手前の確かめにもなり、見開きの半分（`img` を幅 200% で置き、右のページは左へ 1 ページぶんずらす）・ページいっぱいの絵・割合の位置が、寸法どおりに組めた。
- Kindle 向けのメタデータは、`v2-feasibility-notes.md` §4 の V1 の組（`fixed-layout`・`original-resolution`・`orientation-lock: none`・`primary-writing-mode: horizontal-lr`・`book-type: children`）。
- **KDP への登録の仕方（2026-12-09 ユーザー決定）。** 手で上げず、`vivlio-starter-kdp` スキル（技術書典のスキルと同じく Playwright で専用のプロフィールの Chrome を動かす）を作って行う。範囲は、ログイン（初回だけ手）・詳細の入力・EPUB と表紙の上げ・プレビューアーで端末 3 種の全ページを撮る・Claude が PDF と見比べて報告するまで。「保存」「出版」は押さない。順は S9-1〜S9-4 が先（S9-0 の答えは S9-5 まで要らない）で、スキルの最初の本番として A・B を上げる。結果は `v2-feasibility-notes.md` §4 に書き足す。
- **KDP の結果（2026-12-11）。** A・B とも受け付けられ、ページの順・絵・文字の位置とルビ・表紙が通った。§9.1 の表は「B が通る」に当たり、計画どおり（S9-5 の作りのまま）。A だけ、オンラインのプレビューアーで端末が 2 つ・縦だけになり「インタラクティブ機能はプレビューできません」と出た。見開きの左右（オンラインのプレビューアーは組まない）と、B のリンクを押せるか（S10 の動画のリンクの形に関わる）は未確認。表は `v2-feasibility-notes.md` §4.2。

### 11.2 S9-1 軸を開く（2026-12-09）

**2026-12-09 ユーザー了承。** 判型の名前（`B5L`・`A4L`・`SQ210` とプリセットの名前。基準の字の大きさは S9-6 で決める）・`FixedLayoutCatalogCheck` の 🔴 の文面・`theme.name` を S9-6 で足すこと（下の「仕様と違えたこと」の 1）。

#### 作ったもの

- **`OutputTarget.for(id, traits)`**（`build/output_target.rb`）: 登録表の鍵を `[id, layout]` にし、`register(target, layout:)`（既定 `:reflowable`）で登録する。`for` の `traits` は既定で `Common.traits`。`EpubFlow#run!` はビルドの開始時に決めた `BuildPlan.current.traits` を渡す（`v2-architecture-spec.md` §3.2 の「ビルドの途中で設定を読み直さない」）。
- **固定レイアウトの宣言**（`build/targets/*.rb`）: §5.1 の表の値で登録した。リフローの宣言を `with` で写して違う項目だけを書く。`pdf`・`print_pdf` はリフローと同じ。`epub` は変換が `MarkBody` だけ・`packager: :fixed_epub`。`kindle` は変換・本全体の段・`body_classes` が空・`css_form: :none`・`assets.images: :jpeg`・`packager: :fixed_epub_images`。どれもまだ読む箇所は無い（固定レイアウトを止める 🔴 があるため）。
- **`BuildPlan`**: `derive_print?` に `!traits.fixed?`、`viewing_pdf?` に「固定レイアウトで `kindle`」、`rotate_table_images?` に `!traits.fixed?`。
- **段の表**（`pipeline.rb`）: `reflow = !plan.traits.fixed?` を条件に足した段は、`prepare theme images`・`preprocess sections`・`convert sections html`・`generate part title pages`・`generate front and back matter html`・`generate toc html`・`build front and back matter`・`check chapter leads`（全章と単章）。preflight では `prepare theme images`・`preprocess sections`・`estimate chapter leads`。`Common.index_enabled?` は固定レイアウトの本で偽を返す（縦書きと同じ。`index scan and build`・`backlink dedup` が載らない）。
- **判型**: `Common::PAGE_SIZES` に `B5L`・`A4L`・`SQ210`、`config/page_presets.yml` に `b5l_standard`・`a4l_standard`・`sq210_standard`。表紙は `cover-size-independence-spec.md` §8.5。
- **`Guards::FixedLayoutCatalogCheck`**（新）: 固定レイアウトの本の `catalog.yml` に `VOLUMES:` か、中身のある `PREFACE:`・`APPENDICES:`・`POSTFACE:` があれば 🔴（行の番号と直し方を示す）。`vs build` と `vs preflight` の入口に足した。
- **`scripts/dump_build_plan.rb`**（新）: 本の `Common::CONFIG` と、段の並び（出力先 8 組 × 3 モード＋本の設定のままの全章）を書き出す。前の小段階までは scratchpad の使い捨てだったものを、S9 の小段階で繰り返し使うので `scripts/` に置いた。

#### 仕様と違えたこと

1. **`BookProfile` の `picture_book` に `page.use` と `theme.name` を足していない。** `page.use` は、絵本の判型 `b5_standard` が `ConfigKeys` の既定と同じで、`book_profile_test.rb` の「既定値と同じ値は書かない」に当たる。`theme.name` は、`book_profile_test.rb` が「同梱のテーマにある名前だけ」を求め、`picture-book` は S9-6 で同梱するので、S9-6 で足す（`v2-architecture-spec.md` §2.2 の「そのテーマを同梱する段階で足す」に合わせた）。中身の無いテーマを先に同梱すると、`vs theme:list` などで著者に見えるため。それまで、固定レイアウトの材料の本は `theme.name` を書いて材料のテーマを選ぶ。
2. **固定レイアウトの宣言は、空の枠でなく §5.1 の値で書いた。** 値は仕様で決まっており、空にしておく理由が無いため。
3. **`prepare theme images` は、`v2-architecture-spec.md` §3.3 の「テーマが扉絵・節絵の機能を使う」の条件でなく、`reflow` の条件で外した。** 機能の条件に替えると技術書の段の並びが変わりうる（`features` を持たない本で外れる）ので、S9 の範囲では固定レイアウトだけを外す。

#### 仕様に無かったので決めたこと

1. `assets.images` に `:jpeg`（JPEG だけ）を足した。§4.2 の Kindle のページの画像。
2. 判型の名前（`size:` に書く値）は `B5L`・`A4L`・`SQ210`。窓口の名前（表紙のファイル名の部分）は `b5l`・`a4l`・`sq210` で、`cover-size-independence-spec.md` §4.4 の例（`frontcover_b5l.png`）と合う。プリセットの基準の字の大きさは仮の値（10.5pt）で、S9-6 でテーマと一緒に決める。余白と行送りは、リフローの本でこの判型を選んだときのための値。
3. `FixedLayoutCatalogCheck` の 🔴 は、固定レイアウトを止める 🔴 と一緒に出す。索引の 🟡 を止めている間は出さない（`TraitCombinationCheck` の決まり）のと違うのは、どちらも組むために直さなければならない 🔴 だからである。中身の無い区分（`APPENDICES:` だけが残っている）は止めない。

#### 確かめた結果

- 本書と N1 の `Common::CONFIG` と段の並び（各 25 通り）を前後で書き出し、バイト単位で同じだった（`scripts/dump_build_plan.rb`。前は `a33f41c7` の作業ツリー）。
- 絵本の材料の設定（本書の `config/` に `book.type: picture_book`・`page.layout: fixed`）で、段の並びから上の段が外れ、`kindle` だけの組で `build overall pdf` が載り、`print_pdf` だけの組で導出しない経路（`generate entries.js`）になることを書き出しで見た。
- テスト: `plan_test.rb`（＋3 件）・`output_target_test.rb`（＋1 件）・`fixed_layout_catalog_check_test.rb`（4 件）。`cover_size_test.rb` は全プリセットを回すので、足した 3 つの判型も検査している。`rake test` は 4,966 件・失敗 0・スキップ 1。`bundle exec rubocop` は指摘 0。
- **本書と小説を r5.1 と比べた（§9.2 の S9-1 の太字）。** 作業ツリーで B1（`pdf`・`epub`・`kindle`）と N1（同じ 3 つ）を組んだ（台本は `../vivlio-starter-v2-baseline/check/s9-1/build_compare.sh`）。N1 は PDF 30 ページの画素の差 0・EPUB と Kindle 用 EPUB の差 0・Kindle の中間生成物の `computedstyle` の差 0。B1 は、PDF の違うページが 1（p88 の 30 画素）、EPUB と Kindle 用 EPUB の差が 1 件（`22-extensions.xhtml` の 2 行）で、どれも `@today` の出力（基準を組んだ 12/6 と、組んだ日の 12/9）だけである。Kindle の中間生成物は要素 27,590 で `computedstyle` の差 0。EPUBCheck は 4 つとも致命・エラー・警告 0。

### 11.3 S9-2 ページの原稿と契約 HTML（2026-12-09）

**2026-12-09 ユーザー了承。** 記法の名前（`@page`・`@spread`・`colophon`・`blank`・`image=`・`alt=`・`fit=`・`title=`・`:::{.text}` と位置の名前・`x=`・`y=`・`w=`）と既定の位置・🔴 と 🟡 の重さと文面（読めない属性は 🔴）・下の「仕様と違えたこと」の 1。

**2026-12-12 改め（ユーザーと決めた）。** 文字の箱の幅の `w=` を、画像・動画にそろえて `width=` に改め、`height=` を足した（`w=` は 🔴 で `width=` を示す）。経緯と縦書きでの意味は `video-spec.md` §9。

#### 作ったもの

- **原稿の読み取り**（`build/fixed_pages/manuscript.rb`・`FixedPages::Manuscript`）: §2.2 の `@page`・`@spread`（属性 `image=`・`alt=`・`fit=`・`title=`、語 `colophon`・`blank`）と `:::{.text …}`（位置の名前・`x=`・`y=`・`w=`・著者のクラス）を読み、ページ（`Page`）と文字の箱（`Box`）にする。区切りの後の、箱に入れない段落は、位置のクラスの無い既定の箱に入る。ファイルも画像も見ない。
- **本の全ページ**（`build/fixed_pages/page_set.rb`・`FixedPages::PageSet`）: `catalog.yml` の `CHAPTERS:` の順に原稿をつなぎ、紙のページ（`Sheet`）に番号と見開きの左右を振る。見開きの先のページは、左綴じなら左、右綴じなら右。ファイルと画像を見る検査もここに置いた。
- **ページの HTML**（`build/fixed_pages/renderer.rb`）: `theme-contract-spec.md` §2.7 の形。`head` の `viewport` は判型を 96dpi の px に直した値（B5 で `width=688, height=971`）。`body` に `data-vs-page`（紙のページの番号）と、`title=` があれば `data-vs-title`（見開きでは先のページだけ）。どちらも内部の属性で、S9-3 のしおりと S9-4 の `nav` が読む。
- **段 `build page spreads`**（`build/page_spreads.rb`）: 全章・単章で `prepare cover assets` の後に載る（`:chapter`）。ファイルごとに文字の箱を `<div data-vs-box="b1">` で包んだ Markdown を作り、前処理の短い並び → VFM → 後処理の短い並びに通して、箱の中身を引き当て、`.cache/vs/build/html/page-001.html`… を書く。中間の Markdown と HTML は `.cache/vs/build/fixed/` に置く（`html/` の `*.html` を拾う後段が、ページと取り違えないため）。単章のビルドは、そのファイルのページだけを書く（番号は本全体のまま）。preflight には `check page spreads`（ページを作らず、同じ 🟡 を出す）を足した。
- **奥付**: `CreateCommands.colophon_content`（`execute_colophon` から中身を返す部分を抜き出した）を `@page colophon` のページの `div.vs-colophon` に置く。今の奥付と同じ中身。
- **`stylesheets/base/fixed.css`** と、CSS の入口の種類 `fixed-page`（`Css::EntryWriter`）。入口は土台の `base/page.css`（余白・柱・ノンブル）を読まず、`base/fixed.css` と `parts/inline.css` を読む。固定レイアウトの本は、この入口だけを書く（リフローの本の `.cache/vs/` は前と同じ字面）。テーマの `parts_styles:` にも `fixed-page:` を書ける（`Theme::Manifest::PAGE_KINDS`。S9-6 の `picture-book` が使う）。Kindle の CSS の検査（`css_layer_test.rb` の落ちる宣言の表）は、この種類を見ない（Kindle は画像のページで CSS を持たない。§5.1）
- **`HtmlContract`**: 分類 `fixed_page`（§2.7）に、`vs-page-picture`・`vs-page-text`・`vs-page-spread-left`・`vs-page-spread-right`・`vs-page-colophon`・`vs-page-blank`・`vs-page-art`・`vs-page-image`・`vs-text`・`top`・`bottom`・`center`・`left`・`right`。§2.7 の表に無い 2 つ、`vs-fit-contain`（`fit=contain` の絵の枠）と `vs-colophon`（奥付の中身の包み）も保証にした（契約の正典は `HtmlContract` の表）。
- **原稿の検査**: 🔴 は `Guards::FixedPageCheck`（`vs build`・`vs preflight` の入口）、🟡 は段が出す。指摘を作るのはどちらも `PageSet` で、同じ原稿から同じ一覧になる（二度出さない）。

  | 重さ | 指摘 |
  | :--- | :--- |
  | 🔴 | 見開きが奇数ページから始まる・絵のファイルが無い・読めない属性（`imgae=` など）や `fit=` の値・`@spread` に絵が無い・`colophon` と `blank` の併記や、それらに絵・読めない語・`x=` などに `%` が無い・箱の位置の名前の矛盾（`.top .bottom`） |
  | 🟡 | 絵に `alt` が無い・絵の縦横比がページ（見開きは 2 ページぶん）と 3% を超えて違う（`fit=contain` の絵は見ない）・使えない記法（§2.3）・最初の `@page` より前の文字・奥付と白いページの後の文字 |

#### §10 の論点の結果

- **論点 2（Vivliostyle がページごとの HTML を寸法どおりに組むか）: 組める。** 材料の 4 ページ（scratchpad）と材料の本 F1（6 ページ）で、`@page` の余白 0・ページいっぱいの絵（`object-fit: cover`・`contain`）・見開きの半分・`--vs-x` などの変数で置いた文字の箱が、寸法どおりに出た。絵を前もって左右に切る手は取らない。見開きは、絵の枠（`div.vs-page-art`）を 2 ページぶんの幅にして（左のページは `right: -100%`、右のページは `left: -100%`）、絵は枠いっぱいに広げる。
- **論点 6（前処理の段の選び方）: 別の並び。** 走る段は前処理が 8 段（`apply_frontmatter!`・`strip_html_comments!`・`escape_keycap_backticks!`・`transform_web_novel_marks!`・`transform_inline_spans!`・`strip_index_markup!`・`warn_missing_glyphs!`・`write_output!`）で 10 以下。`MarkdownPreprocessor::FIXED_LAYOUT_STEPS` に名前を並べ、`STEPS` から同じ順と条件で選ぶ（記法の実装は二重に持たない）。後処理も同じ考え方で、`page_steps` から 5 段（`apply_replacement_rules`・`mark_url_links`・`add_line_break_opportunities`・`mark_vertical_text`・`final_cleanup`）を選ぶ（`PostProcessCommands::FIXED_LAYOUT_STEPS`）。原稿の行で指摘する前処理の検査（`validate_*`）は載せない。箱の写しは行の番号が原稿と合わないため。ページの記法の検査は `Manuscript` が原稿の行で行う。

#### 仕様と違えたこと

1. **`prepare theme images` は、固定レイアウトの本でも走る**（§6 の表の「載らない」と違う。S9-1 で外したもの（§11.2 の「仕様と違えたこと」の 3）を戻した）。この段は、扉絵・節絵のほかに、ページが読む CSS の入口と `book-settings.css`（判型の `@page { size }` と、文字の箱が読む変数）を書く唯一の段だからである。扉絵・節絵は、テーマの機能が無ければ作らない（今の作りのまま）。

#### 仕様に無かったので決めたこと

1. **読めない属性・語・位置は 🔴。** 書き間違い（`imgae=`）を黙って読み飛ばすと、絵の無いページが組み上がる。`alt` が無いことは、組んだ紙面は壊れないので 🟡 のまま。
2. **見開きの箱で `.left`・`.right` を書かなければ、先のページ（左綴じなら左）に置く。** 箱に入れない段落も同じ。
3. **位置の名前と割合を一緒に書いた箱は、割合が勝つ。** `x=` を書いた箱からは横の名前を、`y=` を書いた箱からは縦の名前を、ページの HTML で外す（両方を残すと、上と下の両方から位置が決まり、箱が伸びる）。見開きの箱の `.left`・`.right` は、ページを選ぶのに使って外す。
4. **既定の位置は「ページの下に幅いっぱい」**（`base/fixed.css`。左右 8%・下 6%）。名前の位置は、`.top`（上 6%）・`.center`（縦の中央）・`.bottom`・`.left`（左 6%・幅 42%）・`.right`（左 52%・幅 42%）。テーマ（S9-6）が上書きする。
5. **使えない記法は、ブロック（空行で区切った塊）ごと落とす。** 行の中のコードと脚注の参照は、その字だけを落とす。フェンスと囲みは閉じまで落とす。どれも 🟡 で行を示す。複数行の HTML コメントの中の `@page` は区切りと読まない。
6. **`image=` は本のルートからの相対。** 書いたとおりに無ければ `images/` の下を見る（`image=p01.jpg` でも通る）。
7. **縦横比の 🟡 の閾値は 3%**（覆うように切ると、端が 1.5% ずつ欠ける）。直し方に、幅を保って高さを合わせた寸法（px）を示す。

#### 確かめた結果

- **材料の本 F1**（`../vivlio-starter-v2-baseline/check/s9-2/`。`make_f1.rb` で作り、`run_f1.rb` で段を走らせる。6 ページ・B5 縦・材料のテーマ `fixture-fixed`（`supports.layout: [fixed]`）・絵と文字・見開き・文字だけ・`fit=contain`・`title=` 2 つ・奥付）で、ページの HTML が 6 枚出て、どれも `HtmlContract` に無いクラスが 0。ページの HTML を Vivliostyle で直に組むと（`vs build` は固定レイアウトの 🔴 がまだあるので使わない。組む段は S9-3）、紙の寸法は 515.9 × 728.5pt（B5）で 6 ページ、文字の箱の位置は割合どおり（既定の左 8% が 41.27pt、`x=10%` が 51.59pt、`y=70%` が 511.2pt。差は 1mm 以内）、見開きの絵はノドの左右の画素の色が同じ、Type 3 の書体は 0。
- **本書と N1 の設定と段の並び**を S9-1 の書き出しと比べ、バイト単位で同じだった（`scripts/dump_build_plan.rb`。630 行・575 行）。
- **本書と小説を r5.1 と比べた**（段の表・CSS の入口・奥付の生成・前処理の入口に手を入れたので、§9.2 の決まり 2。台本は `../vivlio-starter-v2-baseline/check/s9-2/build_compare.sh`）。N1 は PDF 30 ページの画素の差 0・EPUB と Kindle 用 EPUB の差 0・Kindle の中間生成物の `computedstyle` の差 0。B1 は、PDF の違うページが 1（p88 の 30 画素）、EPUB と Kindle 用 EPUB の差が 1 件（`22-extensions.xhtml` の 2 行）で、どれも `@today` の出力（12/6 と 12/9）だけ。Kindle の中間生成物は要素 27,590 で `computedstyle` の差 0。EPUBCheck は 4 つとも致命・エラー・警告 0。
- テスト: `manuscript_test.rb`（5 件）・`page_set_test.rb`（4 件）・`renderer_test.rb`（3 件）・`page_spreads_test.rb`（2 件。VFM を実際に走らせる）・`fixed_page_check_test.rb`（3 件）・`entry_writer_test.rb`（＋1 件）・`markdown_preprocessor_test.rb`（＋1 件）・`step_table_test.rb`（＋1 件）・`plan_test.rb`（期待を直した）。`rake test` は 4,986 件・失敗 0・スキップ 1。`bundle exec rubocop` は指摘 0。

### 11.4 S9-3 PDF と入稿用 PDF（2026-12-09）

**2026-12-09 ユーザー了承。** 下の「仕様と違えたこと」の 1 と「決めたこと」の 1〜6（1 の小説の PDF に表紙が綴じられる出力の変化は、先に了承）。

#### 作ったもの

- **組む並び**（`Build::PageSpreads.page_htmls`）: 閲覧用 PDF（`PdfBuilder.sections_entry_htmls`）・入稿用 PDF（同じ `entries.sections.js` を共用）・単章の PDF（`generate_entries_and_pdf`）が、ページの HTML を原稿の順に並べる。並びは原稿（`PageSet`）から決め、置き場の glob は使わない。`--no-clean` で前のビルドのページ（ページを減らす前の `page-009.html` など）が残っていても拾わない。本文ガードの下限は、1 枚が 1 ページちょうどなので「ページの HTML の数」（リフローの本は今のまま半分）。
- **入稿用 PDF の組み直しと塗り足し**（§5.3）: 固定レイアウトの本は導出しない（S9-1 の `derive_print?`）ので、今の組み直しの経路（`--crop-marks --bleed`）を通る。前付・奥付を個別に組む分かれ道は通らず、`_sections_print.pdf` をそのまま本文の区間にする（奥付は原稿の 1 ページ）。Vivliostyle には `--css ":root { --vs-bleed: 3mm; }"`（値は `output.print_pdf.bleed`）を渡し、`base/fixed.css` が絵の枠をその幅だけ外へ広げ、body の切り取りを `overflow-clip-margin` で同じ幅だけ緩める。文字の箱は body（仕上がりの大きさ）の割合のままなので動かない。`--vs-bleed` の既定は 0 で、閲覧用 PDF と EPUB の組みは変わらない。
- **しおり**（§6）: `title=` を書いたページ（契約 HTML の `data-vs-title`）から作る。閲覧用 PDF は前に綴じた表紙のページ数だけずらし、入稿用 PDF はずらさない。`title=` が 1 つも無ければ付けない。しおりを書くのは今と同じ `Pdf.provider.add_outline!`（標準の経路では書かず 💡 を出す。今のリフローの本と同じ）。
- **見開きで開く指定**（§4.3。段 `set page layout`）: 閲覧用 PDF の文書カタログに `/PageLayout` を書く。qpdf の JSON（`--json-object` で読み、`--update-from-json` で書く）で 2 回の呼び出しで済んだので入れた。本文の 1 ページ目が 1 枚で見える側に来るよう、前に綴じた表紙のページ数が偶数なら `TwoPageRight`、奇数なら `TwoPageLeft`。右綴じの `/ViewerPreferences /Direction /R2L` は Vivliostyle がすでに書いていて、結合の後も残る（小説 N1 の PDF で確かめた）ので、足さない。
- **文字のあふれの検査**（§2.3・§10 の論点 8。段 `check text overflow`。単章のビルドでも走る）: 箱の外に出た行は紙面で切られ、PDF の字に出てこない（材料の本で 40 行の箱を組むと、切れた 2 行が `pdftotext` に出ない）。そこで、ページの HTML（`pdf/` の写し。techbook 後処理の絵文字の画像化・外字の図形化の後で、PDF と同じ字になる）の箱の字と、PDF のそのページの字を、字ごとの数で突き合わせる（文字と数字だけ。約物と空白は組版で形や数が変わるので見ない）。端で切れかけた行は PDF に残るので、語の位置が仕上がり線（TrimBox）の外に 0.5pt を超えて出ていることで見る。どちらかがあれば、そのページの `@page` の行を示して 🟡。入稿用は絵の枠が広がるだけで文字の組みは同じなので、閲覧用の本文で 1 回だけ見る。
- **固定レイアウトを止める 🔴 を、`epub`・`kindle` だけに絞った**（§9.2 の決まり 1）。文面は「固定レイアウト（page.layout: fixed）の本は、この版ではまだ epub・kindle を組めません」と「config/book.yml の output.targets から epub・kindle を外してください（pdf と print_pdf は組めます）」。止めている間は索引の 🟡 を重ねない（PDF だけの本には出る）。テーマがレイアウトに対応するかの 🔴 は、固定レイアウトの本でも出すようにした（standard で組もうとすると止まる）。
- **`techbook post-process`** は `html/*.html` を全部読むので、手を入れずにページの HTML に当たる（材料の本の奥付の副題の波ダッシュが置き換わったことで確かめた）。

#### 仕様と違えたこと

1. **入稿用 PDF の絵は「元の絵のまま」ではなく、閲覧用と同じ置き場（`pdf/`）の絵を読む**（§4.2 の表と違う）。入稿用は閲覧用と同じ `entries.sections.js` の HTML を組み直すためで、リフローの本の `full_bleed` の経路も同じである。置き場の絵は、PDF 向けの派生（JPEG 化）と、組んだ紙面の実効解像度による縮小（`DerivedImage`。印刷に要る 350ppi を下回らせない。B5 の全面の絵は段の上限 2048px を超えるので縮まない）を経ている。元の絵のままにするには入稿用だけの置き場が要り、手間に比べて印刷の質の差は小さいと判断した。

#### 仕様に無かったので決めたこと

1. **結合の表紙の判型の名前を、表紙を書く側（`CoverCommands.trim_size`）と同じ出どころにした。** 結合はプリセットの名前から推していた（`b5l_standard` → `b5`、`sq210_standard` → 既定の `a4`）ので、S9-1 で足した横長・正方形の判型と、幅と高さを書いた本で、書いた表紙を見つけられなかった（本の判型と表紙の名前は `cover-size-independence-spec.md` §2）。今の判型（A4・A5・B5）では同じ名前になる。文庫（`bunko_standard`）では、結合が `a4` と推していたので、小説の雛形の閲覧用 PDF に `combined: true` の表紙が綴じられていなかった。直した後は綴じられる（2026-12-09 ユーザー了承。小説の基準とは表紙の 2 ページが違い、次の基準 r6 で正す）。master（1.x）の判型は A4・A5・B5 だけなので、1.x には無い不具合である。
2. **固定レイアウトの本では `:::{.text}` を既知のクラスにした**（`ContainerClassCheck`）。契約 HTML では `div.vs-text` になるので CSS に `.text` が無く、S9-2 のままでは `vs build` の入口で「未知のコンテナクラス」の 🟡 が箱ごとに出ていた（S9-2 は段を直接走らせて確かめたので、入口の検査を通っていなかった）。リフローの本では既知にしない。
3. **絵本の入稿用 PDF には、vs は白紙のページを足さない。** 製本の方式（`bookbinding`）の倍数にそろえる今の作りは、白紙を奥付の前（無ければ最後）に足す。固定レイアウトでは奥付が原稿の 1 ページで、白紙が奥付の後ろに並ぶ。著者がページを並べる本なので、足りないページ数と `@page blank` の書き足しを示す。製本の方式を書いた本は、その倍数が要るので 🟡（「入稿用 PDF の本文は 7 ページです。無線綴じは偶数のページが要ります（あと 1 ページ）」）、書いていない本は §5.3 のとおり中綴じの 4 の倍数を 💡 で示す。
4. **見開きで開く指定は、閲覧用 PDF にだけ書く**（入稿用は印刷所が読むもので、表示の指定は要らない）。リフローの本には書かない（本書と小説の出力を変えないため。要るなら別に決める）。
5. **あふれの 🟡 の文面**: 「contents/30-nagai.md:1 - 7 ページ目の文字が、紙面からあふれています（28 字が切れています）」（端にかかるだけなら「端で切れかけた行があります」）。直し方は「→ 文を短くするか、箱の位置（:::{.text .top} や y=10%）・幅（w=90%）を変えて、紙面に収めてください」。
6. **原稿の指摘の場所に `contents/` を付けた**（S9-2 の 🔴・🟡 も）。ほかの原稿の指摘（`contents/10-mori.md:8 - 未知のコンテナクラス …`）と形をそろえた。

#### 確かめた結果

- **材料の本 F1**（`../vivlio-starter-v2-baseline/check/s9-3/`。S9-2 の `make_f1.rb` の写しで作り、`scripts/build_copy.rb --targets pdf,print_pdf` で `vs build` を走らせた）は終了コード 0。🟡 は材料の本の設定（この本の `book.yml` の写し）による索引とテーマのキーのものだけで、`.text` の 🟡 は 0。
  - 閲覧用 PDF は 8 ページ（表紙・本文 6・裏表紙）で、紙の寸法は 515.9 × 728.4pt（B5）。`/PageLayout` は `TwoPageLeft`（表紙が 1 枚）。しおりは「森へ」が 2 ページ、「よる」が 6 ページ。
  - 入稿用 PDF は 6 ページ。MediaBox 606.6 × 819.2pt、TrimBox は B5 の大きさで、BleedBox はその外側 3mm（8.5pt）。絵のあるページは、BleedBox の 4 辺から 2pt 内側の画素がどれも絵の色（文字だけのページと奥付は白、`fit=contain` のページの左右は白で、正しい）。見開きの 2 ページは塗り足しまで絵が続く。文字の位置は、閲覧用の本文と比べて、仕上がり線のずれを引いた差が 0.07pt 以内（入稿用だけにある語は隠しノンブル）。しおりは 1・5 ページ。💡「入稿用 PDF の本文は 6 ページです。…（あと 2 ページ）」が出た。
  - 閲覧用の本文 6 ページを S9-2 の直の組み（`f1-check.pdf`）と比べると、文字だけのページは同じで、差は絵の輪郭（PDF 向けの派生の JPEG 化）と奥付の副題の波ダッシュ（techbook 後処理）だけ。変えた CSS のままページの HTML を直に組むと、S9-2 と画素の差 0（`--vs-bleed` が 0 の組みは変わらない）。
  - Type 3 の書体は 0（`pdffonts`。入稿用の TrueType は隠しノンブル）。
- **あふれの検査**: F1 に 40 行の箱のページを足した本（F2）を単章で組む（`vs build 30-nagai`）と、🟡「contents/30-nagai.md:1 - 7 ページ目の文字が、紙面からあふれています（28 字が切れています）」が出た。F1 では 0。
- **本書と小説を r5.1 と比べた**（結合・入稿用・CSS の入口・入口の検査に手を入れたので、§9.2 の決まり 2。台本は `check/s9-3/build_compare.sh`）。B1 は S9-2 と同じく `@today` の出力（12/6 と 12/9）だけが違う（PDF p88 の 30 画素・EPUB と Kindle 用 EPUB の `22-extensions.xhtml` の 2 行・Kindle の中間生成物の `computedstyle` の差 0）。N1 は、閲覧用 PDF に表紙と裏表紙が綴じられて 30 → 32 ページになった（「決めたこと」の 1。表紙を除いた本文 30 ページは画素の差 0）。EPUB と Kindle 用 EPUB の差 0、Kindle の中間生成物の差 0。EPUBCheck は 4 つとも致命・エラー・警告 0。
- テスト: `page_spreads_pdf_test.rb`（7 件。組む並び・しおり・見開きの指定・あふれ・ページ数の知らせ・`--vs-bleed` の渡し方）・`trait_combination_check_test.rb`（固定レイアウトの 2 件を 4 件に書き換えた）・`container_class_check_test.rb`（＋1 件）・`pdf_builder_test.rb`（＋1 件。結合のテストの設定を、プリセットを当てた後の形（`size:` がある）に直した）・`plan_test.rb`（期待を直した）・S9-2 の 4 つのテストの場所の期待（`contents/`）。`rake test` は 4,997 件・失敗 0・スキップ 1。`bundle exec rubocop` は指摘 0。

### 11.5 S9-4 クリーン EPUB（2026-12-09）

**2026-12-09 ユーザー了承。** 下の「作ったもの」の 🔴・🟡・作成の一覧の文面、「仕様と違えたこと」の 1、「決めたこと」の 1〜6。

#### 作ったもの

- **流れ**（`build/epub/fixed_flow.rb`・`Epub::FixedFlow`）: `EpubFlow` が梱包の方法 `:fixed_epub` のときにここへ渡す。html/ のページの HTML をワークスペースの `EPUB/` へ写し、リフローの EPUB と同じ段（平らな CSS・`MarkBody`・`AuthorPriority`・`InversionReport`。`EpubFlow.transform_pages!` に切り出して共用した）を当て、書体を同梱し、絵を WebP にし、CSS が `url()` で指す素材を写し、ページを XHTML にして梱包する。並べるページは原稿（`PageSet`）から決める（`--no-clean` で残った前のビルドのページを拾わない）。EPUB だけを選んだ本は閲覧用 PDF を組まない（PDF を材料にしない）。
- **梱包**（`build/epub/fixed_package.rb`・`Epub::FixedPackage`）: §5.2 の表のとおり。OPF は `rendition:layout` `pre-paginated`・`rendition:spread` `landscape`・`rendition:orientation` `auto`、`spine` の `page-progression-direction`（`traits.binding`）、各 `itemref` の `page-spread-left`・`page-spread-right`（見開きはその左右、ほかは綴じの向きとページの偶奇。左綴じでは奇数ページが右）。識別子は `Epub::Opf.stable_project_uuid`、書誌は `VivliostyleConfigWriter` の解き方（リフローの EPUB と同じ出どころ）。素材は「パッケージの中の位置・種類（MIME）・properties」の一覧で受ける（S10 の動画の種類も表にある）。`mimetype` を無圧縮で先頭に置き、並べた素材だけを zip に入れる。Kindle の指針のメタデータは `Metadata#meta` に渡せば書く形にした（S9-5 で使う）。
- **`nav`**: `title=` を書いたページだけを載せ、1 つも無ければ最初のページを本の題で載せる。`landmarks` は本文の始まり（`bodymatter`）。
- **書体**（`build/epub/fixed_fonts.rb`・`Epub::FixedFonts`）: 字ごとに、実際にその字を組む書体の面を選び、面ごとに使った字だけの部分集合（`SvgFontEmbedder.subset`。ttfunk・maxp の直しも同じ）を `fonts/` に入れる。平らな CSS の `@font-face` は、入れた面だけを残して `src` を付け替え、ほかは消す。選び方は下の「決めたこと」の 1。
- **絵**: ページの絵（PNG・JPEG）を長辺 2048px（見開きのページは 4096px）・品質 85 の WebP にする（§4.2）。見開きの 2 ページは同じ絵を 1 枚だけ入れる。PNG・JPEG でない絵（SVG など）はそのまま入れる。表紙（`output.epub.embed` が true のとき）は今の表紙の画像を縮めずに `cover-image` として入れ、ページの並びには入れない（§5.4）。
- **固定レイアウトを止める 🔴 を `kindle` だけに絞った**（§9.2 の決まり 1）。文面は「固定レイアウト（page.layout: fixed）の本は、この版ではまだ kindle を組めません」と「config/book.yml の output.targets から kindle を外してください（pdf・print_pdf・epub は組めます）」。
- **作成の一覧**（`vs build` の最後の 📚 の行）: 固定レイアウトの本の EPUB に、大きさと同梱した書体を添える（「vivlio_starter_v1.1.0.epub（0.9 MB・同梱した書体: NotoSerifJP-Regular・NotoSerifJP-Bold）」。§4.2 と `v2-migration-plan.md` §2.4 の 14）。リフローの本の一覧は変えない。クリーン EPUB が 100 MB 以上なら 🟡「EPUB の大きさが N MB です（Kobo は 100 MB までの本を受け付けます）」と「→ images/ の絵の画素数を減らすか、PNG の絵を JPEG にしてください（EPUB の絵は長辺 2048px に縮めて入れます）」。

#### 仕様と違えたこと

1. **`landmarks` に表紙を載せない**（§5.2 の表は「表紙と本文の始まり」）。表紙はページの並びに入れない（§5.4）ので XHTML のページを持たず、`landmarks` から画像を指すと、並びの外の資源への参照になる。表紙は OPF の `cover-image` と `<meta name="cover">` で示す（Apple Books の本棚に表紙が出ることを確かめた）。

#### 仕様に無かったので決めたこと

1. **書体の面の選び方。** 「文字の箱で使う書体」を、名前で決め打ちせず、ブラウザと同じ順で字ごとに選ぶ。(1) ページの要素ごとに、当たる規則から `font-family` と `font-weight` を決める（詳細度と出現の順で勝つ宣言。無ければ親から継ぐ。`strong`・`b`・見出しは既定で太字）。`var()` は `LiteralResolver` の変数の表で解く。(2) 字ごとに `font-family` の並びの先頭からその字を持つ面を探し、同じ書体名の面が重なるときは後に書いた面から `unicode-range` と字の有無を見る（CSS Fonts の決まり。本文書体に無い字を HackGen と DejaVu の面で補う `book-fonts.css` の作りがそのまま働く）。太さは近い面を選ぶ。(3) 総称の書体名（`serif` など）に行き着いた字は端末の書体で組まれ、`--log=debug` で一覧にする。材料の本では、明朝の標準と太字の 2 面（96 字・17 字、計 32 KB）だけが入り、使われない 11 面（ゴシック・丸ゴシック・HackGen・DejaVu・キーの図）は入らなかった。`font` の一括指定と、疑似要素の `content` の字は数えない（ページの文字は箱の中の段落と行内の記法だけ。§2.3）。
2. **部分集合を作れない書体（TrueType でないもの）は丸ごと入れ**、`--log` で「書体を同梱しました: 名前（部分集合を作れないため丸ごと・N KB）」と示す。作成の一覧の大きさにも出る。
3. **絵の縮め方は、リフローの EPUB の割合の縮め方（`DerivedImage.viewport_target`）を使わない。** あれは PDF で測った版面に対する割合で縮めるもので、固定レイアウトの絵はいつもページいっぱいに敷かれる。上限（2048px・見開き 4096px）だけで縮める。PDF の枝の測定を待たないので、EPUB の枝が PDF の枝と並んで走れる。
4. **`nav` の見出しは「目次」、`landmarks` の項目は「本文」。** 読書アプリの目次の画面に出るのは項目（`title=`）の方で、見出しは出ない（Apple Books で確かめた）。
5. **パッケージの中の置き場はリフローの EPUB と同じ `EPUB/`**（`content.opf`・`nav.xhtml`・`page-NNN.xhtml`・`styles/`・`fonts/`・`images/pages/`・`covers/`）。`Epub::Opf` の手直し（`EPUB/content.opf` を開く）を S9-5 でもそのまま使える。
6. **奥付の副題の飾り（波ダッシュ）は、この段階では PDF にだけ出る。** 固定レイアウトのページの入口は奥付の CSS（`pages/colophon.css`）を読まず、PDF の飾りは techbook の後処理が足す画像である。奥付の組み方はテーマが書く（§7）ので、S9-6 で `picture-book` が奥付を組むときにそろえる。

#### §10 の論点の結果

- **論点 3（Apple Books が、同梱した書体と重ねた文字を PDF と同じ位置に出すか）: 出る。** 材料の本の EPUB（書名を `vs-test S9-4 F1` にした写し）を Apple Books の見開き（窓 1024 × 768）で開き、§9.3 の 8 か所（表紙・最初のページ・見開き・重ねた文字とルビ・文字だけのページ・`title=` からの目次・奥付・めくる向き）を撮った（`../vivlio-starter-v2-baseline/check/s9-4/books/`）。1 ページ目は右に 1 枚で出て、見開きは絵がノドをまたいでつながる（間に細い線。§4.3 で受け入れたもの）。目次は「森へ 1」「よる 5」。書体が同梱したものかは、EPUB の中の明朝の部分集合を同じ字の丸ゴシックに差し替えた写しで見た。字形が丸ゴシックに変わったので、Apple Books は同梱の書体で組んでいる。
- Chromium で XHTML を `viewport` の大きさ（688 × 971）で描くと、6 ページとも PDF（96dpi で描いたもの）との画素の差は 0.5% 未満（色の差 10% を許して）で、差は字の縁のぼかしと、上の「決めたこと」の 6 の副題だけ。文字の箱の左上は、既定の左 8% が 55.0px（41.27pt）、`x=10%` が 68.8px（51.59pt）で、S9-2 で PDF から測った値と合う。読み込まれた書体は同梱した Noto Serif JP の 400・700 だけ。

#### 確かめた結果

- **材料の本 F1**（`../vivlio-starter-v2-baseline/check/s9-4/`。S9-3 の `make_f1.rb` の写しで作り、`scripts/build_copy.rb --targets pdf,epub` で `vs build`）は終了コード 0。EPUB は 6 ページ・0.9 MB（表紙の画像が 0.85 MB）で、EPUBCheck は致命・エラー・警告 0。OPF の `rendition:*`・`page-spread-*`（右・左・右・左・右・左）・各ページの `viewport`（`width=688, height=971`）・`nav` を見た。`epub` だけを選んだ組み（閲覧用 PDF を組まない）も終了コード 0・EPUBCheck 0。
- **本書と小説を r5.1 と比べた**（`EpubFlow` の段を切り出し、`Epub::Stylesheets.bundle_flat!` に引数を足したので、§9.2 の決まり 2。台本は `check/s9-4/build_compare.sh`）。B1 は S9-3 と同じく `@today` の出力（12/6 と 12/9）だけが違う（PDF p88 の 30 画素・EPUB と Kindle 用 EPUB の `22-extensions.xhtml` の 2 行・Kindle の中間生成物は要素 27,590 で `computedstyle` の差 0）。N1 は、S9-3 で了承を得た表紙の 2 ページ（30 → 32 ページ）だけが r5.1 と違い、S9-3 の N1 の PDF とは 32 ページとも画素の差 0。EPUB と Kindle 用 EPUB の差 0、Kindle の中間生成物の差 0。EPUBCheck は 4 つとも致命・エラー・警告 0。
- テスト: `fixed_package_test.rb`（5 件）・`fixed_fonts_test.rb`（3 件）・`fixed_flow_test.rb`（2 件。ImageMagick が無ければ飛ばす）・`build_command_test.rb`（＋1 件）・`trait_combination_check_test.rb`（kindle だけを止める形に書き換えた）。`rake test` は 5,008 件・失敗 0・スキップ 1。`bundle exec rubocop` は指摘 0。

### 11.6 S9-5 Kindle（画像のページ）（2026-12-09）

**2026-12-10 ユーザー了承。** 下の「作ったもの」の 🔴 の文面と作成の一覧、固定レイアウトでは Kindle Previewer の 💡 を出さないこと、「決めたこと」の 1〜3。

#### 作ったもの

- **流れ**（`build/epub/fixed_image_flow.rb`・`Epub::FixedImageFlow`）: `EpubFlow` が梱包の方法 `:fixed_epub_images` のときにここへ渡す。PDF 枝が組んだ本文の PDF（`_sections.pdf`。表紙を結合する前の、原稿のページだけのもの）を `pdftoppm` で長辺 1920px・品質 85 の JPEG にし、1 ページ 1 枚の XHTML に画像を 1 枚だけ置いて、クリーン EPUB と同じ梱包（`Epub::FixedPackage`）で `<名前>-kindle.epub` にする。KPF にはしない（`v2-feasibility-notes.md` §4.1）。
  - 画像の `alt` は、そのページの絵の `alt` と、ページの文字（文字の箱と奥付。ルビの読みは除く）を全角の空白でつないだもの（§2.4）。
  - `viewport` はページの HTML のもの（判型を 96dpi の px にした値。クリーン EPUB と同じ）。画像は CSS でその大きさに敷く。Kindle の CSS は `var()` を読まないので px で書く。
  - OPF の Kindle の指針のメタデータは、S9-0 の版と同じ組（`fixed-layout` `true`・`original-resolution`（`viewport` の値）・`orientation-lock` `none`・`primary-writing-mode`（横書きは `horizontal-lr`、縦書きは `vertical-rl`）・`book-type` `children`）。
  - 表紙は `output.kindle.embed` が true のときだけ入れる（今の決めのまま。既定の false は、KDP の表紙の欄に上げた画像と二重にならないため）。
  - 本文の PDF のページ数が原稿のページ数と違えば 🔴「Kindle 用の EPUB を作れませんでした（本文 PDF が N ページで、原稿は M ページです）」で作らない（ページと画像が 1 枚ずれた本を出さない）。
- **枝の待ち合わせ**: PDF 枝に段 `snapshot pages for kindle`（`check text overflow` の直後。固定レイアウトで `kindle` を選んだ本だけに載る）を足した。本文の PDF を `.cache/vs/build/kindle-pages.pdf` へ写し、待っている EPUB 枝を解放する。門の形は `RotateTableImages` と同じ（`arm!`・`release!`・`wait_until_ready!`。PDF 枝の終わりにも必ず解放する）。写しを読むのは、PDF 枝の後の段が本文の PDF を書き換えても、組み上がった紙面を読むためである。材料の本では、EPUB 枝が 14 秒待った（クリーン EPUB を先に作っても PDF の方が遅い）。
- **固定レイアウトを止める 🔴 を外した**（§9.2 の決まり 1。`TraitCombinationCheck#fixed_layout` を消した）。固定レイアウトの本は四つの出力先とも組める。
- **作成の一覧**: 固定レイアウトの本の Kindle は KPF ではなく `<名前>-kindle.epub` を載せ、大きさを添える（「vivlio_starter_v1.1.0-kindle.epub（0.1 MB）」）。**Kindle Previewer の入れ方の 💡**（`KindlePreviewerNotice`）は、固定レイアウトの本では出さない（KPF を作らないので、Kindle Previewer が無くても失うものが無い）。

#### 仕様に無かったので決めたこと

1. **材料の PDF は、結合した閲覧用 PDF ではなく、表紙を結合する前の本文の PDF にする。** 表紙は `cover-image`（§5.4）で、ページの並びに入れない。結合した PDF から表紙のページを数えて外すより、原稿のページと 1 対 1 の本文の PDF を読む方が、ページと原稿の対応が作りで決まる。
2. **ページの画像の大きさ（1920px・品質 85）は下げない**（§4.2 の測り）。材料の本の 6 ページは平均 64 KB・最大 82 KB で、目安の 400 KB を大きく下回る。絵が単純な図形なので小さく出ている。写真や細かい筆致の絵では大きくなるので、`vs build --log` に平均と最大を示す（「ページの画像: 平均 64 KB・最大 82 KB（目安 400 KB）」）。雛形の本（S9-7）でも測って記録する。
3. **KDP のプレビューは、この段階では見ない。** S9-0 の答えはまだ無く（`vivlio-starter-kdp` スキルを作ってから）、§9.3 のとおり S9-7 でユーザーが雛形の Kindle 用の EPUB を上げて見る。それまでの作りは §9.1 の「B が通る」の場合（計画どおり）とする。B が通らなかったときの手は §9.1 の表のとおり。

#### 確かめた結果

- **材料の本 F1**（`../vivlio-starter-v2-baseline/check/s9-5/`。S9-4 の `make_f1.rb` の写し）を `--targets pdf,epub,kindle` で `vs build` して終了コード 0。Kindle 用の EPUB は 6 ページ・0.1 MB（表紙なし）、EPUBCheck は致命・エラー・警告 0。クリーン EPUB も EPUBCheck 0。OPF の `rendition:*`・`page-spread-*`（右・左・右・左・右・左）・Kindle の指針のメタデータを見た。
- **Kindle Previewer 4.0.6**（確かめの途中で 4.0.5 から上げ、両方で同じ結果を得た）: 表紙を入れた写し（書名を `vs-test S9-5 F1` にし、`output.kindle.embed: true`・`--targets kindle` だけ。閲覧用 PDF は出さずに組む）を変換して、記録は Success・エラー 0・品質の問題 0・Enhanced Typesetting は Not Supported（固定レイアウトとして正しい）。タブレットの横向きで §9.3 の 8 か所を撮った（`check/s9-5/kp/shots/`）: 表紙・1 ページ目が右に 1 枚・見開きの絵がつながる（間に細い線。§4.3 で受け入れたもの）・ルビ（「森」に「もり」）・文字だけのページ・目次（「森へ」「よる」。「よる」で 4・5 ページの見開きへ飛ぶ）・奥付（PDF の副題の波ダッシュも画像なので出る）・左から右へのめくり。最後のページ（6 ページ・左）は、Kindle Previewer では 1 枚で中央に出る。4.0.6 の画面は `check/s9-5/kp406/shots/`。
- **本書と小説を r5.1 と比べた**（段の表と `EpubFlow` に手を入れたので、§9.2 の決まり 2。台本は `check/s9-5/build_compare.sh`）。S9-4 と同じく、B1 は `@today` の出力だけ（PDF p88 の 30 画素・EPUB と Kindle 用 EPUB の `22-extensions.xhtml` の 2 行・Kindle の中間生成物の `computedstyle` の差 0）、N1 は S9-3 で了承を得た表紙の 2 ページだけが違い、S9-4 の N1 の PDF とは 32 ページとも画素の差 0。EPUBCheck は 4 つとも 0。B1 の KPF の変換（Kindle Previewer 4.0.6）は、4.0.5 と同じくエラー 0・注意 30 件。
- テスト: `fixed_image_flow_test.rb`（4 件）・`kindle_previewer_notice_test.rb`（＋1 件）・`trait_combination_check_test.rb`（四つの出力先とも組める形に書き換えた）・`plan_test.rb`（写しの段）。`rake test` は 5,012 件・失敗 0・スキップ 1。`bundle exec rubocop` は指摘 0。

### 11.7 S9-6 テーマ `picture-book` と縦書きの絵本（2026-12-10）

**2026-12-10 ユーザー了承。** 下の「作ったもの」の紙面・プリセットの値・`tokens:` の名前と値、「仕様と違えたこと」の 1・2、「決めたこと」の 1〜7。

#### 作ったもの

- **テーマ `picture-book`**（`themes/picture-book/`。`theme.yml`・`text.css`・`colophon.css`）: `supports` は組方向が `[horizontal, vertical]`・レイアウトが `[fixed]`・出力先が四つ。`features:` は空・`options:` は置かない。
  - 文字の箱: 白い板（地は不透明度 85% の白・角の丸み 0.5em・余白 0.5em × 0.75em）に、字の大きさは判型の基準の字の大きさの 2 倍（B5 は 21pt）・行送り 1.6・字の色 `#222`。段落の間は半行。文字だけのページは板を敷かない。
  - `tokens:` は `--book-text-box-size`（`calc(var(--book-font-size) * 2)`）・`--book-text-box-color`（`#222`）・`--book-text-box-bg`（`rgb(255 255 255 / 0.85)`）。著者は `custom.css` で変えられる（板を消すなら `--book-text-box-bg: transparent`）。
  - 奥付: リフローの本の奥付（`pages/colophon.css`）と同じ並び（書名・下線つきの副題・発行日・4 字の両端そろえの一覧と下線・権利の表記・右寄せの Powered by）を、判型の基準の字の大きさに対する em で組む。副題の前後の飾りは `book.subtitle_style`（wave・bar・none）のとおり。S9-4 の「決めたこと」の 6（波ダッシュが PDF にだけ出る）を、これでそろえた。
- **本の種類の既定**（`BookProfile` の `picture_book`）: `theme.name: picture-book`、`typography.body.font` と `typography.heading.font` に `Zen Maru Gothic`（丸ゴシック。同梱の書体）。
- **縦書きの絵本**（`page.writing_mode: vertical` と `page.layout: fixed`）: ページの入口に `stylesheets/base/fixed-vertical.css` を足す（`Css::EntryWriter`。`base/fixed.css` の後）。ページ（`body` と絵）は横のまま、文字の箱だけを縦に組み、奥付は横に組む（縦書きの小説と同じ）。見開きの左右（右綴じでは先のページが右）・OPF の `page-progression-direction`・Kindle の `primary-writing-mode`・PDF の `/Direction /R2L` は、S9-1〜S9-5 の作りがすでに `traits.binding` から書いていた。
- **判型のプリセットの値**: 基準の字の大きさを `b5l_standard` 10.5pt・`a4l_standard` 12pt・`sq210_standard` 10.5pt に決めた（文字の箱は 21pt・24pt・21pt）。`page_presets.yml` の「仮の値」を外した。
- **`vs theme:check`**: テーマが対応するレイアウトのページの種類だけを組んで判定する。固定レイアウトのページは EPUB だけで判定し、Kindle の検査（届かない宣言・`kindle_tokens:`）はしない（Kindle の固定レイアウトはページの画像で、CSS を持たない。§2.4）。リフローのテーマでは、固定レイアウトのページを組まなくなった。`vs theme:check picture-book` は 🔴・🟡・💡 とも 0。

#### 仕様と違えたこと

1. **箱の既定の位置は、テーマでなく vs が決める**（§7 の表はテーマに「既定の位置（箱に入れない段落の置き場）・文字だけのページ」を置いていた）。位置は組方向で変わる（下の「決めたこと」の 3）ので、テーマが書くと、横書きと縦書きの両方に対応するテーマは位置の規則を二通り持つことになる。テーマは見た目だけを書き、横書きと縦書きで同じ `text.css` が使える。文字だけのページの、位置を書いていない箱は、ページの HTML を書くときに `.center` を付けて中ほどに置く（`FixedPages::Renderer`）。テーマは、theme 層で位置の規則を書けば今までどおり変えられる。
2. **縦書きの本のクリーン EPUB は、書体を丸ごと同梱する**（§5.2 は「使った字だけの部分集合」）。ttfunk の部分集合は `GSUB`・`vhea`・`vmtx` の表を持たず、縦書きの字形への置き換え（「、」「。」「「」「ー」の `vert`）と縦の送りが無くなる。材料の本を Chromium で描くと、句読点とかぎ括弧と長音が横書きの形で組まれ、字の間が空いた（PDF は正しい）。丸ごとの書体に差し替えると PDF と同じになった。丸ゴシックは 1 面 3.7 MB で、材料の本のクリーン EPUB は 5.0 MB（横書きは 0.9 MB）。100 MB の上限（§4.2）までは遠い。`vs build --log` の記録は「書体を同梱しました: ZenMaruGothic-Regular.ttf（縦書きの字形を保つため丸ごと・3743 KB）」。

#### 仕様に無かったので決めたこと

1. **`tokens:` の名前**は `--book-text-box-*`（文字の箱。契約 HTML の `.vs-text`）。`theme-contract-spec.md` §5.1 の決まりのとおり公開する変数の `--book-*` にし、§7 の三つ（字の大きさ・色・地の色）だけを置いた。行送りと板の余白はテーマの中の値にした（迷う項目は足さない）。
2. **書体は種類の既定値で決める。** 書体は `book-settings.css`（settings 層）が書き、テーマの `tokens:`（tokens 層）に勝つので、小説の見出しの明朝（`novel-vertical-spec.md` §3.3）と同じく、テーマでなく `BookProfile` に置いた。絵本の文字は、子どもが読む大きな字なので丸ゴシックにした。
3. **縦書きの箱の位置は、横書きの軸を入れ替えて決める**（`base/fixed-vertical.css`）。横書きの箱は、行の長さ（幅）がページの 84% で、行を重ねる向き（縦）の位置を名前で選ぶ（既定は下・`.top`・`.center`）。`.left`・`.right` は行の長さを半分にする。縦書きの箱は、行の長さ（高さ）をページの 84% までにし、行を重ねる向き（横）の位置を名前で選ぶ（既定は右＝読み始めの側・`.left`・`.center`）。`.top`・`.bottom` は行の長さを上半分・下半分までにする。割合の `x=`・`y=`・`w=` は横書きと同じく、ページに対する左・上・幅（`y=` を書いた箱は、そこから下の余白 6% までを行の長さの上限にする）。原稿の記法は変えていない。
4. **縦書きの箱の行の長さは中身に合わせて縮め、上の値を上限にする。** 横書きの帯と同じく 84% に伸ばすと、短い文のページで、箱の地が縦の長い棒になった（材料の本の 1 ページ目）。横書きの箱は今のまま、幅を決めた帯にする（絵本の文字の帯として見慣れた形）。
5. **縦書きの絵本で索引を有効にした本には、固定レイアウトの 🟡 だけを出す。** 「縦書きの本では、索引と用語集のページを作りません」と「固定レイアウトの本では、…」が同じ直し方で二つ並んでいた。
6. **対応しないテーマの 🔴 で勧めるテーマは、本の組方向とレイアウトにも対応するものに絞る。** 縦書きの小説の本で `standard` を選ぶと、「縦書きに対応するテーマ: novel・picture-book」と、固定レイアウトだけの `picture-book` を勧めていた。
7. **奥付の副題の飾り（「～」）は疑似要素の字で書く**（`pages/colophon.css` と同じ）。PDF は今までどおり techbook の後処理が画像に替える。クリーン EPUB は、横書きの本では部分集合に入らない（§11.5 の「決めたこと」の 1。疑似要素の字は数えない）ので端末の書体で組まれ、縦書きの本では丸ごとの書体で組まれる。

#### 確かめた結果

- **材料の本**（`../vivlio-starter-v2-baseline/check/s9-6/`。`make_f1.rb` が `book.type: picture_book`・テーマ `picture-book` の F1（横書き）と F1v（縦書き）を作る。`stylesheets/` と `themes/` はリポジトリへの symlink）を `--targets pdf,print_pdf,epub,kindle` で `vs build` して、どちらも終了コード 0・🔴 0。🟡 は材料の本の `book.yml` に残した `standard` の `theme:` のキーと、`index_glossary.enabled: true` の分だけ（雛形の `book.yml` は S9-7 で絵本のキーだけにする）。EPUBCheck は四つの EPUB とも致命・エラー・警告 0。
- **縦書きの本**: PDF は `/Direction /R2L` と `/PageLayout /TwoPageLeft`（前に表紙 1 枚）で、右から左へ読む閲覧ソフトでは本文の 1 ページ目が 1 枚だけ左に、見開きの 2・3 ページが右・左に並ぶ。見開きの絵は、先の 2 ページ（右）が絵の右半分、3 ページ（左）が左半分を見せる。クリーン EPUB と Kindle 用 EPUB の OPF は `page-progression-direction="rtl"`、`page-spread-*` は左・右・左・右・左・右、Kindle 用は `primary-writing-mode` が `vertical-rl`。クリーン EPUB のページを Chromium で `viewport` の大きさに描くと、書体を丸ごと入れた後は PDF と同じ紙面になった（「仕様と違えたこと」の 2）。
- **Kindle Previewer 4.0.6**（縦書き・表紙入りの写し。書名 `vs-test S9-6 F1v`・`output.kindle.embed: true`・`--targets kindle`）: 変換は Success・エラー 0・品質の問題 0・Enhanced Typesetting は Not Supported。タブレットの横向きで、左の矢印で先へ進み（右綴じ）、表紙 → 1 ページ（1 枚）→ 2・3 ページ（右・左。見開きの絵がつながる）→ 4・5 ページ（右・左）→ 奥付（1 枚）の順に出た。縦書きの字・ルビ・強調・色の字も紙面のとおり。撮った画面は `check/s9-6/kp/shots/`。
- **判型**: F1 を `b5l_standard`・`a4l_standard`・`sq210_standard` でも組んだ（`--targets pdf`。終了コード 0。縦長の絵なので、縦横比の 🟡 が出て上下が切れるのは想定どおり）。文字の箱・文字だけのページ・奥付が、どの判型でも同じ釣り合いで組まれる。
- **本書と小説を r5.1 と比べた**（`Css::EntryWriter` と `TraitCombinationCheck` に手を入れたので、§9.2 の決まり 2。台本は `check/s9-6/build_compare.sh`）。B1 は `@today` の出力（12/6 と 12/10）だけが違う（PDF p88 の 253 画素・EPUB と Kindle 用 EPUB の `22-extensions.xhtml` の 2 行・Kindle の中間生成物は日付の行の箱の幅 4 か所。S9-5 の B1 とも、この 4 か所だけ）。N1 は S9-3 で了承を得た表紙の 2 ページだけが r5.1 と違い、S9-5 の N1 の PDF とは 32 ページとも画素の差 0。EPUB と Kindle 用 EPUB の差 0、Kindle の中間生成物の差 0。EPUBCheck は 4 つとも 0。
- テスト: `book_profile_test.rb`・`fixed_fonts_test.rb`・`renderer_test.rb`・`entry_writer_test.rb`・`theme_commands_test.rb`・`trait_combination_check_test.rb`（各 ＋1 件。最後のものは、同梱のテーマが増えた一覧の期待値を直し、字下げの崩れた 1 件を直した）。`rake test` は 5,018 件・失敗 0・スキップ 1。`bundle exec rubocop` は指摘 0。
- 雛形への複製（`ruby scripts/copy_to_scaffold.rb`。`themes/picture-book/`・`stylesheets/base/fixed-vertical.css`・`config/page_presets.yml`）は、まだ行っていない。

### 11.8 S9-7 雛形と完了の確かめ（2026-12-10）

**2026-12-10 ユーザー了承。** 下の「作ったもの」（雛形の作品と絵・表紙・絵本の既定 `book.cover: master`・ほかのコマンドの扱い・文字の箱の `keep-all`）、「仕様と違えたこと」の 1、「決めたこと」の 1〜4、二度組みで見つけた不具合の直し。本書 14 章の「番号の無い」は、表記の揺れを後で決めるまで `<!-- no-lint -->` で抑える（ユーザー判断）。

#### 作ったもの

- **雛形 `scaffolds/picture_book/`**（12 ページの「まるくんの さんぽ」。`b9bdda38`）: 絵と文字のページ・見開き 2 組（2・3 ページと 6・7 ページ）・`fit=contain` の絵・文字だけのページ・ルビ（`{散歩|さんぽ}`・`{森|もり}`）・強調・名前の位置と割合の位置の箱・`title=` の付いたページ 2 つ（「あさ」「よる」）・`@page colophon`。原稿は場面ごとに 2 ファイル（`10-hiru.md` 5 ページ・`20-yoru.md` 7 ページ）で、絵は `vs create` が作るのと同じファイルごとの画像のディレクトリ（`images/10-hiru/`・`images/20-yoru/`）に置いた。`book.yml` は絵本で意味のあるキーだけ（書誌・表紙・テーマ・判型と組方向・書体・出力・振り仮名・校正）。権利ページを作らないので `legal:` は載せず、奥付の書名の書体として `typography.heading` を載せた。
- **絵の台本 `scripts/make_picture_book_art.rb`**: 丸・三角・四角の登場人物（まるくん・さんかくさん・しかくくん）を SVG で描き、`rsvg-convert` で B5 の 350dpi の PNG にする（1 ページ 2508 × 3541px・見開きは 2 倍の幅）。8 枚で 0.8 MB。平らな色の絵なので、JPEG より小さく、輪郭も滲まない。
- **表紙**: `covers/frontcover_master.svg`・`backcover_master.svg`（同じ台本が書く）。書名・副題・著者名は `{{title}}`・`{{subtitle}}`・`{{author}}` で、vs が `book.yml` の値を入れる。`vs new` で付けた書名が、そのまま表紙に載る。座標は同梱の表紙と同じ幅 595 で書き、書名の縮小率 `{{title-scale}}` がそのまま使える。著者が `frontcover_master.png` を置けば、そちらが先に使われる（`covers/_README.md` の順）。
- **本の種類の既定**: 絵本の `book.cover` を `master` にした（§5.4「絵本の表紙は絵」。雛形の `book.yml` の値は種類の既定値と同じでなければならない＝`book_profile_test.rb` の (2)）。絵を置いていない絵本は、今の `master` と同じく、下敷きの場所と `light` への切り替えを示して止まる。
- **`copy_to_scaffold.rb`**: 絵本の判型の表紙の下敷き（B5 横・A4 横・正方形）を絵本の雛形へ分ける。`vs new --type` のヘルプに「picture_book: 絵本」。
- **ほかのコマンド（§6）**:
  - `vs lint`: 固定レイアウトの本では、`@page`・`@spread` の行を校正の対象から外す（`NotationGuard::PAGE_DIRECTIVE`。解析では空行・`--fix` では行ごと退避）。`@page colophon` の `colophon` がスペルチェックに掛かっていた。文字の箱の行（`:::{.text …}`）は、囲みの行としてもう外れていた。分かち書きの空白は、絵本の既定の規則の組 `minimal` が `preset-ja-spacing` を切るので指摘されない。
  - `vs metrics`: 同じ行を記法として数える。材料の本で、絵のパスと属性が本文に入り、英字が 42% になっていた（直した後は本文 83 字・英字 0%）。
  - `vs create`: 固定レイアウトの本では、番号に依らず `CHAPTERS:` に入れ（`00`・`9x` を `PREFACE:`・`APPENDICES:` に入れると、次の `vs build` が `FixedLayoutCatalogCheck` の 🔴 で止まっていた）、ページの見本 `templates/page.md` を使う。
  - `vs rename`: 画像のディレクトリを移すときに、区切りの行の `image=` の `images/<旧>/`（と `<旧>/`）を書き換える（`ChapterRename#follow_page_images`）。絵本の `image=` は書いたパスで引くので、ディレクトリだけが移って絵が見つからなくなっていた。
  - `vs preflight` と単章のビルドは S9-2・S9-3 で済んでいた。`vs furigana` は `@` で始まる行をもともと書き換えない。
- **テーマ `picture-book` の文字の箱**: `word-break: keep-all` と `overflow-wrap: anywhere`。分かち書きの文が語の途中（「いきま／す。」）で折り返されていた。空白と約物の所でだけ折り返し、空白の無い長い文は、あふれる前にどこでも折り返す。

#### 仕様と違えたこと

1. **`vs metrics` の表示は、ほかの種類と同じ節のまま**（§6 は「字数と漢字の水準だけを示す」）。分量の判定（`metrics.use: none`）は外れているが、文構造・語彙・読みやすさの節も出る。絵本だけ節を減らす作りは表示の側の分岐が要り、2.0 の後のページごとの字数（`PLANNED.md`）と一緒に考える方が筋がよい。

#### 仕様に無かったので決めたこと

1. **区切りの行を外すのは固定レイアウトの本だけ。** リフローの本の行頭の `@page` は、CSS の説明の地の文でありうる。綴りはビルドの読み取り（`Manuscript::DIRECTIVE`）を使い、`alt=` の文も校正しない（§6 のとおり行ごと外す）。
2. **ページの見本は共通の雛形の `templates/page.md`**（絵本の雛形で `templates/chapter.md` を差し替えない）。`vs upgrade` は `templates/` を種類に依らず共通の雛形と突き合わせるので、差し替えると技術書の見本に戻されるか、競合として尋ねられる。中身は `@page title="{{TITLE}}"` と、絵の敷き方を一文で示す段落。
3. **雛形の絵は PNG**（JPEG にしない）。350dpi のままで 8 枚 0.8 MB。
4. **雛形のスペルチェックのユーザー辞書は空**（共通の雛形の辞書は本書の語を持つ）。

#### 確かめた結果

**§9.3 の機械で見るもの**（雛形を `scripts/build_copy.rb` で写して組んだ。基準 r6 の P1 も同じ結果）:

1. 四つの出力先とも終了コード 0。🔴・🟡・💡 とも 0。`vs lint`・`vs preflight` も指摘 0。
2. 閲覧用 PDF は 515.9 × 728.5pt（B5）で 14 ページ（原稿の 12 ページ＋表紙・裏表紙）。
3. 入稿用 PDF は 12 ページで、TrimBox が B5、BleedBox が四方に 3mm 広い（606.6 × 819.2pt）。絵を敷いたページは、四辺の端の画素がどれも白でない。白い端は、`fit=contain` の 8 ページの上下・文字だけの 9 ページ・奥付の 12 ページだけ（どれも絵の無い所）。
4. 文字の箱の位置: `x=10%` の箱の左端は 51.59pt（原稿の値との差 0.001pt）、`y=72%` の箱の上端は 524.45pt（同 0.07pt）、名前の位置 `.left .top` は 8%・6% の所。どれも 1mm 以内。
5. Type 3 の書体は 0（表紙は同梱の丸ゴシックを埋め込む）。
6. 契約 HTML は 12 ページで、`HtmlContract` の検査が通り、分類できないページは 0。`body` は `vs-fixed`・ページの種類・`vs-epub` のクラスを持つ。
7. EPUBCheck は 2 つの EPUB とも致命・エラー・警告 0。OPF は `rendition:layout` が `pre-paginated`・`rendition:orientation` が `landscape`・`rendition:spread` が `auto`、`page-progression-direction` が `ltr`、`page-spread-*` は左 6・右 6 で見開き（2・3 ページと 6・7 ページ）の左右が合う。
8. Kindle Previewer 4.0.6 は Kindle 用の EPUB を変換して Success・エラー 0・品質の問題 0（Enhanced Typesetting は Not Supported。固定レイアウトとして正しい）。
9. クリーン EPUB は 298,327 バイト、Kindle 用の EPUB は 439,224 バイト。

**§9.3 の目で見るもの**（画面は基準 r6 の `screens/P1/`）: PDF・Apple Books・Kindle Previewer の 3 つで、表紙・最初のページ（右に 1 枚）・見開きの絵がつながること・絵に重ねた文字とルビ（「散歩」に「さんぽ」・「森」に「もり」）・文字だけのページ・目次（「あさ」「よる」）・奥付・左から右へのめくりを見た。Apple Books では文字の箱が PDF と同じ位置にあり、書体は同梱の Zen Maru Gothic で出る。Kindle Previewer と Apple Books は、表紙を入れて書名を `vs-test S9-7 P1` にした写しで見た（Apple Books の写しは、ユーザーがライブラリから消す）。**KDP のプレビュー**（2026-12-11。`vivlio-starter-kdp` スキル）: 雛形の Kindle 用の EPUB（P1）を KDP に下書きとして上げた。受け付けられ（処理 30 秒・原稿チェックは「誤字脱字はありません」）、オンラインのプレビューアーで 3 つの端末（タブレット・スマートフォン・Kindle 電子書籍リーダー）の縦横とも 13 画面（表紙＋12 ページ）が PDF と同じ並びで出た。見開きは、オンラインのプレビューアーが組まないので Kindle Previewer 4 の画面で見たものを使う。新しいタイトルの週ごとの作成数の上限に掛かったので、S9-0 の B の下書きを上書きして使った（ユーザー判断）。結果の表は `v2-feasibility-notes.md` §4.2。

**全部の比べ**（基準 r6 を組み、r5.1 と比べた。`VERSIONS.md` の r6 の節）: B1〜B5 は、22 章の `@today`（組んだ日）が出る 1 ページと、EPUB・Kindle 用 EPUB の同じ 2 行だけが違う。N1 は S9-3 で了承を得た表紙の 2 ページだけが違い、S9-5 で組んだ N1 とは差 0。B4 は差 0。B1 と P1 は二度組んで、PDF・EPUB・Kindle 用 EPUB・Kindle の中間生成物とも差 0。

**二度組みで見つけた不具合**: 絵本のクリーン EPUB の絵（WebP）の名前に、絵の絶対パスと更新時刻のハッシュを付けていたので、別の場所で組むと、同じ原稿でも絵の名前と OPF・ページの `src` が変わった（P1 の二度組みで 27 件の違い）。名前を絵の中身と大きさのハッシュで決めるよう直した（`Epub::FixedFlow#stage_image`・`fixed_flow_test.rb` に二度組みのテスト）。Kindle 用の EPUB は名前がページの番号なので、もとから変わらない。

**テスト**: `rake test`・`rake test:standard` とも 5,024 件・失敗 0（スキップ 1 件は前からのもの）。`test:layout`・`test:targets`・`test:notation`・`test:package` は緑。`test:manual` は 1 件が赤: 本書の 14 章 77 行の「番号の**無い**原稿」が `vs lint` の規則（「無い → ない」）に掛かる。12/6 に master から取り込んだ文で（改善案 #231・`d7075859`）、master にも同じ文がある。S9 の変更とは関係しない。最初の `rake test`・`test:standard` の赤 1 件は、同梱のテーマに `picture-book` が加わったのに、テストが前の一覧（novel・standard）を期待していたもの（`394e1e47` で直した）。

**gem の大きさ**: `gem build` で 60,473,344 バイト（1.0.1 の 56,281,600 バイトの 1.07 倍。§9.2 の上限は 2 倍）。絵本の雛形の絵（0.8 MB）と、表紙の下敷き（絵本の 3 つの判型）の分が増えた。
