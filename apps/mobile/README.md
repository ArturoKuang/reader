# Reader for iPhone and Android

Expo spike for highlighting PDF and EPUB. The Mac app and `Packages/ReaderCore` are unchanged. The shared sync schemas now live in `docs/sync-design/spec/`, but nothing is generated from them yet, so the phone keeps its own hand-written copy of the record and anchor types.

A long-press on a word highlights it in the last-used color (color 1 the first time). The bottom sheet can change that color, save a separate note, or remove the highlight. PDF.js draws the text layer locally. foliate-js draws the EPUB locally. Neither library is loaded from a CDN.

## Contract

`src/contract/` is the temporary TypeScript contract. A header in `types.ts` says these types will be generated from `spec/`.

- A book is a `sha256:` fingerprint of the file bytes, plus a PDF id or an EPUB id.
- Word ids are `w_` plus Swift `trimmingCharacters(in: .whitespacesAndNewlines).lowercased()`, per code point and without Unicode normalization.
- A highlight and its note are separate records. The note's `highlightId` points at the highlight. Sidecar comments still store that link on the highlight under the key `note`.
- The anchor of record is quote + prefix + suffix. Page, CFI, and rects are hints. Reanchor keeps at most 80 characters of context.

Anchor vectors are JSON in `src/contract/fixtures/` so they can move to `spec/` later.

## Run

```bash
cd apps/mobile
npm ci
npm test
npm run typecheck
npm run lint
```

Supported platforms are iOS (iPhone and iPad) and Android. The Expo web target is out of scope and intentionally excluded from `app.json` `platforms`.

From the repo root, `Scripts/check.sh mobile` runs typecheck, tests, and lint together.

Tap the first word of a passage, then the last, then a color. The swatches are the shared highlight palette at the token opacity on the page. "Move chapter 4 and re-anchor" shifts that sentence and finds it again from the quote, prefix, and suffix.
