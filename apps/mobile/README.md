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
