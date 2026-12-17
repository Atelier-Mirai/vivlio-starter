# 動画（記法と、出力先ごとの置き換え）

> 作成日: 2026-11-17
> ステータス: **実装済み**（段階 S10。S10-1〜S10-5 は 2026-12-17 までに完了・了承。基準 r7。実装記録は §10〜§15）。Kindle の固定レイアウトのリンクの箱は確かめられず、2.0 の後へ回した（§0 の表・`PLANNED.md`）
> 対象: 原稿に動画を置く記法と、`pdf`・`print_pdf`・`epub`・`kindle` のそれぞれでの置き換え。どの種類の本（技術書・小説・絵本）でも使う
> 出自: `v2-s9-picture-book-consultation.md` §4.11（2026-11-17・Fable）
> 組になる仕様書: `v2-architecture-spec.md` §4.5（出力先で形が変わる素材。契約 HTML と置き換えの表の正典）・`picture-book-spec.md`（固定レイアウトのページの箱と梱包）・`notation-implementation-guide.md`（B 型・C 型・E 型）・`v2-migration-plan.md`（段階の順。S10 は S9 の後）

---

## 0. 決定の一覧（骨組み）

**範囲。** 動画は、どの種類の本でも使える記法にする。`v2-architecture-spec.md` §4.5 の置き換えは種類に依らない書き方で決めてあり、技術書の操作の動画にも同じ要望がある。絵本だけにすると、契約 HTML の `figure.vs-video` の変換を固定レイアウト用に閉じ込めることになり、後で開くときに作り直しになる。

| 項目 | 決定 |
| :--- | :--- |
| 記法 | 画像と同じ形で、拡張子で見分ける: `![代替テキスト](clip.mp4){poster=clip.jpg url=https://… width=80%}`。前処理変換型（B 型）で `figure.vs-video` にする。番号は「動画 3-1」と図とは別に数える。固定レイアウトのページでは、ページいっぱいの `@page video=…` と、同じ 1 行に `align=top-right`・`x=`・`y=` で位置を書く形の 2 つ（§2。2026-12-12 決定） |
| 置き場 | 章ごとの `videos/<章のファイル名>/`（画像の `images/<章>/` と同じ決まり。原稿にはファイル名だけを書く。§2.2。2026-12-12 決定）。`build_copy.rb` と雛形の素材の一覧に足す |
| ポスター画像 | `poster=` の指定が先。無ければ、ffmpeg で最初のこまを切り出す（生成資産型。`GeneratedAssetCache`）。**ffmpeg は必須にしない**: `vs doctor` には「`poster=` の無い動画があるときだけ要る道具」として載せる。指定も ffmpeg も無ければ 🔴 で、二つの直し方（`poster=` を書く・ffmpeg を入れる）を示す |
| `url=`（`data-vs-url`） | 必須にしない。無ければ、閲覧用 PDF・入稿用 PDF・Kindle を作るときだけ 🟡（2026-12-13 に改めた。§11）。`example.com/…` のようにドメイン名で始まる値は `https://` を補う。入稿用 PDF の QR コードは `url=` があるときだけ添える |
| 形式の検査 | `.mp4` でない入れ物（`.mov` など）と、H.264 でない符号化（HEVC など）の `.mp4` は、ffmpeg があれば H.264 の `.mp4` に自動で変換する（2026-12-13 決定。§11）。ffmpeg が無ければ、`.mp4` でない入れ物は 🔴、符号化は見ない |
| 大きさ | EPUB が 100 MB を超えたら 🟡（決定済み）。動画 1 本ごとの大きさを出力の一覧に示す |
| 自動再生・繰り返し | 2.0 では作らない（`controls` つきの再生だけ） |
| Kindle の固定レイアウト | 画像のページに、ポスター画像が焼かれて届く（`picture-book-spec.md` §2.4）。リンクは、S9-0 の B でリンクが効けば透明な `<a>` の箱、効かなければポスターの下に URL を字で焼く。**B のリンクはまだ確かめられていない**（KDP のオンラインのプレビューアーでは押せず、Kindle Previewer 4.0.6 では押しても反応がない。`v2-feasibility-notes.md` §4.2）。S10 の初めに、実機で B の 7 ページの箱を押して決める。→ S10 の中では確かめられなかった。ページの画像は閲覧用 PDF から作るので、動画のページには QR が焼かれて届き、読者は QR から動画へ行ける（§13.1）。リンクの箱は 2.0 の後へ回した（`PLANNED.md`。2026-12-17） |

- 記法の名前（`poster=`・`url=`・`@page video=`・`align=` の値）・番号の「動画」・`videos/<章>/` の置き場は、2026-12-12 にユーザーと決めた（§2.4）。

---

## 1. 範囲

- **どの種類の本でも使う。** 技術書（操作の手順の動画）・小説（挿絵の代わりの短い映像）・絵本（動く絵本）で、同じ記法を使う。
- **動画の中身は本の中に入れる（`videos/` のファイル）。** クリーン EPUB は動画のファイルを同梱し、`<video>` で再生する。PDF・Kindle・入稿用 PDF は再生できないので、ポスター画像に置き換え、`url=` があればリンクか QR コードで、Web 上の同じ動画へ案内する（§4）。
- **扱わないもの（2.0）。**
  - Web 上の動画を埋め込むこと（YouTube の `<iframe>` など）。EPUB のリーダーの多くは外の通信や `<iframe>` を扱わない。Web 上にしか無い動画は、今の記法（画像と `@qr:URL`・リンク）で案内する。`![…](https://….mp4)` のように URL を書いた動画は 🔴 で、この書き方を示す。
  - 自動再生・繰り返し・音を消しての再生（§0。`controls` つきの再生だけ）。
  - 音声だけのファイル（`<audio>`）。要望が出たら、同じ形（拡張子で見分ける）で足せるように作る。
  - ffmpeg の無い機械での、`.mp4` 以外の入れ物（`.mov`・`.webm` など）。🔴 で、`vs doctor --fix` で ffmpeg を入れる道と、自分で `.mp4` に書き出す例を示す（§6）。ffmpeg があれば vs が変換する（§11。2026-12-13 に改めた）。

## 2. 記法

### 2.1 リフローの本（技術書・小説）

画像の記法 `![…](…){…}` に、拡張子 `.mp4` のファイルを書く。キャプションの付け方も画像と同じにする（番号の数え方だけが違う）。

```markdown
** 章を作って組むまで @create-and-build **
![vs create で章を作り、vs build で組む操作の画面](create-and-build.mp4){poster=create-and-build.jpg url=https://example.com/videos/create-and-build width=80% align=center}
```

| 書き方 | 意味 | 無いとき |
| :--- | :--- | :--- |
| `![代替テキスト](名前.mp4)` | 動画。`[ ]` の中は代替テキストで、読み上げと、再生できない読者のためのもの（クリーン EPUB の `aria-label` と `<video>` の中の画像の `alt`、PDF・Kindle のポスター画像の `alt`）。紙面には出ない（キャプションは前の行の `** 題 **`） | 何も出さない（画像の `![](a.jpg)` と同じ。2026-12-13 に 🟡 をやめた。§11）。`aria-label` は付けず、画像の `alt` は空にする |
| `poster=名前.jpg` | ポスター画像（再生する前に見せる 1 枚。PDF・Kindle・入稿用 PDF では、これが紙面に載る） | ffmpeg で最初のこまを切り出す。ffmpeg も無ければ 🔴（§5） |
| `url=https://…` | Web 上の同じ動画の場所。PDF と Kindle ではポスター画像のリンク先、入稿用 PDF では QR コードの中身になる。`url=example.com/…` のようにドメイン名で始まる値は `https://` を補う（§11） | ポスター画像だけになる。閲覧用 PDF・入稿用 PDF・Kindle を作るときだけ 🟡（§6.1） |
| `width=`・`align=` | 画像と同じ（幅と配置）。`align=` は §2.3 と同じく縦と横を 1 語ずつ読み、リフローの本は横の語（`left`・`center`・`right`）だけを使う（`align=top-right` は `right`。§11） | 画像と同じ既定 |
| `** 題 @ラベル **`（前の行） | キャプションと番号。**番号は図とは別に「動画 3-1」と数える**（章ごとの通し番号。本文の `@ラベル` も「動画 3-1」になる。§2.4 の 1） | キャプションなし |

- `poster=` と `url=` は、画像の属性（`width=`・`border=` など）と同じ `{…}` に書く。`poster=` の画像は、画像と同じく `images/<章>/` から探す（ファイル名だけを書く。ほかの章の画像は `images/11-intro/a.jpg` と書く）。
- 動画は 1 行に 1 つ、段落として置く（行の途中には置けない。画像と違い、文の中に小さく置く使い方が無いため）。行の途中に書いたら 🔴。
- `@qr:URL` は別に書かなくてよい。入稿用 PDF の QR コードは、`url=` から vs が添える（§4）。

### 2.2 置き場

章ごとの `videos/<章のファイル名>/` に置き、原稿にはファイル名だけを書く（`12-tutorial.md` の `![…](clip.mp4)` は `videos/12-tutorial/clip.mp4`）。ほかの章の動画は `videos/11-workflow/clip.mp4` と書く。

- 画像の `images/<章>/` と同じ決まりにするのは、著者が覚える置き方を 1 つにするためである。`vs create` は `videos/<章>/` を作らない（動画を使う本は少ないので、空のフォルダを増やさない）。`vs rename`・`vs delete` は、`videos/<章>/` があれば画像のフォルダと同じく名前を変え・消す（確認つき）。
- 骨組み（§0）の「本の直下の `videos/`」から変えた。章ごとにしないと、`vs rename` で章の名前が変わったときに、動画だけが前の名前のフォルダに残るためである。

### 2.3 固定レイアウトの本（絵本）

ページいっぱいの動画と、ページの中に置く動画の 2 つを書ける。

