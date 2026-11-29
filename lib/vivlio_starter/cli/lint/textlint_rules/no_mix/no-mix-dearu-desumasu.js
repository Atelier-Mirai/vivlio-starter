// ================================================================
// File: lib/vivlio_starter/cli/lint/textlint_rules/no_mix/no-mix-dearu-desumasu.js
// ================================================================
// 責務:
//   文体の混在の規則 `no-mix-dearu-desumasu` を、上流の規則
//   （textlint-rule-no-mix-dearu-desumasu）を包んで組み直したもの。判定は上流に任せ、
//   上流に見せる文だけを変える。vs lint が `--rulesdir` で読み込み、プリセットの中の上流の規則と
//   差し替える（LintRunner#own_rule_args・#supersede_no_mix!）。
//
// 上流から直した点（改善案 #196）:
//   1. カギかっこ（「」『』）の中を見ない。人物の言葉の「です・ます」は、書き手の文体ではない。
//   2. 章と節のリード（:::{.chapter-lead}・:::{.section-lead}）を、地の文とは別に見る。
//      本文を「である」、リードを「です・ます」で書く本は多い。リードを地の文に数えると、短い章では
//      多数派がリードの文体になり、正しい本文のほうが指摘される。リードの中の混在は、リードの中で見る。
//
// リードの範囲は、vs lint が囲みの開始行と終了行を目印のコメントに置き換えて知らせる
// （NotationGuard::LEAD_START・LEAD_END）。textlint は囲みの記法を知らないため。
//
// 置き場を spellcheck-tech-word.js と分けてあるのは、`--rulesdir` の規則が設定の false では切れず、
// 置き場ごと読み込むかどうかで点け消しするため。
// ================================================================
"use strict";

const fs = require("node:fs");
const path = require("node:path");
const { createRequire } = require("node:module");

const LEAD_START = "<!-- vs-lead-start -->";
const LEAD_END = "<!-- vs-lead-end -->";

// 上流の規則と、プリセットの既定の選択肢を、preset-ja-technical-writing から読む
// （探し方は spellcheck-tech-word.js と同じ）
function loadUpstream() {
  const bases = [path.join(process.cwd(), "package.json")];
  if (process.argv[1]) {
    try {
      bases.push(fs.realpathSync(process.argv[1]));
    } catch {
      // textlint の本体の場所が読めなければ、本のフォルダだけから探す
    }
  }
  for (const base of bases) {
    try {
      const preset = createRequire(base).resolve("textlint-rule-preset-ja-technical-writing/package.json");
      const rule = createRequire(preset)("textlint-rule-no-mix-dearu-desumasu");
      const { rulesConfig } = interop(createRequire(base)("textlint-rule-preset-ja-technical-writing"));
      return { rule: interop(rule), defaults: rulesConfig["no-mix-dearu-desumasu"] };
    } catch {
      // 次の場所を探す
    }
  }
  throw new Error(
    "no-mix-dearu-desumasu の規則（textlint-rule-preset-ja-technical-writing）が見つかりません。" +
      "vs doctor --upgrade で textlint 一式を入れ直してください。"
  );
}

function interop(mod) {
  return mod.default ?? mod;
}

const { rule: upstream, defaults } = loadUpstream();


// いちばん外側のカギかっこの中を、同じ長さの空白にする（改行は残す）。閉じの無い開きは、そのまま残す
const PAIRS = { "「": "」", "『": "』" };
function blankQuotes(text) {
  let result = "";
  let index = 0;
  while (index < text.length) {
    const end = PAIRS[text[index]] ? closingIndex(text, index) : -1;
    if (end < 0) {
      result += text[index];
      index += 1;
      continue;
    }
    result += text[index] + text.slice(index + 1, end).replace(/[^\n]/g, " ") + text[end];
    index = end + 1;
  }
  return result;
}

function closingIndex(text, open) {
  const stack = [];
  for (let i = open; i < text.length; i += 1) {
    if (PAIRS[text[i]]) stack.push(PAIRS[text[i]]);
    else if (text[i] === stack[stack.length - 1]) {
      stack.pop();
      if (stack.length === 0) return i;
    }
  }
  return -1;
}

// 上流に渡す文脈。getSource だけを差し替え、ほかは元の文脈から引く。
// textlint の文脈は凍結されていて、そのまま Proxy の土台にすると差し替えた値を返せないので、空の土台を使う
function viewOf(context) {
  const getSource = (...args) => blankQuotes(context.getSource(...args));
  return new Proxy({}, { get: (_target, property) => (property === "getSource" ? getSource : context[property]) });
}

function leadRanges(source) {
  const ranges = [];
  let start = source.indexOf(LEAD_START);
  while (start >= 0) {
    const end = source.indexOf(LEAD_END, start);
    if (end < 0) break;
    ranges.push([start, end]);
    start = source.indexOf(LEAD_START, end);
  }
  return ranges;
}

const withOptions = (options) => (context) => {
  const { Syntax } = context;
  const view = viewOf(context);
  const leads = leadRanges(context.getSource());
  const body = upstream(view, options);
  // リードは、本文の文体の指定（preferInBody）に縛らず、リードの中の多数派で見る
  const lead = upstream(view, { ...options, preferInBody: "" });

  const inLead = (node) => leads.some(([start, end]) => start <= node.range[0] && node.range[1] <= end);
  const route = (type) => (node) => (inLead(node) ? lead : body)[type]?.(node);
  const exit = `${Syntax.Document}:exit`;

  return {
    [Syntax.Header]: route(Syntax.Header),
    [Syntax.ListItem]: route(Syntax.ListItem),
    [Syntax.Paragraph]: route(Syntax.Paragraph),
    [exit]: (node) => Promise.all([body, lead].map((handlers) => handlers[exit]?.(node))),
  };
};

// `--rulesdir` の規則には設定の選択肢が届かない。著者の選択肢があれば、vs lint が withOptions で包んだ
// ファイルを読み込ませる。無ければプリセットの既定値で動く（textlint と同じ決まり）
module.exports = withOptions(defaults);
module.exports.withOptions = withOptions;
