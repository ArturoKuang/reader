# Reader

Reader is a native macOS app for reading PDF, EPUB, Markdown, and HTML files. It keeps Preview’s viewing behavior — sidebar modes, continuous scroll, single page, two pages, pinch zoom — and adds a side panel for notes, looked-up words, highlights, and AI.

The app is not sandboxed. It is meant to be signed with a Developer ID and notarized for direct download, not shipped on the Mac App Store. That is what lets it launch the `agy`, `claude`, and `codex` command-line tools and write a notes package next to a book in any folder.

## Build and run on a Mac

You need Xcode 26 or later (Swift 6.2; Reader runs on macOS 15 or later, Apple silicon) and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
brew install xcodegen
xcodegen generate
open Reader.xcodeproj
```

Run the **Reader** scheme. The target is ad-hoc signed (`CODE_SIGN_IDENTITY = -`) with the hardened runtime and **no App Sandbox**, so it runs locally without a Developer ID. For distribution, sign with your Developer ID and notarize; do not turn the sandbox on.

To make Reader the default app for any supported file type, use Finder → Get Info → Open with. Reader registers as an alternate viewer, so your current default stays in place.

### API keys

Open **Reader → Settings…** (⌘,).

- **ChatGPT** uses the OpenAI API. Paste an API key; it is stored in the login keychain. The default model is `gpt-4.1`. Change it if your account uses another name.
- **Claude** uses the Anthropic API the same way. The default model is `claude-sonnet-4-5`.
- Keys are not written to `settings.json`.

All of Reader's secrets (both API keys and the Mac mini sync credential) live in one keychain item: service `com.reader.Reader`, account `reader.secrets`, a JSON object keyed `openai`, `anthropic`, and `taildrive.credential`. Reader reads it once per launch, and only when something needs a secret, so a new build asks for keychain access once. Builds before this kept one item per account; the first launch copies those into the combined item and leaves them in place. Removing a key in Settings removes the old item too. The sync device and server ids are kept in the sync database, not the keychain.

The release build is ad-hoc signed, so macOS treats each update as a new app and asks again the first time it reads the item. Choose **Always Allow** to stop the prompts until the next update.

Look Up starts with the on-device dictionary. **What it means here** asks the tutor. Agy (`agy`) is the default for help and for Ask AI. Pick another provider in Settings, or just for one question in the Ask AI panel. To explain a passage, Reader sends that passage and the text around it. For a follow-up question or Ask AI, it sends the book. It does this as soon as you ask, without a confirmation step, and never before.

### Agy, Claude Code, and Codex

Install and sign in to the tools themselves (`agy`, `claude` / `claude auth`, and `codex`). Reader does not collect those logins.

Settings → **Detect installed CLIs** asks your login shell (`zsh -lc 'command -v …'`) because an app opened from the Dock does not see Homebrew’s PATH. You can also type a path by hand.

What Reader actually runs (checked against the public CLI docs, not guessed from the design draft):

```bash
agy --print "Answer the question in focus.md. Use book.txt for context and cite pages. Do not modify any files." \
  --output-format stream-json \
  --disable-slash-commands \
  --settings '{"agentMode":"","toolPermission":"request-review","permissions":{"deny":["write_file(*)","command(*)","mcp(*)","read_url(*)","execute_url(*)","download_url(*)"]}}' \
  --model gemini-4-neon

claude --print --verbose --output-format stream-json \
  --permission-mode dontAsk \
  --tools Read,Grep,Glob \
  --allowedTools Read,Grep,Glob \
  -- "Answer the question in focus.md. Use book.txt for context and cite pages. Do not modify any files."

codex exec --sandbox read-only -c 'approval_policy="never"' \
  --skip-git-repo-check --ephemeral --json \
  -C "$TMP" "Answer the question in focus.md. Use book.txt for context and cite pages. Do not modify any files."