```markdown
@page video=hop.mp4 poster=hop.jpg url=https://example.com/videos/hop alt="うさぎが はねて、いけを とびこえる"

:::{.text .bottom}
ぴょーん！
:::

@page image=forest.jpg alt="もりの なか"

![とりが うたう ようす](bird.mp4){poster=bird.jpg width=45% align=top-right}
```

| 書き方 | 意味 |
| :--- | :--- |
| `@page video=… poster=… url=… alt=…` | ページいっぱいの動画（`@page image=` の動画の版）。`fit=contain` も画像と同じに使える。文字の箱は、動画の上に重ねて置ける |
| §2.1 の 1 行に `align=`・`x=`・`y=` | ページの中の動画。幅は画像と同じ `width=`（ページに対する割合）。位置は下の `align=` か、`x=`・`y=`（動画の左上。ページに対する割合。文字の箱と同じ意味）で書く。両方を書いたら `x=`・`y=` を使う |

`align=` の値（固定レイアウトのページ）:

| 値 | 置く位置 |
| :--- | :--- |
| 書かない・`center` | ページの真ん中 |
| 縦の語（`top`・`center`・`bottom`）と横の語（`left`・`center`・`right`）を 1 語ずつ、`-` でつなぐ | 3×3 の 9 か所（CSS grid の `place-self` と同じ考え方）。どちらから書いてもよい（`top-right` = `right-top`、`top-center` = `center-top`） |
| 1 語だけ（`top`・`left` など） | 書いていない向きは真ん中（`top` = `top-center`、`left` = `center-left`） |

- 同じ向きの語を 2 つ書いた値（`top-bottom`・`left-right`）と知らない語は読めない値とする（2026-12-13 に 3×3 に改めた。§11）。

- `width=100%` なら横に動く余地が無いので、`top-left`・`top-right`・`top` は同じ位置になる。縦の位置は、動画の高さがページより低いときだけ効く。
- 端からの余白は、文字の箱の名前の位置（`.top` など）と同じ値をテーマから読む。
- クラス（`.top` など）で位置を書く形は作らない。`{…}` の中を `属性=値` の形だけにそろえる（文字の箱の `:::{.text .top}` は、囲みの記法のクラスの形のまま）。
- 幅は、画像にそろえて `width=` と書く。文字の箱の幅も `width=` に改めた（§9）。
- キャプションと番号（`** 題 **`）は固定レイアウトのページでは使えない（`picture-book-spec.md` §2.3 の「見出し・図表などは使えない」と同じ扱いで 🟡）。
- リフローの本では、`align=` を同じ規則で読み、横の語だけを使う（`align=top-right` は `align=right`。縦の位置は流れる紙面では意味がないので、何も出さずに捨てる）。読めない値と `x=`・`y=`・`height=` は 🟡 で無視する（§11）。
- `@spread video=…`（見開きの動画）は作らない。見開きを 1 画面で見せるかはリーダーによって違い、動画の再生の枠が見開きの綴じ目をまたぐと、操作のボタンが綴じ目に掛かるためである。
- 固定レイアウトの Kindle は、閲覧用 PDF のページを画像にする（`picture-book-spec.md` §2.4）。動画のページは、PDF に載ったポスター画像のまま届く。リンクを付けるかは §0 の B のリンクの確かめで決める。

### 2.4 決めたこと（2026-12-12・ユーザーと）

1. **番号は、図とは別に「動画 3-1」と数える。** EPUB では図と動画が別のものとして見えるので、名前も分ける（ユーザーの判断）。番号は出力先によらず同じにする（本文の「動画 3-1 で示します」が、PDF でも EPUB でも合うように）。PDF では、ポスター画像の下に「動画 3-1: …」と出る。図とは別に数えるので、相互参照（`CrossReferenceProcessor`）に動画の系列を足す。
2. **置き場は章ごとの `videos/<章>/`**（§2.2）。
3. **記法の名前は `poster=`・`url=`・`@page video=`。位置は `width=`・`align=`・`x=`・`y=` の `属性=値` だけで書く。** 最初の案の `:::{.video .right .top w=45%}`（箱で囲む形）はやめた。幅を画像と同じ `width=` で書きたいこと、クラスと `属性=値` が混ざらないようにすることの 2 点を、ユーザーが求めた。`align=` の 2 語の値は順を入れ替えてもよい（ユーザーの求め）。
4. **入稿用 PDF の QR コードは、どの種類の本でも `url=` のある動画に添える。** リフローの本はポスター画像の下に置く。絵本のページいっぱいの動画のページだけは置く場所が無いので、ページの右下の隅に、白い地を敷いた 18mm 角で置く（仕上がり線から 5mm 内側）。紙の本に QR を載せたくない著者は `url=` を書かなければよい。

## 3. 契約 HTML

前処理（リフロー）と段 `build page spreads`（固定レイアウト）が、出力先に依らない次の形を書く。最も豊かな形（`<video>`）を持ち、出力先の変換が置き換える（`v2-architecture-spec.md` §4.5）。

```html
<figure class="vs-video" id="create-and-build">
  <video src="videos/12-tutorial/create-and-build.mp4" poster="images/12-tutorial/create-and-build.jpg"
         width="1280" height="720" controls data-vs-url="https://example.com/videos/create-and-build"
         aria-label="vs create で章を作り、vs build で組む操作の画面">
    <p class="vs-video-fallback"><img src="images/12-tutorial/create-and-build.jpg" alt="vs create で章を作り、vs build で組む操作の画面">
      <a href="https://example.com/videos/create-and-build">動画を見る</a></p>
  </video>
  <figcaption>動画 12-1: 章を作って組むまで</figcaption>
</figure>
```

- **代わりの表示（`p.vs-video-fallback`）は契約 HTML に入れる。** `<video>` を再生できないリーダーが中身を見せる。EPUB で別に書き足さずに済み、PDF と Kindle は `<video>` ごと置き換えるので、中身が二重に出ない。`url=` が無ければ `<a>` を書かない。
- `width`・`height` は、ポスター画像の画素の大きさを書く（動画の大きさを読むには ffprobe が要るが、ポスター画像はいつもある）。書かないと、リーダーが動画の情報を読むまでの間、`<video>` の枠が 300×150 になる。
- `src` と `poster` は、画像と同じく本のルートからの相対（`asset_prefix` つき）。ffmpeg で切り出したポスター画像だけは、数式の画像と同じく消費者のディレクトリからの相対（`images/<章>/clip-<キー>.jpg`。§5。2026-12-17 に §14.3 の 6 で改めた）。
- **固定レイアウトのページいっぱいの動画（`@page video=`）は、絵の枠を使う。** `<div class="vs-page-art"><video class="vs-page-video" …></video></div>`。`fit=contain`（`.vs-fit-contain`）・見開きでない 1 枚のページ・入稿用の塗り足し（`--vs-bleed`）は、絵の規則（`base/fixed.css`）をそのまま使う。ページの中に置く動画は、上の `figure.vs-video` に、文字の箱と同じ位置のクラス（`align=` から）と `style` の `--vs-x`・`--vs-y`・`--vs-width` を付ける（§2.3・§9。`figcaption` は付けない）。
- `HtmlContract` に載せるもの: `vs-video`（済み）・`vs-video-fallback`・`vs-page-video`。PDF・Kindle の置き換えで現れる `vs-video-poster`・`vs-video-link`・`vs-video-qr`（§4）も載せる（テーマが紙面の見た目を書けるように）。

## 4. 出力先ごとの置き換え（リフロー・固定レイアウト）

### 4.1 置き換えの表

| 出力先 | リフローの本 | 固定レイアウトの本（絵本） |
| :--- | :--- | :--- |
| `epub` | 置き換えない（`<video>` と代わりの表示のまま）。動画のファイルを同梱する | 置き換えない。動画のファイルを同梱する（`Epub::FixedPackage` は `video/mp4` を知っている） |
| `pdf` | `<video>` を、ポスター画像（`img.vs-video-poster`）に置き換える。`url=` があれば画像を `a.vs-video-link` で包み、右下に `url=` の QR コード（`img.vs-video-qr`。白い地つき・18mm 角）を重ねる（2026-12-13 に再生の印から改めた。§12） | ページいっぱいの動画は、ポスター画像を絵（`img.vs-page-image`）として敷き、`url=` があればページの右下の隅に 18mm 角の QR（`a.vs-page-qr`。白い地。仕上がり線から 5mm 内側。§2.4 の 4）。ページの中の動画は、リフローと同じく右下に重ねる（横には並べない。§13） |
| `print_pdf` | `pdf` と同じ紙面（閲覧用 PDF から導出する） | `pdf` と同じ紙面（絵本は塗り足しのために組み直す。§13） |
| `kindle` | `<video>` を、ポスター画像と、その下の 1 行のリンク「▶ 動画を見る」（`url=` があるとき）に置き換える | なし（閲覧用 PDF のページを画像にするので、ポスター画像が PDF の紙面のまま届く。リンクは §0 の B の確かめで決める） |

