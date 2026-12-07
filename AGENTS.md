This codebase is yours: what it's for and how it's built are your call, and you'll keep building on it.

# Working in this repo

Reader is a native macOS app for reading PDF, EPUB, and Markdown, with notes, looked-up words, highlights, marks, Read Aloud, and AI questions. Notes are stored as Markdown next to the book (a `.reader` package) or inside an Obsidian vault. A phone companion app (Expo) and a Mac sync client talk to a sync server on the user's Mac mini. The server lives in another repository.

`README.md` describes features and the on-disk formats for people. This file is how to change the code safely. Read both before a large change.

## Map

| Path | What it is | How it is checked |
| --- | --- | --- |
| `App/Reader/` | AppKit + SwiftUI shell: windows, `PDFView`, `WKWebView`, menus, TTS UI, sync UI, updater UI | `Scripts/check.sh app` (compile), `Scripts/check.sh apptest`, `Scripts/smoke-test.sh` |
| `Packages/ReaderCore/` | Pure Foundation-only logic split into 6 compiler-enforced acyclic targets (`ReaderModels`, `ReaderFormats`, `ReaderStorage`, `ReaderAI`, `ReaderTTS`, `ReaderUpdater`) re-exported via umbrella `ReaderCore` | `Scripts/check.sh core` (~6 s) |
| `Packages/ReaderSync/` | Mac sync client (`ReaderSync`: SQLite outbox, TailDrive `/v1/reader` HTTP client, conflict resolution) + standalone `ReaderSecrets` keychain store | `Scripts/check.sh sync` (~5 s; live test skips) |
| `Packages/ReaderKokoro/` | Re-exports FluidAudio (Kokoro TTS model). No code of its own | Built by `Scripts/check.sh app` |
| `Packages/ReaderTestSupport/` | Test-only corpus manifest types, path resolution, SHA-256 hashing, and `BookHashGuard`. Foundation + CryptoKit only | `Scripts/check.sh corpus` |
| `testdata/corpus/` | Deterministic Tier S test books and `manifest.json` | `Scripts/check.sh corpus` |
| `apps/mobile/` | Expo / React Native phone app with ESLint-enforced acyclic layers (`contract` → `shared` → `highlight` → `sync` → `reader` → `library`/`notebook` → `search` → `ui`) and `test-support/sync-mock/` outside `src/` | `Scripts/check.sh mobile` |
| `docs/sync-design/` | Sync spec pointers, schema generator (`tools/make_schemas.py`), fixtures, and validator (`tools/validate.py`) | `Scripts/check.sh spec` |
| `spec/tokens.json` | Design tokens shared by Mac and phone (highlight palette, sync chip) | Parity tests in `core` and `mobile` |
| `Scripts/` | `check.sh` (all checks), `lint.sh` (gitleaks, shellcheck, swiftlint, import/layer guards), `smoke-test.sh` (isolated launch), packaging, release signing, installer, live sync test | — |
| `project.yml` | XcodeGen spec (including offline `mermaid.min.js.gz` unpack phase). `Reader.xcodeproj` is generated from it, gitignored, and never hand-edited | — |

### Where to change what

