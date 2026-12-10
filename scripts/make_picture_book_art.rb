#!/usr/bin/env ruby
# frozen_string_literal: true

# scripts/make_picture_book_art.rb
# 絵本の雛形（scaffolds/picture_book/）の絵と表紙を作る（picture-book-spec.md §8）。
#
# 絵は丸・三角・四角の登場人物の、単純な図形の絵である。著作権の問題が無く、作り直せて、
# 判型を変えても作り直せるように、リポジトリの中のこの台本で描く。
#
#   ruby scripts/make_picture_book_art.rb
#
# - ページの絵: SVG で描き、rsvg-convert で PNG にする（B5 の 350dpi。見開きは 2 ページぶんの幅）。
#   平らな色の絵なので、JPEG より PNG が小さく、輪郭も滲まない。
# - 表紙と裏表紙: SVG のまま covers/ に置く。書名と著者名は {{title}}・{{author}} で、vs が book.yml の
#   値を入れる（covers/_README.md）。vs new で付けた書名が、そのまま表紙に載る。
#
# 必要な道具: rsvg-convert（vs の表紙と同じ）

require 'fileutils'
require 'open3'

ROOT = File.expand_path('..', __dir__)
BOOK = File.join(ROOT, 'scaffolds', 'picture_book')

PAGE_W = 182.0 # B5 の紙（mm）。絵の座標もこの mm で書く
PAGE_H = 257.0
DPI = 350

# --- 図形 ---

def rect(x, y, w, h, fill, rx: 0) = %(<rect x="#{x}" y="#{y}" width="#{w}" height="#{h}" rx="#{rx}" fill="#{fill}"/>)
def circle(cx, cy, r, fill) = %(<circle cx="#{cx}" cy="#{cy}" r="#{r}" fill="#{fill}"/>)
def polygon(points, fill) = %(<polygon points="#{points.map { it.join(',') }.join(' ')}" fill="#{fill}"/>)
def path(d, stroke, width) = %(<path d="#{d}" fill="none" stroke="#{stroke}" stroke-width="#{width}" stroke-linecap="round"/>)

# 顔。size は顔の幅のめやす（mm）
def face(cx, cy, size, sleep: false)
  eye = size * 0.09
  ex = size * 0.3
  ey = size * 0.12
  eyes = if sleep
           [path("M #{cx - ex - eye} #{cy - ey} q #{eye} #{eye} #{eye * 2} 0", '#222', size * 0.04),
            path("M #{cx + ex - eye} #{cy - ey} q #{eye} #{eye} #{eye * 2} 0", '#222', size * 0.04)]
         else
           [circle(cx - ex, cy - ey, eye, '#222'), circle(cx + ex, cy - ey, eye, '#222')]
         end
  mouth = path("M #{cx - (size * 0.2)} #{cy + (size * 0.08)} Q #{cx} #{cy + (size * 0.3)} #{cx + (size * 0.2)} #{cy + (size * 0.08)}",
               '#222', size * 0.05)
  cheeks = [circle(cx - (ex * 1.35), cy + (size * 0.06), eye * 1.1, '#ffb3b3'), circle(cx + (ex * 1.35), cy + (size * 0.06), eye * 1.1, '#ffb3b3')]
  (cheeks + eyes + [mouth]).join
end

# まるくん（赤い丸）・さんかくさん（紫の三角）・しかくくん（青い四角）。cx・cy は体の中心、size は大きさ
def maru(cx, cy, size, sleep: false) = circle(cx, cy, size / 2.0, '#e85d5d') + face(cx, cy, size * 0.7, sleep:)

def sankaku(cx, cy, size)
  half = size / 2.0
  polygon([[cx, cy - (half * 1.15)], [cx - half, cy + (half * 0.85)], [cx + half, cy + (half * 0.85)]], '#9b5de5') +
    face(cx, cy + (size * 0.2), size * 0.5)
end

def shikaku(cx, cy, size)
  rect(cx - (size / 2.0), cy - (size / 2.0), size, size, '#3a86ff', rx: size * 0.08) + face(cx, cy, size * 0.7)
end

def sun(cx, cy, r) = circle(cx, cy, r, '#ffb703')
def cloud(cx, cy, s) = [circle(cx - s, cy, s * 0.8, '#ffffff'), circle(cx, cy - (s * 0.4), s, '#ffffff'), circle(cx + s, cy, s * 0.8, '#ffffff')].join
def flower(x, y, color) = path("M #{x} #{y} v 8", '#4c956c', 1.2) + circle(x, y, 2.6, color) + circle(x, y, 1.1, '#fff3b0')
def tree(x, y, h, color = '#2d6a4f') = rect(x - 2, y + (h * 0.75), 4, h * 0.25, '#7f5539') + polygon([[x, y], [x - (h * 0.35), y + (h * 0.8)], [x + (h * 0.35), y + (h * 0.8)]], color)
def star(x, y, r = 1.4) = circle(x, y, r, '#ffffff')
def moon(cx, cy, r, sky) = circle(cx, cy, r, '#ffe066') + circle(cx + (r * 0.45), cy - (r * 0.3), r * 0.85, sky)