- **Kindle は画像そのものをリンクにしない。** Kindle の端末では、画像を押すと拡大の表示になり、リンクに飛ばないことがある。字のリンクにする（PDF は画像を押せばリンクに飛ぶので、画像を包む）。
- **PDF には再生の印（▶）を付けない。** 紙に刷る PDF では押せず、画面で読む PDF でも、QR がそこに動画があることを示す。閲覧用 PDF は、ポスター画像（QR を含む）を押せばリンクで飛べる。クリーン EPUB の再生の印は、リーダーが `<video controls>` に描くものに任せる（vs が重ねると、リーダーの操作のボタンを隠すおそれがある）。
- **PDF の置き換えは `pdf/` の写しだけを書き換える**（`PdfBuilder.stage_workspace_htmls!`。今の `swap_images_for_pdf!` と同じ場所）。`html/` の契約 HTML は `<video>` のまま残り、EPUB はそれを読む。Kindle の置き換えは Kindle の変換の並び（`Transforms::Kindle::ReplaceVideos`。`targets/kindle.rb`）に足す。
- **QR は閲覧用 PDF と入稿用 PDF の両方に出す。** 二つの PDF の違いは、これまでどおりトンボ・塗り足しなどの刷るための付け足しだけにする（閲覧用 PDF も、読者が家で刷ることがある）。QR は `pdf/` の写しのリンクの中に、ポスター画像の後に書き、CSS がポスター画像の右下に重ねる（`parts/figure.css`）。QR の画像は `QrTransformer` の生成（`images/qr/<ハッシュ>.svg`）を使う。
- **入稿用 PDF は今までどおり導出する。** QR を重ねても紙面の高さは変わらず、閲覧用 PDF と同じ紙面なので、組み直しは要らない（`v2-architecture-spec.md` §4.5 の「動画のある本は組み直す」は不要になった。§12）。
- **動画のファイルの同梱。** クリーン EPUB は `videos/` の木を消費者のディレクトリへ写し（`Epub::Workspace.localize_assets!` に 1 行。`flavor: :epub` のときだけ）、Kindle と PDF には写さない。リフローの EPUB を Vivliostyle CLI が梱包するときに `.mp4` が拾われるかは、S10-1 の最初に確かめる（§8 の 4）。

### 4.2 動画のない本の出力は変えない

置き換えはどれも `figure.vs-video`・`video.vs-page-video` があるときだけ働く。動画を使わない本（本書・小説の見本・絵本の雛形）の出力は、基準（r5.1・r6）と同じでなければならない（§7）。

## 5. ポスター画像と道具

### 5.1 ポスター画像の決まり方

1. **`poster=` を書いた動画は、その画像を使う。** 画像と同じく `images/<章>/` から探す（ほかの章の画像は `images/11-intro/a.jpg`）。無ければ 🔴（§6）。
2. **書いていない動画は、ffmpeg で最初のこまを切り出す**（生成資産型。`notation-implementation-guide.md` §5）。
   - 命令: `ffmpeg -ss 0 -i <動画> -frames:v 1 -q:v 2 <キャッシュ>/<キー>.jpg`。大きさは動画の画素のまま。
   - キャッシュ: `GeneratedAssetCache` の種類 `video-poster`（`.cache/vs/video-poster/`）。キーは `['v1', 動画のファイルの SHA-256, ffmpeg の版].join('|')` の SHA-256 の先頭 16 字。動画を差し替えれば作り直す。
   - 置き場と参照: `html/images/<章>/clip-<キー>.jpg` へ写し、契約 HTML は `images/<章>/clip-<キー>.jpg` と書く（数式の画像と同じく `asset_prefix` なし）。`html/images/` の下なので、PDF の写しと EPUB の同梱は今の仕組みで拾う。
   - 最初のこまが黒い・白い動画では、紙面のポスター画像も黒い・白い。🟡 にはしない（色で判定すると誤る）。切り出したことは `--log` で 1 行出し、別のこまにしたい著者には `poster=` を書く道を示す。
3. **`poster=` も ffmpeg も無ければ 🔴**（§6）。

### 5.2 ffmpeg と ffprobe

- **必須にしない。** 要るのは「`poster=` の無い動画がある本」だけ（ffmpeg）と、符号化と縦横比の検査（ffprobe。無ければ検査を飛ばす）。ffprobe は ffmpeg に同梱される（Homebrew の `ffmpeg`）。
- **`vs doctor` は、ffmpeg が無いと組めない本でだけ ffmpeg を見る**（`notation-implementation-guide.md` §5.6 の 4 か所。Kindle Previewer を `targets` に `kindle` のある本でだけ入れるのと同じ扱い。2026-12-12 ユーザーと決め、2026-12-16 に「動画が 1 本でもある本」から絞った。§15.3）。
  - ポスター画像を書いていない動画か `.mp4` でない動画がある本: ffmpeg があれば ✅。無ければ `vs build` と同じく 🔴 にして不足に数え、`vs doctor --fix` が入れる。
  - 動画の無い本と、どれも `poster=` のある `.mp4` の本: ffmpeg について何も出さず、`--fix` も入れない（Homebrew の ffmpeg は依存が多く、入れるのに時間がかかる。動画を使わない著者の `--fix` を重くしない）。ffmpeg が無くても組め、H.264 かとポスター画像との縦横比の検査を飛ばすだけ。ffmpeg を入れたい著者は `brew install ffmpeg` で入れればよい。
  - `ToolUpgrader::TOOLS` に足し、`vs upgrade` は入っているときだけ更新する。
- ffmpeg があれば、`.mp4` でない入れ物と H.264 でない符号化の動画を、H.264 の `.mp4` に変換する（§11。2026-12-13 に「書き出す道具は作らない」を改めた）。圧縮は作らない（§6.2 の文面で ffmpeg の命令の例を示す）。

## 6. 検査と大きさの知らせ

### 6.1 原稿の検査

🔴 は組む前に止める（`Guards::VideoCheck`。`vs build` と `vs preflight` の最初）。🟡 は前処理が出し、`vs build` と `vs preflight` で同じものを出す（`IssueRegistry`）。どれも原稿の場所（`contents/12-tutorial.md:34`）を添える。

| 指摘 | 重さ | 直し方の文面（→ の行） |
| :--- | :--- | :--- |
| 動画のファイルが無い | 🔴 | `→ videos/12-tutorial/clip.mp4 に置いてください（原稿にはファイル名だけを書きます）` |
| `.mp4` でない（`.mov`・`.webm`・`.m4v`・`.avi`・`.mkv`） | 🔴（ffmpeg が無いときだけ。あれば変換する。§11） | `→ vs doctor --fix で ffmpeg を入れると、組むときに .mp4 に変換します` と `→ または、動画の編集アプリで .mp4（H.264）に書き出し、![…](clip.mp4) にしてください` の 2 行（S10-4。ffmpeg の無い著者に ffmpeg の命令は示さない。§14.3） |
| ffprobe で読めない動画（動画でないファイル・壊れた動画。ffmpeg があるときだけ） | 🔴 | 見出しは「動画 clip.mp4 を読めません（動画のファイルでないか、壊れています）」、直し方は `→ 動画を再生できるアプリで開けるか確かめ、.mp4 に書き出し直してください`（S10-4 で足した。§14.3） |
| URL の動画（`![…](https://….mp4)`） | 🔴 | `→ Web 上の動画は、ポスター画像と @qr:URL・リンクで案内してください（例: ![…](poster.jpg) と [動画を見る](https://…)）` |
| 行の途中の動画 | 🔴 | `→ 動画は 1 行に 1 つ、前後を空行にして段落として置いてください` |
| `poster=` の画像が無い | 🔴 | `→ images/12-tutorial/clip.jpg に置くか、poster= を外して最初のこまから作らせてください（ffmpeg が要ります）` |
| `poster=` が無く、ffmpeg も無い | 🔴 | `→ poster=clip.jpg のようにポスター画像を書くか、vs doctor --fix で ffmpeg を入れてください` |
| `url=` が `https://`・`http://` で始まらず、ドメイン名でも始まらない（`url=clip`） | 🔴 | `→ url=https://example.com/videos/clip のように書いてください`（`url=example.com/clip` は `https://` を補って読む） |
| `url=` が無い（閲覧用 PDF・入稿用 PDF・Kindle を作るときだけ） | 🟡 | 見出しは「動画 clip.mp4 には url= がないので、PDF と Kindle ではポスター画像だけになります」、直し方は `→ url=https://example.com/videos/clip のように、Web 上の同じ動画の場所を書いてください` |
| 符号化が H.264 でない | なし（ffmpeg で変換する。§11） | 変換したことは `--log` で 1 行出す |
| ポスター画像と動画の縦横比が違う（ffprobe があるとき・2% を超える差） | 🟡 | `→ ポスター画像を動画と同じ縦横比（16:9）にしてください。違うと、再生を始めたときに枠の大きさが変わります` |
| 固定レイアウトのページで、キャプション（`** 題 **`）を付けた | 🟡 | §2.3（組まずに落とす） |
| 読めない `align=`（`align=middle`・`align=top-bottom`） | 🟡 | 見出しは「動画 clip.mp4 の align=middle は読めません（無視します）」、直し方は `→ 配置は align=left・center・right で書いてください` |
| リフローの本で `x=`・`y=`・`height=` を書いた | 🟡 | 見出しは「動画 clip.mp4 の x= は、絵本のページでだけ使えます（無視します）」（`align=top-right` などは横の語を使うので出さない。§2.3） |

- §0 では HEVC を 💡 にしていたが、原稿の場所を指す指摘は 🟡 にそろえる決まり（`terminal-output-notes.md` の「🔴・🟡・💡 は「原稿の場所を指すか」で選ぶ」。build と preflight で同じものを出す）に合わせて 🟡 にした（2026-12-12 ユーザー了承）。2026-12-13 に、ffmpeg で変換することにしたので指摘そのものをやめた（§11）。
- `vs lint` は、`{…}` の `poster=`・`url=` の値をスペルチェックと修正にかけない（画像の属性と同じく、記法として外す）。

### 6.2 大きさ

- **EPUB が 100 MB を超えたら 🟡**（段 `generate epub` の後。上限は定数）。文面は大きい順に 5 本までの動画と大きさを並べ、直し方に圧縮の例を示す。

  ```
  🟡 EPUB が 100 MB を超えました（132.4 MB。Kobo の上限は 100 MB です）
      videos/30-umi/wave.mp4（48.2 MB）・videos/20-yoru/stars.mp4（31.0 MB）・…
      → 大きい動画を、ffmpeg -i wave.mp4 -c:v libx264 -crf 28 -preset slow -c:a aac -b:a 96k wave-small.mp4 で縮めてください
  ```

- 動画 1 本ごとの大きさの一覧は `--log` で出す（既定の出力には出さない。100 MB を超えたときだけ上の 🟡 に載る）。
- Kindle と PDF には動画が入らないので、大きさの検査はクリーン EPUB だけにする。

