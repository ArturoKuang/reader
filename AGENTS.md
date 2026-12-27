This codebase is yours: what it's for and how it's built are your call, and you'll keep building on it.

# Working in this repo

Reader is a native macOS app for reading PDF, EPUB, and Markdown, with notes, looked-up words, highlights, marks, Read Aloud (Kokoro + audiobooks), and AI questions. Notes are stored as Markdown next to the book (a `.reader` package) or inside an Obsidian vault. A phone companion app (Expo) and a Mac sync client talk to a sync server on the user's Mac mini (separate repository).

`README.md` describes features and on-disk formats for people. This file is how to change the code safely and fast. Read both before a large change.

## Architecture & Map

```text
ReaderDocument (NSDocument)
 └─ ReaderSession (+AI/+Annotations/+Lookup/+Marks/+Persistence/+Tutor)
     ├─ Storage: Sidecar (.reader) | Fallback | VaultCoordinator ──▶ SyncController ──▶ SyncEngine ──▶ SyncStore (SQLite)
     └─ ReaderWindowController (+Actions/+Panes/+ReadAloud/+Toolbar/+Vault)
         └─ PaneHostController ──▶ PDFContainerViewController | WebDocumentContainerViewController
```

| Path | What it is | How it is checked |
| --- | --- | --- |
| `App/Reader/` | AppKit + SwiftUI shell: windows, `PDFView`, `WKWebView`, menus, TTS/audiobook UI, sync UI, updater UI | `Scripts/check.sh app apptest`, `Scripts/smoke-test.sh` |
| `Packages/ReaderCore/` | Pure Foundation-only logic in 6 compiler-enforced acyclic targets (`ReaderModels`, `ReaderFormats`, `ReaderStorage`, `ReaderAI`, `ReaderTTS`, `ReaderUpdater`) re-exported via `ReaderCore` | `Scripts/check.sh core` (~6 s) |
| `Packages/ReaderSync/` | Mac sync client (`ReaderSync`: SQLite outbox, TailDrive `/v1/reader` HTTP client, conflict resolution) + standalone `ReaderSecrets` keychain store | `Scripts/check.sh sync` (~5 s; live test skips) |
| `Packages/ReaderKokoro/` | Re-exports FluidAudio (Kokoro TTS model). No code of its own | Built by `Scripts/check.sh app` |
| `Packages/ReaderTestSupport/` | Test-only corpus manifest types, path resolution, SHA-256 hashing, `BookHashGuard` | `Scripts/check.sh corpus` |
| `testdata/corpus/` | Deterministic Tier S test books and `manifest.json` | `Scripts/check.sh corpus` |
| `apps/mobile/` | Expo / React Native phone app with ESLint-enforced acyclic layers (`contract` → `shared` → `highlight` → `sync` → `reader` → `library`/`notebook` → `search` → `ui`) and `test-support/sync-mock/` outside `src/` | `Scripts/check.sh mobile` |
| `docs/sync-design/` | Sync spec pointers, schema source (`docs/sync-design/tools/make_schemas.py`), fixtures, and validator (`docs/sync-design/tools/validate.py`) | `Scripts/check.sh spec` |
| `spec/tokens.json` | Single source of truth for Mac + phone design tokens (`Scripts/gen-tokens.py`) | `Scripts/check.sh lint spec` |
| `Scripts/` | `check.sh` (all checks), `lint.sh` (gitleaks, shellcheck, swiftlint, codegen, boundaries), `gen-tokens.py`, `gen-contract.py`, `smoke-test.sh`, packaging, signing, live sync | — |
| `project.yml` | XcodeGen spec (including `mermaid.min.js.gz` unpack phase). `Reader.xcodeproj` is generated, gitignored, never hand-edited | — |

### Where to change what

