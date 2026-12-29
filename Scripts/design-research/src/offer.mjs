import assert from 'node:assert/strict';

// Keep the primary button, key hint, type, colors and vertical size fixed.
const fields = {
  inset: /(\? EdgeInsets\(top: 6, leading: )(\d+)(, bottom: 6, trailing: )(\d+)(\))/g,
  note: /(Text\("Note"\)\.frame\(minWidth: )(\d+)(, minHeight: 32\))/g,
  more: /(Image\(systemName: "ellipsis"\)\.font\(\.system\(size: 14, weight: \.medium\)\)\.frame\(width: )(\d+)(, height: 32\))/g,
};
const domain = { inset: [5, 6, 7], note: [42, 44, 46, 48, 50], more: [32, 34, 36, 38, 40] };
const gaps = [4, 5, 6, 8];
// The original SwiftUI stack adds 4 points on *each* side of its spacer.
// An explicit spacer can redistribute that room to the hit areas while
// leaving 4 points between the two secondary actions.
const stack = /(HStack\(spacing: )(\d+)(\) \{\n +Button \{ model\.start\(\) \} label:)/g;
const spacer = /(AccessibilityID\.helpStartButton\)\n +Spacer\(minLength: )(\d+)(\))/g;
const trailing =
  /(AccessibilityID\.helpWriteButton\))(\n +\.padding\(\.trailing, 4\))?(\n +Button\(action: actions\.more\))/g;

function single(text, rule) {
  const matches = [...text.matchAll(rule)];
  assert.equal(matches.length, 1, 'The action row changed at ' + rule);
  return matches[0];
}
export const ids = ['help-start-button', 'help-write-button', 'help-more-button'];

export function offerPlan(text) {
  const plan = {};
  for (const [key, re] of Object.entries(fields)) {
    const parts = [...text.matchAll(re)];
    assert.equal(parts.length, 1, 'The offer source has changed at ' + key);
    const value = Number(parts[0][2]);
    if (key === 'inset') assert.equal(Number(parts[0][4]), value, 'Uneven insets');
    assert(domain[key].includes(value), 'Unexpected ' + key);
    plan[key] = value;
  }
  const spacing = Number(single(text, stack)[2]);
  const minimum = Number(single(text, spacer)[2]);
  const padded = Boolean(single(text, trailing)[2]);
  plan.gap = spacing * 2 + minimum;
  assert(gaps.includes(plan.gap));
  if (plan.gap === 8) assert(spacing === 4 && !padded);
  else assert(spacing === 0 && padded);
  return plan;
}
export function offerStyle(text, plan) {
  offerPlan(text);
  for (const [key, re] of Object.entries(fields)) {
    const n = plan[key];
    assert(domain[key].includes(n), 'Invalid ' + key);
    text = text.replace(
      re,
      (_full, a, _value, c, _right, e) => a + n + c + (key === 'inset' ? n + e : ''),
    );
  }
  assert(gaps.includes(plan.gap));
  const automatic = plan.gap === 8;
  text = text
    .replace(stack, (_, a, n, b) => a + (automatic ? 4 : 0) + b)
    .replace(spacer, (_, a, n, b) => a + (automatic ? 0 : plan.gap) + b)
    .replace(
      trailing,
      (_, a, old, b) => a + (automatic ? '' : '\n                .padding(.trailing, 4)') + b,
    );
  assert.deepEqual(offerPlan(text), plan);
  return text;
}

// Model the width cost before spending time compiling. The rendered controls
// still have to meet every rule. Actual widths can depend on the selected text.
export function offers(initial) {
  const width = (p) => 2 * p.inset + p.note + p.more + p.gap;
  const rank = (p) => Math.min(p.note / initial.note, p.more / initial.more);
  const options = [];
  for (const note of domain.note)
    for (const more of domain.more)
      for (const inset of domain.inset) {
        if (note <= initial.note || more <= initial.more) continue;
        for (const gap of gaps) options.push({ inset, note, more, gap });
      }
  const growth = (p) => Math.max(0, width(p) - width(initial));
  return options.sort((a, b) => growth(a) - growth(b) || rank(b) - rank(a) || width(a) - width(b));
}

export function offerMetrics(controls, prior) {
  const frame = (key) => {
    const node = controls[key];
    assert(node?.frame, key + ' is missing');
    const { x, y, width, height } = node.frame;
    assert(
      [x, y, width, height].every(Number.isFinite) && width > 0 && height > 0,
      key + ' has no frame',
    );
    return { x, y, width, height };
  };
  const inside = (outer, inner, pad) =>
    inner.x >= outer.x + pad &&
    inner.y >= outer.y + pad &&
    inner.x + inner.width + pad <= outer.x + outer.width &&
    inner.y + inner.height + pad <= outer.y + outer.height;
  const card = frame('help-card');
  const surface = frame('reader-surface');
  const issues = [];
  if (!inside(surface, card, -1)) issues.push('offer outside reading surface');
  const buttons = ids.map((key, i) => {
    const box = frame(key);
    if (!controls[key].enabled || !controls[key].label) issues.push('unavailable ' + key);
    if (!inside(card, box, 4.5)) issues.push('clipped or crowded ' + key);
    if (Math.min(box.width, box.height) < 32) issues.push('target size ' + key);
    const label = controls[key].label;
    if (prior) {
      const old = prior.buttons[i];
      if (old.label !== label) issues.push('changed action ' + key);
      if (old.width > box.width || old.height > box.height) issues.push('smaller button ' + key);
    }
    return { ...box, label };
  });
  for (let i = 1; i < buttons.length; i++) {
    const a = buttons[i - 1],
      b = buttons[i];
    if (b.x - a.x - a.width < 3.5) issues.push('missing space');
    if (Math.abs(b.y - a.y) > 1) issues.push('misalignment');
  }
  const area = card.width * card.height;
  const gain = prior ? Math.min(...[1, 2].map((i) => buttons[i].width / prior.buttons[i].width)) - 1 : 0;
  // Even two extra points can push an offer out of the book's margin.
  if (prior && (card.width > prior.card.width || card.height > prior.card.height))
    issues.push('larger footprint');
  return { buttons, card, area, gain, issues };
}
export function offerScore(rows, count) {
  if (
    !count ||
    rows.length !== count ||
    rows.some((r) => !r.persisted || !r.unchanged || r.error || r.views?.length !== 2)
  )
    return { eligible: false, reason: 'incomplete interaction' };
  const views = rows.flatMap((r) => r.views);
  const issues = [...new Set(views.flatMap((v) => v.issues))];
  if (issues.length) return { eligible: false, reason: issues.join(', ') };
  const gain = Math.min(...views.map((v) => v.gain));
  if (!Number.isFinite(gain) || gain < 0.04)
    return { eligible: false, reason: 'less than four percent on both targets' };
  return { eligible: true, gain, meanArea: views.reduce((total, v) => total + v.area, 0) / views.length };
}