## 7. 段階ごとの完了の条件

| 小段階 | 作るもの | 完了の条件 |
| :--- | :--- | :--- |
| S10-1 記法とリフローの置き換え | `![…](x.mp4){…}` の前処理（`figure.vs-video` の契約 HTML・`videos/<章>/` の解決・番号「動画 3-1」と相互参照）・`Guards::VideoCheck` の 🔴 と前処理の 🟡（ffprobe の要るものを除く）・PDF と Kindle の置き換え・クリーン EPUB の同梱・`build_copy.rb`・`vs rename`・`vs delete` の `videos/<章>/` の追随・`vs lint` の属性の除外 | 動画のある見本の章（scratchpad）で、4 つの出力先の紙面と EPUB を確かめる（EPUBCheck のエラー・警告 0・Apple Books で再生・Kindle Previewer で変換のエラー無し）。動画のない本（本書・N1）は基準と同じ（ビルドなしで HTML を比べる道具。`v2-migration-plan.md` §3.6） |
| S10-2 入稿用 PDF | QR の添え方（`img.vs-video-qr` と、組み直しの `--css`）・`derive_print?` の条件 | 動画のある見本で、入稿用 PDF に QR が出て、閲覧用 PDF には出ない。QR を読み取ると `url=` に行く。動画のない本の入稿用 PDF は導出のまま |
| S10-3 固定レイアウト | `@page video=`（絵の枠の動画）・ページの中の動画（位置と `height=`。§9.1 から回したもの）・固定レイアウトの EPUB への同梱・絵本の入稿用 PDF の右下の QR | 動画のページのある絵本（scratchpad）で、固定レイアウトの EPUB を Apple Books で再生し、PDF・入稿用 PDF・Kindle（PDF のページの画像）の紙面を確かめる |
| S10-4 ポスター画像と検査 | ffmpeg の切り出し（`GeneratedAssetCache`）・`.mp4` でない入れ物と H.264 でない符号化の変換（§11）・ffprobe の検査（縦横比）・EPUB の大きさの 🟡・`vs doctor` と `vs upgrade` の ffmpeg | ffmpeg のある機械と無い機械（`PATH` から外す）の両方で、§5.1 の 3 つの道と §6 の文面を確かめる |
| S10-5 見本と完了 | 動画の見本（§8 の 2）・本書の記法の章への記述（章立てを書く前に見せる）・基準を r7 へ | `rake test`・`rake test:layout`・`test:release` が通る。r7 の作成 |

## 8. 論点（未決）

| # | 論点 | 決める時点 | 判断の軸 |
| :--- | :--- | :--- | :--- |
| 1 | `@page video=…`（ページいっぱいの動画） | 済み（2026-12-12） | §2.3（作る。`@spread video=` は作らない） |
| 2 | 動画の見本を雛形に足すか、別の見本の本にするか | 済み（2026-12-16） | 本書の 23 章に 1 本（約 500 KB）載せる（§15.1。gem の大きさは `v2-migration-plan.md` §2.4 の 11 の範囲） |
| 3 | 図番号・置き場・記法の名前・絵本の QR の置き場 | 済み（2026-12-12） | §2.4 |
| 4 | リフローの EPUB を Vivliostyle CLI が梱包するとき、`.mp4` を同梱するか | 済み（2026-12-12） | 既定では拾わない。`copyAsset.includeFileExtensions` に `mp4` を足し、OPF の `application/mp4` を `video/mp4` に直す（§10） |
| 5 | HEVC の指摘を 🟡 にするか（§0 は 💡） | 済み（2026-12-12） | 🟡 にする（§6.1） |
| 6 | ページいっぱいの動画の上に `.bottom` の文字の箱を置くと、再生の操作のボタンが箱に隠れる | 済み（2026-12-14） | 隠れない。操作の帯は動画の下の端に出て、`.bottom` の箱（下から 6%）より下にある（Apple Books で確認。§13.2） |
| 7 | 著者に見える文面と見た目（「動画を見る」「▶ 動画を見る」・再生の印・QR の置き方） | 済み（2026-12-13）。小さいポスター画像は QR を図の横に並べる（§12.4） | 文面は §3・§4.1 のとおり。PDF は再生の印をやめ、ポスター画像の右下に QR を重ねる（2026-12-13 ユーザーと決定）。再生の印の見た目（2026-12-12 了承）は使わなくなった |
| 8 | 入稿用 PDF だけ QR のぶん紙面が伸び、閲覧用 PDF とページがずれる | 済み（2026-12-13） | 起きない。QR は両方の PDF でポスター画像に重ね、入稿用 PDF は閲覧用 PDF から導出する（§12） |

## 9. 文字の箱と動画の幅・高さ（2026-12-12・ユーザーと決めた。S10 の前に S9 の直しとして入れる）

- **幅は `width=` にそろえる。** 絵本の文字の箱の `w=`（S9-2 で決めた名前）をやめ、画像と同じ `width=` にする（`:::{.text x=55% y=10% width=35%}`）。`x`・`y`・`width`・`height` は SVG の `<rect>` と同じ組。`w=` は受け付けず、書いたら 🔴 で `width=` を示す（2.0 は未公開で、使っているのは雛形の `scaffolds/picture_book/contents/20-yoru.md` の 1 か所だけ）。`w=` にそろえる案（画像の `width=` を書き換える）と、両方を受け付ける案は採らなかった。
- **`height=` を足す**（文字の箱と、固定レイアウトのページの動画）。

  | 書くもの | 横書きの箱 | 縦書きの箱 |
  | :--- | :--- | :--- |
  | `width=` | 行の長さ（折り返す位置） | 箱の幅（行を並べる量） |
  | `height=` | 箱の高さ | 行の長さ（折り返す位置） |

  - 書かなければ今の既定（縦書きの `.top`・`.bottom` は 42%、`y=` は `calc(94% - y)` まで。`base/fixed-vertical.css`）。
  - 動画は、`width=` と `height=` の両方を書いたらその四角の中に縦横の比を保って収める。片方だけなら、もう片方は比から決まる。リフローの本の画像と動画には足さない。
  - 文字が箱に収まらない（横書きで `height=` が小さい・縦書きで `width=` が狭い）と、箱の外にはみ出して見える。今のあふれの検査（`check text overflow`。紙面の外だけを見る）を、箱の外へのはみ出しにも広げて 🟡 で知らせる。
- 直すもの: `fixed_pages/manuscript.rb`（`w` の読み取りと案内の文）・`base/fixed.css`・`base/fixed-vertical.css`（`--vs-w` → 幅の変数、高さの変数を足す）・あふれの 🟡 の文面（「幅（w=90%）」）・雛形 `20-yoru.md`・テスト・`theme-contract-spec.md` §2.7 の変数の表（あれば）・`picture-book-spec.md` に決め直した経緯を 1 行。

### 9.1 実装の記録（2026-12-12）

- **作ったもの。** `FixedPages::Manuscript` が `width=`・`height=` を読み（`Box` の `width`・`height`）、`w=80%` は 🔴「文字の箱の幅は w= でなく width= と書きます（w=80%）」と「→ w=80% を width=80% に書き換えてください」で止める。`FixedPages::Renderer` は `style` に `--vs-width`・`--vs-height` を書き、`base/fixed.css` は横書きの箱の `height`、`base/fixed-vertical.css` は縦書きの箱の `height`（`max-height: none` で、上限でなくその長さで折り返す）を読む。雛形 `20-yoru.md` を `width=80%` に直した。
- **箱からのはみ出しの検査**（段 `check text overflow`。`PageSpreads.box_overflow_finding`）。行の進む向きの長さを書いた箱（横書きは `height=`・縦書きは `width=`）だけを見る。書いていない箱は中身に合わせて伸びるので、はみ出さない。箱のページの中の四角を、HTML のクラスと割合から `base/fixed.css`・`base/fixed-vertical.css` と同じ値で求め、`pdftotext -bbox-layout` の字の塊（block）のうち、箱の中で始まって行の進む向き（横書きは下・縦書きは左）へ箱の端を 1pt より越えるものがあれば 🟡 にする。はみ出した行は箱の中の行に続いて並ぶので、同じ塊にまとまる。紙面からのあふれ（今の検査）が出たページでは、こちらは出さない。
  - 🟡 の文面: 「contents/10-hiru.md:9 - 2 ページ目の文字が、height=4% の箱からはみ出しています」「→ 文を短くするか、height=4% を大きくして（外せば中身に合わせて伸びます）、箱に収めてください」。場所は箱の `:::` の行。
  - 紙面からのあふれの 🟡 の直し方は「幅（width=90%）」に改めた。
- **確かめ。** 雛形の絵本の写しで、横書き（`height=4%` の箱は 🟡・`height=15%`・`height=30%` の箱は出ない）と、縦書きに変えた写し（`width=5%` の箱は 🟡・`width=20%` の箱は出ない）を組み、紙面の画像と突き合わせた。縦書きの行も、pdftotext は 1 つの塊にまとめた。変えない雛形は 🟡 なし。
- **仕様に無かったので決めたこと。** 名前の位置（`.top` の 6% など）を Ruby の定数に写した（`PageSpreads::HORIZONTAL_LEFT` など）。`base/fixed.css` の値を変えたら、ここも合わせる。
- **S10-3 へ回したもの。** 固定レイアウトのページの動画の `height=`（両方を書いたら四角に収める・片方なら比から決める）。動画の箱（`figure.vs-video`）を作る S10-3 で、実物の動画で確かめて入れる。今は `--vs-width` の名前の変更だけを `figure.vs-video` にも当てた。

## 10. S10-1 の実装の記録（2026-12-12）

### 10.1 作ったもの

