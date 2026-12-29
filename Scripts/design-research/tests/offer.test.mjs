import { test } from 'node:test';
import assert from 'node:assert/strict';
import { ids, offers, offerStyle, offerPlan, offerMetrics, offerScore } from '../src/offer.mjs';

const swift = [
  '? EdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)',
  'HStack(spacing: 4) {',
  '                Button { model.start() } label:',
  '.accessibilityIdentifier(AccessibilityID.helpStartButton)',
  '                Spacer(minLength: 0)',
  'Text("Note").frame(minWidth: 42, minHeight: 32)',
  '.accessibilityIdentifier(AccessibilityID.helpWriteButton)',
  '                Button(action: actions.more)',
  'Image(systemName: "ellipsis").font(.system(size: 14, weight: .medium)).frame(width: 32, height: 32)',
].join('\n');

test('Mac trials preserve the type, spacing rules and meaning of each control', () => {
  const initial = offerPlan(swift);
  assert.equal(offerStyle(swift, initial), swift);
  const plans = offers(initial);
  assert(plans.length >= 24);
  assert.equal(new Set(plans.map((x) => JSON.stringify(x))).size, plans.length);
  for (const plan of plans) {
    const trial = offerStyle(swift, plan);
    assert.deepEqual(offerPlan(trial), plan);
    assert.equal(offerStyle(trial, initial), swift);
  }
  assert.throws(() => offerPlan(swift.replace('"Note"', '"Edit"')));
  assert.throws(() => offerStyle(swift, { inset: 1, note: 8, more: 20 }));
  assert.throws(() => offerPlan(swift + '\n' + swift));
  assert.throws(() => offerPlan(swift.replace('spacing: 4', 'spacing: 3')));
  assert.throws(() => offerStyle(swift, { ...initial, gap: 3 }));
  assert.throws(() => offerPlan(swift.replace('helpStartButton', 'unknown')));
});

test('spends the extra spacer width before growing the menu', () => {
  const current = { inset: 5, note: 44, more: 34, gap: 8 };
  const next = offers(current)[0];
  assert.deepEqual(next, { inset: 5, note: 46, more: 36, gap: 4 });
  const updated = offerStyle(swift, next);
  assert.equal(offerStyle(updated, next), updated);
  assert.equal(offerStyle(offerStyle(updated, offers(next)[0]), next), updated);
  assert.throws(() => offerPlan(updated.replace('.padding(.trailing, 4)', '.padding(.trailing, 3)')));
});

const button = (x, width, label) => ({ frame: { x, y: 16, width, height: 32 }, label, enabled: true });
const controls = (candidate = false) => ({
  'reader-surface': { frame: { x: 0, y: 0, width: 800, height: 500 } },
  'help-card': { frame: { x: 40, y: 10, width: 235, height: 45 } },
  [ids[0]]: button(45, 135, 'Say it plainly'),
  [ids[1]]: button(candidate ? 184 : 188, candidate ? 46 : 44, 'Write a note'),
  [ids[2]]: button(candidate ? 234 : 236, candidate ? 36 : 34, 'More'),
});
const base = offerMetrics(controls());
const row = (next) => ({ persisted: true, unchanged: true, views: [next, next] });

test('both targets improve without sacrificing the primary action or another workflow', () => {
  const improved = offerMetrics(controls(true), base);
  assert(offerScore([row(improved)], 1).eligible);
  for (const trial of [
    { ...row(improved), persisted: false },
    { ...row(improved), unchanged: false },
    { ...row(improved), views: [improved] },
    { ...row(improved), error: 'lost draft' },
    row(base),
  ])
    assert(!offerScore([trial], 1).eligible);
  assert(!offerScore([row(improved)], 2).eligible);
  assert(!offerScore([], 0).eligible);
});

test('a single bad frame, label, or disabled action vetoes a layout', () => {
  for (const mutate of [
    (x) => x[ids[0]].frame.width--,
    (x) => (x[ids[1]].frame.height = 30),
    (x) => (x[ids[1]].label = 'Edit'),
    (x) => (x[ids[2]].enabled = false),
    (x) => (x[ids[1]].frame.x += 1),
    (x) => (x[ids[1]].frame.y += 2),
    (x) => (x['help-card'].frame.width += 2),
    (x) => (x['reader-surface'].frame.width = 100),
  ]) {
    const sample = controls(true);
    mutate(sample);
    const metric = offerMetrics(sample, base);
    assert(metric.issues.length);
    assert(!offerScore([row(metric)], 1).eligible);
  }
  assert.throws(() => offerMetrics({}));
});
