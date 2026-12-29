# Reader for iPhone and Android

Read PDF, EPUB, Markdown and HTML on a phone or tablet. PDF, EPUB and Markdown can sync to Reader on Mac. The [mobile design system](DESIGN.md) covers the library, reading controls, playback and study tools.

## Library, Notes and Search

**Library** opens on the book you are reading, with the last line you saw. If that was on your Mac, it says so, and the book opens at that line. A book that is not on this phone yet downloads when you tap it. The rest of your books follow as covers. A book shows its title on cloth until you open it on this phone, then its own cover or first page. Sync state and updates are at the end of the page, and move to the top only when they need you.

**Notes** has everything you wrote and every word you kept, from all your books. **By idea** puts notes that share a subject together. The phone sorts them itself and sends nothing. **By book** follows each book’s own order. Tap a note to read it whole, then **Open the book here**.

**Search** looks through your notes, the text of your books, and titles. Tap a line to open the book there. Text is searched in books you have opened on this phone. For the others, Reader searches titles, notes and highlights, and says so.

## On the page

Try **A Field Guide to Gravity** in the Library. Hold a word, or hold and drag to a sentence or a paragraph. Reader offers help for what you selected, and nothing happens until you take it:

| You select | You are offered | You get |
| --- | --- | --- |
| A word | **What it means here** | The dictionary’s meaning, then what the word means in this sentence. **Keep meaning** saves it |
| A sentence | **Say it plainly** | Short quotes from it, each with plain wording. **Another way** tries once more |
| A longer passage | **Show the steps** | The steps of the argument, numbered in the margin beside the sentences they come from. **Fold steps** leaves only the numbers |

Help opens in the line, between the last selected line and the next, and the text goes back to where it was when you close it. On an iPad held sideways it opens beside the page instead, with a line to your passage, and the page moves over to make room. A page you have zoomed in on keeps its place, and help opens in the line. **Ask** answers a question of your own and shows the line it rests on, or says **Beyond this book**. **In my words** hides the explanation so you can write your own. **Compare** then lists what the passage says, and **Keep** saves your note.

If you wrote about something similar before, in this book or another, your own note comes first. Tap it to read it whole and go to its place.

**…** holds the highlight colors, **Select the whole paragraph**, **Write a note**, **Listen from here**, **Copy** and **Share**. A yellow line marks words you wrote about or kept the meaning of, and a dot marks a note on a whole passage. Tap either, or a highlight, to open it. Words you typed are kept however you leave the card. **Cancel** drops a change to a note you already had.

**Connect** on an open note lists your other notes, with other books first. Choose one to connect the two, or choose it again to disconnect. A connected note is shown under yours. Tap it to read it, then **Go to this line** or **Open the book here**. A connection written in another book’s note is removed in that book.

A hollow yellow square in the margin means the page has come back to something you wrote elsewhere. Tap it to read that note. Reader compares words on the phone and sends nothing. The squares are hidden while help is open or the book is being read aloud.

Open **Notes in this book → Notebook** for this book’s highlights, notes and words. **All notes** opens your writing across books. Both destinations stay below the scrolling list. **Show passages** reveals the source text. In **Words**, tap a word to expand it and choose **Open in book** to jump to a source. Back restores the expanded row and filters. **Words** at the top of Notes holds the words from every book.

In Notebook, tap **Bring back in 3 days** under a note or word to add it to review. When it’s due, choose **Review** in Library. Give an answer or think it through, reveal the saved note or word, then rate how well you remembered it. To stop reviewing an item you added on this device, choose **In review · Take out**. The original note or word stays in the book.

If a book already includes a review schedule, choose **In review · Pause here** to stop seeing that item on this device. **Resume review here** restores the latest schedule. Pausing leaves the book and the grades on your other devices alone.

A book has the whole screen. Its controls show for a moment when it opens and leave when you read on. Tap the center of the page to bring them back. With a screen reader on they stay.

- **Contents** lists the chapters, bookmarks and marks. Find, the bookmark for this page, page jump and Back and Forward are here too. On an iPad, tap the title.
- **Listen** reads aloud from the page you are on.
- **Text size and theme** changes the page while you look at it. Silent Pacer is at the end.
- **Notes in this book** lists what you wrote. Tap a note to go to its line. Add a note on the page, or open the full notebook with highlights and words.

