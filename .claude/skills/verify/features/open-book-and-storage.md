# Open books and sidecar storage

Opening a PDF, EPUB, Markdown, or HTML book displays the document in a Reader window, creates or pairs its sidecar notes package without altering the book file, records it in the library index, falls back to Application Support when the book folder is read-only, and reports unreadable files cleanly.

## Sub-features

- `open-pdf-sidecar` opens a PDF, displays page count and reading surface, and creates a sibling `<Book>.reader` package with all five sidecar files.
- `open-epub-sidecar` opens an EPUB document in the WebKit reading surface and pairs its sibling `.reader` package.
- `open-markdown-sidecar` opens a `.md`, `.markdown`, or `.mdown` document, renders it in the WebKit reading surface, and pairs its sibling `.reader` package.
- `open-html-sidecar` opens local UTF-8 `.html` and `.htm` files as static pages. Launch with `$RV launch --book /path/to/essay.html`, check `kind=html` in `$RV doctor`, and inspect text with `$RV web bodyText`. Hosted coverage for local assets, headings, selection, saved highlights and reopening lives in `ReaderAppTests/HTMLDocumentTests`.
- `open-fallback-storage` falls back to `Application Support/Reader/Sidecars/<sha256>.reader` when the book's parent directory is read-only.
- `open-broken-book` rejects corrupt PDF, broken ZIP/missing-OPF EPUB, or invalid UTF-8 Markdown or HTML files without crashing or corrupting state.
- `open-book-immutable` leaves every opened book's bytes untouched across open, view, and save operations.

## How to get to it (user POV)

- Open a PDF, EPUB, Markdown, HTML file, or `.reader` package from Finder or pass the file path on launch.
- Choose `File` → `Open…` (`⌘O`) or `File` → `Open Recent`.
- Choose `Window` → `Library` (`⇧⌘1`) or press `toolbar-library` in a book, then pick a book or press the open button. See [Library, notes from every book, and search](./library-and-notes.md).
- Follow a `reader://open?…` link pointing at a book by fingerprint or path.

## Driving it with reader-verify

Preconditions:

- Debug `Reader.app` is built (`$RV build`) and no previous verification run is active.
- Tier S corpus books exist under `testdata/corpus/small/` (`pdf-text-10p`, `epub-v3-nav`, `markdown-journal`, `pdf-bad-xref`).

- **Open PDF with sibling sidecar.** Launch with the 10-page text PDF. Run `$RV launch --book pdf-text-10p` and `$RV doctor`. Output reports `READY … storage=sidecar` and `DOCTOR PASS` with `kind=pdf page=1/10 storage=sidecar` and a sibling `text-10p.reader` folder.
- **Inspect initial sidecar and index.** Capture the window and sidecar files on disk. Run `$RV snapshot open-pdf-after` and `$RV sidecar open-pdf`. The PNG shows the Reader toolbar (`text-10p.pdf`, `Page 1 of 10`), and `sidecar-open-pdf/` contains `highlights.md`, `marks.md`, `notes.md`, `state.json`, `words.md`, and `_support_index.json`.
- **Open EPUB in the same session.** Open the EPUB3 corpus book. Run `$RV open-book epub-v3-nav`, `$RV state`, and `$RV snapshot open-epub-after`. `state` lists a document with `"kind": "epub"`, `"pageCount": 3`, `"storageMode": "sidecar"`, and sibling `epub3-nav.reader`.
- **Open Markdown in the same session.** Open the Markdown corpus file. Run `$RV open-book markdown-journal`, `$RV state`, and `$RV snapshot open-markdown-after`. `state` lists a document with `"kind": "markdown"`, `"pageCount": 3`, `"storageMode": "sidecar"`, and sibling `journal.reader`.
- **Open a `.reader` package directly.** Open the sibling `text-10p.reader` folder inside the scratch `books/` directory (locate it via `$RV paths`). Run `$RV open-book <books_dir>/text-10p.reader` and `$RV state`. Reader resolves the paired `text-10p.pdf` without duplicating or corrupting the open document.
- **Verify readiness signals and book immutability.** Check signals and SHA-256 digests. Run `$RV signals --since 0` and `$RV verify-books`. Signals include `reader.document.opened`, `reader.page.firstDrawn`, `reader.annotations.painted`, and `reader.bookText.ready` for all three books; `verify-books` prints `OK: 3 tracked book(s) unchanged`.
- **Clean up sidecar session.** Tear down the first run. Run `$RV cleanup`. Output prints `CLEANED` and `.verify-evidence/<run-id>/` still holds the snapshots, `sidecar-open-pdf/`, `signals.jsonl`, and `app.log`.
- **Open PDF in read-only folder (fallback storage).** Relaunch in fallback storage mode. Run `$RV launch --book pdf-text-10p --storage fallback`, `$RV doctor`, `$RV state`, and `$RV sidecar open-fallback`. `state` reports `"storageMode": "fallback"` and a `sidecarFolder` under `<scratch>/support/Sidecars/<sha256>.reader`; the read-only book directory contains no `.reader` package.
- **Reject corrupt book cleanly.** Attempt to open a corrupt PDF in the running session. Run `$RV open-book pdf-bad-xref` and `$RV doctor`. `open-book` returns an `open_failed` error (`Couldn't read this PDF.`), and `$RV doctor` still reports `DOCTOR PASS` with the original PDF intact.
- **Final teardown.** Clean up the fallback run. Run `$RV cleanup`. Output prints `CLEANED` with `verify-books` passing and evidence preserved.

## Gotchas

- Never test `File` → `Open…` (`⌘O`) in automated runs because the macOS modal Open dialog blocks the main thread; use `$RV launch --book` or `$RV open-book` instead.
- Never run `open 'reader://…'` from the shell; LaunchServices may route the URL to the user's own running Reader instance.
- `READER_TEST_MODE=1` suppresses the Library window on empty launch (`--no-book`). To open it, invoke `$RV menu Window Library` after launch. Check the Library with `$RV snapshot library`, press `$RV press library-sample-button` and wait for `$RV wait-settled`. Confirm the local sample matches `apps/mobile/assets/samples/gravity.md` byte for byte. The harness only tracks books staged through launch or open-book. Use `LibrarySampleTests` for the managed sample’s preservation and layout restoration checks.
- Window snapshots capture offscreen AppKit surfaces; on PDF windows the toolbar and title bar render reliably while layer-backed PDF pages or inspector panes can appear blank in PNGs. Always pair PNG snapshots with `$RV state`, `$RV signals`, and `$RV sidecar` assertions.
- Fallback mode sets `chmod 555` on `<scratch>/books/readonly`. Always finish with `$RV cleanup` so permissions are restored before removing the scratch directory.
- Opening a `.reader` package directly pairs with its sibling `.pdf`, `.epub`, or `.md`/`.markdown`/`.mdown` file (or falls back to `index.json`); opening an orphan `.reader` package fails with `This notes package has no book next to it.`
