# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/furigana.rb
# ================================================================
# 責務:
#   vs furigana（半自動の振り仮名）の部品を読み込む入口。
#     Target     … 振る字と振る語（furigana.level）
#     Aligner    … 送り仮名を外に出す割り付けと、記法との行き来
#     Dictionary … 著者の辞書 config/furigana.yml
#     Analyzer   … MeCab の窓口
#     Reading    … 文ごとに、振る語の読みとレビューの節を決める
#     Manuscript … 原稿の字ごとの区分（書き込める・数えるだけ・見ない・既にルビ）
#     Scanner・Plan … 振る語の出現を集め、書き込む出現と語ごとのまとめを決める
#     Review     … レビューのファイル _furigana_review.md
#     Auto       … vs furigana:auto の本体
#     Apply      … vs furigana:apply の本体（DictionaryWriter が著者の辞書へ書き足す）
#
# 仕様: furigana-spec.md
# ================================================================

require_relative 'furigana/reading'
require_relative 'furigana/auto'
require_relative 'furigana/apply'