- **Sidecar & merge** (`notes.md`, `highlights.md`, `words.md`, `marks.md`, `state.json`): `Sidecar.swift`, `SidecarMerge.swift`, `MarkdownDocuments.swift`, `Annotations.swift`, `JSONValue.swift` (`ReaderComment`), `Models.swift`.
- **Anchoring & EPUB**: `Reanchor.swift`, `EPUBCFI.swift`, `EPUB.swift`, `ZipArchive.swift`.
- **Obsidian vault**: `Vault.swift`, `VaultNotes.swift`, `VaultAnnotationSync.swift`, `OwnedBlocks.swift`, `VocabularyFile.swift`, `Concepts.swift`, `Tutor.swift`. App: `VaultCoordinator.swift`, `VaultBookSettingsForm.swift`.
- **Words, marks, find**: `Words.swift`, `Marks.swift`, `FindSelection.swift`.
- **AI providers, prompts, CLI flags**: Core `AI.swift`, `AIRouter.swift`, `FastLookupRouter.swift`, `AIDiagnostics.swift`, `CLICommandRunner.swift`, `Prompt.swift`, `Tutor.swift` (CLI argv asserted in `CoreTests.swift`). App `AskAIView.swift`, `AskAITurnView.swift`, `AISettingsTab.swift`, `ReaderSession+AI.swift`.
- **Help beside a passage**: Core `PassageHelp.swift` (what is asked and how a reply is read), `Sentences.swift`, `LooseText.swift`, `RelatedNotes.swift`, `NoteLibrary.swift`, `DictionaryEntry.swift`. App `PassageHelpModel.swift`, `HelpCardController.swift` (where the card goes), `HelpCardView.swift`, `PDFHelpOverlay.swift`, `WebHelpScript.swift`, `ReaderSession+Lookup.swift`. The tutor runs only after the reader asks.
- **Markdown, Mermaid & lightbox**: Core `MarkdownParser.swift`, `MarkdownModel.swift`, `MarkdownHTMLRenderer.swift`, `MarkdownStyles.swift`, `MarkdownWikiLinkResolver.swift`, `SyntaxHighlighter.swift`, `LaTeXMathRenderer.swift`, `ImageLightbox.swift`. App `WebDocumentContainerViewController.swift`, `WebDocumentContainerViewController+Zoom.swift`, `WebMermaidScript.swift`, `BundledAssetSchemeHandler.swift`, `LocalAssetSchemeHandler.swift`, `MarkdownFileWatcher.swift`, `ImageLightboxViewController.swift`.
- **Read Aloud & audiobooks**: Core `TTSModels.swift`, `TTSTextPlanner.swift`, `TTSPDFChromeFilter.swift`, `TTSFollow.swift`, `TTSStart.swift`, `TTSSynthesisPaging.swift`, `TTSSpeechTextSanitizer.swift`, `KokoroTTS.swift`, `AudiobookSync.swift`, `AudiobookTextAligner.swift`. App `TTSEngine.swift`, `TTSPlayerView.swift`, `TTSBridge.swift`, `KokoroEngineService.swift`, `AudiobookPlayer.swift`, `PDFTTSOverlay.swift`, `WebTTSScript.swift`, `*+TTS.swift`.
- **Library, notes from every book, search**: Core `LibraryShelf.swift`, `LibrarySearch.swift`, `NoteIdeas.swift`, `ReadingLine.swift`, `NoteLibrary.swift`. App `App/Reader/Home/` (`HomeModel.swift` holds the state, one file per page, `BookFace.swift` draws covers).
- **Window, chrome & selection UI**: `ReaderDocument.swift`, `ReaderSession.swift`, `ReaderWindowController.swift`, `PDFContainerViewController.swift`, `PaneHostController.swift`, `Shortcuts.swift`, `SidebarView.swift`, `RightPanelView.swift`, `SettingsView.swift`, `SwatchControl.swift`, `NotePopover.swift`, `NoteOverlay.swift`, `HighlightContextMenu.swift`, `AnnotationBrowser.swift`, `WordsBrowserView.swift`. Selection actions: `ReaderWindowController+Selection.swift`, `PDFContainerViewController+Selection.swift`. Menus: `AppDelegate.swift`.
- **Sync & Secrets**: `Packages/ReaderSync` (`Contract.generated.swift`, `WireTypes.swift`, `SyncEngine.swift`, `SyncStore.swift`, `ProjectionGuard.swift`, `ReaderSecrets`), `App/Reader/Sync/`, phone `apps/mobile/src/sync/`.
- **Mobile (`apps/mobile/src/`)**: `contract/` (generated tokens + schema types, book identity, word IDs), `shared/`, `highlight/`, `sync/` (`engine.ts`, `wire.ts`, `storage.ts`), `markdown/`, `reader/` (`viewerHtml.ts`, `bridge.ts`), `library/`, `notebook/`, `search/`, `ui/` (`BookReader.tsx`, `LibraryScreen.tsx`, `SearchScreen.tsx`, `tokens.ts`).
- **Updates & releases**: `Updater.swift`, `App/Reader/Updater/`, `Scripts/package-macos.sh`, `Scripts/sign-manifest.swift`, `Scripts/install-macos-app.sh`, `.github/workflows/release-main.yml`.