- **前処理**（`PreProcessCommands::VideoTransformer`）。動画の行の読み取り（`scan`）を、組む前の 🔴・前処理の 🟡・置き換えが共有する。段は 2 つ: `validate_videos!`（🟡。原稿の行番号をそのまま使える、最初の検査の並び）と `transform_videos!`（`normalize_image_paths!` の直前。後だと `.mp4` を画像として `images/<章>/` から探し、代わりの画像にされる）。行にそれだけが書かれた `.mp4` を、§3 の `figure.vs-video` の HTML にする（キャプションは付けない）。
- **番号**（`CrossReferenceProcessor`）。種類 `:video`（「動画」）を足した。ラベルは原稿の `![…](clip.mp4)` の行から集め、キャプションは前処理が組んだ `<figure class="vs-video"` へ、showcase の図と同じ道（`BUILT_FIGURE_OPEN`）で差し込む。`@auto` の番号は `video-<章>-<n>`。
- **🔴**（`Guards::VideoCheck`。`Guards.manuscript_checks` に足したので、`vs build` と `vs preflight` の両方で、組む章だけを見る）。§6.1 の 🔴 の 7 つ。固定レイアウトの本では見ない（S10-3）。
- **PDF**（`PdfBuilder.replace_videos_for_pdf!`。`pdf/` の写しだけ）と **Kindle**（`Transforms::Kindle::ReplaceVideos`。`DecorateTalk` の直後・WebP の変換より前）。置き換えの本体は `Build::VideoReplacement`。
- **クリーン EPUB**。`videos/` の木を `flavor: :epub` のときだけ写し（`Epub::Workspace.localize_assets!`）、組んでいない章の動画は、画像と同じ回収（`sweep_unreferenced_assets!` の拡張子に `mp4`）で外す。Vivliostyle の設定に `copyAsset: { includeFileExtensions: ['mp4'] }`、OPF の後処理（`sanitize_epub_opf_ids!`）で `application/mp4` → `video/mp4`。
- **CSS**（`parts/figure.css`）。ポスター画像と `<video>` の幅、閲覧用 PDF の再生の印（`a.vs-video-link::after`。SVG の背景で描く。S10-2 で QR に改めて消した。§12）、Kindle の字のリンク。
- **契約 HTML**（`HtmlContract`）: `vs-video-fallback`（contract）・`vs-video-poster`・`vs-video-link`（target）。
- **追随**: `vs rename`・`vs renumber`（`ChapterRename#follow_video_dir`）・`vs delete`（確認つき。まとめに「動画ディレクトリ N 件」）・`scripts/build_copy.rb` の素材に `videos`。`Common::VIDEOS_DIR`。
- `vs lint` は直していない。今の画像の記法の扱いで、`{…}` の属性はスペルチェックと `--fix` から外れていた（確かめた）。

### 10.2 確かめ

- 見本の本（本書の 00・11 章に、動画の章を 1 つ足した写し。scratchpad）を `pdf`・`epub`・`kindle` で組んだ。
  - PDF: ポスター画像の上に再生の印。リンク注釈の行き先は `url=`。`url=` の無い動画は印もリンクも無い。キャプションは「動画 2-1」と「図 2-1」で、別々に数えている。
  - クリーン EPUB: EPUBCheck のエラー・警告 0。動画 2 本を同梱し、manifest は `video/mp4`。
  - Kindle: Kindle 用の EPUB に動画は入らず、ポスター画像と「▶ 動画を見る」になる。KPF の変換はエラー 0（注意 8 件はどれも写しの索引の飛び先で、動画とは関わらない）。
  - `vs preflight` が `.mov` とポスター画像の無い動画を 🔴 で止める。
- **動画のない本は変わらない。** 本書の写し（`--targets epub --no-clean`）で、出力先の変換を前後の lib で走らせ直し（`scripts/pages_snapshot.rb`・`pages_diff.rb`）、EPUB と Kindle の 90 ページがすべて同じだった。本書には動画の記法が 1 つも無いので、前処理（`transform_videos!`）は何も変えない。
- `rake test` は 5,042 件が通った（スキップ 1）。
- **Apple Books（macOS）で再生できた**（2026-12-12・ユーザーが確かめた）。試験の動画は映像の道だけで、音声の道は無い（AVFoundation で書き出した 6 秒の H.264。音声のある動画の再生は、S10-5 の見本で確かめる）。

### 10.3 組んで見つかった不具合（直した）

1. **画像の余白の 🟡 が、動画の行に `trim=on` を勧めた。** `ImageTrimmer#hint_candidate` の画像の解決（`ImagePathNormalizer.resolve_existing_image`）が拡張子を替えて探すので、`count.mp4` から同じ名前のポスター画像 `count.jpg` を引き当てた。動画の拡張子の行を候補から外した。
2. **クリーン EPUB で `<video poster>` の画像が切れた（EPUBCheck の RSC-007）。** EPUB の画像の WebP への差し替え（`Epub::Images.transcode_to_webp_in_file!`）は `<img>` だけを差し替え、元の画像をパッケージから落とす。`<video poster>` も同じ派生へ向けるようにした。

### 10.4 仕様に無かったので決めたこと

- `poster=` が無い動画は、ffmpeg があっても今は 🔴（切り出しは S10-4）。🔴 の直し方の文面は §6.1 のまま、ffmpeg を入れる道も示す。
- 前処理の 🟡 は、行の途中の動画（🔴）には出さない（同じ行に二重に出さない）。
- 動画の属性のうち、知らない名前（`postr=` など）は黙って読み飛ばす（画像と同じ）。`poster=` の書き間違いは、ポスター画像の無い 🔴 で気づける。
- 直接ビルド（プロジェクトの外の `vs build file.md`）は動画を扱わない（S10 の範囲の外）。
- `parts/figure.css` の選択子に `:is()` を使わない（`figure.vs-video video, figure.vs-video img.vs-video-poster` と並べて書く）。`:is(video, .vs-video-poster)` と書くと、層を外したときの勝ち負けの検査（`css_layer_test`）が、章題の `h1`・`h2` の規則と勝ち負けの変わる組として数えた。

## 11. 文面の見直しで決めたこと（2026-12-13・ユーザーと）

S10-1 の 🔴・🟡 の文面をユーザーに見せた際に、次の 5 点を決めた。§0〜§6 の該当箇所はこの決定に合わせて改めてある。

1. **`.mp4` でない入れ物と H.264 でない符号化は、ffmpeg で自動で変換する**（S10-4 で作る）。画像を自動で変換するのと同じ扱いにする。§5.2 の「動画を書き出す道具は作らない」を改めた。
   - 道具は ffmpeg にする。変換・ポスター画像の切り出し（§5.1）・中身の検査（ffprobe）を一つの道具でまかなえる。HandBrake は変換しかできず、vs から呼ぶには画面のアプリ（HandBrake.app）とは別の HandBrakeCLI が要る。
   - 元のファイルは残し、変換した `.mp4` は生成資産のキャッシュ（`GeneratedAssetCache` の種類 `video-mp4`）に作る。キーは元のファイルの SHA-256 と ffmpeg の版から作り、元のファイルを差し替えたときだけ作り直す。変換の命令は §6.1 の文面の例と同じ（`-c:v libx264 -pix_fmt yuv420p -c:a aac -movflags +faststart`）。変換したことは `--log` で 1 行出す。
   - ffmpeg が無ければ、`.mp4` でない入れ物は 🔴 にして、`vs doctor --fix` で ffmpeg を入れる道と、自分で書き出す道の 2 つを示す。符号化は見ない（HEVC の 🟡 はやめる）。
   - `vs doctor` が ffmpeg を見る条件（§5.2）に、「`.mp4` でない動画がある本」も含める。
2. **`url=` は、ドメイン名で始まる値に `https://` を補う。** `url=example.com/clip` は `https://example.com/clip` として読み、何も出さない。`http://` で始まる値はそのまま使う。ドメイン名と読めない値（`url=clip`）は、これまでどおり 🔴。
3. **代替テキストは求めない。** `![](a.mp4)` を画像の `![](a.jpg)` と同じく許し、🟡 をやめた。vs のキャプションは前の行の `** 題 **` で付けるので、代替テキストは紙面に出ず、使い道は読み上げと再生できないリーダーの画像の `alt` だけである。空なら `aria-label` を付けず、画像の `alt` を空にする（EPUBCheck はエラーにしない）。用語は「代わりの文」をやめ、「代替テキスト」と書く（絵本の絵の `alt` の 🟡 の文面も改めた）。
4. **`url=` が無いときの 🟡 は、閲覧用 PDF・入稿用 PDF・Kindle を作るときだけ出す。** クリーン EPUB だけを作る本では動画が再生できるので、出しても意味がない。文面は結果を述べる形に改めた（§6.1）。
5. **`align=` は縦と横を 1 語ずつ読む 3×3 にする**（§2.3）。どちらから書いてもよく、省いた向きは真ん中。リフローの本は横の語だけを使う（`align=top-right` は `align=right` として、何も出さない）。

### 11.1 実装の記録（2026-12-13）

- 2〜5 は `PreProcessCommands::VideoTransformer` に入れた（`complete_url`・`parse_align`・`Video#reflow_align`・`warnings(text, url_used:)`）。`url_used` は `MarkdownPreprocessor#validate_videos!` が `BuildPlan` の出力先から渡す。`Guards::VideoCheck` は補った後の `url=` を見る。
- 固定レイアウトの `align=` の 9 か所の置き方は S10-3 で作る（読み方の `parse_align` は共有する）。1 は S10-4 で作る。

## 12. S10-2 の実装の記録（2026-12-13）

### 12.1 経緯

最初は §4.1 のとおりに作った。閲覧用 PDF は再生の印、入稿用 PDF はポスター画像の下に QR とし、入稿用 PDF だけに QR を出すため、`url=` の動画がある本は入稿用 PDF を組み直した（79e3b6da）。紙面をユーザーに見せたところ、二つの PDF の違いはこれまでトンボなどだけだったと指摘があり、次のように改めた（2026-12-13 ユーザーと決定）。

