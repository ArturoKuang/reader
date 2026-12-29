# Reader verification map

This directory is the maintained source for verifying the user-facing behavior of Reader. Read the index before driving the app, then use the matching feature file as the recipe. Commands assume `RV=.claude/skills/verify/scripts/reader-verify` from the repository root.

## Baseline preconditions

- Build the Debug app with `$RV build` (includes `READER_E2E` and passes staleness checks in `$RV doctor`).
- Launch an isolated instance with `$RV launch --book <corpus-id>` (default `pdf-text-10p`, `storage=sidecar`) and require `READY`.
- Run `$RV doctor` and require `DOCTOR PASS` with the expected PID, `0600` socket inside `READER_QA_ROOT`, open document, and unchanged book SHA-256.
- Never drive, focus, or kill any Reader instance not started by this verification run.
- Keep `READER_TEST_MODE=1` active (default in `$RV launch`) so login Keychain, user `~/Library/Application Support/Reader/`, live updater, live sync, and paid AI CLIs/APIs are never touched.

## Driving conventions

- Start each feature recipe from a freshly launched instance unless its preconditions state otherwise. Run `$RV cleanup` and relaunch between recipes that mutate storage mode or library state.
- Prefer `AccessibilityID` handles (`$RV press <id>`), exact menu paths (`$RV menu <Menu> <Item>`), keyboard shortcuts (`$RV key <key> [modifiers...]`), and `$RV select-quote` over raw coordinates.
- Treat every command as literal. Keep quoted menu titles, `AccessibilityID`s, and corpus IDs unchanged.
- Trigger a deterministic save with `$RV key s command` (or wait for `reader.sidecar.saved`) before inspecting sidecar or vault Markdown files on disk.
- Wait for readiness signals (`$RV wait-signal`) or `$RV wait-settled` instead of fixed sleeps.
- Always run `$RV cleanup` at the end of a session (including failed runs). Never delete `.verify-evidence/<run-id>/` during cleanup.

## Proof and skip reporting

- Capture the user action and the resulting state, not only the final screen.
- UI proof includes a window PNG (`$RV snapshot <feature-id>-<step>`) and live `$RV state` (plus `$RV web` output for EPUB/Markdown/HTML DOM assertions).
- Mutation proof includes a `$RV sidecar <label>` snapshot of the persisted `.reader` package or vault folder on disk after save, plus `$RV verify-books` confirming book bytes are unchanged.
- Sync and phone proof include stdout, exit code, and `FAKE_VALIDATE=1` clean shutdown from `Scripts/synce2e.sh` or `Scripts/phone-e2e.sh`.
- Record the feature ID and entry point used with every artifact name (for example `open-pdf-after.png`, `sidecar-open-pdf/`).
- Report an unreachable path with the attempted command and the unmet precondition (such as missing Android AVDs or iOS Simulators for live phone E2E).
- Do not report a skipped entry point as verified through a different path.

## Feature entry contract

Each feature file starts with an H1 title and one paragraph describing the user-visible behavior. It then uses exactly four H2 sections in this order.

1. `Sub-features` lists short IDs with one line for each behavior.
2. `How to get to it (user POV)` lists every user entry point.
3. `Driving it with <harness>` starts with `Preconditions:` and uses labeled bullets that pair each user action with an exact command and observable result.
4. `Gotchas` lists traps that can waste or invalidate a verification run.

Keep implementation details out of the map. Name only user paths, stable handles, required state, commands, and observable proof.

## Features

- [Open books and sidecar storage](./open-book-and-storage.md) covers opening PDF, EPUB, Markdown, and HTML books, sibling `.reader` packages, read-only fallback storage, opening a `.reader` package directly, broken-book errors, and book-bytes immutability.
- [Library, notes from every book, and search](./library-and-notes.md) covers the Library window: the book to continue, covers, removing a book, notes by idea and by book, search, and the sync state.
- [Reading, navigation, layout, appearance, and split panes](./reading-navigation-and-layout.md) covers sidebar modes, page layouts, zoom and PDF rotation, Find, page/chapter/history navigation, EPUB/Markdown/HTML appearance themes and typography, and split panes.
- [Help beside a passage](./passage-help.md) covers the card offered for a selection: meanings, sentences, arguments, follow-up questions, earlier notes, and notes in the reader's own words.
- [Study and Daily Review](./study.md) covers original questions, recall and reveal, word recovery, and grading a long answer in a short window.
- [Highlights, notes, and annotation browser](./highlights-and-notes.md) covers six highlight colors, note popover editing and persistence, the annotation browser, margin notes, and Markdown export.
- [Vim marks and bookmarks](./vim-marks-and-bookmarks.md) covers local and cross-book global vim marks, jump-back history, Marks and Bookmarks sidebars, `marks.md`, `global-marks.md`, and `state.json` bookmarks.

## Automated feature verification

From a prepared worktree, use the [development workflow](../../../../docs/development.md) for executable verification routes and log locations. The commands below run isolated hosted tests or the local fake server. Use the interactive recipes above for additional user paths.

- `./reader verify help` explains passages with a scripted tutor and saves a note and a word.
- `./reader verify ai` runs scripted Ask AI and word cases, including provider diagnostics and focus changes.
- `./reader verify tts` checks first audio with a system voice, click-to-seek, text selection and follow behavior.
- `./reader verify audiobooks` exercises discovery, pause, scrub, voice switching and unplayable media.
- `./reader verify mermaid` checks offline rendering, invalid source fallback, theme changes and reload.
- `./reader verify lightbox` checks images in all three document formats, zoom and dismissal.
- `./reader verify sync` validates the spec and drives the local fake server with Swift and phone clients.
- `./reader verify highlights` and `./reader verify marks` also launch the isolated driver, save a real edit, inspect disk state and verify the book hash.
