# 補助コマンドとカスタマイズ

:::{.chapter-lead}
原稿を書く作業の周りには、PDF の閲覧・圧縮・画像化、生成物の片づけといった小さな作業があります。本章では、そのときに使う補助コマンドと、紙面の見た目を `custom.css` で調整する方法をまとめます。必要な場面から読んでください。
:::

** 本章で扱うコマンドとファイル **

| コマンド・ファイル | 目的 |
| :--- | :--- |
| `vs --version` | Vivlio Starter のバージョンを表示する |
| `vs --help` | コマンドの使い方を表示する |
| `vs open` | PDF を開く |
| `vs pdf:compress` | PDF を圧縮する |
| `vs pdf:pages` | PDF のページを画像にする |
| `vs clean` | 生成したファイルやキャッシュを削除する |
| `stylesheets/custom.css` | 紙面の見た目を調整する |

## バージョンと使い方を調べる

:::{.section-lead}
インストールされている Vivlio Starter のバージョンや、コマンドの名前・オプションは、本書を開かなくても端末で確かめられます。
:::

```bash
vs --version       # インストールされている Vivlio Starter のバージョン
vs --help          # コマンドの一覧
vs build --help    # vs build のオプション
```

`vs --version` は、`vs upgrade` で本体が更新されたかを確かめるときに使えます。

:::{.output}
vivlio-starter 1.0.0
:::

どのコマンドにも `--help` を付けられます。

## PDF を開く

:::{.section-lead}
ビルドの後に閉じた PDF をもう一度確かめるときは、`vs open` を使います。単章ビルドの PDF も開けます。
:::

```bash
vs open                # 本全体の閲覧用 PDF を開く
vs open 11-intro       # 11-intro.pdf を開く（.pdf は省略可）
vs open upper          # 分冊の本で、上巻（id が upper）の PDF を開く
```

引数を省略すると、本全体の閲覧用 PDF（`mybook_v0.1.0.pdf`）を開きます。圧縮版（`mybook_v0.1.0_compressed.pdf`）もあるときは、更新日時の新しいほうを開きます。ファイル名を指定したときは、プロジェクト直下、`sources/` の順に探します。分冊の本では、巻の id を指定するとその巻の PDF を開き、引数を省略すると、合本と各巻のうち最後に組んだ PDF を開きます。

ビルドの後と同じく、`close_existing_windows` が `true` なら、開く前にプレビューのウィンドウをすべて閉じます（@chapref:ch-build）。

## PDF を圧縮する

:::{.section-lead}
`vs pdf:compress` は、レビュー用の PDF を送る前に容量を抑えたいときに使います。Ghostscript で画像の解像度を 150 dpi に下げ、別のファイルに書き出します。元の PDF は変更しません。
:::

```bash
vs pdf:compress                       # 本全体の閲覧用 PDF を圧縮する
vs pdf:compress 11-intro              # 11-intro.pdf を圧縮する（.pdf は省略可）
vs pdf:compress input.pdf output.pdf  # 出力するファイル名も指定する
```

出力するファイル名を省略すると、元のファイル名に `_compressed` を付けた名前になります（`11-intro.pdf` → `11-intro_compressed.pdf`）。

印刷所へは、圧縮していない入稿用 PDF を渡してください。入稿用 PDF を指定すると、印刷所の基準（300〜350 dpi）を下回ることを 🟡 で警告し、圧縮を続けるかを確認します。

ビルドのたびに圧縮版も作るときは、`config/book.yml` の `output.pdf.compress` を `true` にします（@chapref:ch-build）。

## ページを画像にする

:::{.section-lead}
見本のページを画像にして、SNS やイベントの告知に載せるときは、`vs pdf:pages` を使います。
:::

```bash
vs pdf:pages                   # 本全体の閲覧用 PDF の全ページ
vs pdf:pages 95-sample         # 95-sample.pdf の全ページ
vs pdf:pages --pages=1,3,5-8   # 1・3・5〜8 ページだけ
```

引数を省略すると、本全体の閲覧用 PDF を画像にします。画像は `page-001.jpg` のような名前で、`mybook_v0.1.0_images/` のようなフォルダに保存されます。単章ビルドの PDF は、ファイル名を指定したときだけ対象になります。ページ番号は PDF の 1 枚目から数えるので、紙面のノンブルとは一致しないことがあります。

同じ PDF をもう一度画像にすると、保存先のフォルダにある前回の画像（`page-*.jpg`）は削除されます。残す画像は、別のフォルダへ移すか、`--output` で保存先を変えます。

** vs pdf:pages のオプション **

| オプション | 既定値 | 説明 |
| :--- | :---: | :--- |
| `--pages` | （全ページ） | 画像にするページ（`1,3,5-8`） |
| `--dpi` | `350` | 解像度。大きくするほど鮮明になり、ファイルも大きくなる |
| `--quality` | `95` | JPEG の品質（1〜100） |
| `--output` | （自動） | 保存先のフォルダ（`--output=./samples`） |

**見本の画像を作る**

頒布サイトや SNS に本の内容を見本として載せるときは、見せたいページだけを選び、保存先を分けておくと扱いやすくなります。画面で見せる画像なら、解像度も下げます。

```bash
vs pdf:pages --pages=1,5,12-14 --dpi=150 --output=./samples
```