## Fast Inner Loop & Verification Tiers

### Worktree workflow

Start with `./reader setup` in a new worktree, then `./reader doctor --fetch <feature>` for tool checks, stale branches and overlapping local work. Use `./reader describe` to list features, `./reader describe markdown` for source and test paths, `./reader test markdown` for focused tests and `./reader verify markdown` for integration coverage. Keep `Scripts/dev/features.json` current when moving code or adding routes. See [development and benchmarks](docs/development.md).

### Fast inner-loop commands

```bash
swift test --parallel --package-path Packages/ReaderCore --filter <Suite/testName> # ~2 s
swift test --parallel --package-path Packages/ReaderSync --filter <Suite/testName> # ~2 s
Scripts/apptest.sh -only-testing:ReaderAppTests/<TestClass>                        # targeted hosted app test
READER_APPTEST_SKIP_BUILD=1 Scripts/apptest.sh -only-testing:ReaderAppTests/<Cls>  # reuse built ReaderTests
READER_SKIP_RELEASE_CHECK=1 Scripts/check.sh app                                   # Debug-only build while iterating
npx --prefix apps/mobile tsx --test src/<path>.test.ts                             # single mobile Node test
npx --prefix apps/mobile jest <pattern> --watchman=false                           # single mobile Jest test
Scripts/check.sh --plan-pr                                                         # preview exact PR CI plan
```

### Task → minimum verification tier

| Change area | Minimum verification before claiming done |
| --- | --- |
| Pure `ReaderCore` logic | Targeted `swift test` → `Scripts/check.sh --parallel lint core sync` |
| Sync, Vault, or Updater | Above + `Scripts/check.sh --parallel spec synce2e` (+ `mobile` if wire/contract touched) |
| Mac UI / AppKit / WebKit | `READER_SKIP_RELEASE_CHECK=1 Scripts/check.sh app` + targeted `apptest` (incl. `DeallocationTests` on lifecycle changes) + interactive `.claude/skills/verify/scripts/reader-verify` (`snapshot` + `sidecar` + `verify-books` + `cleanup`) |
| Mobile TypeScript / UI | `Scripts/check.sh --parallel lint mobile` (+ `synce2e` if `src/sync/` touched; `Scripts/phone-e2e.sh --dry-run` if flows changed) |
| Docs / scripts only | `Scripts/check.sh lint` (`Scripts/check.sh --plan-pr` confirms docs-only plan) |
| Pre-PR final gate | `Scripts/check.sh pr` (runs `lint`, parallel fast checks, diff-selected `app` + `apptest`) |

Full check runner commands: `Scripts/check.sh` (auto vs freshest `origin/main`/`github/main`), `Scripts/check.sh pr`, `Scripts/check.sh all`, `Scripts/check.sh lint`, `Scripts/smoke-test.sh`.