Pull a sheet down to close it. After a jump, **Back to where you were** stays for 12 seconds.

When you reopen a Markdown book on this phone or go Back, Reader returns to your scroll position within the section. If the layout has changed enough to put that position in another section, Reader returns to the saved heading.

To connect the optional tutor, follow the [Mac Studio setup](../../Scripts/studio/README.md). In **Library → Settings → Mac Studio tutor**, enter your Mac’s full Tailscale name and choose **Check & save**. Taking help on a passage shares the title, location, passage, nearby text, question and any preceding exchange with the Studio and its provider. Selecting text shares nothing. Closing help ends your wait, though the Mac may finish the request. The dictionary, notes and reading work with the tutor disconnected.

## Features

- **Formats:** PDF (PDF.js), EPUB (foliate-js), and Markdown (`.md`, `.markdown`, `.mdown`; offline CommonMark + GFM tables, task lists, footnotes, YAML frontmatter cards, Obsidian callouts, wikilinks, syntax highlighting, native MathML math, TOC, and bundled Mermaid diagrams with Source toggle). Zero CDN dependencies.
- **HTML files** (`.html`, `.htm`) open from the Library **Add book** button or the system file picker. Reader shows UTF-8 text, headings, lists, tables, internal links, and embedded raster images in the reading theme. Scripts, page styles, external resources, and sibling files are excluded. HTML books and their annotations stay on this device and are labeled **On this phone only**.
- **Help in the line:** Meaning, plain wording or argument steps for what you select, your own earlier notes on the subject, and notes in your own words. Works the same in PDF, EPUB, Markdown and HTML. The page of a PDF is cut between two lines and joined again.
- **Highlights & Notes:** 6 shared colors (`spec/tokens.json`), notes on any passage with or without a highlight, standalone page notes, 8-second Undo on delete, automatic re-anchoring by quote/prefix/suffix.
- **Words & Vocabulary:** **What it means here** sends the selected word to the dictionary service. **Keep meaning** saves it with the source sentence, with Undo. Mark words as learned, browse by book or across the library, and export Markdown or CSV. Saved notes and word explanations from the Mac remain available through sync.
- **Navigation, Bookmarks & Marks:** Hierarchical Table of Contents, Go to Page, Back/Forward reading history, bookmarks, local marks (`a–z`/`0–9`), and global cross-book marks (`A–Z`).
- **In-Document Find:** Compact Find bar with match counts and Previous/Next stepping across PDF, EPUB, Markdown, and HTML.
- **Read Aloud:** Native device speech and a floating player with Play/Pause, steps of one sentence, **Explain this**, speed presets (`0.75×`–`2.0×`), time left, and Follow Along (**Settings → Read Aloud**).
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

The help card is written in TypeScript under `src/viewer` and bundled into the book pages. After changing it, or anything it imports from `src/shared`, run `npm run build:viewer` and commit `src/reader/helpViewer.generated.ts`. A test fails when the bundle is out of date.

Supported platforms are iOS (iPhone and iPad) and Android. From the repo root, `Scripts/check.sh mobile` runs typecheck, tests, and lint together.

## Listen and Pace

Tap **Listen** for the device’s speech engine. Step back or forward a sentence. When a sentence loses you, tap **Explain this**: listening pauses and help opens for that sentence. The page highlights the sentence and moves with it, unless you turn that off in **Settings → Read Aloud**. Pausing and resuming start at the beginning of a sentence. The time left is an estimate. If the voice is unavailable, check the phone’s text-to-speech settings and install a voice.

Tap **Text size and theme → Silent Pacer** in a PDF, EPUB or Markdown file to follow the words silently. Pause, step by sentence, set words per minute or toggle Spotlight and Ramp. Both players take the place of the dock and pause when Reader leaves the foreground. Close the player to return to the reading tools. In Markdown, both players start at the heading you chose or near the top of the visible text. They skip front matter and Mermaid diagrams.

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

On Android, scroll to the end of the Library and tap **Updates**, or open **App Updates** in the sync sheet. Older installations without these controls need a manual install. If the old app used a debug certificate, save and verify any local books, notes and unsynced changes before replacing it. Android will reject a direct update signed with a different certificate. TestFlight manages updates for iPhone and iPad builds distributed through Apple.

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