- PDF（閲覧用・入稿用）は同じ紙面にする。再生の印は意味が薄いのでやめ、代わりにポスター画像の右下に QR を重ねる。
- 再生の印は、再生できるクリーン EPUB でこそ役に立つ。ただし EPUB では、リーダーが `<video controls>` に描くものに任せる。
- Kindle は画面で読むので、今の「▶ 動画を見る」の字のリンクのまま（Kindle は動画を再生できない。KDP は動画や音声の入った版を今は受け付けていない）。

決める前に、ほかの PDF のやり方を調べた。画面で読む PDF は、ポスター画像に再生の印を描いて Web の動画へリンクする形が定番だった（PDF に動画を埋め込む形は、YouTube などの https の URL では再生できない）。紙の本は QR で動画へ案内する。写真に QR を重ねるなら、白い地の上に置き、周りに 4 マスほどの余白を空け、2cm 角ほどの大きさにする、という手引きが多かった。

### 12.2 作ったもの

- **QR コードの書き込み**（`Build::VideoReplacement.for_pdf!(doc, qr:)`）。`url=` のある動画は `<a class="vs-video-link" href="…"><img class="vs-video-poster" …><img class="vs-video-qr" src="images/qr/<hash>.svg" alt="<url>"></a>` にする。QR をリンクの中に置くのは、重ねる位置の基準をポスター画像の箱にするため。`pdf/` の写しだけを書き換える。SVG は `@qr:URL` と同じ生成（`QrTransformer.write_svg`。`render_one` から書き出しの部分を分けた）で `html/images/qr/` に書き、この後の `images/` のミラーで `pdf/` へ写る。作れなければ QR を書かない（リンクは残す）。
- **重ね方**（`parts/figure.css`）。`img.vs-video-qr` を、ポスター画像の右下から 2mm の所に `position: absolute` で置く。18mm 角に白い地の余白 2.5mm（QR の画像は周りに余白を持たないので、読み取りに要る 4 マスほどをここでとる）で、白い四角は 23mm 角になる。位置は物理方向で書く（縦書きの本でも右下）。再生の印（`a.vs-video-link::after`）は消した。
- `HtmlContract` に `vs-video-qr`（`:target` の保証）を足した。
- 入稿用 PDF の導出の条件（`BuildPlan#derive_print?`）と、組み直しの `--css`（`PrintPdfCommandRunner`）は変えていない（最初の作りで変えたものを元に戻した）。

### 12.3 確かめ

写しの本（00・11 章の写しと 12-video.md）で、`targets: pdf, print_pdf` を組んだ。

- 二つの PDF は同じ紙面で、ポスター画像（幅 80%）の右下に白い地つきの QR が重なる。入稿用 PDF は閲覧用 PDF から導出された（トンボ・塗り足しは今までどおり）。
- 入稿用 PDF の QR を 300dpi で画像にし、Core Image（`CIDetector`）で読み取ると `https://example.com/videos/count` だった。
- `url=` の無い動画には、QR もリンクも無い。
- 小さいポスター画像は、§12.4 のとおり図の横に並べることにした。

### 12.4 小さいポスター画像（2026-12-13・ユーザーと決定）

幅 30% ほどの小さいポスター画像では、重ねた QR が絵の大半を覆う。ユーザーと相談し、**小さいときは QR を図の横に並べる**ことにした（最初はポスター画像の下に出す形を作り、紙面を見たユーザーの提案で横に改めた）。

- **コンテナクエリは使えない。** Vivliostyle は CSS を自前で解釈し、`container-type` と `@container` を知らない（`@vivliostyle/core` 2.47.0 の中に無い）。写しの本で `@container (max-width: 60mm)` を書いて組んでも、幅 30% の QR は重なったままだった。
- **vs が紙面での大きさを見積もって決める**（`Build::VideoReplacement.for_pdf!(doc, qr:, text_width_mm:)`）。ポスター画像の幅は、図の `style` の幅（`%` は版面の幅に対する割合・`px` と単位の無い数は 1/96 in・`mm` などは `Units.length_to_mm`）か、書いていなければ画素の大きさから求め、版面の幅を上限にする。高さは画素の縦横比から求める。版面の幅は `BookSettingsCss.text_area_width_mm`（`PdfBuilder.video_text_width_mm`）。
- **決まり**:
  1. QR の白い四角（23mm 角）がポスター画像の面積の 4 分の 1 までなら、右下に重ねる（`QR_OVERLAY_MAX_AREA`）。
  2. 超えたら、図の横に並べる。図の横に QR のぶんの余白（25mm）をとり、その中のポスター画像の上の端にそろえて置く。右寄せの図は左、ほかは右。
  3. 余白を足すと版面に収まらないとき（幅を書いていない左寄せの図は版面の幅いっぱい・細長いポスター画像）と、大きさが求められないとき（画素の大きさが無い・`em` の幅）は、重ねる。
  版面 162mm の本の 16:9 のポスター画像では、幅 80%（約 130mm）と 50%（約 81mm）は重ね、30%（約 49mm・27mm 高）は横に並べる。
- **CSS**（`parts/figure.css`）。横に並べる図に `.vs-video-qr-beside` を付け、QR をリンクの後に置く。図は `box-sizing: content-box` で `padding-right: 25mm`（右寄せの図は `padding-left`）をとり、QR は図の中に `position: absolute`（右上・右寄せは左上）。余白は図の箱の一部なので、`align=left`・`align=right` の図（回り込みの `float`）に流れる本文は QR を避ける。中央の図は、ポスター画像と QR がまとめて中央に寄る。横に並べた QR はリンクで包まない（ポスター画像を押せば飛べる）。`HtmlContract` に `vs-video-qr-beside` を足した。
- **QR の大きさを直した。** `base/reset.css` が全要素に `box-sizing: border-box` を掛けているため、`width: 18mm; padding: 2.5mm` の QR は白い四角が 18mm、QR そのものが 13mm になっていた。QR に `box-sizing: content-box` を付け、QR 18mm・白い四角 23mm にした（§12.2 の値のとおり）。
- 写しの本で、幅 80%・50% と、幅 30% の左寄せ（`align` なし）・中央・右寄せ・`align=left` を、回り込む本文つきで組んだ。80% と 50% は重なり、30% はどれも横に並び、回り込む本文は QR を避けた。横に並べた 4 つの QR を 300dpi の画像にして Core Image で読み取ると、どれも `url=` のとおりだった。

## 13. S10-3 の実装の記録（2026-12-13）

### 13.1 作ったもの

- **原稿の読み取り**（`FixedPages::Manuscript`）。`@page` の属性に `video=`・`poster=`・`url=` を足した（`Page#video`。種類は絵のページと同じ `:picture`）。文字の箱の外に 1 行で書いた `![…](x.mp4){…}` は、ページの中の動画（`Page#videos`。`FixedPages::PageVideo` に `align=` の [縦, 横] と、文字の箱と同じ割合の `x=`・`y=`・`width=`・`height=`）として読む。`url=` の `https://` の補い・`align=` の読み方（`parse_align`）は、リフローの本の `VideoTransformer` と同じものを使う。
  - 🔴: `@spread video=`（見開きの動画は作らない）・`image=` と `video=` を一緒に書いた・`video=` の無い `poster=`・`url=`・`colophon`・`blank` に `video=`・割合でない `x=`・`y=`・`width=`・`height=`（文字の箱と同じ文面）。
  - 🟡: 読めない `align=`（ページの真ん中に置く）・動画の前の行のキャプション（`** 題 **`。組まずに落とす）・文字の箱の中の動画・行の途中の動画・奥付と白いページの後の動画（どれも組まずに落とす）。
- **ファイルの検査**（`Guards::VideoCheck`）。固定レイアウトの本でも、ページいっぱいの動画とページの中の動画を、リフローの本と同じ文面の 🔴 で止める（動画・ポスター画像が無い・`.mp4` でない・URL の動画・`url=` の形）。置き場はリフローの本と同じ `videos/<章>/`・`images/<章>/`（`poster=images/10-hiru/hop.jpg` と本のルートから書いてもよい。絵本の `image=` の書き方と同じ）。
- **ページの 🟡**（`FixedPages::PageSet`）。`url=` が無い（閲覧用 PDF・入稿用 PDF・Kindle を作るときだけ。リフローの本と同じ文面）・ページいっぱいの動画に `alt=` が無い（絵のページと同じく、Kindle の画像のページの代替テキストになるため）・ページいっぱいの動画のポスター画像の縦横比がページと 3% を超えて違う（`fit=contain` なら見ない。16:9 の動画を縦長のページに敷くと、左右が大きく切れる）。
- **ページの HTML**（`FixedPages::Renderer`）。ページいっぱいの動画は `<div class="vs-page-art"><video class="vs-page-video" …>` で、代わりの表示の画像は `img.vs-page-image`。ページの中の動画は `figure.vs-video` に、縦の名前（`.top`・`.center`・`.bottom`）と横の名前（`.left`・`.right`。横の真ん中は名前なし）と割合の変数を付け、文字の箱より前に置く（箱の字が動画に隠れないように）。`x=` を書いた動画は横の名前を、`y=` を書いた動画は縦の名前を外す（文字の箱と同じ）。`<video>` の中身は、リフローの図と同じ `VideoTransformer.video_html`（`figure_html` から分けた）が書く。
- **CSS**（`base/fixed.css`）。今まで文字の箱の規則を共有していた `figure.vs-video` を分け、動画の規則を足した。既定はページの真ん中にページの幅の半分（`width: 50%`）。端からの余白は文字の箱と同じ 6%。真ん中へ寄せるずらしは縦と横を別の変数（`--vs-shift-x`・`--vs-shift-y`）に持ち、1 つの `transform` にまとめる。`height=` を書いた動画は、`width=` もあればその四角に縦横の比を保って収め（`object-fit: contain`）、`height=` だけなら幅は比から決まる（§9.1 から回したもの）。QR の大きさはリフローの本（`parts/figure.css`。固定レイアウトの入口は読まない）と同じ値を写した。
- **PDF**（`VideoReplacement.for_pdf!`）。ページの中の動画は、リフローの本と同じくポスター画像の右下に QR を重ねる。絵本のページは版面の幅を持たないので、小さいポスター画像でも横には並べない（`PdfBuilder.video_text_width_mm` は固定レイアウトの本で nil）。ページいっぱいの動画は、ポスター画像を絵（`img.vs-page-image`）として敷き、`url=` があれば絵をリンクにして、`body` の最後に `a.vs-video-link.vs-page-qr` の QR を置く。CSS が仕上がり線から 5mm 内側の右下の隅に、白い四角 23mm 角で置く（§2.4 の 4）。閲覧用 PDF と入稿用 PDF は同じ紙面（§12 の決定に合わせた。§4.1 の表の「S10-3 で決める」はこれで済み）。
- **固定レイアウトの EPUB**（`Epub::FixedFlow.stage_page_videos!`）。`<video>` の `src` の動画はそのまま入れ、`poster` は絵と同じく WebP にする。Kindle は閲覧用 PDF のページを画像にするので、動画を入れない（変えていない）。
- `HtmlContract` に `vs-page-video`（固定レイアウトの契約）と `vs-page-qr`（PDF の置き換え）を足した。

