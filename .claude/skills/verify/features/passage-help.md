# Help beside a passage

Selecting text in a PDF, EPUB, Markdown, or HTML book offers help with it. The offer is a small card next to the selection. Nothing is sent and the page does not move until the reader asks. The answer opens beside the page when the pane is wide enough, and under the passage when it is not. Reader saves only what the reader keeps, in `notes.md` and `words.md`.

## Sub-features

- `help-word` shows a word's meaning in its sentence. **Keep meaning** saves it to `words.md`.
- `help-sentence` pairs the hardest parts of a sentence with plain wording. **Another way** adds an everyday example.
- `help-argument` lists the steps of a longer passage and numbers them in the margin.
- `help-ask` answers a typed question. **Show the line** goes to the line the answer rests on.
- `help-own-words` hides the explanation while the reader writes. **Compare** shows what the passage says. **Keep** saves the note.
- `help-related` shows up to two earlier notes about the same subject, from this book or another. Open one with several screens of text. Page Down, End and Home should move the preview without a click. Its title and source button stay in view. Follow a connected note and use Back to return to the top of the first note.

## How to get to it (user POV)

- Select text and press `Return`, or click **What it means here**, **Say it plainly**, or **Show the steps**. The length of the selection decides which one appears.
- Select a passage and choose **Note** to write directly. Escape from the editor returns to the offer.
- Choose `Tools` → `Look Up` (`⌃⌘D`) for the Mac dictionary's meaning first.
- Close with `Esc`, the × that appears on hover, or a click elsewhere in the text. The page returns to where it was. Words still being written are not closed by a click. `Esc` or × puts them aside for the next time help opens on that passage. Any other command that closes the card keeps them as a note.
- Open **⋯** for highlight colors, `Select the Whole Paragraph`, `Write a Note`, `Listen from Here`, `Copy`, and `Ask in the Inspector…`.
- Settings → General → **Offer help when selecting text** turns the offer off. Look Up still works.

## Driving it with reader-verify

Preconditions:

- Debug `Reader.app` is built (`$RV build`) and no previous verification run is active.
- A script of fake replies. Each entry in `commands` is used once, and `match` is a part of the command's arguments. Use `"definition"` with its quotation marks for a word, `hardest parts` for a sentence, `makes its argument` for a longer passage, `another way` for **Another way**, and `focus.md` for a typed question. A Claude reply's `stdout` is one line of JSON: `{"type":"result","is_error":false,"result":"> brown fox\\nAn animal."}`.

- **Start with a fake tutor.** Run `$RV launch --no-book --ai-script <file>`, write `{"claudeCLIPath":"/fake/bin/claude","defaultProvider":"claudeCode"}` to `settings.json` in the `support_dir` from `$RV paths`, then run `$RV open-book pdf-text-10p`.
- **Check the placement.** Try the first paragraph of the sample `apps/mobile/assets/samples/gravity.md` at a window width of 1280 points. A one-row offer that fits in the right margin should leave the heading and nearby lines visible. Narrow the window and check the offer stays clear of the selected words. Scroll the passage away and back and check that the bare offer follows it. Pressing Return when the offer is offscreen should leave the fake tutor idle.
- **Write directly.** Select a passage, run `$RV click --id help-write-button`, type with `$RV text "My words."`, then use `$RV press help-keep-button`, `$RV key s command` and `$RV sidecar direct`. Check the quotation and your words in `notes.md`.
- **Ask about a sentence.** Run `$RV select-quote "The quick brown fox jumps over the lazy dog."`, `$RV snapshot offer`, `$RV press help-start-button`, and `$RV snapshot answer`. The first snapshot shows the page where it was. The second shows a narrower page with the card beside it.
- **Keep a note.** Run `$RV press help-write-button`, `$RV text "One animal clears another."`, `$RV press help-compare-button`, `$RV press help-keep-button`, `$RV key s command`, and `$RV sidecar help`. `sidecar-help/notes.md` contains the words.
- **Check the book and clean up.** Run `$RV verify-books` and `$RV cleanup`.

## Gotchas

- The ⋯ menu blocks the driver while it is open. `PassageHelpTests` covers its actions.
- An answer for the same passage is remembered while the book is open, so a second request does not use another scripted reply.
- PDF text is drawn into snapshots by the driver. Look at the app itself to judge PDF rendering.
