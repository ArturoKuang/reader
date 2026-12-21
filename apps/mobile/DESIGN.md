# Reader mobile design

[Product context](PRODUCT.md) · [Production design](../../docs/tutor-design/PRODUCTION.md) · [Implementation tokens](src/ui/tokens.ts)

## Library and navigation

Use a single column with the book title as the strongest signal in each row. A colored spine, serif initial and format distinguish files without downloading cover art. Pick a deterministic color from the book fingerprint. Keep the actual format in the subtitle for screen readers. Give the latest unfinished local book a Continue reading label in place, with no duplicate row.

Pair Add book with connection status. Keep Words and Settings in the header, search visible and format filters underlined. Use the same tab treatment for the notebook and search. Keep book titles to two lines on the shelf. Use system text for controls and metadata, tabular digits for progress, and a serif for book titles, quotations, notes and headwords.

Use Back for navigation. Following a source from Search, Notebook or Words remembers the originating list, including its query and filters. Restore expanded words and the scroll position in Notebook and Words. Returning from conflict review goes back to the shelf. Use Close or a disclosure chevron to dismiss details in place. Keep Android hardware Back consistent with the visible control.

## Reading

The title and position share a compact header. The document gets the remaining space between header and tools. Center tap hides reading chrome. Keep Listen and Pace adjacent and label both. When either is active, replace the toolbar with its transport dock, respecting the bottom inset. Give Play the strongest contrast, keep Close accessible and wrap controls on narrow screens. Playback controls stay available when reading chrome is hidden.

A translucent green wash marks a spoken passage or paced sentence. A stronger tint indicates the paced word. Spotlight dims the area above and below the sentence. These effects are temporary and separate from saved highlights. Keep motion tied to actual progress. Avoid continuous animations, polling and layout changes on word ticks.

## Notes, words and tutor

Anchor a note or definition below the relevant text. Prefer above when there is too little room. A bounded, scrollable card keeps the actions usable when the keyboard or a page edge constrains the viewport. Keep the card open until the reader acts. Preserve the page geometry beneath the overlay. Use a pencil and writing-first layout on Notes, and lead with the passage in Highlights. Keep page notes, the six highlight filters, sorting, conflict labels and Markdown sharing available.

Reuse [WordBubble](src/ui/WordBubble.tsx) in the book's Words tab and the library word bank. The collapsed row includes the headword, definition preview and source. Expand the same row to see the full definition, pronunciation, saved explanation and each source sentence. Underline the word in context. Use a separate Open in book control per navigable occurrence. Retain learned state, removal, filters, per-book Markdown export, and library Markdown and CSV export. Keep entries from different books distinct even when they share a word ID.

Keep tutor help in the selected passage or lookup. Nothing runs until the reader asks. Keep the source and destination clear, offer Stop and retry, and make saving an answer an explicit edit. Set the Mac Studio address in Settings. Preserve reading, note taking and saved vocabulary when the tutor is unavailable.

## Motion

Use the shared [Unfold and Slide components](src/ui/CardMotion.tsx). Unfold reveals the measured height from the top and fades the contents over 310 ms, reversing over 210 ms. Keep text at its final size. Slide brings navigation in from the left and appearance and notebook panels in from the right over 250 ms. Exit takes 210 ms. Animate only the moving panel.

Dismissed content can finish closing visually while hidden from touch and accessibility navigation. Reversing a transition cancels the previous completion. Restore expanded rows at their natural size. The shared theme listens for the system's Reduce Motion setting. Apply final geometry immediately while that preference is enabled or unknown.

## Color and controls

| Role | Day | Night |
| --- | --- | --- |
| Canvas | `#EEEFEA` | `#11161C` |
| Paper | `#FCFBF8` | `#1B2026` |
| Primary text | `#252B29` | `#EEF2EF` |
| Actions | `#235E59` | `#93D4C6` |

Reading themes Original, Paper, Quiet and Night remain independent of app chrome. Resolve [cardPalette](src/shared/cardPalette.ts) against the actual page background in the reader and against app paper in lists. It blends eucalyptus (`#469981`) for notes and blue (`#6287C8`) for words, then adjusts the final opaque colors for contrast. Keep the six saved highlight colors and sync status contract from `spec/tokens.json`.

Use at least 4.5:1 contrast for text and 3:1 for essential icons and edges. Pair color with a label, underline, check or disclosure cue. [Contrast tests](src/ui/tokens.jest.ts) measure rendered sRGB values across app and reading themes, all grays and a color grid. Keep controls at least 44 points, playback controls at least 48 and Play at least 52. Inputs use at least 16-point text. Expose meaningful names, roles and selected or expanded state to assistive technology.
