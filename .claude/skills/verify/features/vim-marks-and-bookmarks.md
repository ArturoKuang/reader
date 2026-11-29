# Vim marks and bookmarks

Reader provides vim-style local marks (`a`–`z`, digits, punctuation), cross-book global marks (`A`–`Z`), jump-back navigation, and page/section bookmarks, persisting local marks to `marks.md`, global marks to `global-marks.md`, and bookmarks to `state.json`.

## Sub-features

- `marks-local-set-jump` sets a local mark with `m` + lowercase key, persists it in `marks.md`, and jumps back to it with `` ` `` + key.
- `marks-jump-back` returns to the previous reading position with `` `` `` (or `''`) and toggles back on repeat.
- `marks-global-cross-book` sets an uppercase global mark (`m` + `A`–`Z`), persists it in `global-marks.md`, and opens the target book in the other split pane when jumped to from another book.
- `marks-sidebar-list` displays `"This book"` and `"Other books"` marks in the Marks sidebar (`⌥⌘7` or `` `? ``) and supports deletion.
- `bookmarks-toggle-persist` adds and removes bookmarks with `⌘D`, lists them in the Bookmarks sidebar (`⌥⌘5`), and persists them to `state.json`.

## How to get to it (user POV)

- Press `m` followed by a lowercase letter/digit/punctuation key to set a local mark, or `m` followed by `A`–`Z` to set a global mark, while focus is outside a text input.
- Press `` ` `` (or `'`) followed by the mark key to jump to that mark, `` `` `` (or `''`) to jump back, or `` `? `` to open the Marks sidebar. Pausing briefly after `` ` `` shows the jump overlay.
- Choose `View` → `Marks` (`⌥⌘7`) or select `Marks` in the sidebar picker to browse or delete local and global marks.
- Choose `Tools` → `Add Bookmark` / `Remove Bookmark` (`⌘D`) to toggle a bookmark on the current page or section, and `View` → `Bookmarks` (`⌥⌘5`) to view, rename, or remove bookmarks.

## Driving it with reader-verify

Preconditions:

- Debug `Reader.app` is built (`$RV build`) and no previous verification run is active.
- Tier S corpus books `pdf-text-10p` and `epub-v3-nav` exist under `testdata/corpus/small/`.

- **Launch and confirm empty marks/bookmarks.** Start an isolated PDF session. Run `$RV launch --book pdf-text-10p`, `$RV doctor`, and `$RV state`. `state` reports `"page": 1`, `"marks": 0`, and `"bookmarks": 0`.
- **Move to page 3 and set local mark `a`.** Navigate forward twice, press `m` then `a`, and save. Run `$RV menu Go "Next Page"`, `$RV menu Go "Next Page"`, `$RV wait-settled`, `$RV key m`, `$RV key a`, `$RV key s command`, `$RV state`, and `$RV sidecar marks-local`. `state` reports `"page": 3` and `"marks": 1`; `sidecar-marks-local/marks.md` contains `"symbol":"a"`, `"scope":"local"`, and `"page":3`.
- **Jump from page 1 to mark `a` and jump back.** Move to page 1, jump to `a` with `'a`, then jump back with `''` (the single-quote prefix is equivalent to backtick and avoids shell command-substitution quoting). Run `$RV menu Go "Previous Page"`, `$RV menu Go "Previous Page"`, `$RV wait-settled`, `$RV key "'"`, `$RV key a`, `$RV wait-settled`, `$RV state`, `$RV key "'"`, `$RV key "'"`, `$RV wait-settled`, and `$RV state`. After `'a`, `state` reports `"page": 3`; after `''`, `state` returns to `"page": 1`.
- **Set global mark `A` and verify `global-marks.md`.** Press `m` then `A` (with Shift) and save. Run `$RV key m`, `$RV key a shift`, `$RV key s command`, and `$RV sidecar marks-global`. `sidecar-marks-global/_support_global-marks.md` exists and contains `"symbol":"A"` and `"scope":"global"` referencing `text-10p.pdf`.
- **Toggle bookmark and persist to `state.json`.** Bookmark page 1 with `⌘D`, save, and verify both `state` and `state.json`. Run `$RV key d command`, `$RV key s command`, `$RV state`, `$RV sidecar marks-bookmark`, and `$RV menu View Bookmarks`. `state` reports `"bookmarks": 1` and `sidecar-marks-bookmark/state.json` contains a non-empty `"bookmarks"` array with `"page": 1`.
- **Inspect Marks sidebar and remove bookmark.** Open the Marks sidebar, capture a snapshot, toggle `⌘D` again to remove the bookmark, save, and clean up. Run `$RV menu View Marks`, `$RV snapshot marks-sidebar-after`, `$RV key d command`, `$RV key s command`, `$RV state`, `$RV verify-books`, and `$RV cleanup`. `state` returns to `"bookmarks": 0`, `verify-books` passes, and evidence survives cleanup.

## Gotchas

- Vim mark keys (`m`, `` ` ``, `'`) are ignored whenever a text field or text editor has focus (such as the Find bar, Note popover, or Annotation search). Press `$RV key escape` to dismiss text inputs before sending vim mark keys.
- In bash/zsh, prefer the single-quote mark prefix (`$RV key "'"`) over backtick so the shell does not treat it as command substitution; both `'` and `` ` `` invoke the same mark-jump behavior.
- The `Tools` menu item for `⌘D` dynamically changes title between `"Add Bookmark"` and `"Remove Bookmark"` depending on whether the current page is already bookmarked; prefer `$RV key d command` so recipes stay invariant to current bookmark state.
- Toggling a bookmark marks the document dirty rather than writing `state.json` immediately on non-vault books; press `$RV key s command` before checking `state.json` on disk.
- For Obsidian vault books, local marks are stored under `<support>/book-marks/sha256-<hex>.md` (fingerprint with `:` and `/` replaced by `-`) rather than inside the vault's notes folder.
- `View` → `Bookmarks` (`⌥⌘5`) is not a segment in the 3-tab `sidebar-picker` (`Pages`, `Contents`, `Marks`); open it through the `View` menu or toolbar sidebar dropdown.
- Vim mark keys (`m`, `'`, `` ` ``) require an active key window; in headless/unfocused SSH sessions where no window is key, verify mark persistence through `MarksTests` (`Scripts/check.sh core`) or bring the isolated Reader window forward before sending bare vim keys.
