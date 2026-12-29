import test from 'node:test';
import assert from 'node:assert/strict';
import { retained, search } from '../src/rounds.mjs';

test('a win becomes the next reference and a tie stops the search', () => {
  const sequence = [];
  let reference = 'original';
  search(
    7,
    4,
    (round, trials) => {
      sequence.push([round, trials, reference]);
      return round === 1 ? 'candidate-1' : null;
    },
    (_, key) => {
      reference = key;
    },
  );
  assert.deepEqual(sequence, [
    [1, 4, 'original'],
    [2, 4, 'candidate-1'],
  ]);
});

test('a gain in the final round requires a fresh check of the actual files', () => {
  const seen = [];
  search(
    2,
    3,
    (_, count) => {
      seen.push(count);
      return count ? 'candidate-2' : null;
    },
    () => {},
  );
  assert.deepEqual(seen, [3, 3, 0]);
  assert.throws(() =>
    search(
      1,
      2,
      () => 'candidate-1',
      () => {},
    ),
  );
});

test('the Mac search only accepts a complete, matching and confirmed run', () => {
  const result = {
    revision: 'abc',
    finished: 'done',
    trials: 2,
    reference: { cases: 6, completed: 6 },
    winner: 'candidate-1',
    candidates: [{ name: 'candidate-1', screen: { eligible: true }, audit: { eligible: true } }],
  };
  const choose = (change) => retained('mac', 'abc', 2, { ...result, ...change });
  assert.equal(choose({}), 'candidate-1');
  assert.equal(choose({ winner: 'incumbent' }), null);
  for (const change of [
    { finished: null },
    { smoke: true },
    { revision: 'def' },
    { trials: 1 },
    { reference: { cases: 6, completed: 5 } },
    { candidates: [] },
    { candidates: [{ name: 'candidate-1', screen: { eligible: true } }] },
  ]) {
    assert.throws(() => choose(change));
  }
});

test('the mobile search requires both engines, all cases and a positive decision', () => {
  const config = { finished: 'done', head: '123', trials: 3, engines: ['webkit', 'chromium'] };
  const summary = (n) => ({ cases: n, completed: n, failed: 0 });
  const selection = {
    winner: 'candidate-02',
    eligible: true,
    attempts: 3,
    proposals: [{ key: 'candidate-02', keep: true }],
  };
  const result = {
    selection,
    current: summary(80),
    'candidate-02': summary(24),
    'audit-candidate-02': summary(56),
  };
  const choose = (scores = {}, meta = {}) =>
    retained('viewer', '123', 3, { ...result, ...scores }, { ...config, ...meta });
  assert.equal(choose(), 'candidate-02');
  assert.equal(choose({ selection: { ...selection, winner: 'incumbent' } }), null);
  assert.throws(() => choose({}, { engines: ['webkit'] }));
  assert.throws(() => choose({}, { head: '456' }));
  assert.throws(() => choose({ 'candidate-02': summary(23) }));
  assert.throws(() => choose({ 'audit-candidate-02': { ...summary(56), failed: 1 } }));
  assert.throws(() => choose({ selection: { ...selection, proposals: [] } }));
  assert.throws(() =>
    choose({ selection: { ...selection, winner: 'incumbent' }, current: summary(79) }),
  );
});
