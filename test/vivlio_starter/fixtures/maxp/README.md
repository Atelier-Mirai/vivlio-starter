# maxp の不良の実物（改善案 #227）

2026-12-04 に技術書典の審査で否承認になった PDF と、その原因になったキャッシュから取り出した実物です。
`font_maxp_check_test.rb` と `math_transformer_test.rb` が使います。

| ファイル | 出どころ | 形 |
|---|---|---|
| `rejected-subset-6c8858.ttf` | 否承認になった PDF の 18 ページの書体 `HAAAAA+6c8858_NotoSerifJP-Regular`（FontFile2 の中身） | 輪郭 10 本の字（「高」）があるのに、`maxp` の `maxContours` は 5。Adobe Acrobat はこの書体の字を描かず、「埋め込みフォント「HAAAAA+6c8858_NotoSerifJP-Regular」を抽出できません」と出した |
| `stale-math-6649a79a.svg` | その本の `.cache/vs/math/`（2025-10-29 作成・#139 より前）。式は「高さメートル」 | ttfunk 1.8.0 が作った字の組を抱く。`maxp` は `maxPoints` 93・`maxContours` 5 で、実際は 118・10。字の組の作り方の印（`data-vs-text-font`）を持たない |

PDF の書体と SVG の書体は同じものではありません。Chrome は SVG の書体を作り直して PDF に埋めるので、
バイト列が違い、`maxPoints` は直っていて `maxContours` だけが足りません。

どちらも Noto Serif JP（SIL Open Font License 1.1）の部分集合です。同梱の `stylesheets/fonts/Noto_Serif_JP/` と同じ許諾で置いています。