```

Why this differs from the draft:

- `--allowedTools` auto-approves tools. It does **not** limit which tools exist. `--tools` is what restricts Claude Code to Read, Grep, and Glob.
- `--print` is the long form of `-p`.
- `stream-json` requires `--verbose`, so the panel can read events as they arrive.
- `--permission-mode dontAsk` refuses anything that would pop a dialog Reader cannot answer. `--dangerously-skip-permissions` is not used.
- `--` ends the variadic tool flags so the prompt is not swallowed as another tool name.
- `codex exec` is the non-interactive command. `-c approval_policy="never"` stops it waiting for a person; current `codex exec` rejects `--ask-for-approval`. `--skip-git-repo-check` is required because the temp folder is not a git repo. `--ephemeral` skips session rollout files. `--json` is JSONL. `-C` is the documented short form of `--cd`. `--full-auto` is not used; current docs say it is no longer supported.

Each run gets a fresh temp folder with `book.txt` (the whole book, with page or section markers), `focus.md` (the selection and the question), and a symlink to the original file. Stop ends the process.

If a book is longer than the model’s context window, API providers get the current section in full plus passages that overlap the question, and the answer label says so. The CLI providers still receive the whole `book.txt`.

## Tests

For a new worktree, run `./reader setup`, then `./reader doctor`. Use `./reader describe` to find focused test and verification commands. See the [development workflow](docs/development.md) for PR checks, merging and benchmarks.

The storage, anchors, word list, export, prompts, and CLI argument builders live in `Packages/ReaderCore` and do not import AppKit or PDFKit. The Mac sync client is `Packages/ReaderSync`.

```bash
Scripts/check.sh        # the checks for what changed since origin/main
Scripts/check.sh all    # ReaderCore, ReaderSync, the phone app, the sync spec, and an app build
```

Or run one package directly: `swift test --package-path Packages/ReaderCore`. Swift 5.9 or later. On Linux ReaderCore links libz (`zlib1g-dev`). `Scripts/smoke-test.sh` also builds the app and launches it in isolation against a throwaway PDF. `AGENTS.md` lists what each check covers.

## How a book is stored

Next to `MyBook.pdf` Reader creates `MyBook.reader`. Finder shows that folder as one package because the app exports the UTI `com.reader.sidecar` (`com.apple.package`, extension `reader`). The app id is `com.reader.Reader`.

Inside the package:

| File | Contents |
| --- | --- |
| `notes.md` | Passage notes and page notes |
| `words.md` | Lookups: word, definition, in-context explanation, every sentence |
| `highlights.md` | Colors 1–6, quote, prefix, suffix, optional PDF rects |
| `marks.md` | Lowercase (and digit / punctuation) vim marks for this book |
| `state.json` | Last page, zoom, sidebar, panel tab, rotation, bookmarks |
| `learning.json` | Re-entry cue state, unfinished Honest Check drafts, chapter recall and connection drafts, note links, and FSRS-6 review cards (stored as `.reader-learning.json` in vault mode) |

Every entry has a `<!-- reader {…} -->` comment with an id, a page, EPUB CFI, or section anchor (`mdloc` for Markdown and HTML), the quote, and a little text before and after. The comment is the machine-readable anchor; the Markdown around it is for you. An entry with a missing or damaged comment is ignored, reported as a warning, and preserved verbatim in the file across saves so hand-edited text is never discarded. Deleting a block deletes it in Reader. If you edit a sidecar file outside Reader while the book is open, saving detects the on-disk changes and merges them by entry id: outside edits win when only the file changed, both copies are kept when both sides edited the same entry, and deletions on either side are respected.

Each file’s front matter stores `fingerprint: sha256:…` of the book bytes, plus `pdf-id` or `epub-id` when those survive a small edit. `~/Library/Application Support/Reader/index.json` remembers where each fingerprint was last seen. For the Library it also keeps when you last read the book (`read`), the line at the top of the page (`line`), its chapter (`section`), and whether you removed the book from the Library (`hidden`).

| What happened | What Reader does |
| --- | --- |
| Book and package renamed or moved together | Nothing. They stay paired. |
| Only the book was renamed | Finds the sibling package with the same fingerprint and renames it, with a banner. |
| Only the book was moved | Offers to move the package next to the book. |
| Same PDF id or EPUB id, different bytes | Updates the fingerprint (a small edit). |
| Different file entirely | Asks to re-anchor. Each entry is found again by its quote; anything left over is listed. |
| The folder cannot be written | Tries to create the package. If that fails, saves under `~/Library/Application Support/Reader/Sidecars/<sha256>.reader` and says so. |

Global vim marks (A–Z) live in `~/Library/Application Support/Reader/global-marks.md`, not in the sidecar. There is no git history of sidecars. Git is only for this source tree.

A note can be connected to other notes, in this book or another. Each connection is a plain line at the end of the note, `↔ [the other note’s first words](reader://open?path=…&id=…&fp=…)`. It is written in one of the two notes and shown on both.

A word is saved when you choose **Keep meaning** (word, definition, what it means here, sentence, section, page or CFI). ⌘Z takes it back. **File → Export All Words…** (⇧⌘E) reads every sidecar in the index and writes one alphabetical Markdown file, or CSV if you choose a `.csv` name. Books the index can no longer find are listed.

## Reading

Open the Library with **Window → Library** (⇧⌘1) or the books button in a reading window. The book you read last comes first, with the line you stopped at. If you read on somewhere else, it shows that line and says **last read on your phone**, and the book opens there. Back returns to where this Mac was. Below it are the books you have opened, with their own covers where they have one. **Remove from Library** hides a book and leaves its file and notes alone. The book comes back when you open it again.

**Notes from Every Book** (⇧⌘2) shows your notes **By idea** or **By book**. An idea is a group of notes that share words. Reader finds these on your Mac without AI. Click a note to read it with its passage, then choose **Open the book here**. The search field looks through your notes, your books' titles and the text inside them, and opens a book at the line it found.

Try **A Field Guide to Gravity**, the same illustrated chapter as on the phone. The Library makes a local copy the first time you open the sample. You can keep notes on it. That copy stays on the Mac.

New books open with the page in focus. The strip under the page opens Contents, jumps to a location or toggles a bookmark. The toolbar has the sidebar, the Library, **Listen**, text size and theme, and **Notes**. Back and Forward appear once you have jumped somewhere. Sync and the vault appear there only when they need you. The Library always shows how sync is doing. The Notes panel keeps all the book’s highlights and notes together. Search, filter by color or select notes only. Use **Show passages** to read the quotations alongside them. Reader remembers your sidebar choices for each book.

Select anything you are stuck on and press Return. A word gets its meaning in that sentence. A sentence gets its hardest parts, each beside plain wording. A paragraph gets the steps of its argument, numbered in the margin. The page moves over and the answer sits beside it, and closing with Escape puts the page back. **Another way** gives an everyday example. **Ask** takes a follow-up question and can point to the line that answers it. Nothing is sent until you ask. If you wrote about the same subject before, in this book or another, that note is shown first.

Select a passage and choose **Note** to write without asking the tutor. If you already have an explanation, **In my words** hides it while you write. **Compare** lists what the passage says next to your words. **Keep** saves the note. If you asked a question, it becomes the note’s first line in bold. **⋯** has the highlight colors, **Select the Whole Paragraph**, **Write a Note**, **Listen from Here** and **Copy**. To turn the card off, open Settings and clear **Offer help when selecting text**.

Your notes are yellow. A thin yellow line runs under the words a note is about, and the note itself sits in the margin beside them. A note on a whole paragraph has no line. If the margin notes are hidden, a small square marks it instead. A word you kept has the same line: click it to see its meaning again, or to remove it. **View → Show Notes in Margin** (⌥⌘E) hides the margin notes, and the lines stay.

When a line touches something you wrote earlier, in another book or well before this page, a small hollow square appears beside it. Point at it to see which sentence it means. Click it to read your note, then **Go to this line** or **Open the book here**. In a long preview, scroll or use Page Up, Page Down, Home and End. The book title and the button stay in sight. Follow a connected note in the same preview and use the back arrow to return.

Each note comes back at most once in a book, where it fits best. Reader finds these lines by comparing words on your Mac. No AI is involved. The squares step aside while help or Read Aloud is open.

**Connect** on a note lists your other notes, with other books first. Choose one to connect the two, or choose it again to disconnect. To remove a connection that was written in another book’s note, open that book.

Click a note’s line or its margin card to unfold it. **Edit** changes the words and the question above them, and shows the color controls if the passage is also highlighted. **Save** leaves the card open, and **×** or Escape closes it. Notes also save as you type. To ask about the source, choose **… → Ask About Passage…** and enter a question. In **Words**, expand a row to see its definition and sentence together. **Full definition** reveals long entries in place. **Open in book** or **Go to Page** returns to a passage. Cards unfold and sidebars slide, respecting Reduce Motion. See the [Mac design and screenshots](docs/tutor-design/DESKTOP.md) and [cross-platform spec](docs/tutor-design/PRODUCTION.md).

The [phone companion](apps/mobile/README.md) can optionally reach a [private Mac Studio tutor](Scripts/studio/README.md) over Tailscale. It uses a separate address from sync and sends an excerpt only when you ask a question.

The center of the window is a `PDFView`. Pinch zoom, ⌘+ / ⌥⌘−, continuous scroll, and single- or two-page layout are PDFKit’s. Reader does not reimplement scrolling.

The sidebar button’s chevron matches Preview:

Hide Sidebar, Thumbnails, Table of Contents, Highlights and Notes, Bookmarks, Contact Sheet, then Continuous Scroll, Single Page, Two Pages.

Highlights and Notes in the sidebar is the Preview-style annotation list. The right-hand inspector (Notes, Words, Highlights, Ask AI) stays as well.

The title bar subtitle is `Page N of M`, and `Page N of M — Edited` while sidecar changes are unsaved. Autosave writes the sidecar and leaves the original file untouched. Rotation and bookmarks are stored in `state.json` and applied in memory, so the book file itself is left alone.

EPUB is a `WKWebView`, not Readium. Readium’s navigator is a large UIKit-centered stack, it does not build on Linux where the core tests run, and it wants to own the view. Reader needs Preview’s chrome (sidebar modes, contact sheet, our inspector), so the app owns the view. `ReaderCore` unzips the EPUB, reads the package and the nav or NCX, extracts text, and round-trips a CFI subset (`epubcfi(/6/<spine-step>!…)` plus character offsets). The quote, prefix, and suffix are what re-anchoring uses if the CFI goes stale. Zoom (⌘+ / ⌘− and trackpad pinch) changes the font size. “Pages” are spine items.

Markdown uses the same web view. Fenced ` ```mermaid ` blocks (any letter case) are drawn as diagrams by a pinned copy of Mermaid bundled in the app (`App/Reader/Resources/Mermaid/`, refreshed only with `Scripts/update-mermaid.sh`). Nothing is fetched from the network: the page's Content-Security-Policy allows inline scripts and Reader's own `reader-asset:` scheme, and Mermaid runs with `securityLevel: 'strict'`, so diagram text cannot run script or restyle the page. Diagrams follow the theme, font, and zoom, scroll sideways when they are too wide to shrink legibly, and are skipped by Read Aloud, Find, and highlights. **Source** on a diagram shows its text (with Copy); a diagram Mermaid cannot read shows its source with a one-line reason.

### HTML files

Open a local UTF-8 `.html` or `.htm` file with **File → Open…** (⌘O), or drop it on the Library. Reader uses headings to build the Contents sidebar. Files without headings open as a single section. Find, Read Aloud, highlights, and notes use the rendered text. On macOS, Ask AI also uses the rendered text, and notes follow the usual sidecar or vault settings.

On iPhone, iPad, and Android, tap **Add book** in Library or open the file with Reader. The phone applies its reading theme and keeps text formatting, tables, internal links, and embedded raster images. The picker imports one file, so neighboring assets and author styles are omitted. HTML books, reading positions, and annotations stay on each device. Open the file separately on each device where you want to read it.

Reader displays a static page. On the Mac it can load images, stylesheets, and fonts from the file’s folder and its subfolders. Page scripts, forms, embedded frames, and remote resources are disabled. On the Mac, click a web link to open it in your browser. Pages that rely on JavaScript to generate their text may appear empty.

### Marks

With focus in the document, and not in a text field:

- `m`, then a key, sets a mark. Lowercase, digits, and punctuation are per book. `A`–`Z` are global and open that book if it is a different one. Setting a mark again overwrites it.
- `` ` ``, then the key, jumps to it.
- `` ` ` `` jumps to the position before the last jump, and the toolbar Back stack records it too.

A toast says `Mark a set` or `Jumped to a`. Reader stores the PDF page, scroll fraction, zoom, and PDF point for a PDF, an EPUB CFI for an EPUB, or a section anchor for Markdown and HTML. Local marks are in `marks.md`. The Bookmarks sidebar has a Marks section.

### Pacing and study

Press **Listen** in the toolbar to hear the book. Step back or forward a sentence (an audiobook steps 15 seconds). When a sentence loses you, press **Explain this**. Listening pauses and help opens for that sentence. The page follows the voice until you scroll away. A button in the player then takes you back to it.

Choose **Tools → Silent Visual Pacer** (⌥⌘P) to follow the text without audio. The player lets you change words per minute, step by sentence, switch to Read Aloud, or gradually increase speed. **Focus Spotlight** (⌥⌘S) dims the area around the current sentence.

**Pre-Read Chapter Brief** (⇧⌘B) asks the selected AI provider for a preview and caches it locally. **Unpack Passage** (⇧⌘U) explains the selected text. **Recall Checkpoint** (⇧⌘R) lets you save your own answer as a note, with optional AI questions and feedback. In vault mode a checkpoint also logs metadata and the response length in `learning/events.jsonl`, without the answer text.

The **Study** menu and inspector tab bring together **Check My Words** (⇧⌘K), **Wrap Up Chapter** (⇧⌘L), **Show Re-entry Cue** and **Daily Review…** (⌃⇧R). Reader saves your unfinished writing in `learning.json` (`.reader-learning.json` in vault mode).

Select a passage and choose **Check My Words**. You can start with a question and come back to it in **Unfinished**. The location beside your draft takes you back to the passage. Reader also saves the surrounding words with new passage drafts to tell repeated lines apart. Your writing stays above the passage as you scroll. **Compare** works offline. Mark the parts your words explain and choose **Passage** to read the text again. **Check with AI** explicitly asks your provider to identify the passage’s claims, then compare your draft with them. If the provider is unavailable, the local checklist stays usable. **Keep** saves your own words as a note. The feedback stays out of the note.

In **Wrap Up Chapter**, write what you remember and choose **Compare** to read your notes and highlights offline. Choose **Connect two notes** to put a note from this book next to another note from here or a different book. Use **Change** to try a different pairing. Reader keeps a separate draft for each pair and resumes the last unfinished one when you return. **Save linked note** adds your connection to the current book and shows the two notes it links.

Choose **Show Re-entry Cue → Recall my note** to start with the question or passage. Reader picks the most recently edited note on this page when it can, and hides that note in the margin until you finish. You can think silently or type a response. Each note keeps its own recall draft. Choose **Show my note** to compare, then **Go to line** to read the source or **In my words** to keep writing. With **Guess, then read**, the question stays put once you start answering.

**Daily Review** uses FSRS-6 to schedule notes and words you opt into. A bare highlight never enters the queue. On the Mac, the selected line is the prompt if a note has no question or scenario. You can write a response or just think it through, then choose **Reveal note** to compare your recall with the saved note. If you start answering while **Another setting** is loading, the question stays put. For long answers, scroll or use Page Up, Page Down, Home, and End in the focused reading area. The grades and their next review intervals stay visible.

For a word, Reader looks for a saved sentence containing the word and blanks out each occurrence. **View source line** takes you to that lookup. If the sentence is missing, try recalling the word from its saved meaning or explanation. If neither offers a clue, choose **Show word**. Revealing the answer leaves the schedule unchanged until you grade it. A missed word comes back for another try. If the word you typed meant the same thing, you can undo that miss and grade it yourself.

On the Mac, returning from a passage keeps your current card and draft even if another item has become due. If the note, question, word meaning or example sentence changed while you were answering, you can copy your draft before choosing **Reload review** to try the updated version. Reader keeps the existing schedule. If a grade fails to save, your answer stays visible in the review window. Choose the grade again to retry, or choose **Reload list** to read the latest schedule without saving that answer.

On the phone, open **Notes in this book → Notebook**, choose **Notes** or **Words**, and tap **Bring back in 3 days** under an entry. The Library review count includes due words saved on this device. A note without a question uses the selected line as a prompt. Choose **View source line** to read the passage without opening the saved answer. **Back to review** returns to your response, confidence choice or recovery step. **Reveal note** keeps your response next to the saved note. On a small screen or with larger text, choose **Grades** to jump to the ratings. On iPhone, **Done** hides the keyboard without grading your answer.

If the item or its schedule changes while you check the book, Reader keeps the newer version. You can copy your answer before choosing **Reload review**. If a grade fails to save, tap it again to retry.

### Keyboard

Preview’s viewing shortcuts win where the design draft overlapped them. ⌘1, ⌘2, and ⌘3 are Continuous Scroll, Single Page, and Two Pages. The inspector tabs are ⌃1–⌃3 (with ⌃4 kept as a compatibility alias for Ask AI). Fit Width (⌘8) is extra; Zoom to Fit is ⌘9, as in Preview. Split panes use ⌘\ (side by side) and ⌘− (horizontally); Zoom In is ⌘+ (or ⌘=) and Zoom Out is ⌥⌘−. Help → Keyboard Shortcuts (and Settings → Shortcuts) list the unified set.

## Vault mode

If the book lives inside an Obsidian vault (a parent folder contains `.obsidian`), Reader does not create a `.reader` package. The book folder is the file's parent, for example `books/beginning-of-infinity/`.

- Notes and highlights are appended to `notes/Chapter N.md`. Reader only edits blocks it wrote, wrapped as `<!-- reader:begin id=... -->` … `<!-- reader:end -->`. Hand-written outline text is left byte for byte. Each block ends with `[↗ Open in Reader](reader://open?...)` and an Obsidian block id `^id`.
- Words go to `learner/vocabulary.md` when that file exists, otherwise `words.md`. The heading is `# Vocabulary — <title>`, then `## Chapter N` and `### Word` with Meaning, Book context, and Added. In plain language and Example are omitted when empty. Hand-written entries are shown in the Words tab and are not rewritten.
- Marks and view state live in hidden `.reader-state.json` (notes folder, vocab path, Claude session id, and an unused concept-marker key that is kept so older builds can still read the file).
- Reader watches the book folder and reloads external edits after about a quarter second. Its own writes are ignored. If the same Reader block changed on both sides, both copies are kept and flagged.
- `reader://open?path=&loc=&id=` opens the book and can scroll to the passage. Tools → Reveal in Obsidian opens `obsidian://open`; Tools → Reveal Vocabulary in Obsidian opens the vocabulary file.
- Tools → Vault Settings… turns saving into the vault on or off for this book and sets its notes folder and vocabulary file. Settings → Vault lists every vault book.
- `curriculum/concepts.md` supplies `[[wikilinks]]`, find-terms, and Claim/Trap. Missing concept stubs can be created under `concepts/` and are never overwritten.
- If `CLAUDE.md` is in the book folder, Ask AI can run Claude Code with that folder as the working directory, `--resume` / `--continue` (not a one-shot ephemeral session), and write access limited to `learner/`, `learning/`, and `reviews/`. Learn, Review, and Wrap send `/learn`, `/review`, and `/wrap`. Reader appends a `reader_passage_question` line to `learning/events.jsonl` without the passage text.

Books outside a vault keep the `.reader` sidecar.

## Layout

```
project.yml                  XcodeGen project (Reader.xcodeproj is generated, not committed)
App/Reader                   SwiftUI + AppKit shell, PDFView, WKWebView, menus, TTS, sync UI, updater
Packages/ReaderCore          Sidecars, anchors, EPUB, Markdown, words, marks, prompts, CLI argv, TTS planning
Packages/ReaderSync          Mac sync client for the TailDrive server on the Mac mini
Packages/ReaderKokoro        Kokoro text-to-speech (FluidAudio)
apps/mobile                  Expo phone app (see apps/mobile/README.md)
docs/sync-design             Sync spec, OpenAPI, JSON schemas, fixtures, validators
spec/tokens.json             Design tokens shared by the Mac and the phone
Scripts                      Checks, smoke test, packaging, release signing, installer
```

## Known gaps

Covered by unit tests in `Packages/ReaderCore`: vault tests cover block preservation, vocabulary order, concept parsing, mastery, tutor events, and sync conflicts. That covers SHA-256, PDF trailer ids, ZIP store and deflate, EPUB package/nav/text, CFI parse and build, Markdown round-trip for notes, words, highlights, and marks, sidecar create / rename / move offer / unwritable fallback / stable-id refresh / re-anchor, word undo and export, prompt assembly including the long-book fallback, OpenAI and Anthropic request shape and SSE parsing, and the exact `claude` / `codex` argument lists.

Not covered by automated tests. `Scripts/check.sh app` only proves the app compiles, and `Scripts/smoke-test.sh` only proves it launches:

- No test drives the window: PDFView smoothness, pinch zoom, contact sheet, note overlay, keychain, or Dictionary Services.
- Tests assert the exact `claude` and `codex` argument lists but never run either tool. A future CLI can rename a flag; the panel shows the tool’s own error text.
- EPUB rendering quality is below Readium: spine-level “pages”, CSS columns for two-page mode, and a CFI subset.
- PDF notes are cards anchored under the passage. PDFKit does not reflow text, so the note does not push the paragraph down. Space scrolls the page, as in Preview; it expands a note when that note’s margin control is focused.
- Highlights, bookmarks, and rotation are not written into the PDF. Other apps will not see them. “Edited” means the sidecar has unsaved changes.
- Flip Horizontal and Flip Vertical are not implemented.
- Preview’s image viewing, Customize Toolbar, and a polished slideshow are not in this version. Slideshow turns pages every three seconds until Escape.
- File → Open Recent is not a separate menu. The Library lists the books you have opened.
- API answers are parsed from the full HTTP body, so they show up at once. CLI output is streamed. Suggested notes, quizzes, and “ask your notes” from the design’s extra-ideas list are not built; the suggested-notes setting stays off.
- Very large ZIP64 EPUBs are not read.
- The app icon is a simple generated image.
