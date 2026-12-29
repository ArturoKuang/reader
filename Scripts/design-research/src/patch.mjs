import { spawnSync, execFileSync } from 'node:child_process';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

// Keep the generator authoritative. Run it on scratch copies, never in
// the checkout. The caller checks the emitted viewers against the trial.
export function buildViewer(root, styles) {
  const app = path.join(root, 'apps/mobile');
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'reader-viewer-'));
  const generator = 'scripts/build-viewer.mjs';
  try {
    for (const file of ['package.json', 'tsconfig.json']) {
      fs.copyFileSync(path.join(app, file), path.join(dir, file));
    }
    fs.cpSync(path.join(app, 'src'), path.join(dir, 'src'), { recursive: true, dereference: true });
    fs.mkdirSync(path.join(dir, 'scripts'));
    fs.copyFileSync(path.join(app, generator), path.join(dir, generator));
    fs.symlinkSync(path.join(app, 'node_modules'), path.join(dir, 'node_modules'), 'dir');
    fs.writeFileSync(path.join(dir, 'src/viewer/styles.ts'), styles);
    execFileSync(process.execPath, [generator], { cwd: dir });
    execFileSync(process.execPath, [generator, '--check'], { cwd: dir });
    return fs.readFileSync(path.join(dir, 'src/reader/helpViewer.generated.ts'), 'utf8');
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
}

// A regular file works on both BSD and GNU diff, including when Node uses a
// socket for stdin. Retain the full candidate for independent inspection.
function difference(root, file, out, proposed) {
  const copy = path.join(out, 'winner.' + path.basename(file));
  fs.writeFileSync(copy, proposed, { flag: 'wx' });
  const diff = spawnSync(
    'diff',
    ['-u', '--label', 'a/' + file, '--label', 'b/' + file, path.join(root, file), copy],
    { encoding: 'utf8', maxBuffer: 8_000_000 },
  );
  if (diff.error) throw diff.error;
  assert.equal(diff.status, 1, diff.stderr || 'The winner must differ from the original');
  assert(diff.stdout.startsWith('--- a/' + file + '\n+++ b/' + file + '\n@@ '));
  return diff.stdout;
}

export function keepPatch(root, file, out, proposed, companions = {}) {
  const patch = path.resolve(out, 'winner.patch');
  const diff = Object.entries({ [file]: proposed, ...companions })
    .map(([key, value]) => difference(root, key, out, value))
    .join('');
  execFileSync('git', ['apply', '--check', '--whitespace=error', '-'], {
    cwd: root,
    input: diff,
    encoding: 'utf8',
  });
  fs.writeFileSync(patch, diff, { flag: 'wx' });
}