`--dpi=150` なら、A4 の 1 ページが約 1240 × 1750 ピクセルの画像になり、画面で読むには十分な大きさです。既定の 350 dpi は、チラシなど印刷物に使うときの大きさです。

## 生成物を削除する

:::{.section-lead}
ビルドの途中で作る中間ファイルは、ビルドの後に自動で削除されます。`vs clean` は、キャッシュを作り直したいときや、プロジェクト直下に出力した PDF などをまとめて削除したいときに使います。
:::

** vs clean が削除するもの **

| コマンド | 削除するもの |
| :--- | :--- |
| `vs clean` | キャッシュ（`.cache/`） |
| `vs clean --purge` | キャッシュと、プロジェクト直下に出力したファイル |
| `vs clean --index-dictionaries` | 索引・用語集の辞書（確認あり） |

キャッシュには、生成した表紙・扉絵・節絵の画像も含まれます。キャッシュは、次のビルドや `vs lint` の実行時に作り直されます。`covers/` に置いた表紙の元の画像と、`vs upgrade` が退避したファイル（`.vs-backup/`）は削除しません。

`--purge` は、PDF・EPUB・Kindle 用のファイル・表紙の JPEG に加えて、索引のレビューファイル（`_index_glossary_review.md`）も削除します。レビューファイルを編集している間は、先に `vs index:apply` で辞書へ登録してから実行してください（@chapref:ch-index-glossary）。

`--index-dictionaries` は、索引・用語集に登録した語・除外した語・読みの辞書を削除します。キャッシュは削除しません。削除の前に確認があります。

:::{.tip}
原稿や設定を直したのに紙面が変わらないときは、`vs clean` の後にビルドし直すと、キャッシュを作り直した紙面で確かめられます。
:::

## 紙面の見た目を調整する @custom-css

:::{.section-lead}
判型・書体・テーマ色は `config/book.yml` で選べます。リンクやコラムの色など、`book.yml` に設定のない部分の見た目は、`stylesheets/custom.css` で調整します。
:::

章の HTML には、次の順でスタイルシートが読み込まれます。

1. `theme.css`: テーマ色などの CSS 変数の既定値
2. `chapter.css` など: 章の種類ごとの紙面
3. `book-settings.css`: `book.yml` の設定から、ビルドのたびに作られる
4. `custom.css`: 著者が編集するファイル

`custom.css` は最後に読み込まれるので、同じ詳細度（どの指定を優先するかを決める、セレクタの強さ）の指定なら、ここに書いたものが優先されます。`vs upgrade` は `custom.css` を書き換えません。ほかの CSS は新しい雛形へ更新されるので、直接編集せず、変えたい指定を `custom.css` に書いてください。

:::{.note}
**custom.css によるカスタマイズは実験的な機能です**

CSS 変数やクラスの名前は、今後のバージョンで変わることがあります。バージョンを上げたら、`custom.css` の指定が紙面に反映されているかを確かめてください。
:::

### CSS 変数で色を変える @custom-css-colors

色の多くは CSS 変数で決まっています。`custom.css` の `:root` に同じ名前の変数を書くと、その色に変わります。

```css:stylesheets/custom.css
:root {
  --color-link: #1a73e8;       /* リンクを青に */
  --color-column-bg: #f5f5dc;  /* コラムの背景をベージュに */
}
```

** custom.css で変えられる色 **

| 変数名 | 既定値 | 色を付ける箇所 |
| :--- | :--- | :--- |
| `--color-link` | `#000` | リンクの文字 |
| `--color-strong` | テーマ色 | 太字（`**強調**`） |
| `--color-em-underline` | テーマ色 | 強意（`*強意*`）の下線 |
| `--color-column-bg` | テーマ色を淡くした色 | コラムの背景 |
| `--color-column-border` | テーマ色 | コラム・メモの枠線 |
| `--color-figure-border` | `#ccc` | 画像の枠線 |
| `--color-mark` | テーマ色 | 小見出し（`###`・`####`）の記号、`.note` の上下の線、`.notice` の左の線 |
| `--color-border-weak` | `#ddd` | 引用の左の線、`.notice` の枠線 |
| `--color-output-border` | `--color-border-weak` と同じ | `.output`・`.diagram` の枠線 |
| `--folio-color` | `#777` | ノンブル（ページ番号）<br><span class="small">※ PDF のみ</span> |
| `--section-number-color` | テーマ色 | 節番号（`style: image` の本）<br><span class="small">※ PDF のみ</span> |
| `--heading-accent` | テーマ色 | 章・節の見出しの枠線（`style: simple` の本） |
| `--talk-bg` | `#fff` | 会話文の吹き出しの地<br><span class="small">※ PDF・EPUB のみ</span> |
| `--spot-balloon-border` | テーマ色 | 小さな挿絵（`.spot-*`）の吹き出しの枠線 |
| `--spot-balloon-bg` | テーマ色をごく淡くした色 | 小さな挿絵（`.spot-*`）の吹き出しの地 |

Kindle は CSS 変数に対応していませんが、この表の色は、ビルドのときに Kindle 用の色へ置き換えて組みます（※ の付いた色を除きます）。

### 規則を書いて変える

表にない部分も、CSS の規則を書けば変えられます（`.column { font-size: 9pt; }` など）。独自のクラスに装飾を付ける方法は、@pageref:custom-class で説明しています。
