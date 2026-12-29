#!/usr/bin/env node
import { execFileSync } from 'node:child_process';
import { buildViewer, keepPatch } from './src/patch.mjs';
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { parseArgs } from 'node:util';
import assert from 'node:assert/strict';
import { checks, summarize, decision } from './src/score.mjs';
import { readStyle, applyStyle, generator } from './src/propose.mjs';

const { values: cli } = parseArgs({
  options: {
    repo: { type: 'string' },
    base: { type: 'string' },
    trials: { type: 'string', default: '0' },
    seed: { type: 'string', default: '715298' },
    out: { type: 'string' },
    engines: { type: 'string', default: 'chromium,webkit' },
    smoke: { type: 'boolean' },
    help: { type: 'boolean' },
  },
});
if (cli.help) {
  console.log(
    'node compare.mjs --repo PATH [--base COMMIT] [--trials 0..96] [--out NEW_FOLDER] [--seed NUMBER] [--engines chromium,webkit] [--smoke]',
  );
  process.exit(0);
}
process.env.READER_REPO = execFileSync('git', ['rev-parse', '--show-toplevel'], {
  cwd: path.resolve(cli.repo ?? '.'),
  encoding: 'utf8',
}).trim();
const trials = Number(cli.trials),
  seed = Number(cli.seed);
assert(Number.isInteger(trials) && trials >= 0 && trials <= 96, 'Use a finite batch of 0–96 proposals');
assert(Number.isSafeInteger(seed) && seed >= 0);
const engines = [...new Set(cli.engines.split(','))];
assert(engines.length && engines.every((x) => ['webkit', 'chromium'].includes(x)));
const { root, code, launch, open, inspect, exercise, visual } = await import('./src/viewer.mjs');
const { train, audit } = await import('./src/deck.mjs');
const trialSet = cli.smoke ? [train[0], train[2], train[3]] : train;
const checkSet = cli.smoke ? [audit[0], audit[12], audit[20]] : audit;
const started = new Date().toISOString();
const out = path.resolve(cli.out ?? path.join('runs', started.replace(/[:.]/g, '-')));
const write = (name, value) =>
  fs.writeFileSync(path.join(out, name + '.json'), JSON.stringify(value, null, 2) + '\n');
const git = (...args) =>
  execFileSync('git', ['-C', root, ...args], { encoding: 'utf8', maxBuffer: 8_000_000 });
const base = cli.base
  ? git('rev-parse', '--verify', '--end-of-options', cli.base + '^{commit}').trim()
  : null;
const hash = (s) => createHash('sha256').update(s).digest('hex');
const browserSet = {};
const originals = [
  'reader/viewerHtml.ts',
  'reader/markdownViewerHtml.ts',
  'reader/bridge.ts',
  'reader/help.ts',
  'reader/helpViewer.generated.ts',
];
const sheet = 'viewer/styles.ts';
const file = 'apps/mobile/src/' + sheet;
const source = () => fs.readFileSync(path.join(root, file), 'utf8');
const css = source();
const initial = trials ? readStyle(css) : null;
execFileSync(process.execPath, ['scripts/build-viewer.mjs', '--check'], {
  cwd: path.join(root, 'apps/mobile'),
});
const versions = {};
const metadata = {
  started,
  head: git('rev-parse', 'HEAD').trim(),
  base,
  versions,
  seed,
  trials,
  initial,
  engines,
  smoke: !!cli.smoke,
  styles: hash(css),
  bundles: {},
};
fs.mkdirSync(path.dirname(out), { recursive: true });
fs.mkdirSync(out);
write('scenes', { train: trialSet, audit: checkSet });
write('config', metadata);
const output = {};
let winner = null;

async function runScene(engine, pkg, spec, name, record) {
  const row = { id: engine + '-' + spec.i, format: spec.format, task: spec.task, ok: false };
  const browser = browserSet[engine];
  let page;
  try {
    page = await open(browser, pkg, spec);
    const { p, selected } = page;
    const obs = await p.evaluate(inspect);
    const view = await p.evaluate(visual);
    Object.assign(row, {
      visibleSelection: obs.selected > 0,
      visible: obs.visible,
      area: obs.area,
      overlap: obs.covered,
      primary: view.primary,
      note: view.noteText ?? null,
      location: selected.cfi ?? selected.page,
      contrast: view.contrast,
      iconContrast: view.icon,
      wrapped: view.wrap,
      preview: view.preview,
      previewWidth: view.previewWidth,
      previewShortened: view.previewShortened,
      sourceWidth: view.sourceWidth,
      sourceShortened: view.sourceShortened,
      lostSource:
        !!spec.earlier && (!view.metadata || !view.preview || view.sourceCut || !view.previewWhole),
      reachable: obs.buttons.length > 0 && obs.buttons.every((b) => b.reachable && !b.overflow),
      smallest: Math.min(...obs.buttons.map((b) => Math.min(b.width, b.height))),
    });
    if (record)
      await p.screenshot({ path: path.join(out, name + '-' + row.id + '.png'), animations: 'disabled' });
    const a = await exercise(p, spec.task);
    assert.deepEqual(page.errors, []);
    // For paged documents the select-quote command first navigates to its
    // destination. Measure from there. For Markdown also check the opening.
    const y = obs.before?.pageY ?? obs.pageY;
    const x = obs.before?.x ?? obs.pageX;
    row.displacement = Math.max(
      Math.abs(obs.pageY - y),
      Math.abs(obs.pageX - x),
      Math.abs(a.pageY - y),
      Math.abs(a.pageX - x),
    );
    row.clicks = a.clicks;
    row.scrolls = a.targets.filter((t) => !t.safe).length;
    row.ok = true;
  } catch (err) {
    row.error = String(err.message).slice(0, 250);
    await page?.p
      .screenshot({ path: path.join(out, name + '-' + row.id + '-issue.png'), timeout: 1500 })
      .catch(() => {});
  } finally {
    if (page) await page.context.close().catch(() => {});
  }
  return row;
}

