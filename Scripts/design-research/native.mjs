#!/usr/bin/env node
import fs from 'node:fs';
import { execFileSync } from 'node:child_process';
import path from 'node:path';
import assert from 'node:assert/strict';
import { parseArgs } from 'node:util';
import { ids, offerPlan, offerStyle, offers, offerMetrics, offerScore } from './src/offer.mjs';
import { keepPatch } from './src/patch.mjs';

const { values: cli } = parseArgs({
  options: {
    repo: { type: 'string' },
    out: { type: 'string' },
    trials: { type: 'string', default: '0' },
    smoke: { type: 'boolean' },
    help: { type: 'boolean' },
  },
});
if (cli.help) {
  console.log('node native.mjs [--repo PATH] [--trials 0..24] [--out NEW_FOLDER] [--smoke]');
  process.exit(0);
}
assert.equal(process.platform, 'darwin', 'This test requires macOS');
const trials = Number(cli.trials);
assert(Number.isInteger(trials) && trials >= 0 && trials <= 24, 'Choose 0 to 24 trials');
const git = (cwd, ...args) =>
  execFileSync('git', args, { cwd, encoding: 'utf8', timeout: 120000 }).trim();
const repo = git(path.resolve(cli.repo ?? '.'), 'rev-parse', '--show-toplevel');
const revision = git(repo, 'rev-parse', '--verify', 'HEAD');
const file = 'App/Reader/HelpCardView.swift',
  driver = '.claude/skills/verify/scripts/reader-verify';
const started = new Date().toISOString();
const out = path.resolve(cli.out ?? path.join('runs', 'mac-' + started.replace(/[:.]/g, '-')));
const clone = path.join(out, 'lab');
const report = (name, data) =>
  fs.writeFileSync(path.join(out, name + '.json'), JSON.stringify(data, null, 2) + '\n');
