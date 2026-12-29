import assert from 'node:assert/strict';

export function checks(row, incumbent) {
  const issues = [];
  const required = [
    'area',
    'visible',
    'overlap',
    'smallest',
    'contrast',
    'iconContrast',
    'clicks',
    'scrolls',
    'preview',
    'previewWidth',
    'sourceWidth',
    'displacement',
  ];
  if (
    row.ok &&
    (required.some((k) => !Number.isFinite(row[k])) ||
      ['wrapped', 'lostSource', 'previewShortened', 'sourceShortened'].some(
        (k) => typeof row[k] !== 'boolean',
      ) ||
      !row.primary?.trim() ||
      row.area <= 0 ||
      row.area > 1 ||
      row.location == null)
  )
    issues.push('missing measurement');
  // One failed action must not disappear into a mean over many screen sizes.
  if (!row.ok) issues.push('action');
  if (!row.visibleSelection) issues.push('selection offscreen');
  if (!row.reachable || row.visible < 0.999) issues.push('edge or target');
  if (row.overlap > 0.005) issues.push('passage covered');
  if (row.smallest < 43.95) issues.push('target below 44');
  if (row.wrapped) issues.push('wrapped controls');
  if (row.lostSource) issues.push('missing related note');
  if (row.contrast < 4.49 || row.iconContrast < 3) issues.push('contrast');
  if (row.displacement > 2) issues.push('reading position');
  if (incumbent) {
    assert.equal(incumbent.id, row.id, 'Mismatched scenes');
    if (row.primary !== incumbent.primary || row.note !== incumbent.note)
      issues.push('renamed or missing action');
    if (row.clicks > incumbent.clicks) issues.push('extra tap');
    if (row.scrolls > incumbent.scrolls) issues.push('extra scroll');
    if (row.preview + 0.01 < incumbent.preview) issues.push('shorter preview');
    if (
      row.previewShortened &&
      (!incumbent.previewShortened || row.previewWidth + 0.25 < incumbent.previewWidth)
    )
      issues.push('less room for clipped text');
    if (
      row.sourceShortened &&
      (!incumbent.sourceShortened || row.sourceWidth + 0.25 < incumbent.sourceWidth)
    )
      issues.push('less room for attribution');
    if (row.area > incumbent.area + 0.01) issues.push('larger footprint');
    if (incumbent.location != null && row.location !== incumbent.location)
      issues.push('different location');
  }
  return issues;
}

export function summarize(rows, controls) {
  assert(rows.length > 0, 'Empty sample');
  if (controls) assert.equal(rows.length, controls.length);
  const issues = {};
  let failed = 0;
  let taps = 0;
  let area = 0;
  let completed = 0;
  let pass = 0;
  for (let i = 0; i < rows.length; i++) {
    const r = rows[i];
    const failures = checks(r, controls?.[i]);
    for (const key of failures) (issues[key] ??= []).push(r.id);
    if (failures.length) failed++;
    else pass++;
    if (r.ok) {
      taps += r.clicks;
      completed++;
    }
    area += r.area ?? 1;
  }
  return {
    cases: rows.length,
    completed,
    pass,
    failed,
    issues,
    meanTaps: completed === 0 ? null : taps / completed,
    meanArea: area / rows.length,
  };
}

// Keep the incumbent on a tie. A smaller footprint must repeat on unseen scenes.
// A quarter of a percentage point is a practical threshold, not a significance test.
export function decision(incumbent, candidate, confirmation, challenger) {
  for (const [a, b] of [
    [incumbent, candidate],
    [confirmation, challenger],
  ]) {
    if (!a || !b || a.cases !== b.cases || !b.cases) return { keep: false, reason: 'incomplete' };
    if (
      b.failed !== 0 ||
      b.completed !== b.cases ||
      !Number.isFinite(a.meanArea) ||
      !Number.isFinite(b.meanArea)
    )
      return { keep: false, reason: 'failed guardrail' };
    if (a.failed === 0 && a.meanArea - b.meanArea < 0.0025 - 1e-9)
      return { keep: false, reason: 'no repeatable gain' };
  }
  return { keep: true, reason: 'passed both sets' };
}
