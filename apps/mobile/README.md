# Reader for iPhone and Android

Read PDF, EPUB, Markdown and HTML on a phone or tablet. PDF, EPUB and Markdown can sync to Reader on Mac. The [mobile design system](DESIGN.md) covers the library, reading controls, playback and study tools.

## On the page

Try **A Field Guide to Gravity** in the Library. Select a sentence, choose a color, write a note and tap **Save**. The card stays open until you close it with **×**. Tap the pencil or highlight to reopen it. Markdown and HTML make room after a nearby paragraph when possible. PDF, EPUB and tight spaces use a floating card.

Open **Notebook → Notes** for the book’s notes. **Show passages** reveals the source text. In **Words**, tap a word to expand it and choose **Open in book** to jump to a source. Back restores the expanded row and filters. The Library’s **Words** button searches across books.

Tap the position at the bottom for Contents, bookmarks and marks. Use **…** beside Back for Find, reading appearance, bookmarks, page notes and Silent Pacer. Tap the center of the page to hide or restore the controls.

To connect the optional tutor, follow the [Mac Studio setup](../../Scripts/studio/README.md). In **Library → Settings → Mac Studio tutor**, enter your Mac’s full Tailscale name and choose **Check & save**. Select a passage and tap **… → Ask** in the card, or choose **Explain in context** from a lookup. Sending a question shares the title, location, excerpt, nearby text, question and any preceding exchange with the Studio and its provider. Use **Add to note…** to review the reply before saving. **Stop** ends your wait, though the Mac may finish the request. Reading and notes work with the tutor disconnected.

## Features

- **Formats:** PDF (PDF.js), EPUB (foliate-js), and Markdown (`.md`, `.markdown`, `.mdown`; offline CommonMark + GFM tables, task lists, footnotes, YAML frontmatter cards, Obsidian callouts, wikilinks, syntax highlighting, native MathML math, TOC, and bundled Mermaid diagrams with Source toggle). Zero CDN dependencies.
- **HTML files** (`.html`, `.htm`) open from the Library **Add book** button or the system file picker. Reader shows UTF-8 text, headings, lists, tables, internal links, and embedded raster images in the reading theme. Scripts, page styles, external resources, and sibling files are excluded. HTML books and their annotations stay on this device and are labeled **On this phone only**.
- **Highlights & Notes:** Long-press to highlight in 6 shared colors (`spec/tokens.json`), attach passage notes or standalone page notes, 8-second Undo on delete, automatic re-anchoring by quote/prefix/suffix.
- **Word Lookup & Vocabulary:** Look Up sends the selected word to the dictionary service and saves it with the source sentence. Undo Save, mark words as learned, browse by book or across the library, and export Markdown or CSV. Saved notes and word explanations from the Mac remain available through sync.
- **Navigation, Bookmarks & Marks:** Hierarchical Table of Contents, Go to Page, Back/Forward reading history, bookmarks, local marks (`a–z`/`0–9`), and global cross-book marks (`A–Z`).
- **In-Document Find:** Compact Find bar with match counts and Previous/Next stepping across PDF, EPUB, Markdown, and HTML.
- **Read Aloud:** Native device speech and a docked player with Play/Pause, ±15s skip, speed presets (`0.75×`–`2.0×`), progress tracking, and Follow Along.
- **Reading Appearance & Themes:** App-wide System/Light/Dark themes plus reading themes (`Original`, `Paper`, `Quiet`, `Night`), font families, font scale, line spacing, margins, justification, PDF Continuous/Single Page layout, zoom, and non-destructive per-page PDF rotation.
- **Notebook & Sync:** Filter by color/search/learned, sort by page/recent, export annotations as Markdown, and sync PDF, EPUB, and Markdown books, highlights, notes, words, lookups, and reading positions with Mac via TailDrive.

## Run

```bash
cd apps/mobile
npm ci
npm test
npm run typecheck
npm run lint
```

Supported platforms are iOS (iPhone and iPad) and Android. From the repo root, `Scripts/check.sh mobile` runs typecheck, tests, and lint together.

## Listen and Pace

Tap **Listen** for the device’s speech engine. **Follow** highlights the current passage and moves the document with it. Turn Follow off to browse independently. Pause and resume start at sentence or chunk boundaries. The time display and 15-second skips use estimates. If the voice is unavailable, check the phone’s text-to-speech settings and install a voice.

Tap **… → Silent Pacer** in a PDF, EPUB or Markdown file to follow the words silently. Pause, step by sentence, set words per minute or toggle Spotlight and Ramp. Both players replace the toolbar and pause when Reader leaves the foreground. Close the dock to return to the reading tools. In Markdown, both players start at the heading you chose or near the top of the visible text. They skip front matter and Mermaid diagrams.

Native speech and SVG controls require a fresh native build after upgrading dependencies. Restarting Metro alone cannot add these modules.

## Playback tests

Run these from `apps/mobile`. The Jest budgets also run in the regular mobile checks.

```sh
npm run test:playback
```

The tests exercise the viewer scripts with synthetic pages, text nodes and timers. They check that a 500-page PDF renders nearby pages only, 1,000 words reuse a single text index and overlay, and 10,000 speech progress updates use a bounded number of chunk reads. They also cover closing, interruption, stale callbacks, missing voices, follow, seek and replay.

**Maestro clears Reader data. Use a disposable QA device** with Reader installed and a system voice available. To test an Android debug build, start Metro, reverse its port and pass the host. For a bundled build omit the host and reverse step.

```sh
adb -s "$ANDROID_SERIAL" reverse tcp:8081 tcp:8081
maestro --udid "$ANDROID_SERIAL" test -e APP_ID=com.reader -e METRO_HOST=127.0.0.1:8081 .maestro/playback.yaml
maestro --udid "$IOS_QA_UDID" test -e APP_ID=com.reader.Reader .maestro/playback.yaml
```

The flow waits for a native speech start and a PDF page transition. It exercises both playback docks on the bundled samples. It also runs in `Scripts/phone-e2e.sh`. A passing flow checks callbacks and navigation. It cannot check audible quality or phone temperature.

### Android load and heat

On a dedicated Android test phone, use a release build and a book long enough for the run. Hold device, voice, display brightness, book and starting temperature constant. Sample idle reading, Listen with Follow off and on, and Pace separately. Start each mode before sampling and keep it active for the full run.

```sh
python3 scripts/playback-perf.py --serial "$ANDROID_SERIAL" --samples 60 --interval 5 > pace.jsonl
```

The sampler only reads metrics. It reports Reader RSS, CPU by process group (100% means one core) and Android thermal status when exposed. The WebView number includes other WebView renderers on the device. The speech group defaults to Google TTS, configurable via `--tts-package`. It exits unsuccessfully on app restart or severe thermal status. Set `--max-cpu` and `--max-growth` (MiB) from a same-device baseline to fail regressions. Debug builds and virtual devices are useful for checking instrumentation only. Repeat on hardware before drawing battery or heat conclusions.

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
