---
name: verify
description: Launch, drive, and prove user-facing behavior of Reader (native macOS SwiftUI/AppKit PDF, EPUB, and Markdown reader, plus cross-device sync and Expo phone companion) using the isolated Debug READER_E2E Unix socket driver, deterministic corpus books, screenshots, and on-disk sidecar/vault evidence. Use after changing App/Reader, Packages/ReaderCore, Packages/ReaderSync, or apps/mobile before claiming a behavior works.
---

# Verify Reader

Reader's primary user-facing surface is the native macOS desktop app (`App/Reader/`), which opens PDF, EPUB, and Markdown documents in isolated windows with a sidebar, reading surface (`PDFView` or `WKWebView`), floating selection bar, inspector, Read Aloud player, Obsidian vault bridge, and sync status controls. Secondary surfaces are the headless two-client sync engine (`Scripts/synce2e.sh` against `apps/mobile/scripts/fake-sync-server.ts`) and the Expo phone companion (`Scripts/phone-e2e.sh` with Maestro flows under `apps/mobile/.maestro/`).

In Debug builds (`SWIFT_ACTIVE_COMPILATION_CONDITIONS` includes `READER_E2E`), Reader exposes an in-app E2E driver over a `0600` Unix domain socket bound inside `READER_QA_ROOT` when `READER_TEST_MODE=1`. The driver speaks newline-delimited JSON directly to the app's responder chain, `NSAccessibility` tree, WebKit bridge, and window renderer — no macOS Accessibility permission, no Screen Recording permission, and no focus stealing. Release builds strip `READER_E2E` completely (verified by `Scripts/check-release-driver.sh`).

All macOS interactive commands below use the bundled helper:

```bash
RV=.claude/skills/verify/scripts/reader-verify
```

