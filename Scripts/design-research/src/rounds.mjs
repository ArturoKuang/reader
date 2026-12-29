import assert from 'node:assert/strict';

// An interrupted run may have a patch, partial scores or an apparent winner.
// Require the runner's final decision for the precise commit we gave it.
export function retained(target, revision, attempts, result, config = result) {
  assert(config.finished && !config.smoke && config.trials === attempts, 'Incomplete experiment');
  if (target === 'mac') {
    assert.equal(result.revision, revision);
    assert.deepEqual(result.reference, { cases: 6, completed: 6 });
    if (result.winner === 'incumbent') return null;
    const row = result.candidates.find((c) => c.name === result.winner);
    assert(attempts && row?.screen.eligible && row.audit?.eligible, 'Unconfirmed Mac proposal');
    return row.name;
  }
  assert.equal(target, 'viewer');
  assert.equal(config.head, revision);
  assert.deepEqual(config.engines.toSorted(), ['chromium', 'webkit']);
  const { selection } = result;
  assert(selection?.eligible && selection.attempts === attempts);
  const passed = (row, count) =>
    row?.cases === count && row.completed === count && row.failed === 0;
  if (selection.winner === 'incumbent') {
    assert(passed(result.current, 80), 'Incomplete viewer reference');
    return null;
  }
  const key = selection.winner;
  assert(attempts && selection.proposals.some((p) => p.key === key && p.keep));
  assert(
    passed(result[key], 24) && passed(result['audit-' + key], 56),
    'Unconfirmed viewer proposal',
  );
  return key;
}

// Each round remeasures the last winner. If we hit the limit after a gain,
// run one last measurement without proposals on the committed files.
export function search(rounds, trials, measure, promote) {
  for (let round = 1; round <= rounds; round++) {
    const key = measure(round, trials);
    if (!key) return;
    promote(round, key);
  }
  assert.equal(measure(rounds + 1, 0), null);
}