const result = { revision, started, trials, smoke: !!cli.smoke, candidates: [], winner: null };
fs.mkdirSync(path.dirname(out), { recursive: true });
fs.mkdirSync(out);
report('results', result);
console.log('Testing committed revision', revision);
git(repo, 'clone', '--quiet', '--local', '--no-hardlinks', '--no-checkout', '--no-tags', repo, clone);
git(clone, 'remote', 'set-url', '--push', 'origin', 'file:///dev/null');
git(clone, 'checkout', '--quiet', '--detach', revision);
const swift = path.join(clone, file);
const original = fs.readFileSync(swift, 'utf8');
const plan = offerPlan(original);
result.initial = plan;
const current = path.join(clone, '.verify-evidence/current-run');
const env = { ...process.env };
delete env.RUN_ID;
for (const key of Object.keys(env)) if (/^READER_(TEST|QA)_/.test(key)) delete env[key];
const sample = 'apps/mobile/assets/samples/gravity.md';
const scenes = [
  ['phrase', sample, 'With each throw it lands a little farther away.'],
  ['pdf', 'pdf-text-10p', 'brown fox'],
  ['epub', 'epub-v3-nav', 'tidal observatory'],
  ['journal', 'markdown-journal', 'drift velocity'],
  ['sentence', sample, 'The Moon is falling too. It just keeps missing the Earth.'],
  [
    'argument',
    'docs/tutor-design/PRODUCTION.md',
    'A second tap may interrupt a transition. Prevent hidden controls from remaining interactive. Never animate font size or scale the book. Do not update storage or history for intermediate animation frames.',
  ],
];
const train = cli.smoke ? scenes.slice(0, 1) : scenes.slice(0, 2);
const audit = cli.smoke ? scenes.slice(2, 3) : scenes.slice(2);
const commands = path.join(out, 'commands.log');
function run(...args) {
  fs.appendFileSync(commands, JSON.stringify(args) + '\n');
  try {
    const output = execFileSync(path.join(clone, driver), args, {
      cwd: clone,
      env,
      encoding: 'utf8',
      timeout: args[0] === 'build' ? 900000 : 75000,
      maxBuffer: 16_000_000,
      stdio: ['ignore', 'pipe', 'pipe'],
    }).trim();
    if (args[0] !== 'tree') fs.appendFileSync(commands, output + '\n');
    return output;
  } catch (e) {
    fs.appendFileSync(commands, String(e.stdout) + '\n' + String(e.stderr) + '\n');
    throw Error(args[0] + ' failed. See commands.log');
  }
}
function controls() {
  const seen = {};
  function walk(node) {
    if (node.identifier) seen[node.identifier] = node;
    for (const sub of node.children ?? []) walk(sub);
  }
  for (const window of JSON.parse(run('tree')).windows) walk(window.root);
  return seen;
}
function build(choice) {
  if (fs.existsSync(current)) throw Error('An isolated test host is already open');
  fs.writeFileSync(swift, offerStyle(original, choice));
  run('build');
}
function measure(target, scene, prior) {
  const [key, book, quote] = scene;
  const row = { key, views: [], persisted: false, unchanged: false };
  assert(!fs.existsSync(current), 'A prior host is still running');
  const wait = () => run('wait-settled');
  const save = () => {
    run('key', 's', 'command');
    wait();
  };
  try {
    run('launch', '--book', book);
    assert.match(run('doctor'), /DOCTOR PASS/);
    const id = fs.readFileSync(current, 'utf8').trim();
    assert(/^[\w-]+$/.test(id));
    const evidence = path.join(clone, '.verify-evidence', id);
    row.run = id;
    for (const theme of ['light', 'dark']) {
      run('appearance', theme);
      run('select-quote', quote);
      wait();
      const metric = offerMetrics(controls(), prior?.views[row.views.length]);
      row.views.push({ theme, ...metric });
      const name = key + '-' + theme;
      const image = path.resolve(clone, run('snapshot', name).split('\n')[0]);
      assert(image.startsWith(evidence + path.sep));
      fs.copyFileSync(image, path.join(target, name + '.png'));
      if (theme === 'light') run('key', 'escape');
    }
    run('click', '--id', ids[1]);
    wait();
    assert(controls()['help-keep-button'], 'The writing surface did not open');
    const thought = 'The next line is evidence for that observation.';
    run('text', thought);
    wait();
    run('press', 'help-keep-button');
    wait();
    save();
    run('sidecar', 'note');
    const saved = fs.readFileSync(path.join(evidence, 'sidecar-note/notes.md'), 'utf8');
    assert(saved.includes(thought) && saved.includes(quote), 'Missing body or source in the saved note');
    run('select-quote', quote);
    wait();
    run('menu', 'Tools', 'Highlight Yellow');
    save();
    run('sidecar', 'color');
    const highlights = fs.readFileSync(path.join(evidence, 'sidecar-color/highlights.md'), 'utf8');
    assert(
      highlights.includes(quote) && highlights.includes('"color":1'),
      'Missing highlight or changed color',
    );
    row.persisted = true;
  } catch (error) {
    row.error = String(error.message).slice(0, 240);
  } finally {
    if (fs.existsSync(current)) {
      try {
        run('verify-books');
        row.unchanged = true;
      } finally {
        run('cleanup');
      }
    }
  }
  fs.appendFileSync(path.join(target, 'cases.jsonl'), JSON.stringify(row) + '\n');
  return row;
}
function test(name, cases, prior) {
  const target = path.join(out, name);
  fs.mkdirSync(target);
  const rows = cases.map((scene) =>
    measure(
      target,
      scene,
      prior?.find((r) => r.key === scene[0]),
    ),
  );
  const scores = offerScore(rows, cases.length);
  const completed = rows.filter((r) => r.persisted && r.unchanged && !r.error).length;
  console.log(name, completed + '/' + cases.length, prior ? (scores.reason ?? 'clear') : 'reference');
  return { rows, scores, completed };
}
const options = offers(plan).slice(0, trials);
try {
  build(plan);
  const reference = test('incumbent', [...train, ...audit]);
  result.reference = { cases: reference.rows.length, completed: reference.completed };
  report('results', result);
  assert.equal(reference.completed, reference.rows.length, 'Incomplete reference run');
  for (const row of reference.rows) for (const view of row.views) assert.deepEqual(view.issues, []);
  for (const [index, candidate] of options.entries()) {
    const name = 'candidate-' + (index + 1);
    build(candidate);
    const measured = test(name, train, reference.rows);
    result.candidates.push({ name, plan: candidate, screen: measured.scores });
    report('results', result);
  }
  const finalists = result.candidates
    .filter((v) => v.screen.eligible)
    .sort((a, b) => b.screen.gain - a.screen.gain || a.screen.meanArea - b.screen.meanArea)
    .slice(0, 2);
  for (const candidate of finalists) {
    build(candidate.plan);
    const repeat = test('audit-' + candidate.name, audit, reference.rows);
    candidate.audit = repeat.scores;
    if (!result.winner && !cli.smoke && repeat.scores.eligible) result.winner = candidate.name;
    report('results', result);
  }
  const winner = finalists.find((v) => v.name === result.winner);
  fs.writeFileSync(swift, original);
  if (winner) keepPatch(clone, file, out, offerStyle(original, winner.plan));
  result.winner ??= 'incumbent';
  result.finished = new Date().toISOString();
  console.log('Retained', result.winner, 'in', out);
} finally {
  fs.writeFileSync(swift, original);
  report('results', result);
}