**Sandbox note:** macOS Seatbelt agent sandboxes block `xcodebuild` (SwiftPM's inner `sandbox-exec`) and `AF_UNIX` / `tsx` sockets. Run `$RV build`, `$RV launch`, `$RV` drive commands, and `Scripts/synce2e.sh` outside the sandbox.

## Isolation

- The user's own Reader is often running. **Never drive, focus, or kill it** (`pkill Reader` and `open -a Reader` / `open 'reader://…'` are off-limits).
- `$RV launch` copies Debug `Reader.app` into a short scratch directory under `${READER_QA_TMP_ROOT:-/private/tmp}/rv-<stamp>-<hex>` and starts its binary directly with `-ApplePersistenceIgnoreState YES`, `HOME`, `CFFIXED_USER_HOME`, `READER_QA_ROOT`, `READER_QA_SUPPORT`, `READER_QA_CACHES`, `TMPDIR`, `READER_TEST_MODE=1`, `READER_E2E_SOCKET`, `READER_TEST_SIGNALS`, and `READER_TEST_METRICS`.
- In `READER_TEST_MODE=1`, `AppEnvironment` fails closed on any path escape, uses an in-memory secret store (zero login Keychain access), disables the self-updater, disables live sync unless `--sync-url` is passed, uses system-voice TTS unless `--kokoro-models` is passed, routes AI providers through `FakeAITransport` / `FakeCommandRunner` (`--ai-script`), and suppresses the welcome window and first-run tips.
- Every book opened in a run is copied into scratch and SHA-256 hashed. Reader must never modify book bytes.

## Launch

Build the Debug app once per Swift change (writes `build/Build/Products/Debug/Reader.app`, or set `READER_VERIFY_DERIVED` / `READER_VERIFY_APP`):

```bash
$RV build
```

Launch an isolated instance with a deterministic corpus book (default `pdf-text-10p`, storage `sidecar`):

```bash
$RV launch --book pdf-text-10p
```

Common launch flags:
- `--book <corpus-id|path>` — any ID from `testdata/corpus/manifest.json` (e.g. `pdf-text-10p`, `pdf-outline`, `epub-v3-nav`, `epub-footnotes-links`, `markdown-journal`) or an explicit file path; pass `--no-book` to launch without an initial book.
- `--storage sidecar|fallback|vault` — sibling `<Book>.reader` package (default), read-only parent folder forcing `Application Support/Reader/Sidecars/<sha256>.reader` fallback, or an isolated scratch Obsidian vault (`<scratch>/vault/.obsidian/`).
- `--sync-url <http://127.0.0.1:PORT/v1/reader>` — point the app at `apps/mobile/scripts/fake-sync-server.ts`.
- `--ai-script <path.json>` — script deterministic `FakeAITransport` / `FakeCommandRunner` replies.
- `--kokoro-models <dir>` — opt in to local Kokoro TTS models instead of system voice.
- `--app <path/to/Reader.app>` — override the Debug bundle path.

Ready means `$RV launch` prints `READY run=<id> pid=<pid> socket=<path> storage=<mode> book=<path>`: the process is alive, the `0600` E2E socket responds to `state`, the book is open, and `idle.settled` is `true` (main run loop idle, WebKit finished loading, no finite Core Animation in flight). Run ID is saved in `.verify-evidence/current-run` (override with `$RV --run-id <id>` or `RUN_ID=<id>`).

Teardown is `$RV cleanup`.

## Doctor

Run before the first drive and after any unexpected behavior:

```bash
$RV doctor
```

Doctor is read-only and verifies:
- Recorded PID is alive and its argv contains this run's scratch path (other Reader processes are reported as `INFO … NOT ours — untouched`).
- `e2e.sock` exists with `0600` permissions inside `READER_QA_ROOT`.
- Debug `Reader.app` is newer than Swift sources under `App/Reader` and `Packages/` (`WARN` if stale).
- E2E driver answers `state` with the expected PID, open documents, and storage mode.
- Every tracked book's SHA-256 matches its pre-launch hash.

Exits non-zero on any `FAIL`.

## Drive

Every drive subcommand talks to our run's `e2e.sock` only. Prefer stable handles: `AccessibilityID` values from `App/Reader/AccessibilityIDs.swift`, exact menu paths from `App/Reader/AppDelegate.swift`, and deterministic quote selection via `select-quote`. Avoid screen coordinates unless testing a raw pointer interaction.

| Command | What it does |
| --- | --- |
| `$RV state` | Live `AppState` JSON: windows, documents (kind, page/pageCount, annotation counts, storageMode, sidecarFolder, isDirty, error), appearance, idle |
| `$RV tree --compact` | Accessibility tree with element `ref`, `role`, `id`, `title`/`label`, `value`, `enabled`, `focused` |
| `$RV signals --since <N>` | Readiness signals (`reader.document.opened`, `reader.page.firstDrawn`, `reader.annotations.painted`, `reader.bookText.ready`, `reader.sidecar.saved`, `reader.tts.firstAudio`) |
| `$RV metrics` | Main app + WebKit child memory footprints, timings, DOM and highlight element counts |
| `$RV open-book <id\|path>` | Copy a corpus book or path into scratch, track its SHA-256, open it, and wait to settle |
| `$RV select-quote "<q>" [--prefix <p>] [--suffix <s>]` | Select text by quote in PDF or WebKit and trigger Reader's real selection path |
| `$RV press <id\|ref\|title>` | Press a button/control by `AccessibilityID` (e.g. `highlight-color-1`, `toolbar-inspector`), `ref` (`e12`), or exact title |
| `$RV click --id <id> [--button right] [--count 2]` | Synthesize mouse click on an element (or `--ref` / `--point x,y`) |
| `$RV key <key> [modifiers...]` | Send key event (`key s command`, `key 1 control command`, `key m`, `key return`, `key escape`) |
| `$RV text "<string>"` | Insert text into the focused text field or editor |
| `$RV menu <Menu> <Item> [...]` | Invoke a main menu item (`menu Tools "Highlight Yellow"`, `menu View Appearance Night`) |
| `$RV web <query>` | Safe read-only WebKit query (`countHighlights`, `bodyText`, `selectionText`, `textContains:<s>`, `selector:<css>`, `domNodeCount`, `marginNoteCount`, `findMatchCount`) |
| `$RV appearance light\|dark` | Switch macOS window appearance |
| `$RV wait-settled` | Wait until `idle.settled == true` |
| `$RV wait-signal <name> --since <N>` | Wait for a specific readiness signal |
| `$RV flow <file.yaml>` | Execute a declarative YAML flow via `Packages/ReaderE2E` (`reader-flow test`) |

Secondary surfaces:
- **Two-client sync (Mac Swift + Phone TS against HTTP fake server):** `Scripts/synce2e.sh` (runs `FAKE_VALIDATE=1`, `FakeServerIntegrationTests`, and the 7-step two-client scenario).
- **Phone companion (Maestro on Android AVDs / iOS Simulators):** `Scripts/phone-e2e.sh --dry-run` validates the fake server, corpus seeding, and Maestro flows without booting devices; drop `--dry-run` with `--platform android|ios|both` to drive emulators/simulators.
- **Formal verification (sync, vault owned blocks, updater):** `./Scripts/formal-verify.sh` (see `.cursor/skills/formal-verify-reader/SKILL.md`).

Feature recipes and exact user journeys live in [`features/README.md`](features/README.md).

## Evidence

Artifacts are written to `.verify-evidence/<run-id>/` (gitignored, never deleted by cleanup):

- `run.json` and `run.log` — run metadata and timestamped command history.
- `<name>.png` from `$RV snapshot <name>` — rendered PNG of the Reader window captured directly by the in-app driver.
- `sidecar-<label>/` from `$RV sidecar <label>` — full copy of the book's `.reader` sidecar or vault book folder, plus `_support_index.json`, `_support_global-marks.md`, and `_support_settings.json` when present.
- `app.log`, `signals.jsonl`, and `metrics.jsonl` — copied from scratch during cleanup.

Proof standards:
- Exercise the real user path (menu items, shortcuts, `AccessibilityID` controls, `select-quote`). Never edit sidecar files by hand or call internal setters to prove UI behavior.
- Capture before and after: a snapshot or sidecar copy before the mutation, the action, `key s command` (or autosave signal `reader.sidecar.saved`), then the after snapshot and sidecar copy.
- Verify side effects on disk (`highlights.md`, `notes.md`, `words.md`, `marks.md`, `state.json`, or vault files) alongside screenshots and `state`. A screenshot alone is not mutation proof.
- Verify `$RV verify-books` passes so book bytes remain unchanged.
- Never run live AI APIs or real `claude`/`codex` CLIs in verification without explicit user approval; use `--ai-script` in `READER_TEST_MODE=1`.

## Cleanup

```bash
$RV cleanup
```

Sends `quit` over the E2E socket, falls back to `SIGTERM`/`SIGKILL` only after confirming the PID's argv contains our scratch path, verifies every tracked book's SHA-256, copies `app.log`, `signals.jsonl`, and `metrics.jsonl` into `.verify-evidence/<run-id>/`, restores any read-only fallback permissions, removes bundle defaults/caches/prefs and the scratch directory, and clears `.verify-evidence/current-run`. Evidence in `.verify-evidence/<run-id>/` always survives cleanup. Run `$RV cleanup` after failed runs too so no process or scratch tree is left behind.

## Helpers

- `.claude/skills/verify/scripts/reader-verify`: self-contained Python 3 CLI wrapping `READER_TEST_MODE=1`, `READER_E2E_SOCKET`, `testdata/corpus/manifest.json`, and `reader-flow`. Run `$RV --help` or `$RV <subcommand> --help` for full options.
- `$RV paths` prints the active run's scratch, socket, books, support, vault, and evidence paths.
