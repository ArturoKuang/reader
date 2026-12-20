# Highlights, notes, selection bar, and annotation browser

Selecting text in a PDF, EPUB, Markdown, or HTML book reveals the floating selection bar and enables six-color highlighting, attaching and editing notes in the note popover, browsing/filtering/deleting annotations in the inspector or sidebar, showing margin notes, and copying or exporting notes as Markdown while persisting entries to `highlights.md` and `notes.md`.

## Sub-features

- `annot-selection-bar` shows the floating selection bar on text selection with six highlight swatches, Note, Look Up, Ask AI, Listen, and Copy actions.
- `annot-highlight-colors` creates and recolors highlights across all six fixed colors (`Yellow`, `Green`, `Blue`, `Pink`, `Purple`, `Orange`) and persists them to `highlights.md`.
- `annot-note-popover` opens the note editor popover, saves note body text, shows the saved indicator, and drops blank drafts on dismiss.
- `annot-browser-search-filter` lists, searches, filters by color or notes-only, jumps to, and deletes annotations from the Inspector `Notes` tab and Sidebar `Highlights and Notes`.
- `annot-margin-and-export` toggles margin notes (`⌥⌘E`), copies selection with citation (`⇧⌘C`), and copies/exports all notes as Markdown.

## How to get to it (user POV)

- Select a passage in a PDF, EPUB, Markdown, or HTML book to show the floating selection bar (`Highlight Yellow`…`Orange`, `Remove Highlight` when over an existing highlight, `Note`, `Look Up`, `Ask AI`, `Listen`, `Copy`).
- Choose `Tools` → `Highlight Yellow`…`Highlight Orange` (`⌃⌘1`–`⌃⌘6`), `Tools` → `Highlight with Last Color` (`⌃⌘H`), or `Tools` → `Add Note` (`⇧⌘N` or `⌃⌘N`).
- Click an existing highlight or margin note glyph to open its note popover, or right-click a highlight for the context menu (`Color`, `Add/Edit Note`, `Copy`, `Copy Link`, `Remove Note`, `Remove Highlight`).
- Open the Inspector (`View` → `Show Inspector` `⌘I`, toolbar `Inspector`, or `View` → `Notes` `⌃1`) or Sidebar (`View` → `Highlights and Notes` `⌥⌘4`) to search, filter, edit, or delete annotations.
- Choose `View` → `Show Notes in Margin` (`⌥⌘E`), `Edit` → `Copy with Citation` (`⇧⌘C`), `Edit` → `Copy All Notes as Markdown`, or `File` → `Export Notes as Markdown…` (`⌥⇧⌘E`).

## Driving it with reader-verify

Preconditions:

- Debug `Reader.app` is built (`$RV build`) and no previous verification run is active.
- Tier S corpus books `pdf-text-10p` (contains `"brown fox"` on p. 3 and `"harbor beacon"` on p. 5) and `epub-v3-nav` (contains `"tidal observatory"` in ch. 1) exist under `testdata/corpus/small/`.

- **Launch and capture baseline.** Start an isolated PDF session. Run `$RV launch --book pdf-text-10p`, `$RV doctor`, and `$RV sidecar annot-before`. `sidecar-annot-before/highlights.md` and `notes.md` contain no entries.
- **Select a quote and highlight via selection bar.** Select `"brown fox"` on page 3 and click Yellow (`highlight-color-1`). Run `$RV select-quote "brown fox" --prefix "The quick " --suffix " jumps"`, `$RV tree --compact`, `$RV press highlight-color-1`, `$RV key s command`, `$RV wait-signal reader.sidecar.saved --since 0`, and `$RV state`. `tree` shows `selection-bar` with `highlight-color-1`…`highlight-color-6` and `selection-note-button`; `state` reports `"highlights": 1` and `"isDirty": false`.
- **Add a second highlight via menu and attach a note.** Select `"harbor beacon"` on page 5, highlight Green via menu, open the note popover, type a note, and save. Run `$RV select-quote "harbor beacon" --prefix "From the jetty the " --suffix " blinked twice."`, `$RV menu Tools "Highlight Green"`, `$RV menu Tools "Add Note"`, `$RV text "Verified jetty beacon note"`, `$RV key escape`, `$RV key s command`, and `$RV state`. `state` reports `"highlights": 2` and `"notes": 1`.
- **Verify persisted sidecar files.** Snapshot the sidecar and window. Run `$RV sidecar annot-after` and `$RV snapshot annot-pdf-after`. `sidecar-annot-after/highlights.md` contains both `<!-- reader {...} -->` entries (`"color":1` for `"brown fox"`, `"color":2` for `"harbor beacon"`), and `sidecar-annot-after/notes.md` contains `"Verified jetty beacon note"` linked to the highlight ID.
- **Inspect in Annotation Browser.** Focus the Inspector Notes tab and confirm the annotation list is populated. Run `$RV menu View Notes`, `$RV tree --compact`, and `$RV snapshot annot-inspector`. `tree` includes `inspector-picker`, `inspector-tab-notes`, `annotation-browser`, `annotation-search-field`, `annotation-filter-menu`, and `annotation-list`.
- **Verify EPUB highlight DOM rendering.** Open `epub-v3-nav`, select `"tidal observatory"`, highlight Blue (`⌃⌘3`), and assert WebKit highlight count. Run `$RV open-book epub-v3-nav`, `$RV select-quote "tidal observatory" --prefix "Morning crews open the " --suffix " at six."`, `$RV key 3 control command`, `$RV wait-settled`, `$RV web countHighlights`, `$RV key s command`, and `$RV sidecar annot-epub --doc-index 1`. `web countHighlights` returns `1` and `sidecar-annot-epub/highlights.md` persists `"color":3` with quote `"tidal observatory"`.
- **Toggle margin notes and tear down.** Toggle margin notes, verify book immutability, and clean up. Run `$RV menu View "Show Notes in Margin"`, `$RV verify-books`, and `$RV cleanup`. All tracked books are unchanged and `.verify-evidence/<run-id>/` retains the snapshots and sidecar copies.

## Gotchas

- Note popover edits are debounced (~0.3 s); pressing `⌘S` flushes pending note text and writes `highlights.md` and `notes.md` without closing an open popover, whereas dismissing an empty or placeholder-only popover discards the note while keeping its highlight.
- A note attached to a highlight reuses the highlight's `h_...` identifier in both `highlights.md` (`"note":"h_..."`) and `notes.md` (`"id":"h_..."`).
- `remove-highlight` only appears inside `selection-bar` when the active selection matches an existing highlight.
- `View` → `Show Inspector` (`⌘I`) toggles the Inspector open or closed, and the Inspector starts open by default; calling it unconditionally when the Inspector is already open hides it. Use `$RV menu View Notes` (under default settings where `"Open the inspector for notes and lookups"` is enabled) or inspect `$RV tree --compact` before toggling.
- `File` → `Export Notes as Markdown…` (`⌥⇧⌘E`) opens a modal Save panel; prefer `Edit` → `Copy All Notes as Markdown` or `$RV sidecar` assertions in automated runs.
- In EPUB/Markdown/HTML, `$RV select-quote` searches the currently loaded WebKit document after `$RV wait-settled`; in Single Page or Two Pages mode, EPUB searches only the loaded spine items. Markdown and HTML load the whole file.
