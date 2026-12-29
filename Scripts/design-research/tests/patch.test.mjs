import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { keepPatch } from '../src/patch.mjs';
import { execFileSync } from 'node:child_process';

test('the saved candidate applies cleanly and leaves the source alone', (t) => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-design-diff-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const out = path.join(root, 'result');
  fs.mkdirSync(out);
  const file = path.join(root, 'sample.ts');
  fs.writeFileSync(file, 'a\nb\nc\n');
  keepPatch(root, 'sample.ts', out, 'a\nB\nc\n');
  assert.equal(fs.readFileSync(file, 'utf8'), 'a\nb\nc\n');
  assert.equal(fs.readFileSync(path.join(out, 'winner.sample.ts'), 'utf8'), 'a\nB\nc\n');
  assert.match(fs.readFileSync(path.join(out, 'winner.patch'), 'utf8'), /\n-b\n\+B\n/);
});

test('a source change and its generated companion apply as one patch', (t) => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-design-pair-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const out = path.join(root, 'output folder');
  fs.mkdirSync(out);
  fs.mkdirSync(path.join(root, 'src'));
  const source = path.join(root, 'src/styles.ts');
  const generated = path.join(root, 'src/app.generated.ts');
  fs.writeFileSync(source, 'old\n');
  fs.writeFileSync(generated, 'old generated\n');
  keepPatch(root, 'src/styles.ts', out, 'new\n', { 'src/app.generated.ts': 'new generated\n' });
  assert.equal(fs.readFileSync(generated, 'utf8'), 'old generated\n');
  const patch = path.join(out, 'winner.patch');
  execFileSync('git', ['apply', patch], { cwd: root });
  assert.equal(fs.readFileSync(source, 'utf8'), 'new\n');
  assert.equal(fs.readFileSync(generated, 'utf8'), 'new generated\n');
});