def house(x, y, w, window)
  polygon([[x, y], [x + (w / 2.0), y - (w * 0.45)], [x + w, y]], '#bc4749') + rect(x + (w * 0.1), y, w * 0.8, w * 0.7, '#e9c46a') +
    rect(x + (w * 0.2), y + (w * 0.15), w * 0.22, w * 0.2, window) + rect(x + (w * 0.55), y + (w * 0.3), w * 0.2, w * 0.4, '#7f5539')
end

# --- 絵 ---

# 1 ページの絵。width はページの数（見開きは 2）、height は ratio で変える（fit=contain の見本）
Art = Data.define(:file, :pages, :height, :body)

NIGHT = '#1d3557'

def stars(points) = points.map { star(*it) }.join

ARTS = [
  # 1 ページ: あさの はらっぱの まるくん
  Art.new(file: '10-hiru/p01.png', pages: 1, height: PAGE_H, body: [
    rect(0, 0, 182, 257, '#bfe6ff'), sun(150, 40, 16), cloud(50, 55, 10), rect(0, 175, 182, 82, '#8fd18b'),
    flower(30, 190, '#ff8fab'), flower(150, 198, '#ffd166'), maru(91, 150, 56)
  ].join),
  # 2・3 ページ（見開き）: ころがって いく。道はノドをまたぐ
  Art.new(file: '10-hiru/p02-03.png', pages: 2, height: PAGE_H, body: [
    rect(0, 0, 364, 257, '#fff3b0'), cloud(80, 40, 9), cloud(260, 30, 11), rect(0, 150, 364, 107, '#b5e08c'),
    path('M 0 230 C 90 180 200 250 364 190', '#d4a373', 14),
    [[40, 165, '#ff8fab'], [130, 175, '#ffd166'], [215, 160, '#ff8fab'], [245, 172, '#cdb4db'], [300, 165, '#ffd166'],
     [330, 180, '#ff8fab'], [270, 215, '#cdb4db']].map { flower(*it) }.join,
    maru(95, 185, 44)
  ].join),
  # 4 ページ: おかの うえの さんかくさん
  Art.new(file: '10-hiru/p04.png', pages: 1, height: PAGE_H, body: [
    rect(0, 0, 182, 257, '#d8f3dc'), cloud(140, 45, 9), %(<ellipse cx="120" cy="215" rx="120" ry="75" fill="#95d5b2"/>),
    rect(0, 200, 182, 57, '#74c69d'), sankaku(122, 128, 52), maru(42, 178, 30)
  ].join),
  # 5 ページ: かわの そばの しかくくん
  Art.new(file: '10-hiru/p05.png', pages: 1, height: PAGE_H, body: [
    rect(0, 0, 182, 257, '#e0f0ff'), sun(30, 35, 12), rect(0, 150, 182, 107, '#a7c957'),
    %(<polygon points="110,150 150,150 182,200 182,257 120,257" fill="#90e0ef"/>), shikaku(118, 125, 42), maru(48, 165, 30)
  ].join),
  # 6・7 ページ（見開き）: よるの もり。ほしと つき
  Art.new(file: '20-yoru/p06-07.png', pages: 2, height: PAGE_H, body: [
    rect(0, 0, 364, 257, NIGHT),
    stars([[20, 20], [60, 45], [110, 18], [150, 60], [200, 25], [240, 55], [285, 15], [330, 40], [350, 80], [175, 95], [25, 90]]),
    moon(300, 70, 18, NIGHT), rect(0, 185, 364, 72, '#264653'),
    [[25, 120, 75], [175, 110, 80], [230, 130, 65], [345, 115, 80]].map { tree(*it) }.join,
    path('M 0 240 C 120 200 240 255 364 215', '#6c584c', 12),
    maru(70, 192, 30), sankaku(110, 188, 32), shikaku(148, 194, 26)
  ].join),
  # 8 ページ: まんまるの おつきさま（横長の絵。fit=contain で切らずに収める見本。上と下に文字の場所が空く）
  Art.new(file: '20-yoru/p08.png', pages: 1, height: 140.0, body: [
    rect(0, 0, 182, 140, NIGHT), stars([[25, 25], [150, 20], [30, 110], [160, 115], [100, 12]]),
    circle(91, 62, 38, '#ffe066'), maru(91, 118, 26)
  ].join),
  # 10 ページ: おうちに かえった まるくん
  Art.new(file: '20-yoru/p10.png', pages: 1, height: PAGE_H, body: [
    rect(0, 0, 182, 257, '#2b2d42'), stars([[20, 25], [70, 15], [160, 35], [120, 60]]), moon(40, 60, 13, '#2b2d42'),
    rect(0, 190, 182, 67, '#3d405b'), house(45, 130, 92, '#ffd166'), maru(73.5, 153, 14, sleep: true)
  ].join),
  # 11 ページ: あくる あさ。さんにん そろって（おしまい）
  Art.new(file: '20-yoru/p11.png', pages: 1, height: PAGE_H, body: [
    rect(0, 0, 182, 257, '#bfe6ff'), sun(91, 120, 22), rect(0, 175, 182, 82, '#8fd18b'),
    sankaku(45, 160, 40), maru(91, 165, 40), shikaku(137, 168, 32)
  ].join)
].freeze

