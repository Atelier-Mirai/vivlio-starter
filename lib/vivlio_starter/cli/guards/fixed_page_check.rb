# frozen_string_literal: true

require_relative '../build/fixed_pages/page_set'

module VivlioStarter
  module CLI
    module Guards
      # 固定レイアウト（絵本）の原稿に、組むと壊れたページになる書き方があれば 🔴 で止める
      # （picture-book-spec.md §2.2・§4.3）。見開きが奇数ページから始まる・絵のファイルが無い・
      # 読めない属性や位置。どれも黙って組むと、左右の入れ替わった見開きや、絵の無いページができる。
      #
      # 🟡（alt が無い・縦横比・使えない記法）は build page spreads の段が出す（ここで出すと、
      # 段と二度出る）。指摘を作るのはどちらも FixedPages::PageSet で、同じ原稿から同じ一覧になる
      class FixedPageCheck < BaseCheck
        # @return [Array<Violation>]
        def validate
          return [] unless Common.traits.fixed?

          Build::FixedPages::PageSet.load(url_used: false).errors.map do |finding|
            error("#{finding.location} - #{finding.message}", detail: [finding.detail])
          end
        end
      end
    end
  end
end