### Failure triage & artifact locations

- The CLI prints a separate run directory under `build/reader-check/` for each invocation.
- Check logs: `$READER_CHECK_LOG_DIR` (default `build/reader-check/<check>.log`). Read `check.sh` stdout first—failing test names are excerpted inline.
- Hosted app test artifacts: `build/reader-check/apptest/`.
- Interactive verification evidence: `.verify-evidence/<run-id>/` (`run.log`, `app.log`, `signals.jsonl`, `metrics.jsonl`, `*.png`, `sidecar-*/`).
- A check showing `SKIP … not verified` is **not** a pass—report it explicitly.

### Setup & sandbox notes

- Needs Xcode (Swift 5.9+; Kokoro needs Swift 6.2 + macOS 15), `brew install xcodegen`, `npm ci --prefix apps/mobile` once (`postinstall` populates gitignored `assets/vendor/`), and Python `jsonschema` + `referencing` (or `READER_SPEC_PYTHON`). Install git hooks once via `./Scripts/install-hooks.sh`.
- **Sandboxed agent shells** (macOS Seatbelt): SwiftPM, `xcodebuild`, and `tsx` fail with `sandbox_apply: Operation not permitted`, `output-file-map.json`, or `listen EPERM`. Those are sandbox failures, not code failures—run outside the sandbox. For `npm ci` `EPERM` on `~/.npm`, pass `--cache "$TMPDIR/npm-cache"`.
- **Parallel worktrees:** Do not share a writable `READER_BUILD_DIR` (Xcode DerivedData) across concurrent `xcodebuild` processes. If your branch's `origin/main` is stale, pass `READER_DIFF_BASE=<sha>` explicitly.

## Seeing the app

Debug builds include an in-app E2E driver (`#if READER_E2E`, stripped from Release and verified by `Scripts/check-release-driver.sh`) listening on a `0600` Unix socket inside `READER_QA_ROOT` when `READER_TEST_MODE=1`. Follow `.claude/skills/verify/SKILL.md` and `.claude/skills/verify/features/README.md` (mirrored in `.agents/skills/verify` and `.cursor/skills/verify`), driving via `.claude/skills/verify/scripts/reader-verify`.

