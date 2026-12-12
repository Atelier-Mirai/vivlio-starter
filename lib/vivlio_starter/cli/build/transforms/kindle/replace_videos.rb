# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/build/transforms/kindle/replace_videos.rb
# ================================================================
# 責務:
#   動画を、ポスター画像と字のリンクへ差し替える（video-spec.md §4.1）
# ================================================================

require_relative '../../video_replacement'
require_relative '../context'

module VivlioStarter
  module CLI
    module Build
      # 動画を、ポスター画像と字のリンクへ差し替える
      module Transforms::Kindle::ReplaceVideos
        module_function

        # Kindle（KFX）は <video> を扱わず、変換がエラーを記録する（v2-feasibility-notes.md §5）。
        # 動画のファイルも Kindle の消費者のディレクトリには写さない（Epub::Workspace）。
        # @param doc [Nokogiri::HTML5::Document] 1 ページの HTML（破壊的に書き換える）
        # @param ctx [Transforms::Context]
        def call(doc, ctx)
          replaced = VideoReplacement.for_kindle!(doc)
          Common.log_info("[EPUB] #{ctx.page_name} の動画 #{replaced} 本をポスター画像へ差し替えました") if replaced.positive?
        end
      end
    end
  end
end
