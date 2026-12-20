# Reader for iPhone and Android

Expo companion app for reading PDF, EPUB, and Markdown (`.md`, `.markdown`, `.mdown`) on iPhone, iPad, and Android—with full desktop feature parity adapted for mobile ergonomics under the **Quiet Editorial Utility** design system (`DESIGN.md`). The shared sync schemas live in `docs/sync-design/spec/`, and the phone keeps its own hand-written copy of the record and anchor types.

## Features

- **Formats:** PDF (PDF.js), EPUB (foliate-js), and Markdown (`.md`, `.markdown`, `.mdown`; offline CommonMark + GFM tables, task lists, footnotes, YAML frontmatter cards, Obsidian callouts, wikilinks, syntax highlighting, native MathML math, TOC, and bundled Mermaid diagrams with Source toggle). Zero CDN dependencies.
- **Highlights & Notes:** Long-press to highlight in 6 shared colors (`spec/tokens.json`), attach passage notes or standalone page notes, 8-second Undo on delete, automatic re-anchoring by quote/prefix/suffix.
- **Word Lookup & Vocabulary:** Look up selected words in context (dictionary + optional AI gloss), automatic word saving with Undo Save, Learned toggle, per-book Words tab, global **All Words Browser**, and Markdown/CSV export.
- **Ask AI (Editorial Margin Scholar):** Flat typographic marginalia with 2pt margin rules, passage focus pin/unpin, quick prompts (`Explain`, `Summarize`, `Key claims`, `Quiz me`), OpenAI & Anthropic providers (API keys stored in `expo-secure-store`), and Save Answer as Note.
- **Navigation, Bookmarks & Marks:** Hierarchical Table of Contents, Go to Page, Back/Forward reading history, one-tap Bookmarks, local marks (`a–z`/`0–9`), and global cross-book marks (`A–Z`).
- **In-Document Find:** Compact Find bar with match counts and Previous/Next stepping across PDF, EPUB, and Markdown.
- **Read Aloud:** Floating/docked TTS player with Play/Pause, ±15s skip, speed presets (`0.75×`–`2.0×`), progress tracking, and Follow Along.
- **Reading Appearance & Themes:** App-wide System/Light/Dark themes plus reading themes (`Original`, `Paper`, `Quiet`, `Night`), font families, font scale, line spacing, margins, justification, PDF Continuous/Single Page layout, zoom, and non-destructive per-page PDF rotation.
- **Notebook & Sync:** Filter by color/search/learned, sort by page/recent, export annotations as Markdown, and sync books, highlights, notes, words, lookups, and reading positions with Mac via TailDrive.

## Run

```bash
cd apps/mobile
npm ci
npm test
npm run typecheck
npm run lint
```

Supported platforms are iOS (iPhone and iPad) and Android. From the repo root, `Scripts/check.sh mobile` runs typecheck, tests, and lint together.

## Silent pacer

Tap **Pace** in a PDF or EPUB to follow the words silently. You can pause, step by sentence, change the speed, or toggle spotlight and gradual speed increases.

## Updates

Scroll to the bottom of Library and tap **Check for updates**, or open **App Updates** in the sync sheet. Older installations without these controls need one manual install of a compatible signed build.

The mobile app checks `mobile-main-latest/manifest.json` on GitHub Releases, verifies the Ed25519 signature (`manifest.json.sig`) against the same pinned public key used by the macOS app, enforces anti-downgrade and trusted URL prefix checks, and on Android downloads the APK with streaming SHA-256 and package-name (`com.reader`) verification before opening Android's native installer (`FileProvider` + `REQUEST_INSTALL_PACKAGES`). On iOS, the sheet displays release notes and opens the GitHub Release page.

### Building and publishing Android releases

To package a release APK locally:

```bash
./Scripts/package-android.sh
```

Automated releases run in `.github/workflows/release-mobile.yml` on pushes to `main` touching `apps/mobile/**`, publishing `mobile-main-<N>` and updating `mobile-main-latest`. Android requires updates to be signed by the same keystore certificate as the installed app. Reuse the original signing key for existing installs. Only generate a keystore for a new distribution. Until signing is configured, pushes warn and skip APK publication. Run **Release mobile** manually on main after configuring the following GitHub repository secrets.

```bash
keytool -genkeypair -v -keystore reader-android-release.keystore \
  -alias reader-release -keyalg RSA -keysize 2048 -validity 10000
base64 -i reader-android-release.keystore | pbcopy
```

- `READER_ANDROID_KEYSTORE_BASE64` (or repo variable `READER_ANDROID_KEYSTORE_PATH` pointing to the keystore file on the self-hosted runner)
- `READER_ANDROID_KEYSTORE_PASSWORD`
- `READER_ANDROID_KEY_ALIAS`
- `READER_ANDROID_KEY_PASSWORD`
