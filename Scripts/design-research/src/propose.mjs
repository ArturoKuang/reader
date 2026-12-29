import assert from 'node:assert/strict';

// Restrict the search to spacing and width. Text, meanings, colors and touch
// target floors are part of the interface contract.
const domain = {
  pad: [5, 6, 7, 8, 9],
  width: [318, 334, 350, 366],
  start: [10, 11, 12, 13, 14],
  write: [6, 7, 8, 9, 10],
  gap: [4, 5, 6, 7],
  row: [44, 46, 48],
};
export const center = { pad: 7, width: 350, start: 12, write: 8, gap: 5, row: 44 };
export function generator(seed, initial = center) {
  let state = seed >>> 0;
  const random = () => (state = (Math.imul(1664525, state) + 1013904223) >>> 0) / 4294967296;
  const seen = new Set([JSON.stringify(initial)]);
  return (best = initial) => {
    for (let attempt = 0; attempt < 100; attempt++) {
      const plan = {};
      for (const [k, values] of Object.entries(domain)) {
        plan[k] = attempt < 4 && random() < 0.45 ? best[k] : values[Math.floor(random() * values.length)];
      }
      if (seen.has(JSON.stringify(plan))) continue;
      seen.add(JSON.stringify(plan));
      return plan;
    }
    throw new Error('No unused proposal in this batch');
  };
}

const width = /^\.bub\{position:absolute;width:max-content;max-width:min\((\d+)px,calc\(100% - 16px\)\)/m;
const pad = /^\.bub\{[^}\n]*;padding:(\d+)px;animation:rise /m;
const start = /^\.bub \.primary\{padding-inline:(\d+)px\}/m;
const write =
  /^\.bub \[data-act=write\]\{min-width:44px;justify-content:center;padding-inline:(\d+)px;color:var\(--ink\)\}/m;
const gap = /^\.bub \.actions\{column-gap:(\d+)px\}\n/m;
const row = /^\.bub \.actions button\{min-height:(\d+)px\}\n/m;

function setting(css, rule, fallback) {
  const matched = css.match(rule);
  if (!matched && fallback != null) return fallback;
  assert(matched && css.match(new RegExp(rule, 'gm')).length === 1, 'Style seam moved: ' + rule);
  return Number(matched[1]);
}

function validate(plan) {
  for (const [key, values] of Object.entries(domain))
    assert(values.includes(plan[key]), 'Invalid ' + key);
}

export function readStyle(css) {
  const plan = {
    pad: setting(css, pad),
    width: setting(css, width),
    start: setting(css, start),
    write: setting(css, write),
    gap: setting(css, gap, 5),
    row: setting(css, row, 44),
  };
  validate(plan);
  return plan;
}

export function applyStyle(original, plan) {
  validate(plan);
  readStyle(original);
  let css = original.replace(gap, '').replace(row, '');
  for (const [key, rule] of Object.entries({ width, pad, start, write })) {
    const [lo, hi] = new RegExp(rule, 'md').exec(css).indices[1];
    css = css.slice(0, lo) + plan[key] + css.slice(hi);
  }
  const extra = [];
  if (plan.gap !== 5) extra.push('.bub .actions{column-gap:' + plan.gap + 'px}');
  if (plan.row !== 44) extra.push('.bub .actions button{min-height:' + plan.row + 'px}');
  if (extra.length) css = css.replace(start, extra.join('\n') + '\n$&');
  assert.deepEqual(readStyle(css), plan);
  return css;
}