### 13.2 確かめ

雛形の絵本の写し（scratchpad）の 10-hiru.md に、ページの中の動画 3 本（`width=40% align=top-right`・`x=8% y=8% height=12%`・`width=30% align=center-left`）と、ページいっぱいの動画のページ 2 枚（ページを覆う形で `url=` と `.bottom` の文字の箱・`fit=contain` で `url=` なしと `.top` の箱）を足し、`targets: pdf, print_pdf, epub, kindle` で組んだ。

- 閲覧用 PDF と入稿用 PDF は同じ紙面（入稿用はトンボと塗り足しだけが違う）。ページの中の動画は書いた位置に出て、QR がポスター画像の右下に重なる。ページいっぱいの動画の QR は、仕上がり線から右 5.1mm・下 5.0mm、白い四角 22.9mm（300dpi の画像で測った）。4 つの QR を Core Image で読み取ると、どれも `url=` のとおりだった。
- 🟡 は `url=` の無い 2 本と、ページを覆う 16:9 の動画の縦横比の 3 件。
- クリーン EPUB・Kindle の EPUB とも EPUBCheck のエラー・警告 0。クリーン EPUB に `videos/10-hiru/count.mp4`（`video/mp4`）とポスター画像の WebP が入り、Kindle の EPUB には動画が入らない。
- `rake test` 5058 件が通る。
- Apple Books（Mac）で、ユーザーが確かめた（2026-12-14）。ページいっぱいの動画もページの中の動画も再生できる。全画面にもでき、全画面では操作の帯をすべて使える。`.bottom` の文字の箱は操作の帯を隠さない（§8 の 6）。
- Mac のブックでは、窓の下の端にポインタを近づけるとページのサムネイルの列が出る。窓の高さがページの高さに近いと、ページいっぱいの動画の操作の帯（動画の下の端）にこの列が重なり、操作できない。上の端の全画面のボタンと音量も、ツールバーが出ている間は隠れる。窓の高さを少し伸ばしてページの下に余白ができると、重ならずに操作できる（ユーザーが確かめた）。読者の窓の大きさで決まることなので、組み方は変えない（EPUB だけ動画の下の端を上げる案は、再生中に止まった帯が残るので採らない）。

### 13.3 残り

- ページいっぱいの動画の QR は、`.bottom` の文字の箱（既定でページの幅の 84%）の右下の角に重なる。写しの本では字には掛からなかったが、行が長いと最後の字が隠れうる。

## 14. S10-4 の実装の記録（2026-12-14）

### 14.1 作ったもの

- **`PreProcessCommands::VideoTools`**（`video_tools.rb`）: ffmpeg・ffprobe を呼ぶ低い層。`available?`（ffmpeg と ffprobe の両方が起動できるか）・`version`・`probe`（符号化と、回転の情報を当てた後の幅と高さ）・`extract_poster`・`convert`。ビルドの中では `VideoTools.current` を共有する。テストは同じ形の偽物（`test/vivlio_starter/support/fake_video_tools.rb`）を渡す。
- **`PreProcessCommands::VideoAssets`**（`video_assets.rb`）: 動画 1 本の、契約 HTML に書く動画とポスター画像の場所を決める。
  - 動画: `.mp4` で H.264 なら著者のファイル（`asset_prefix` 付き）。`.mp4` でない入れ物と H.264 でない符号化は、変換したもの（`videos/<章>/clip-<キー>.mp4`）。ffprobe で読めない `.mp4` は変換しない（🔴 で止めている）。
  - ポスター画像: `poster=` があればその画像。無ければ切り出したもの（`images/<章>/clip-<キー>.jpg`。§5.1 のとおり）。
  - 生成資産のキャッシュは `video-mp4` と `video-poster`。キーは `['v1', 元の動画の SHA-256, ffmpeg の版]`。動画の SHA-256 は、大きさと時刻が同じあいだは同じプロセスの中で読み直さない。作れなかったときは `VideoAssets::Error` を上げてビルドを止める（組む前の 🔴 の後に動画が壊れたか、ffmpeg が途中で失敗したときだけ）。
  - リフローの図（`VideoTransformer.video_html`）と絵本のページ（`FixedPages::Renderer` の `video_tag`）が同じものを通る。
- **変換の命令**: §6.1 の例に `-vf scale=trunc(iw/2)*2:trunc(ih/2)*2` を足した（yuv420p の H.264 は奇数の画素数を受け付けず、変換が失敗する）。回転の情報のある動画は、ffmpeg が既定で向きを直して切り出し・変換する（縦に撮った 640×360・90 度の動画で、ポスター画像が 360×640 になることを確かめた）。
- **🔴（`Guards::VideoCheck`）**: ffmpeg があれば、`.mp4` でない動画とポスター画像の無い動画を通す。ffprobe で読めない動画を止める（§6.1 の表に足した行）。絵本も同じ道具で見る。
- **🟡 ポスター画像と動画の縦横比**（`VideoTransformer.poster_aspect_warning`）: 2% を超えて違えば、§6.1 の文面で出す。見出しは「動画 clip.mp4 とポスター画像 clip.jpg の縦横比が違います（動画 1920×1080px・ポスター画像 1200×900px）」。比は約分して 32 以下なら `16:9` の形、それより大きい数（1366×768）は画素数のまま示す。リフローの本は前処理の段、絵本は `PageSet` が出す。
- **絵本のページいっぱいの動画の、ページとの縦横比**（S10-3 の 🟡）: ポスター画像を書いていない動画は、ffprobe で測った動画の画素数で見る（見出しの「ポスター画像 W×Hpx」は「動画 W×Hpx」になる）。
- **EPUB の大きさ**（`Epub::SizeReport`）: §6.2 の文面。絵本の既存の 🟡（picture-book-spec.md §4.2）を同じ部品にまとめ、見出しを §6.2 の「EPUB が 100 MB を超えました（132.4 MB。Kobo の上限は 100 MB です）」にそろえた。動画があれば大きい順に 5 本と ffmpeg の縮め方、無ければ絵本は絵の直し方、リフローの本は何も出さない（動画の無い本の出力を変えない。§4.2）。変換した動画は、著者が置いた元のファイルの名前で示す。動画ごとの大きさは `--log` で出す。中身の一覧は `zipinfo` で読む。
- **梱包**: リフローのクリーン EPUB は `html/videos/` も `videos/` へ写す（`Epub::Workspace.localize_assets!`）。固定レイアウトの EPUB は、本のルートに無い素材を `html/` の下から探す（`FixedFlow.source_path`）。切り出したポスター画像は、PDF の写しと EPUB の同梱が `html/images/` から拾う。
- **`vs doctor`**: 原稿（`contents/*.md`）を `VideoTransformer.ffmpeg_required?` で読み、ポスター画像を書いていない動画か `.mp4` でない動画があるときだけ見る。無ければ「🔴 ffmpeg: 見つかりません（…）」として不足に数える。それ以外の本では何も出さない（2026-12-16 に、どれも `poster=` のある `.mp4` の本の 🟡 をやめた。§15.3）。`--fix` は Homebrew の `ffmpeg` を入れる（formula は `ToolUpgrader::TOOLS`）。絵本の `@page video=` も数える。
- **`vs upgrade`**: `ToolUpgrader::TOOLS` に `ffmpeg` を `optional: true` で足した。入っていれば他の formula と同じく更新し、入っていなければ計画に載せない（「未導入」にしない）。

### 14.2 確かめ

- **ffmpeg の無い機械**（この Mac に ffmpeg が無い状態）: リフローの写しの本で、ポスター画像の無い動画と `.mov` が 🔴 で止まる。`vs doctor` は「🔴 ffmpeg: 見つかりません（ポスター画像を書いていない動画か、.mp4 でない動画があります）」と不足 1 件。
- **ffmpeg のある機械**（2026-12-14 にユーザーの了承を得て `brew install ffmpeg`。9.1）:
  - リフローの写しの本（H.264 の `.mp4`・HEVC の `.mp4`・`.mov`・ポスター画像の無い動画・4:3 のポスター画像）を `targets: pdf, print_pdf, epub, kindle` で組んだ。HEVC と `.mov` は H.264（yuv420p）の `.mp4` に変換されて EPUB に入り、ポスター画像の無い動画には最初のこまが付く。🟡 は 4:3 のポスター画像の縦横比と、`url=` の無い HEVC の 2 件。閲覧用 PDF では、切り出したポスター画像に QR が重なる。EPUBCheck はエラー・警告 0。組み直すと変換と切り出しをやり直さない（キャッシュ）。
  - 読めない動画（字を書いたファイル）は 🔴 で止まる。`vs doctor` は「✅ ffmpeg: OK」。
  - 絵本の写しで、ページの中の `.mov`（ポスター画像なし）と、ページいっぱいの HEVC（ポスター画像なし・`fit=contain`）を組んだ。どちらも変換と切り出しが働き、PDF の紙面とクリーン EPUB に出る。EPUBCheck はクリーン EPUB・Kindle の EPUB ともエラー・警告 0。