- Always isolate scripted launches via `Scripts/lib/isolate.sh` (`reader_iso_init`, `reader_iso_launch`, `reader_iso_finish`) with `READER_TEST_MODE=1` (in-memory secrets, zero Keychain access, updater/live-sync off, fake AI via `FakeAITransport`/`FakeCommandRunner` and `$READER_TEST_AI_SCRIPT`, readiness signals via `READER_TEST_SIGNALS`).
- Never use `open -a Reader` or `open 'reader://…'` (LaunchServices can route to the user's running Reader). Always run `$RV cleanup` (even after failures) so scratch `.app` bundles don't linger in LaunchServices.
- Proof of a mutation is the persisted sidecar/vault file on disk after ⌘S (or `reader.sidecar.saved`) plus an unchanged book SHA-256—not a screenshot alone.

## Single Source of Truth & Invariants

- **Edit sources, never generated outputs:** `spec/tokens.json` (`python3 Scripts/gen-tokens.py`), `docs/sync-design/tools/make_schemas.py` (`python3 Scripts/gen-contract.py`), `project.yml` (`Scripts/ci/ensure-xcodeproj.sh`), and `App/Reader/AccessibilityIDs.swift` (typed `AccessibilityID` enum). `Scripts/lint.sh` and CI fail closed on drift, raw string a11y IDs, layer violations, fixed test sleeps, Android asset basename collisions, and stale doc paths.
- **Never write to the book file.** All annotations and state live in the sidecar, vault, or `state.json`; mutating book bytes changes its SHA-256 fingerprint.
- **Sidecar contract & preservation:** Every entry carries one `<!-- reader {sorted compact JSON} -->` comment; unknown keys round-trip through `extras`; unreadable blocks, trailing blank lines, mixed CRLF/LF endings, and EOF bytes must be preserved across saves/merges. Update `README.md` and `docs/sync-design/spec/markdown-mapping.md` if fields change.
- **Vault owned blocks:** Edit only `<!-- reader:begin id=… -->` … `<!-- reader:end -->`. Handwritten prose stays byte-for-byte intact; concept stubs are never overwritten; concurrent edits preserve both copies.
- **Phone tutoring is opt-in.** Use the separately configured private Mac Studio tutor over Tailscale after an explicit question. Do not add provider keys to mobile, send books in the background or reuse sync credentials. Preserve offline lookup, synced notes, word explanations and their metadata.
- **Word IDs:** `w_` + `trimmingCharacters(in: .whitespacesAndNewlines).lowercased()` with no Unicode normalization. Vectors live in `docs/sync-design/spec/fixtures/word-id/normalize.json`.
- **AppKit/WebKit lifecycle:** Use `[weak self]` on closures/observers, detach `PDFDocument` before teardown, and wait on `ReaderSignals` / `wait-settled` instead of sleeps so `DeallocationTests` stays green.
- **Security & CLI boundaries:** App stays unsandboxed with hardened runtime on. CLI runs stay read-only (`claude` uses `--tools Read,Grep,Glob --permission-mode dontAsk`; `codex exec` uses `--sandbox read-only`; never `--dangerously-skip-permissions`). Vault tutoring may write only `learner/`, `learning/`, and `reviews/`.

## Finishing your changes

Work on a branch. Commit your changes and use `./reader finish` to run the PR gate, push and merge. Preview with `./reader finish --dry-run`. The command creates a pull request against `main` or updates the existing one.

**No human review is required by default.** Once required checks pass and GitHub allows the merge, merge the PR into `main` before ending the session unless the user asks otherwise. This includes PRs that trigger releases. If the PR has zero reviews, proceed without asking for a reviewer or separate merge confirmation. Honor any review requirement enforced by GitHub. Never push directly to `main` or move release tags.

**Merging production macOS changes ships to the user's Mac.** `.github/workflows/release-main.yml` builds, signs, and publishes `main-<N>` / `main-latest` whenever `main` changes matching production macOS paths.

## Things that reach outside the repo (ask the user first)

- `Scripts/live-taildrive-sync.sh` (`READER_SYNC_LIVE=1`) hits the live Mac mini sync test server (`127.0.0.1:8789/v1/reader`).
- `Scripts/install-macos-app.sh` quits the user's Reader and replaces `~/Applications/Reader.app`.
- Never drive, focus, or kill the user's running Reader (`pkill Reader` is off-limits). Read secrets only through `SecretStore` (`Packages/ReaderSync/Sources/ReaderSecrets/SecretStore.swift`)—extra direct Keychain reads trigger repeated password prompts after updates.
- Never run live AI APIs or real `agy`/`claude`/`codex` CLIs without explicit user approval (costs money).
- The update-signing public key is pinned in `AppUpdater.swift`, `Scripts/install-macos-app.sh`, and `.github/workflows/release-main.yml`.

## Conventions & Known Drift

- Commit subjects: one imperative sentence (`Add …`, `Fix …`, `Polish …`). Branches: `feat/…` or `fix/…`, merged via PR.
- Swift: 4-space indent; `.swiftlint.yml` (`--strict`) runs in `Scripts/lint.sh`. Put testable logic in `ReaderCore` (`MemoryFileSystem` in `Support.swift` fakes disk).
- Mobile: `*.test.ts` runs under `tsx --test`, `*.jest.ts` under Jest in Node, `*.jest.tsx` under `jest-expo`. Keep `README.md` accurate when formats or behavior change.
- `docs/sync-design/SYNC_SPEC.md` points to the separate server repo; the client follows TailDrive rev 3.2 (`TailDriveAPI.swift`, `apps/mobile/src/sync/NETWORK.md`).
