# Library, notes from every book, and search

The Library window is where Reader opens. It shows the book to continue with the line the reader stopped at, the other books with their covers, every note grouped by idea or by book, and one search over notes, titles and book text.

## Sub-features

- `library-continue` shows the last book read, its last line and chapter, and opens it at that place.
- `library-elsewhere` shows the line another device read last (`last read on your phone`) and opens the book there, with Back to this Mac's place.
- `library-shelf` lists opened books with a cover from the PDF's first page or the EPUB's cover image. Markdown and HTML books get a plain paper cover with their opening words.
- `library-remove` hides a book without touching its file or notes. Opening it again brings it back.
- `library-notes` shows notes **By idea** or **By book**. Ideas come from shared words on this Mac, without AI.
- `library-search` finds notes, titles and lines in books, and opens a book at the line.
- `library-sync-state` shows the sync state at the foot of the sidebar.

## How to get to it (user POV)

- Open Reader without a book, or click its Dock icon when no window is open.
- Choose `Window` → `Library` (`⇧⌘1`) or press the toolbar Library button in a book.
- Choose `Window` → `Notes from Every Book` (`⇧⌘2`).
- Type in the window's search field.

## Driving it with reader-verify

Preconditions:

- Debug `Reader.app` is built (`$RV build`).
- At least two books hold notes. Launch one with `$RV launch --book markdown-journal`, write a note with `$RV select-quote`, `$RV key n command shift`, `$RV text`, `$RV key escape`, and save with `$RV key s command`. Repeat with `$RV open-book`.

- **Continue a book.** Scroll a book, save, close its window with `$RV key w command`, then run `$RV menu Window Library`. `$RV snapshot library` shows the book first with the line you left at the top. `$RV press home-continue` opens it at that line.
- **Continue from another device.** Launch with `--sync-url` and read further in the same book on a paired phone, or push a `position` record with `extras.read` and `extras.line`. Within one sync pass `home-continue` shows that line. `$RV press home-continue` opens the book with the line at the top, also when its window was already open. `$RV key '[' command` goes back.
- **Check what is remembered.** Run `$RV sidecar library`. `_support_index.json` has `read`, `line` and `section` for the book.
- **Remove a book.** Right-click a `home-book` element and choose **Remove from Library**. `_support_index.json` gains `hidden`, and the book and its `.reader` folder are still on disk. Open the book again and check it returns.
- **Read notes together.** Run `$RV menu Window "Notes from Every Book"`. Switch with `$RV press "By book"` and `$RV press "By idea"`. Press a `home-note-card` to read the note with its passage.
- **Search.** Focus the search field, type a word that is in a note and in a book, and check that both appear. Press a `home-found-line` and check the book opens at that line.
- **Open from a book.** `$RV press toolbar-library` brings the window forward and keeps the book open.
- Finish with `$RV verify-books` and `$RV cleanup`.

## Gotchas

- `READER_TEST_MODE=1` does not open the Library on an empty launch. Use the menu command.
- Popovers are separate windows and do not appear in window snapshots. Use `$RV tree --compact` for the open note.
- The sync state is only shown when sync is available (`--sync-url`).
- Every `$RV launch` pairs as a new Mac, so the last run counts as another device.
- Opening the same corpus book twice in one run makes a second copy with its own entry.
- `HomeWindowTests` covers the same actions without a visible window.