function fingerprints(pkg) {
  return Object.fromEntries(['md', 'pdf', 'epub', 'host', 'article'].map((k) => [k, hash(pkg[k])]));
}

async function sample(name, pkg, deck, controls, record = false) {
  const rows = [];
  metadata.bundles[name] = fingerprints(pkg);
  for (const engine of engines)
    for (const spec of deck) {
      assert(browserSet[engine].isConnected(), engine + ' stopped');
      const row = await runScene(engine, pkg, spec, name, record);
      const faults = checks(row, controls?.[rows.length]);
      rows.push(row);
      fs.appendFileSync(path.join(out, 'cases.jsonl'), JSON.stringify({ name, ...row, faults }) + '\n');
    }
  const summary = summarize(rows, controls);
  output[name] = summary;
  write('results', output);
  console.log(
    name,
    summary.completed + '/' + summary.cases,
    'actions',
    summary.failed,
    'scenes with issues, mean area',
    (100 * summary.meanArea).toFixed(2) + '%',
  );
  return { rows, summary };
}

const propose = generator(seed, initial);
try {
  for (const engine of engines) {
    browserSet[engine] = await launch(engine);
    versions[engine] = browserSet[engine].version();
  }
  write('config', metadata);
  const current = await code();
  const previous = base
    ? await code(
        Object.fromEntries(originals.map((f) => [f, git('show', base + ':apps/mobile/src/' + f)])),
      )
    : null;
  const training = await sample('incumbent', current, trialSet, null, true);
  const ranking = [];
  for (let i = 1; i <= trials; i++) {
    const plan = propose(ranking[0]?.plan ?? initial);
    const key = 'candidate-' + String(i).padStart(2, '0');
    const app = await code({ [sheet]: applyStyle(css, plan) });
    const trial = await sample(key, app, trialSet, training.rows);
    const result = { key, plan, summary: trial.summary };
    fs.appendFileSync(path.join(out, 'proposals.jsonl'), JSON.stringify(result) + '\n');
    if (!result.summary.failed) ranking.push(result);
    ranking.sort((a, b) => a.summary.meanArea - b.summary.meanArea);
  }

  const final = await sample('confirmation', current, checkSet, null, true);
  output.current = summarize([...training.rows, ...final.rows]);
  if (previous) {
    const reference = await sample('baseline', previous, [...trialSet, ...checkSet], null, true);
    const byID = new Map(reference.rows.map((r) => [r.id, r]));
    const comparison = [...training.rows, ...final.rows].map((next) => {
      const prior = byID.get(next.id);
      return {
        id: next.id,
        format: next.format,
        task: next.task,
        previous: prior.ok,
        current: next.ok,
        previousIssues: checks(prior),
        currentIssues: checks(next),
        tapDelta: next.ok && prior.ok ? next.clicks - prior.clicks : null,
        sameLocation: next.ok && prior.ok ? prior.location === next.location : null,
      };
    });
    write('pairs', comparison);
  }
  const proposals = [];
  for (const candidate of ranking.slice(0, 3)) {
    const next = applyStyle(css, candidate.plan);
    const auditResult = await sample(
      'audit-' + candidate.key,
      await code({ [sheet]: next }),
      checkSet,
      final.rows,
      true,
    );
    const result = decision(training.summary, candidate.summary, final.summary, auditResult.summary);
    proposals.push({ key: candidate.key, ...result });
    if (result.keep && !winner && !cli.smoke && engines.length === 2) winner = candidate;
  }
  assert.equal(hash(source()), metadata.styles, 'Styles changed during the run');
  assert.deepEqual(
    fingerprints(await code()),
    fingerprints(current),
    'Viewer inputs changed during the run',
  );
  if (winner) {
    const styles = applyStyle(css, winner.plan);
    const generated = buildViewer(root, styles);
    const shipped = await code({ 'reader/helpViewer.generated.ts': generated });
    const tested = metadata.bundles['audit-' + winner.key];
    assert.deepEqual(
      tested,
      metadata.bundles[winner.key],
      'Screen and confirmation used different builds',
    );
    assert.deepEqual(fingerprints(shipped), tested, 'Generated build differs from the tested one');
    keepPatch(root, file, out, styles, { 'apps/mobile/src/reader/helpViewer.generated.ts': generated });
  }
  output.selection = {
    eligible: !cli.smoke && engines.length === 2,
    proposals,
    winner: winner?.key ?? 'incumbent',
    attempts: trials,
  };
  metadata.finished = new Date().toISOString();
  console.log('Retained', output.selection.winner, 'in', out);
  if (output.current.failed && !winner) process.exitCode = 1;
} finally {
  for (const browser of Object.values(browserSet)) await browser.close().catch(() => {});
  write('config', metadata);
  write('results', output);
}