- `rake test` が通る。

### 14.3 仕様に無かったので決めたこと（2026-12-17 ユーザー了承。5・6 は問いを受けて改めた）

1. ffmpeg の無い著者への `.mp4` でない動画の 🔴 の 2 行目は、ffmpeg の命令でなく「→ または、動画の編集アプリで .mp4（H.264）に書き出し、![…](clip.mp4) にしてください」にした。ffmpeg の無い著者には打てない命令だったため。
2. ffprobe で読めない動画を 🔴 にした（見出しと直し方は §6.1 の表）。組む途中で変換が失敗してビルドが止まるより、組む前に場所を示して止めるほうがよい。
3. 変換に偶数の画素数にそろえる `scale` を足した（§14.1）。
4. EPUB の大きさの 🟡 の見出しを、絵本でも §6.2 の文面にそろえた（「EPUB の大きさが X MB です（Kobo は 100 MB までの本を受け付けます）」から改めた）。
5. `--log` の文面。`--log` は S10 で作ったものでなく、前からある経過の表示（既定は 🟡・🔴 だけ）で、動画ではそこに行を足す。
   - 変換する動画 1 本につき、次のどちらか 1 行: 変換するときは「[video] videos/12-video/clip.mov を H.264 の .mp4 に変換しています…」、前のビルドで変換したものを使うときは「[video] videos/12-video/clip.mov は、前に変換した .mp4 を本に入れます」。最初は「変換しています…」と「変換したものを本に入れます」を両方出していたが、初めて変換するビルドで 2 行が重なるので、1 行にまとめた（2026-12-17 ユーザー了承）。
   - 「… のポスター画像は最初のこまです（ほかの絵にするなら poster= を書いてください）」と「[EPUB] 動画 videos/…（48.2 MB）」は残す（別の絵にする道と、縮める動画を示すため）。
6. 変換した動画とポスター画像の置き場は、著者のファイルと同じ `<章>/` の下にする: `videos/<章>/clip-<キー>.mp4`・`images/<章>/clip-<キー>.jpg`（2026-12-17 ユーザー了承）。最初は `videos/converted/<章>/`・`images/video/<章>/<キー>.jpg` と分けていたが、分けたのは著者の動画と区別するためだけだった。著者の `videos/` には書き込まない（置くのはビルドの作業場所 `.cache/vs/build/html/` と EPUB の中）。名前の後ろのキー（16 字）で、著者の `clip.mp4`・`clip.jpg` とはぶつからない。EPUB の大きさの一覧（`Epub::SizeReport`）は、変換した動画を元のファイルの名前で示し、著者の置いたファイルがあればその名前のまま示す。

### 14.4 残り

- S10-5（見本・記法の章への記述・r7）。→ §15 で済んだ。

## 15. S10-5 の記録（2026-12-16）

### 15.1 見本の置き場（§8 の 2）

**本書の 23 章「画像と図版」に、実例として 1 本載せる（案 A。2026-12-16 ユーザー決定）。** 本書の原稿は標準の雛形になるので、`vs new` した著者は、自分の本の中で書き方と出力を見比べられる。

- 動画は `videos/23-figures/haruka-mirai.mp4`（『遙香と未來のRPGプログラミング入門』（アトリヱ未來）の表紙の絵から作った 10 秒・800×1120 の縦長・H.264・AAC・約 1.5 MB）、ポスター画像は `images/23-figures/haruka-mirai.jpg`（最初のこま。表紙の絵と同じ構図）。2026-12-17 にユーザーの提案で差し替えた（最初は本書の見開きを 6 回めくる動画を `scripts/make_sample_video.rb` で作っていた。その台本は消した）。
  - 元のファイル（7.1 MB・5.4 Mbps・埋め込みの表紙画像と「Signature」の印つき）を、§6.2 の命令と同じ crf 28 で縮め、印と埋め込みの画像を外した。目で見て違いは分からない。
  - 動画は、ほかの原稿・画像と同じ CC BY-NC-SA 4.0 で配る（2026-12-17 ユーザー決定）。`CONTENT-LICENSE.md` と README の対象に `videos/` を足した。非営利の条件は、haruka_mirai の表紙の絵の「お願い」（売る・グッズにするのは遠慮してほしい）とも合う。
  - 人物は左が遙香・右が未來（剣を掲げる）。題と代替テキストに名字は書かない（haruka_mirai の決まり）。書名に空白を入れないので、その段落は `<!-- no-lint -->` にした。
- `poster=` を書き、H.264 の `.mp4` にしてあるので、ffmpeg の無い著者の手元でも 🔴 にならずに組める。`url=` はその本のサポートページ（`https://atelier-mirai.net/support/haruka-mirai/`。2026-12-17 ユーザー決定）。同じ動画ではないので、23 章の `url=` の説明を「同じ動画か、その動画を紹介するページ」に広げた。
- 雛形に `videos/` が入るので、次を直した: `copy_to_scaffold.rb` の `DIRS` に `videos`・`ScaffoldLock::AUTHOR_DATA_DIRS` に `videos`（`vs upgrade` は著者の動画に触れない）・`ScaffoldTypes::SAMPLE_DIRS` に `videos`（小説と絵本の雛形には写さない）・`ImportCommands::CLEANUP_DIRS` に `videos`（`vs import` は見本の動画も片付ける）。

### 15.2 本書への記述

- 23 章に節「動画」（`@video`）: 置き方・`poster=` と `url=`（出力先ごとの見え方の表）・ffmpeg による変換と切り出し・EPUB の大きさ（100 MB の 🟡 と、1 分あたりの大きさの実測）。章リードに動画を足した。
- 90 章の早見表「画像・図」に 2 行、51 章「診断の対象」に ffmpeg の 1 段落。
- 絵本の `@page video=` は、本書に絵本の章ができる S11b で書く。
- 1 分あたりの大きさは、手元の 2 本で測った（画面の録画 1440×1574: 8.4 MB → 0.7 MB、動きのある映像 1280×720: 37.3 MB → 9.9 MB。§6.2 の命令で縮めた後）。
- 本書の閲覧用 PDF は 280 → 285 ページ。EPUBCheck はクリーン EPUB・Kindle 用 EPUB ともエラー・警告 0。KPF の変換の記録はエラー 0・注意 30（r6 と同じ）。

### 15.3 `vs doctor` の ffmpeg を、無いと組めない本に絞る（2026-12-16 ユーザー了承）

- 本書に見本の動画が入り、`vs new` した雛形の本にも動画がある。それまでの §5.2 では、ffmpeg の無い著者の `vs doctor` に「🟡 ffmpeg が入っていないので、動画の符号化と、ポスター画像との縦横比を検査しません」が出ていた。自分で書いていない動画についての 🟡 で、著者には直すことがない。`vs doctor --fix` も、要らない ffmpeg を入れていた。
- そこで、ffmpeg を見るのは、ポスター画像を書いていない動画か `.mp4` でない動画がある本（無いと 🔴 で組めない本）だけにした。どれも `poster=` のある `.mp4` の本では、ffmpeg があってもなくても何も出さず、`--fix` も入れない。
- `VideoTransformer.ffmpeg_demand`（`:none`・`:optional`・`:required`）は、`:optional` の使い道が無くなったので `ffmpeg_required?`（真偽）にした。

### 15.4 確かめと基準 r7（2026-12-17）

- `rake test`（5071 件）と `test:release` の 6 段（standard・layout・targets・notation・manual・package）が `525735a5` で通った。
- 基準 r7 を `525735a5` で組んだ（`v2-migration-plan.md` §3.2。r6 と同じ 9 本で、動画の見本は B1 の 23 章に入ったので本は足さない）。9 本とも 🔴 0、🟡 は B4 の 7 件だけ（r6 と同じ）。EPUBCheck は全 EPUB でエラー・警告 0。B1・P1 の二度組みは PDF・EPUB・Kindle の中間生成物とも差 0。
- r6 との差は、23 章の節「動画」とそれで送られたページ・「無い」を「ない」にそろえた原稿と CSS のコメント・組んだ日・動画の CSS（N1・P1 の EPUB の CSS だけで、紙面は変わらない）・道具の版（ImageMagick 7.1.2-37 で N1 の表紙の JPEG の 257 画素）。B4・N1・P1 の PDF は差 0。記録は基準のディレクトリの `VERSIONS.md`。

### 15.5 画面と、S10 を閉じる（2026-12-17）

- Apple Books と Kindle Previewer 4.0.6 で、r7 の B1 の動画のページを撮った（基準のディレクトリの `r7/screens/B1-video/books/`・`kindle/`）。Apple Books では、226–227 ページに節「7-5 動画」と動画 7-1 が出る。再生ボタンを押すと再生が始まり、8 秒後には後半の剣を掲げるこまになった。Kindle Previewer では Location 4062 に、ポスター画像と「▶ 動画を見る」が出る。見本の動画には音声（AAC）があるが、音が出るかは画面では確かめられない。
- §14.3 の 6 点を了承いただいた（5・6 はユーザーの問いを受けて改めた。63f68ced）。変換と切り出しの置き場を変えた後、ffmpeg を使う確かめの本（`.mov`・HEVC・ポスター画像の無い動画）で組んだ。EPUB には `videos/12-video/count-<キー>.mp4` が著者の `count.mp4` と並んで入り、EPUBCheck はエラー・警告 0。`--log` は動画 1 本につき 1 行で、著者の `videos/`・`images/` には何も書き込まない。
- S10 を閉じ、この仕様書を archives へ移した。絵本の `@page video=` の本書への記述は S11b で行う（§15.2）。