- **Sidecar files** (`notes.md`, `highlights.md`, `words.md`, `marks.md`, `state.json`): `ReaderStorage/Sidecar.swift`, `MarkdownDocuments.swift`, `Annotations.swift`, `ReaderModels/JSONValue.swift` (`ReaderComment`), `Models.swift`.
- **Anchoring and re-anchoring**: `ReaderStorage/Reanchor.swift`, `ReaderModels/EPUBCFI.swift`. EPUB reading: `ReaderFormats/EPUB.swift`, `ZipArchive.swift`.
- **Obsidian vault mode**: `ReaderStorage/Vault.swift`, `VaultNotes.swift`, `VaultAnnotationSync.swift`, `OwnedBlocks.swift`, `VocabularyFile.swift`, `Concepts.swift`, `ReaderAI/Tutor.swift`. App side: `App/Reader/VaultCoordinator.swift` (wired via `VaultSessionBridge`).
- **Words, lookups, export**: `ReaderStorage/Words.swift`. **Marks and Back/Forward**: `ReaderStorage/Marks.swift`. **Find**: `ReaderModels/FindSelection.swift`.
- **AI providers, prompts, CLI flags**: `ReaderAI/AI.swift`, `Prompt.swift`, `Tutor.swift`, `AIRouter.swift`, `FastLookupRouter.swift`. The exact `claude`/`codex` argument lists are asserted in `CoreTests.swift`.
- **Markdown as a document**: `ReaderFormats/MarkdownParser.swift`, `MarkdownModel.swift`, `MarkdownHTMLRenderer.swift`, `MarkdownStyles.swift`, `MarkdownWikiLinkResolver.swift`, `SyntaxHighlighter.swift`, `LaTeXMathRenderer.swift`. App side: `WebDocumentContainerViewController.swift`, `LocalAssetSchemeHandler.swift`, `MarkdownFileWatcher.swift`.
- **Read Aloud**: `ReaderTTS/TTSModels.swift`, `TTSTextPlanner.swift`, `KokoroTTS.swift`. App `TTSEngine.swift`, `TTSPlayerView.swift`, `TTSBridge.swift`, `KokoroEngineService.swift`, `PDFTTSOverlay.swift`, `WebTTSScript.swift`, `*+TTS.swift`.
- **Window and document**: `ReaderDocument.swift` (`NSDocument`), `ReaderSession.swift` (one open book's state and actions), `ReaderWindowController.swift`, `PDFContainerViewController.swift`, `PaneHostController.swift` (side-by-side panes), `Views.swift` (SwiftUI sidebar, inspector, welcome). Menus and shortcuts: `AppDelegate.buildMenu()`.
- **Selection UI**: `SelectionBar.swift`, `NotePopover.swift`, `HighlightContextMenu.swift`, `AnnotationBrowser.swift`.
- **Sync & Secrets**: `Packages/ReaderSync` (`ReaderSync` + `ReaderSecrets`), `App/Reader/Sync/`, phone `apps/mobile/src/sync/`, contract in `docs/sync-design/spec/`.
- **Updates and releases**: `ReaderUpdater/Updater.swift`, `App/Reader/Updater/`, `Scripts/package-macos.sh`, `Scripts/sign-manifest.swift`, `Scripts/install-macos-app.sh`, `.github/workflows/release-main.yml`.

## Checks

One command picks the checks from the files you changed relative to `origin/main`:

```bash
Scripts/check.sh            # auto: pick checks from changed files
Scripts/check.sh pr         # PR tier: fast checks in parallel + diff-selected GUI checks
Scripts/check.sh all        # everything (fast checks in parallel + app + apptest)
Scripts/check.sh core app   # only these
Scripts/lint.sh             # gitleaks, shellcheck, swiftlint, import & layer boundary checks
Scripts/smoke-test.sh       # unit tests + Debug build + isolated launch smoke proof
```

| Check | Runs | Picked by changes under |
| --- | --- | --- |
| `core` | `swift test` in `Packages/ReaderCore` (including `PerformanceBudgetTests`, `TokenParityTests`, `FormalPropertyTests`) | `Packages/ReaderCore/`, `spec/`, `docs/sync-design/spec/fixtures/` |
| `sync` | `swift test` in `Packages/ReaderSync` (including `ReaderSecrets` & `FormalSyncHarnessTests`) | `Packages/ReaderCore/`, `Packages/ReaderSync/`, `docs/sync-design/spec/fixtures/` |
| `mobile` | `tsc` (app + `tsconfig.scripts.json`), `tsx --test` (including `src/formal/`), `jest`, `eslint` (with layer rules) | `apps/mobile/`, `spec/`, `docs/sync-design/spec/fixtures/` |
| `spec` | `validate.py` (dynamically generates schemas via `make_schemas.py` and validates fixtures) | `docs/sync-design/` |
| `corpus` | `swift test` in `Packages/ReaderTestSupport` (verifies Tier S corpus hashes) | `testdata/`, `Packages/ReaderTestSupport/` |
| `synce2e` | `Scripts/synce2e.sh` (HTTP fake server with `FAKE_VALIDATE=1`, `FakeServerIntegrationTests`, real Swift↔Phone two-client flow) | `Packages/ReaderSync/`, `apps/mobile/src/sync/`, `apps/mobile/scripts/fake-sync-server.ts`, `docs/sync-design/spec/` |
| `app` | `xcodegen generate` + Debug & Release `xcodebuild` into `build/` + `Scripts/check-release-driver.sh` (verifies zero test-mode/E2E symbols in Release) | `App/`, `project.yml`, `Scripts/check-release-driver.sh`, any Swift package |
| `apptest` | `Scripts/apptest.sh` (hosted `ReaderAppTests`: corpus integration across storage modes, AI fakes, vault edit/link/unlink, Read Aloud, Markdown live reload, broken books, deep links, termination flush, deallocation checks) | `App/ReaderAppTests/`, `Scripts/apptest.sh`, `App/Reader/`, `project.yml`, `testdata/` |

It prints one line per check and only the error lines of a failure. Full logs go to `$TMPDIR/reader-check/`. A check whose tools are missing shows `SKIP … not verified`. That is not a pass, so say so in your report.

**CI & Hooks:** every pull request to `main` runs unified, diff-aware `.github/workflows/checks.yml` on `mac-studio`: `Scripts/lint.sh`, parallel fast checks (`core`, `sync`, `mobile`, `spec`, `corpus`, `synce2e`), diff-selected `app` and `apptest`, and a Job Summary table. Persistent runner caches (`Scripts/ci/setup-caches.sh`) live under `~/ci/reader-cache`. Install local pre-commit/pre-push hooks once with `./Scripts/install-hooks.sh` (runs `Scripts/lint.sh`). Releases happen only in `release-main.yml` on `macmini-ci` using an explicit `paths:` allowlist for macOS production sources.

Setup the checks need:

- Xcode (Swift 5.9+; the TTS package needs Swift 6.2 and macOS 15) and `brew install xcodegen`.
- `npm ci --prefix apps/mobile` once, for `mobile` (`postinstall` runs `scripts/sync-vendor.mjs` to populate gitignored `assets/vendor/`).
- For `spec`: `pip install jsonschema referencing`, or point `READER_SPEC_PYTHON` at a venv's `python` that has them.

**From a sandboxed agent shell** (Claude Code, Codex, and other macOS Seatbelt sandboxes): SwiftPM, `xcodebuild`, and `tsx` cannot run inside the sandbox. SwiftPM fails with `sandbox-exec: sandbox_apply: Operation not permitted` or `You don't have permission to save the file "output-file-map.json"`. `tsx` fails with `listen EPERM`. Those are sandbox failures, not code failures, and `check.sh` reports them as such. Run it with the sandbox off. If `npm ci` fails with `EPERM` on `~/.npm`, add `--cache "$TMPDIR/npm-cache"`.

A change is done when `Scripts/check.sh` passes, new logic in `ReaderCore` or `ReaderSync` has tests, and a UI change has been seen running.

## Seeing the app

Debug builds include an in-app E2E driver (`#if READER_E2E`, stripped from Release builds) listening on a `0600` Unix domain socket inside `READER_QA_ROOT` when `READER_TEST_MODE=1`, alongside kebab-case accessibility identifiers in `App/Reader/AccessibilityIDs.swift`. The project verification skill and user-facing feature maps live in `.claude/skills/verify/SKILL.md` and `.claude/skills/verify/features/README.md` (with symlinks in `.agents/skills/verify` and `.cursor/skills/verify`); use `.claude/skills/verify/scripts/reader-verify` to drive the app interactively and `/maintain-verification-skill` to keep the feature maps in sync as the app changes.

- `Scripts/check.sh apptest` runs hosted `ReaderAppTests` inside an isolated Debug host app (corpus integration, AI fakes, vault edit/link/unlink, Read Aloud, Markdown live reload, broken books, `reader://` deep links, termination flush, and deallocation checks).
- `Scripts/smoke-test.sh` runs `ReaderCore` and `ReaderSync` tests, builds Debug `Reader.app`, and drives an isolated launch via `Scripts/lib/isolate.sh` + the Debug E2E socket (proving isolated launch, `reader.page.firstDrawn`, unchanged book SHA-256, and scratch cleanup). Use it to prove the app still starts.
- Scripted launches source `Scripts/lib/isolate.sh` (`reader_iso_init`, `reader_iso_launch`, `reader_iso_finish`) instead of copying the isolation. To launch by hand, copy it: a unique `PRODUCT_BUNDLE_IDENTIFIER`, `CFFIXED_USER_HOME`, `READER_QA_ROOT`, `READER_QA_SUPPORT`, and `READER_QA_CACHES` pointing into a scratch folder, and `-ApplePersistenceIgnoreState YES`. Without them, the build shares the user's library index, global marks, settings, and saved window state.
- Set `READER_TEST_MODE=1` (with `READER_QA_ROOT`, `READER_QA_SUPPORT`, and `READER_QA_CACHES` inside the scratch root; the app fails closed otherwise) to run against `AppEnvironment`'s test configuration: in-memory secrets (zero Keychain access), updater disabled, sync off unless `READER_TEST_SYNC_URL` is set, system-voice TTS unless `READER_TEST_KOKORO_MODELS` points at a read-only model folder, no CLI discovery, no welcome window, and no first-run tips. Set `READER_TEST_SIGNALS=<path>` to append readiness signals (`reader.document.opened`, `reader.page.firstDrawn`, `reader.annotations.painted`, `reader.bookText.ready`, `reader.sidecar.saved`, `reader.tts.firstAudio`) as JSON lines.
- Never use `open -a Reader` or `open 'reader://…'`. LaunchServices can hand them to the user's own running Reader.
- Proof of a feature is the sidecar file on disk after ⌘S, plus an unchanged `shasum` of the book. A toast or screenshot alone is not proof.
- In `READER_TEST_MODE=1`, AI requests and CLI providers route through `FakeAITransport` and `FakeCommandRunner` (scriptable via `$READER_TEST_AI_SCRIPT` JSON or in-process in tests) with zero network or `agy`/`claude`/`codex` runs. Outside test mode, API providers use the user's keychain keys and CLI providers run the real `agy`/`claude`/`codex`; both cost money, so do not run live AI without the user's OK.

## Invariants

- **Never write to the book file.** Highlights, rotation, bookmarks, and notes live in the sidecar, vault, or `state.json`. Changing the book's bytes changes its fingerprint and makes every entry re-anchor.
- **The sidecar format is a user-facing contract.** Each entry carries one `<!-- reader {sorted compact JSON} -->` comment; unknown keys round-trip through `extras`; a block without a comment is ignored and reported. If you change a field, update `README.md`, `docs/sync-design/spec/markdown-mapping.md`, and the round-trip tests together.
- **Vault mode edits only blocks Reader owns** (`<!-- reader:begin id=… -->` … `<!-- reader:end -->`). Hand-written text stays byte for byte. Concept stubs are never overwritten. External edits win when only one side changed; when both changed, both copies are kept.
- **Highlight colors are numbers 1–6 in a fixed order.** `HighlightPalette` in `ReaderModels/Models.swift`, `spec/tokens.json`, and `apps/mobile/src/ui/tokens.ts` must agree (verified by `TokenParityTests` and `tokens.jest.ts`).
- **Word ids** are `w_` + `trimmingCharacters(in: .whitespacesAndNewlines).lowercased()`, with no Unicode normalization. Vectors live in `docs/sync-design/spec/fixtures/word-id/normalize.json`.
- **ReaderCore imports only Foundation** (plus zlib), never AppKit, PDFKit, or SwiftUI, so its tests run without the app. Enforced by `Scripts/lint.sh`.
- **The app is not sandboxed and must stay that way.** It runs `claude`/`codex` and writes next to books in any folder. The hardened runtime stays on.
- **CLI runs stay read-only.** `claude` gets `--tools Read,Grep,Glob` and `--permission-mode dontAsk`; `codex exec` gets `--sandbox read-only`. Do not add `--dangerously-skip-permissions`. Vault tutoring is the one exception: it may write only `learner/`, `learning/`, and `reviews/`.
- **Phone types are hand-written copies** of the Swift models (`apps/mobile/src/contract/`, `apps/mobile/src/sync/wire.ts`). Change Swift and TypeScript in the same change.
- **The JSON schemas are generated on demand** by `docs/sync-design/tools/make_schemas.py` during `validate.py` and `Scripts/synce2e.sh`. Edit `make_schemas.py`, never commit generated `*.schema.json` files.

## Things that reach outside the repo (ask the user first)

- **Merging to `main` ships to the user's Mac.** `.github/workflows/release-main.yml` runs on pushes to `main` matching its explicit `paths:` allowlist (`App/Reader/**`, `Packages/ReaderCore/Sources/**`, `Packages/ReaderSync/Sources/**`, `Packages/ReaderKokoro/**`, `project.yml`, `Scripts/package-macos.sh`, `Scripts/sign-manifest.swift`, `Scripts/check-release-driver.sh`). It builds, signs, and publishes `main-<N>`, then moves `main-latest`. The installed app checks `main-latest` in the background, stages the update, and swaps it in silently on quit. Work on a branch and open a PR. Do not push to `main` or move release tags.
- `Scripts/live-taildrive-sync.sh` (`READER_SYNC_LIVE=1`) talks to the real sync test server on the Mac mini (`127.0.0.1:8789/v1/reader`).
- `Scripts/install-macos-app.sh` quits the running Reader and replaces `~/Applications/Reader.app`.
- The user's own Reader is often running. Never drive, focus, or kill it (`pkill Reader` is off-limits). Their data is in `~/Library/Application Support/Reader/` and in the login keychain (service `com.reader.Reader`: the combined `reader.secrets` item, plus the older `openai`, `anthropic`, and `taildrive.*` items). Read secrets only through `SecretStore` (`Packages/ReaderSync/Sources/ReaderSecrets/SecretStore.swift`): it reads the keychain once per launch, and every extra direct read is another password prompt for the user after each update.
- The update-signing public key is pinned in `AppUpdater.swift`, `install-macos-app.sh`, and the workflow. Changing it breaks updates for every installed copy.

## Conventions

- Commit subjects are one imperative sentence: `Add …`, `Fix …`, `Polish …`. Branches are `feat/…` or similar, merged into `main` through a PR.
- Swift: 4-space indent, no formatter or linter configured. Match the surrounding file. Put testable logic in `ReaderCore` and test it with XCTest. `MemoryFileSystem` in `Tests/ReaderCoreTests/Support.swift` fakes the disk.
- Mobile: `*.test.ts` files run under `tsx --test` (Node's runner), `*.jest.ts` under Jest in Node, `*.jest.tsx` under `jest-expo`. Maestro flows in `apps/mobile/.maestro/` need an emulator.
- Keep `README.md` true when behavior or a file format changes. It is the user's spec for the formats.

## Known drift

- `docs/sync-design/SYNC_SPEC.md` was written for the server project. Its `Packages/SyncServer/` and `spec/gen.sh` are not in this repo, and its `spec/…` paths mean `docs/sync-design/spec/…` here. The client in this repo follows the TailDrive rev 3.2 API (`TailDriveAPI.swift`, `apps/mobile/src/sync/NETWORK.md`).
- The phone's contract types are still hand-written. No codegen from the schemas exists yet.
