import assert from 'node:assert/strict';
import { test } from 'node:test';
import { checks, summarize, decision } from '../src/score.mjs';
import { readStyle, applyStyle, generator } from '../src/propose.mjs';

const scene = {
  id: 'webkit-3',
  ok: true,
  visibleSelection: true,
  visible: 1,
  area: 0.08,
  overlap: 0,
  primary: 'Explain',
  note: 'Note',
  location: 'mdloc(a=1)',
  contrast: 5.1,
  iconContrast: 3.2,
  wrapped: false,
  preview: 20,
  previewWidth: 308,
  previewShortened: true,
  sourceWidth: 308,
  sourceShortened: false,
  lostSource: false,
  reachable: true,
  smallest: 44,
  displacement: 0,
  clicks: 2,
  scrolls: 0,
};

test('preserves the source, legibility, position and cost of a successful action', () => {
  assert.deepEqual(checks(scene, scene), []);
  for (const change of [
    { ok: false },
    { visibleSelection: false },
    { visible: 0.96 },
    { overlap: 0.07 },
    { primary: 'Changed' },
    { note: null },
    { location: 'wrong page' },
    { contrast: 4.1 },
    { iconContrast: 2.9 },
    { wrapped: true },
    { preview: 14 },
    { previewWidth: 278 },
    { previewShortened: undefined },
    { sourceShortened: true },
    { primary: '' },
    { lostSource: true },
    { reachable: false },
    { smallest: 43 },
    { displacement: 18 },
    { clicks: 3 },
    { scrolls: 1 },
    { location: null },
    { displacement: undefined },
    { area: Number.NaN },
    { area: 0.16 },
  ]) {
    assert(checks({ ...scene, ...change }, scene).length, JSON.stringify(change));
  }
  assert.throws(() => checks({ ...scene, id: 'other' }, scene), /Mismatched/);
  assert.throws(() => summarize([], []), /Empty/);
});
test('a smaller menu cannot win by hiding more of an earlier note or its source', () => {
  const truncated = { ...scene, sourceShortened: true };
  const contender = { ...truncated, area: 0.07, sourceWidth: 280, previewWidth: 280 };
  assert.deepEqual(checks(contender, truncated), [
    'less room for clipped text',
    'less room for attribution',
  ]);
  assert.deepEqual(
    checks({ ...contender, sourceShortened: false, previewShortened: false }, truncated),
    [],
  );
});
test('the next batch can use a previous winner and roll it back byte for byte', () => {
  const sample = [
    '.bub{position:absolute;width:max-content;max-width:min(350px,calc(100% - 16px));padding:6px;animation:rise .2s ease}',
    '.bub .primary{padding-inline:12px}',
    '.bub [data-act=write]{min-width:44px;justify-content:center;padding-inline:8px;color:var(--ink)}',
  ].join('\n');
  const original = readStyle(sample);
  const propose = generator(715298, original);
  let css = sample;
  for (let i = 0; i < 96; i++) {
    const plan = propose(readStyle(css));
    assert.notDeepEqual(plan, original);
    css = applyStyle(css, plan);
    assert.deepEqual(readStyle(css), plan);
  }
  assert.equal(applyStyle(css, original), sample);
  assert.throws(() => readStyle(sample + '\n' + sample), /Style seam moved/);
});
test('a candidate has to earn its improvement a second time', () => {
  const old = summarize([scene]);
  const better = summarize([{ ...scene, area: 0.073 }]);
  const broken = summarize([{ ...scene, area: 0.04, ok: false }]);
  assert.equal(decision(old, better, old, better).keep, true);
  assert.equal(decision(old, better, old, old).keep, false);
  assert.equal(decision(old, better, old, broken).keep, false);
  assert.equal(decision(old, better, old, null).keep, false);
  assert.equal(decision(old, old, old, better).keep, false);
});
test('bounded proposals are deterministic, distinct and stop on style drift', () => {
  const f = generator(42),
    g = generator(42);
  const samples = Array.from({ length: 96 }, () => f());
  assert.deepEqual(
    samples,
    Array.from({ length: 96 }, () => g()),
  );
  assert.equal(new Set(samples.map((s) => JSON.stringify(s))).size, 96);
  assert.throws(() => applyStyle('unrelated styles', samples[0]), /Style seam moved/);
  assert.throws(() => applyStyle('styles', { ...samples[0], row: 12 }), /Invalid row/);
});
