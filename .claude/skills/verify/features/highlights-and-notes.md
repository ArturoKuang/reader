# Highlights, notes, and annotation browser

Readers can highlight a selection in six colors from the menu bar or the ⋯ menu of the [help card](./passage-help.md), and edit a note in a card attached to the passage. They can also browse, filter, or delete annotations in the inspector or sidebar, connect notes to each other, and copy or export notes as Markdown. Notes are yellow and sit in the margin beside a yellow line under their words. Reader saves annotations in `highlights.md` and `notes.md`.

## Sub-features

- `annot-highlight-colors` creates and recolors highlights across all six fixed colors (`Yellow`, `Green`, `Blue`, `Pink`, `Purple`, `Orange`) and persists them to `highlights.md`.
- `annot-note-popover` opens an editable note card, saves its text, shows the saved indicator, and drops blank drafts on close. The original accessibility identifiers still work.
- `annot-browser-search-filter` lists, searches, filters by color or notes-only, jumps to, and deletes annotations from the Inspector `Notes` tab and Sidebar `Highlights and Notes`.
- `annot-page-marks` draws a yellow line under a note's words and under kept words, a filled square beside a note on a whole paragraph (when its margin card is hidden), and nothing else. Clicking a kept word shows `note-peek` with **Remove**.
- `annot-echoes` draws a hollow square beside a line that touches a note from another book, or from more than 40 sentences away in this one. Hovering colors the sentence. Clicking opens `note-peek` with **Go to this line** or **Open the book here**. Hidden while help or Read Aloud is open.
- `annot-connect` links notes. **Connect** (`note-popover-connect-button`) opens `connect-list`. The link is a `↔` line at the end of one note's body in `notes.md`.
- `annot-margin-and-export` toggles margin notes (`⌥⌘E`), copies selection with citation (`⇧⌘C`), and copies/exports all notes as Markdown.

## How to get to it (user POV)

- Select a passage and open the ⋯ menu on the card that appears. It has the six colors, `Remove Highlight` over an existing highlight, `Select the Whole Paragraph`, `Write a Note`, `Listen from Here`, `Copy`, and `Ask in the Inspector…`.
- Choose `Tools` → `Highlight Yellow`…`Highlight Orange` (`⌃⌘1`–`⌃⌘6`), `Tools` → `Highlight with Last Color` (`⌃⌘H`), or `Tools` → `Add Note` (`⇧⌘N` or `⌃⌘N`).
- Click a note's line, its margin card, or its square to unfold its card below the passage. Near the bottom of the pane it can open above instead. Read or select elsewhere without closing the card. Scroll the passage out of view and back to see the card follow it. Reduce Motion makes opening and closing immediate.
- For a new note, type into the card. Press `note-popover-edit-button` to Save. The compact card stays open and the button changes to Edit. Edit restores the six swatches when the passage is also highlighted. A note on plain words has no color. On a short single-column Markdown paragraph, the next paragraph moves down and returns to its original position on close.
- Close with the × button, `Esc`, `⌘Return`, or another click on the same line or margin card. Opening another note saves and closes the first. While Read Aloud is active, a click in the text seeks playback. Use the margin card to edit.
- Right-click a highlight for the context menu (`Color`, `Add/Edit Note`, `Copy`, `Copy Link`, `Remove Note`, `Remove Highlight`). The card’s ellipsis menu includes `Ask About Passage…`, `Copy Link`, removal actions, and `Reveal in Obsidian` in vault mode. The `Draft` action appears for a quoted passage when suggested notes are enabled.
- Open the Inspector (`View` → `Show Inspector` `⌘I`, toolbar `toolbar-inspector`, or `View` → `Notes` `⌃1`) or Sidebar (`View` → `Highlights and Notes` `⌥⌘4`) to search, filter, edit, or delete annotations.
- Choose `View` → `Show Notes in Margin` (`⌥⌘E`), `Edit` → `Copy with Citation` (`⇧⌘C`), `Edit` → `Copy All Notes as Markdown`, or `File` → `Export Notes as Markdown…` (`⌥⇧⌘E`).

## Driving it with reader-verify

Preconditions:

- Debug `Reader.app` is built (`$RV build`) and no previous verification run is active.
- Tier S corpus books `pdf-text-10p` (contains `"brown fox"` on p. 3 and `"harbor beacon"` on p. 5) and `epub-v3-nav` (contains `"tidal observatory"` in ch. 1) exist under `testdata/corpus/small/`.

