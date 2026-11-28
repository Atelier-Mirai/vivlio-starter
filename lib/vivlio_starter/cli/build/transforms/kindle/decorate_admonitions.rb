# frozen_string_literal: true

# ================================================================
# File: lib/vivlio_starter/cli/build/transforms/kindle/decorate_admonitions.rb
# ================================================================
# 責務:
#   囲みのラベルを、実体の段落で入れる
# ================================================================

require_relative '../context'

module VivlioStarter
  module CLI
    module Build
      # 囲みのラベルを、実体の段落で入れる
      module Transforms::Kindle::DecorateAdmonitions
        module_function

        # PDF では ::before（position:absolute）でラベル帯を描くが、Kindle は absolute を無視して
        # ラベルが消える。実体の <p class="vs-adm-label"> を先頭に挿し、枠線は code/chapter CSS の
        # body.vs-kindle ルール（px 枠線）に委ねることで、Kindle でもラベル付きの囲み枠を保証する（§5）。
        # notice / note は PDF では ::before ラベルを持たないが、Kindle では囲み枠＋ラベルへ劣化させる。
        ADMONITION_LABELS = {
          'tip' => '【TIP】', 'memo' => '【MEMO】', 'column' => '【COLUMN】',
          'notice' => '【NOTICE】', 'note' => '【NOTE】',
          'output' => '【OUTPUT】', 'terminal' => '【TERMINAL】'
        }.freeze

        # 枠を描く囲み。中の横並びは表で組む（lay_out_in_table!）。
        FRAMED_BOX_SELECTOR = [*ADMONITION_LABELS.keys, 'diagram'].map { "div.#{it}" }.join(', ').freeze

        #
        # @param doc [Nokogiri::HTML5::Document] 1 ページの HTML（破壊的に書き換える）
        # @param ctx [Transforms::Context]
        def call(doc, ctx)
          changed = false
          ADMONITION_LABELS.each do |klass, label|
            doc.css("div.#{klass}").each do |box|
              # 二重注入を防ぐ。直下だけを見る（入れ子の囲みのラベルで外側を飛ばさない）
              next if box.element_children.any? { %w[vs-adm-label vs-adm-head].intersect?(it['class'].to_s.split) }

              node = Nokogiri::XML::Node.new('p', doc)
              node['class'] = 'vs-adm-label'
              node.content = label
              frame!(box, node)
              changed = true
            end
          end
          Common.log_info("[EPUB] #{ctx.page_name} のコラム枠にラベルを注入しました") if changed
        end

        # ラベルを差し込み、囲みの中を次の形に組み直す（master の 536e78e4）。
        #
        #   <div class="tip">                         枠の左右と下の線（左右の余白は 0）
        #     <div class="vs-adm-head">               割らない包み。枠の上辺の線を描く
        #       <p class="vs-adm-label">【TIP】</p>   枠の上の余白
        #       <div class="vs-adm-body">最初の中身</div>
        #     </div>
        #     <div class="vs-adm-body">残りの中身</div>
        #   </div>
        #
        # KFX は page-break-after: avoid を守らず、ページの残りが少ないとラベルだけを前のページに
        # 残す。包みの page-break-inside: avoid は効くので、ラベルは最初の中身と同じページに組まれる
        # （最初の中身が 1 ページより長ければ、包みを次のページから始めて中で割る。実測）。
        # ただし効くのは線を持つ包みだけで、線のない div の avoid は捨てられた。
        # 枠の上辺は包みが描く。枠のほうに上辺があると、包みが次のページへ移ったとき、枠の上端
        # だけが前のページに残るため。上辺を枠の左右の線までつなぐため、左右の余白は枠でなく
        # ラベルと .vs-adm-body が持つ（負の余白は Previewer が浅く描き、余白の大きさで深さが変わった）。
        # 寸法と色は targets/kindle.css の body.vs-kindle .vs-adm-head ほか。
        def frame!(box, label)
          doc = box.document
          first = box.element_children.first
          rest = first ? first.xpath('following-sibling::node()').to_a : []

          head = doc.create_element('div', class: 'vs-adm-head')
          box.prepend_child(head)
          head.add_child(label)
          return unless first

          head.add_child(body(doc, [first]))
          box.add_child(body(doc, rest)) if rest.any? { it.element? || !it.text.strip.empty? }
        end

        # 囲みの中身を、左右の余白を持つ div.vs-adm-body へ移す。
        def body(doc, nodes)
          div = doc.create_element('div', class: 'vs-adm-body')
          nodes.each { div.add_child(it) }
          div
        end
      end
    end
  end
end
