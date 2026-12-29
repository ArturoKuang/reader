#!/usr/bin/env node
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { retained, search } from './src/rounds.mjs';

const { values } = parseArgs({
  options: {
    target: { type: 'string', default: process.platform === 'darwin' ? 'both' : 'viewer' },
    repo: { type: 'string', default: '.' },
    out: { type: 'string' },
    rounds: { type: 'string', default: '3' },
    trials: { type: 'string', default: '7' },
    seed: { type: 'string', default: '715298' },
    help: { type: 'boolean' },
  },
});
if (values.help) {
  console.log(
    'node loop.mjs [--target both|mac|viewer] [--repo PATH] [--rounds 1..8] [--trials N] [--seed N] [--out NEW_FOLDER]',
  );
  process.exit(0);
}
const files = {
  mac: ['App/Reader/HelpCardView.swift'],
  viewer: ['apps/mobile/src/reader/helpViewer.generated.ts', 'apps/mobile/src/viewer/styles.ts'],
};
const targets = values.target === 'both' ? ['mac', 'viewer'] : [values.target];
assert(
  targets.every((t) => Object.hasOwn(files, t)),
  'Choose mac, viewer or both',
);
if (targets.includes('mac')) assert.equal(process.platform, 'darwin', 'Mac trials require macOS');
const rounds = Number(values.rounds),
  trials = Number(values.trials),
  seed = Number(values.seed);
assert(Number.isInteger(rounds) && rounds >= 1 && rounds <= 8, 'Choose 1 to 8 rounds');
const limit = targets.includes('mac') ? 24 : 96;
assert(
  Number.isInteger(trials) && trials > 0 && trials <= limit,
  'Choose 1 to ' + limit + ' trials',
);
assert(
  Number.isSafeInteger(seed) && seed >= 0 && seed <= 0xffffffff,
  'Choose an unsigned 32-bit seed',
);

const kit = path.dirname(fileURLToPath(import.meta.url));
const env = { ...process.env };
// A parent Git command can otherwise redirect a child to the caller's index.
for (const key of [
  'GIT_DIR',
  'GIT_WORK_TREE',
  'GIT_COMMON_DIR',
  'GIT_INDEX_FILE',
  'GIT_OBJECT_DIRECTORY',
  'GIT_ALTERNATE_OBJECT_DIRECTORIES',
  'GIT_PREFIX',
])
  delete env[key];
const git = (cwd, ...args) =>
  execFileSync('git', args, { cwd, env, encoding: 'utf8', maxBuffer: 8000000 });
const repo = git(values.repo, 'rev-parse', '--show-toplevel').trim();
const base = git(repo, 'rev-parse', '--verify', 'HEAD').trim();
const started = new Date().toISOString();
const out = path.resolve(values.out ?? path.join('runs', 'loop-' + started.replace(/[:.]/g, '-')));
const lab = path.join(out, 'work');
const local = (...args) => git(lab, ...args);
const read = (dir, file) => JSON.parse(fs.readFileSync(path.join(dir, file + '.json'), 'utf8'));
const report = { started, base, targets, rounds, trials, seed, runs: [] };
const save = () =>
  fs.writeFileSync(path.join(out, 'loop.json'), JSON.stringify(report, null, 2) + '\n');
fs.mkdirSync(path.dirname(out), { recursive: true });
fs.mkdirSync(out);
save();
console.log('Starting from', base, 'in', out);
git(repo, 'clone', '--quiet', '--local', '--no-hardlinks', '--no-tags', '--no-checkout', repo, lab);
local('remote', 'remove', 'origin');
local('checkout', '--quiet', '--detach', base);
if (targets.includes('viewer')) {
  const deps = 'apps/mobile/node_modules';
  fs.symlinkSync(fs.realpathSync(path.join(repo, deps)), path.join(lab, deps), 'dir');
  // The app ignores a directory here. A symlink needs its own local exclusion.
  fs.appendFileSync(path.join(lab, '.git/info/exclude'), '\n/' + deps + '\n');
  execFileSync(process.execPath, ['apps/mobile/scripts/sync-vendor.mjs'], { cwd: lab, env });
}
assert.equal(
  local('status', '--porcelain'),
  '',
  'The prepared copy differs from the starting commit',
);
const changed = new Set();
for (const target of targets) {
  const viewer = target === 'viewer';
  const folder = (r) => path.join(out, target + '-' + r);
  function measure(round, count) {
    const revision = local('rev-parse', 'HEAD').trim();
    const args = [
      path.join(kit, viewer ? 'compare.mjs' : 'native.mjs'),
      '--repo',
      lab,
      '--out',
      folder(round),
      '--trials',
      String(count),
    ];
    if (viewer) args.push('--seed', String((seed + round - 1) >>> 0));
    const entry = { target, round, revision, trials: count };
    report.runs.push(entry);
    save();
    execFileSync(process.execPath, args, { cwd: lab, stdio: 'inherit', env });
    assert.equal(local('status', '--porcelain'), '', 'Unexpected edits during measurement');
    const result = read(folder(round), 'results');
    const key = retained(
      target,
      revision,
      count,
      result,
      viewer ? read(folder(round), 'config') : result,
    );
    entry.winner = key ?? 'incumbent';
    save();
    return key;
  }
  function promote(round) {
    const patch = path.join(folder(round), 'winner.patch');
    local('apply', '--index', '--whitespace=error', patch);
    assert.deepEqual(local('diff', '--cached', '--name-only').trim().split('\n'), files[target]);
    local(
      '-c',
      'user.name=Reader Design Research',
      '-c',
      'user.email=reader@localhost',
      '-c',
      'commit.gpgSign=false',
      'commit',
      '--quiet',
      '-m',
      'Keep the verified ' + target + ' layout from round ' + round,
    );
    for (const file of files[target]) changed.add(file);
    report.runs.at(-1).commit = local('rev-parse', 'HEAD').trim();
    save();
  }
  search(rounds, trials, measure, promote);
}
report.head = local('rev-parse', 'HEAD').trim();
if (changed.size) {
  const patch = path.join(out, 'winner.patch');
  const diff = local('diff', '--binary', '--no-ext-diff', base, 'HEAD', '--', ...changed);
  assert(diff.length);
  fs.writeFileSync(patch, diff, { flag: 'wx' });
  local('apply', '--check', '--reverse', '--index', patch);
  report.patch = 'winner.patch';
}
report.finished = new Date().toISOString();
save();
console.log(report.patch ? 'Verified combined patch' : 'Kept the original layout', 'in', out);