- **Launch and capture baseline.** Start an isolated PDF session. Run `$RV launch --book pdf-text-10p`, `$RV doctor`, and `$RV sidecar annot-before`. `sidecar-annot-before/highlights.md` and `notes.md` contain no entries.
- **Select a quote and highlight it.** Select `"brown fox"` on page 3 and choose Yellow from the menu bar. Run `$RV select-quote "brown fox" --prefix "The quick " --suffix " jumps"`, `$RV tree --compact`, `$RV menu Tools "Highlight Yellow"`, `$RV key s command`, `$RV wait-signal reader.sidecar.saved --since 0`, and `$RV state`. `tree` shows `help-card` with `help-start-button` and `help-more-button`; `state` reports `"highlights": 1` and `"isDirty": false`.
- **Attach a note to a second highlight.** On page 5 run `$RV select-quote "harbor beacon" --prefix "From the jetty the " --suffix " blinked twice."`, `$RV menu Tools "Highlight Green"`, `$RV menu Tools "Add Note"`, `$RV text "Verified jetty beacon note"`, and `$RV key s command`. Check `$RV tree --compact` for `highlight-note-input`, `note-popover-more-button`, and `note-popover-close-button`. Run `$RV snapshot annot-card` to review the editor, the swatches, and its position beside the passage.
- **Close and check the counts.** Run `$RV press note-popover-close-button`, `$RV wait-settled`, and `$RV state`. Expect two highlights and one note. The card should disappear while the line under the words stays, with the note beside it in the margin.
- **Verify persisted sidecar files.** Snapshot the sidecar and window. Run `$RV sidecar annot-after` and `$RV snapshot annot-pdf-after`. `sidecar-annot-after/highlights.md` contains both `<!-- reader {...} -->` entries (`"color":1` for `"brown fox"`, `"color":2` for `"harbor beacon"`), and `sidecar-annot-after/notes.md` contains `"Verified jetty beacon note"` linked to the highlight ID.
- **Inspect in Annotation Browser.** Focus the Inspector Notes tab and confirm the annotation list is populated. Run `$RV menu View Notes`, `$RV tree --compact`, and `$RV snapshot annot-inspector`. `tree` includes `inspector-picker`, `inspector-tab-notes`, `annotation-browser`, `annotation-search-field`, `annotation-filter-menu`, and `annotation-list`.
- **Verify EPUB highlight DOM rendering.** Open `epub-v3-nav`, select `"tidal observatory"`, highlight Blue (`⌃⌘3`), and assert WebKit highlight count. Run `$RV open-book epub-v3-nav`, `$RV select-quote "tidal observatory" --prefix "Morning crews open the " --suffix " at six."`, `$RV key 3 control command`, `$RV wait-settled`, `$RV web countHighlights`, `$RV key s command`, and `$RV sidecar annot-epub --doc-index 1`. `web countHighlights` returns `1` and `sidecar-annot-epub/highlights.md` persists `"color":3` with quote `"tidal observatory"`.
- **Bring a note back in another book.** Write a note in one Markdown file, save, close it, and open a second file with a sentence on the same subject. About a second after it opens, `$RV web "selector:.reader-echo"` returns `1`. `$RV snapshot` shows the hollow square beside the sentence.
- **Toggle margin notes and tear down.** Margin notes are on for every book. Toggle them off, verify book immutability, and clean up. Run `$RV menu View "Show Notes in Margin"`, `$RV verify-books`, and `$RV cleanup`. All tracked books are unchanged and `.verify-evidence/<run-id>/` retains the snapshots and sidecar copies.

## Gotchas

- The editor waits about 0.3 seconds after typing before applying an edit. Pressing `⌘S` flushes pending text and writes `highlights.md` and `notes.md` while the card stays open. Closing an empty or placeholder-only draft drops the note and keeps its highlight.
- In a narrow split, the editor can extend over the divider so the controls fit. Clicking the card focuses its source pane. Check that typing changes only that pane’s book and that the area beneath the card is clickable again immediately after closing it.
- A note attached to a highlight reuses the highlight's `h_...` identifier in both `highlights.md` (`"note":"h_..."`) and `notes.md` (`"id":"h_..."`).
- `$RV click` does not reach WebKit's own click handling, and popovers are not part of a window snapshot. `NotesOnThePageTests` covers clicking a word or a square, the preview, and Connect.
- The margin takes no room until the book has a note with words in it.
- The card's ⋯ menu blocks the driver while it is open. Highlight through `$RV menu Tools …` instead. `PassageHelpTests` covers the menu's own actions. `remove-highlight` appears there only over an existing highlight.
- New books start with the inspector closed. `⌘I` toggles it. Use `$RV press toolbar-inspector` or `$RV menu View Notes` to show all annotations, then `$RV press "Show passages"` to include source quotations. `$RV menu View Words` opens the word bank. Expand a long dictionary entry, verify the sentence stays visible and use `$RV press "Full definition"` and `$RV press "Show less"` without changing the reading position.
- `File` → `Export Notes as Markdown…` (`⌥⇧⌘E`) opens a modal Save panel; prefer `Edit` → `Copy All Notes as Markdown` or `$RV sidecar` assertions in automated runs.
- In EPUB/Markdown/HTML, `$RV select-quote` searches the currently loaded WebKit document after `$RV wait-settled`; in Single Page or Two Pages mode, EPUB searches only the loaded spine items. Markdown and HTML load the whole file.
