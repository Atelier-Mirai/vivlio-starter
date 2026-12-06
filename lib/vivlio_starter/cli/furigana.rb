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
#
# 仕様: furigana-spec.md
# ================================================================

require_relative 'furigana/reading'