def svg(width, height, body, pixels: nil)
  size = pixels ? %( width="#{pixels[0]}" height="#{pixels[1]}") : ''
  %(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 #{width} #{height}"#{size}>#{body}</svg>\n)
end

def px(mm) = (mm / 25.4 * DPI).round

def render!(art)
  width = PAGE_W * art.pages
  out = File.join(BOOK, 'images', art.file)
  FileUtils.mkdir_p(File.dirname(out))
  _, err, status = Open3.capture3('rsvg-convert', '-w', px(width).to_s, '-h', px(art.height).to_s, '-o', out,
                                  stdin_data: svg(width, art.height, art.body))
  abort "rsvg-convert が失敗しました（#{art.file}）: #{err}" unless status.success?
  puts format('ART   images/%-20s %5d × %4d px  %4d KB', art.file, px(width), px(art.height), File.size(out) / 1024)
end

# --- 表紙 ---

# 表紙の座標は、同梱の表紙（covers/bundled/frontcover.svg）と同じく幅 595 で書く。書名の縮小率
# {{title-scale}} が、この幅の欄（495）に収まるように vs が求めるため。高さは B5 の釣り合いの 840
COVER_W = 595
COVER_H = 840
COVER_FONT = "'Hiragino Maru Gothic ProN', 'Zen Maru Gothic', 'BIZ UDPGothic', 'Yu Gothic', sans-serif"

def cover_scene(scale)
  %(<g transform="scale(#{scale})">#{[
    rect(0, 0, 182, 257, '#bfe6ff'), cloud(35, 95, 9), cloud(150, 110, 7), rect(0, 190, 182, 67, '#8fd18b'),
    flower(25, 205, '#ff8fab'), flower(160, 210, '#ffd166'),
    sankaku(48, 170, 40), maru(91, 172, 44), shikaku(136, 176, 32)
  ].join}</g>)
end

FRONT = <<~SVG
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 #{COVER_W} #{COVER_H}" width="#{COVER_W}" height="#{COVER_H}">
    <!--
      絵本の雛形の表紙（scripts/make_picture_book_art.rb が作る）。
      書名・副題・著者名は {{title}}・{{subtitle}}・{{author}} の所に、vs が config/book.yml の値を入れます。
      自分の絵に替えるときは、covers/frontcover_master.png を置いてください（この SVG より先に使われます）。
    -->
    #{cover_scene(COVER_W / PAGE_W)}
    <g data-vs-anchor="middle">
      <text transform="translate(297 150) scale({{title-scale}}) scale(1.15)" text-anchor="middle" font-family="#{COVER_FONT}"
            font-size="38" font-weight="700" fill="#1d3557" letter-spacing="2">{{title}}</text>
      <text transform="translate(297 205) scale({{subtitle-scale}})" text-anchor="middle" font-family="#{COVER_FONT}"
            font-size="24" fill="#457b9d" letter-spacing="4">{{subtitle}}</text>
      <text x="297" y="790" text-anchor="middle" font-family="#{COVER_FONT}" font-size="22" fill="#1d3557"
            letter-spacing="4">{{author}}</text>
    </g>
  </svg>
SVG

BACK = <<~SVG
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 #{COVER_W} #{COVER_H}" width="#{COVER_W}" height="#{COVER_H}">
    <!-- 絵本の雛形の裏表紙（scripts/make_picture_book_art.rb が作る）。自分の絵に替えるときは covers/backcover_master.png を置く -->
    #{rect(0, 0, COVER_W, COVER_H, '#fff3b0')}
    #{rect(0, 640, COVER_W, 200, '#b5e08c')}
    <g transform="scale(#{COVER_W / PAGE_W})">#{[sankaku(55, 178, 34), maru(91, 180, 36), shikaku(127, 183, 27)].join}</g>
  </svg>
SVG

def write_cover!(side, content)
  out = File.join(BOOK, 'covers', "#{side}cover_master.svg")
  FileUtils.mkdir_p(File.dirname(out))
  File.write(out, content)
  puts format('COVER covers/%-22s %5d KB', File.basename(out), (File.size(out) / 1024.0).ceil)
end

ARTS.each { render!(it) }
write_cover!('front', FRONT)
write_cover!('back', BACK)
total = Dir.glob(File.join(BOOK, '{images,covers}', '**', '*')).select { File.file?(it) }.sum { File.size(it) }
puts format("\n合計 %.1f MB", total / 1024.0 / 1024)
