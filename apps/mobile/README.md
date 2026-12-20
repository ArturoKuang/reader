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

On Android, scroll to the bottom of Library and tap **Check for updates**, or open **App Updates** in the sync sheet. Older installations without these controls need a manual install. If the old app used a debug certificate, save and verify any local books, notes and unsynced changes before replacing it. Android will reject a direct update signed with a different certificate. TestFlight manages updates for iPhone and iPad builds distributed through Apple.

The Android app checks `mobile-main-latest/manifest.json` on GitHub Releases. It verifies the Ed25519 signature against the same pinned public key used by the macOS app and checks the build number and download URL. Before opening the Android installer it checks the APK's SHA-256 and package name (`com.reader`).

## Automated releases

Production paths on `main` select independent GitHub Actions workflows. Each also supports a manual run against `main`. The Mac workflow publishes to `main-latest`. Mobile changes trigger both workflows below.

### Android

**Release mobile** runs the mobile checks, packages the APK, verifies its package name, version code, release flag, signature and certificate fingerprint, and publishes `mobile-main-<N>` and the signed `mobile-main-latest` manifest. Missing settings or a mismatched certificate fail the release. Keep the original keystore and password backed up separately. Replacing the signing key breaks updates for existing installations.

Use GitHub Actions secrets `READER_ANDROID_KEYSTORE_BASE64` (base64 of the keystore), `READER_ANDROID_KEYSTORE_PASSWORD`, `READER_ANDROID_KEY_ALIAS`, `READER_ANDROID_KEY_PASSWORD` and the shared `READER_UPDATE_SIGNING_KEY`. A runner-local `READER_ANDROID_KEYSTORE_PATH` variable can replace the base64 secret. Set the repository variable `READER_ANDROID_CERT_SHA256` to the release certificate's lowercase SHA-256 digest without separators. Keep private signing files out of the repository.

The runner needs JDK 17 and the Expo project's Android SDK, build tools, CMake and NDK. For development, `Scripts/package-android.sh` can build a debug-signed APK. The `main` channel always requires release credentials.

### iOS and iPadOS

**Release iOS** runs the mobile checks, builds an Xcode Release archive for physical devices and verifies the bundle ID, build number, commit, bundled JavaScript and iPhone/iPad support. With no Apple settings, CI verifies an unsigned archive without uploading it. Partial settings fail the job.

To enable internal TestFlight delivery, set up the `com.reader.Reader` app record in App Store Connect and a team API key with permission to manage signing and upload builds. The release runner needs Xcode 26 or later, CocoaPods and access to Apple automatic signing. Set the GitHub Actions variable `READER_IOS_TEAM_ID` and secrets `READER_ASC_KEY_ID`, `READER_ASC_ISSUER_ID` and `READER_ASC_PRIVATE_KEY` (the full multiline contents of the .p8 file). Run **Release iOS** on `main` or merge the next mobile change. Enable automatic distribution in the internal TestFlight group to deliver processed builds. The workflow does not submit the app for public review.

Run `Scripts/package-ios.sh --verify` locally for the unsigned archive. Both platforms use the commit count as the build number, so rerunning an already uploaded Apple build requires a new commit.
