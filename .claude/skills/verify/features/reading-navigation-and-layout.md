# Reading, navigation, layout, appearance, and split panes

Reader lets a user switch sidebar modes, page layouts, zoom levels, PDF page rotation, EPUB/Markdown/HTML typography and themes, in-document Find, reading history navigation, and side-by-side or stacked split panes, persisting per-book view preferences in `state.json` without modifying the book file.

## Sub-features

- `nav-sidebar-modes` switches between Hide Sidebar, Thumbnails, Table of Contents, Highlights and Notes, Bookmarks, Contact Sheet, and Marks.
- `nav-layout-and-zoom` toggles Continuous Scroll, Single Page, Two Pages, zoom presets, zoom in/out, and per-page PDF rotation.
- `nav-page-and-history` moves across pages, chapters, Go to Page, and Back/Forward history.
- `nav-find-bar` opens the Find bar (`⌘F`), searches text, steps through matches (`⌘G` / `⇧⌘G`), and closes cleanly (`Esc`).
- `nav-web-appearance` changes EPUB, Markdown, and HTML theme, font family, line spacing, margins, and justification, plus macOS light/dark appearance.
- `nav-split-panes` splits the window side-by-side or stacked, moves focus between panes, and closes an individual pane without closing the window.
- `nav-markdown-live-reload` updates an open Markdown document in place when the source file changes on disk.
- `nav-markdown-mermaid` draws ` ```mermaid ` fences as SVG diagrams (bundled Mermaid, offline), falls back to the source with a notice on bad syntax, and redraws on theme change and live reload. Probe with `$RV web 'selector:figure.md-mermaid[data-mermaid="rendered"]'` (and `="error"`); the SVG lives in the `.md-mermaid-diagram` shadow root, so `bodyText` and Find do not see diagram labels. Hosted proof: `Scripts/apptest.sh -only-testing:ReaderAppTests/MarkdownMermaidTests`.

## How to get to it (user POV)

- On a fresh book check `folio-contents`, `folio-bookmark` and `folio-position` at the foot of the page. Toggle the bookmark, save and inspect `bookmarks` in `state.json`. Start the Silent Visual Pacer and verify the player replaces the strip. Dismiss the player and check the strip returns.
- Choose sidebar modes from `View` (`Hide Sidebar` `⌥⌘1`, `Thumbnails` `⌥⌘2`, `Table of Contents` `⌥⌘3`, `Highlights and Notes` `⌥⌘4`, `Bookmarks` `⌥⌘5`, `Contact Sheet` `⌥⌘6`, `Marks` `⌥⌘7`), the toolbar sidebar button (`toolbar-sidebar`), or the sidebar tabs (`Pages`, `Contents`, `Marks`).
- Choose page layouts from `View` (`Continuous Scroll` `⌘1`, `Single Page` `⌘2`, `Two Pages` `⌘3`) and zoom/rotation from `View` (`Actual Size` `⌘0`, `Zoom to Fit` `⌘9`, `Fit Width` `⌘8`, `Zoom In` `⌘+`/`⌘=`, `Zoom Out` `⌥⌘-`, `Zoom to Selection` `⌘*`, `Rotate Left` `⌘L`, `Rotate Right` `⌘R`) or `toolbar-appearance` on a PDF, which has zoom and the page layouts.
- Navigate using `Go` (`Back` `⌘[`, `Forward` `⌘]`, `Go to Page…` `⌥⌘G`, `Next Page` `⌥⌘↓`, `Previous Page` `⌥⌘↑`, `Next Chapter` `⌥⌘→`, `Previous Chapter` `⌥⌘←`) or the toolbar Back/Forward control (`toolbar-back-forward`), which stays hidden until a jump or a followed link gives it somewhere to go.
- Search with `Edit` → `Find…` (`⌘F`), `Find Next` (`⌘G`), `Find Previous` (`⇧⌘G`), or the Find bar controls.
- Adjust EPUB/Markdown/HTML typography from `View` → `Appearance` or the `toolbar-appearance` menu (themes: `Original`, `Paper`, `Quiet`, `Night`; fonts: `Original`, `New York`, `San Francisco`, `Georgia`, `Charter`, `Iowan`; line spacing: `Tight`, `Comfortable`, `Loose`; margins: `Narrow Margins`, `Normal Margins`, `Wide Margins`; `Justify`).
- Manage split panes from `View` (`Split Side by Side` `⌘\`, `Split Horizontally` `⌘-`, `Focus Next Pane` `⌃⇥`, `Focus Previous Pane` `⌃⇧⇥`), `File` → `Open in Other Pane…`, `File` → `Close` (`⌘W`), or `⌃W` chords (`v`, `s`, `w`, `W`, `q`).

## Driving it with reader-verify

Preconditions:

- Debug `Reader.app` is built (`$RV build`) and no previous verification run is active.
- Tier S corpus books `pdf-text-10p`, `epub-v3-nav`, and `markdown-journal` exist under `testdata/corpus/small/`.

- **Launch PDF and verify baseline.** Start an isolated PDF session. Run `$RV launch --book pdf-text-10p` and `$RV doctor`. `doctor` passes with `kind=pdf page=1/10 storage=sidecar`.
- **Switch sidebar and display modes.** Show Table of Contents and switch to Two Pages, then rotate right and save. Run `$RV menu View "Table of Contents"`, `$RV menu View "Two Pages"`, `$RV menu View "Rotate Right"`, `$RV key s command`, `$RV wait-signal reader.sidecar.saved --since 0`, and `$RV sidecar nav-pdf-state`. `sidecar-nav-pdf-state/state.json` records `"sidebar": "tableOfContents"`, `"twoPages": true`, `"continuous": false`, and `"rotations": {"1": 90}` while `$RV verify-books` confirms the PDF bytes are unchanged.
- **Step pages and use Find bar.** Open Find, search for `harbor beacon`, and close Find. Run `$RV key f command`, `$RV text "harbor beacon"`, `$RV key return`, `$RV tree --compact`, and `$RV snapshot nav-find-after`. `tree` lists `find-bar`, `find-field`, `find-count-label` (matching count), `find-previous-button`, `find-next-button`, and `find-close-button`; pressing `find-close-button` or `$RV key escape` dismisses the Find bar.
- **Navigate history and split panes.** Jump forward a page, split side by side, and close the extra pane. Run `$RV menu Go "Next Page"`, `$RV menu View "Split Side by Side"`, `$RV wait-settled`, `$RV snapshot nav-split-after`, `$RV menu File Close`, and `$RV state`. The window splits into two panes and `File` → `Close` closes only the active pane while keeping the document window open.
- **Switch EPUB appearance and macOS dark mode.** Open the EPUB3 corpus book, apply Night theme, Charter font, loose spacing, and dark appearance, then save. Run `$RV open-book epub-v3-nav`, `$RV menu View Appearance Night`, `$RV menu View Appearance Charter`, `$RV menu View Appearance Loose`, `$RV appearance dark`, `$RV key s command`, `$RV state`, `$RV snapshot nav-epub-appearance`, and `$RV sidecar nav-epub-state --doc-index 1`. `state` reports `"appearance": "dark"` and `sidecar-nav-epub-state/state.json` records `"epubTheme": "night"`, `"epubFont": "Charter"`, and `"epubLine": 2`.
- **Teardown and immutability proof.** Clean up the session. Run `$RV verify-books` and `$RV cleanup`. All opened books match their original SHA-256 hashes and `.verify-evidence/<run-id>/` retains the snapshots and `state.json` copies.

## Gotchas

- `View` → `Appearance` is only available for EPUB, Markdown, and HTML documents. On PDFs `toolbar-appearance` offers zoom and page layouts instead. The `Original` theme follows light and dark mode. PDF pages stay white. Both the Theme and Font sections contain an item titled `"Original"`, so prefer explicit theme/font names (`Paper`, `Night`, `Charter`) when invoking `$RV menu View Appearance <item>`.
- On EPUB, Markdown, and HTML, the Find bar does not populate `find-count-label` or a sidebar search-results list (only PDF populates both); verify Web Find matches via `$RV web "findMatchCount:<query>"`.
- `Split Side by Side` requires a window width of at least 900 pt; narrower windows automatically fall back to a stacked split. Split-pane layout is intentionally session-only and is not persisted in `state.json`.
- View-state writes (zoom, scroll, appearance, window frame) are debounced (~0.4 s) and PDF rotation marks the document dirty rather than writing `state.json` immediately; press `$RV key s command` (or wait for `reader.sidecar.saved`) before asserting `state.json` on disk instead of relying on `$RV wait-settled`.
- `Next Chapter` and `Previous Chapter` (`⌥⌘→` / `⌥⌘←`) apply to EPUB/Markdown/HTML windows; on PDFs use `Next Page` / `Previous Page` (`⌥⌘↓` / `⌥⌘↑`).
- Do not invoke `Go` → `Go to Page…` (`⌥⌘G`) or `File` → `Open in Other Pane…` in non-interactive runs because they open modal sheets/panels that block the driver until dismissed.
