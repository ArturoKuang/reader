# Reader mobile design system

[Product](PRODUCT.md) · [Cross-platform spec and original mock](../../docs/tutor-design/PRODUCTION.md) · [Components](src/ui/Paper.tsx) · [Tokens](src/ui/tokens.ts)

**Between the lines** is the default. Open the book at the last passage, keep the page quiet, and open help or the reader’s own writing in the line it belongs to. The book supplies the illustration and chapter structure. The app supplies consistent typography, controls, motion and a route back.

| Library · Android | Reading · Android | Night · iPhone |
| --- | --- | --- |
| <img src="design/library.png" width="246" alt="Illustrated Library with an unfinished book, search, filters and sync status"> | <img src="design/reading.png" width="246" alt="The reader’s own note open between the line it is about and the next"> | <img src="design/night.png" width="246" alt="The same passage at night, with the reader’s earlier note above the offer of help"> |

These captures show the running app on an emulator and simulator. **A Field Guide to Gravity** is a bundled Markdown sample. The note, marks and word in these examples were created during QA. A fresh copy opens unmarked.

## Foundations

Use [Paper](src/ui/Paper.tsx) for typography, geometry, the book mark, controls, tabs, fields and progress ticks. Use [Icon](src/ui/Icon.tsx) for strokes and [PaperSheet](src/ui/PaperSheet.tsx) for panels. Reuse these components when adding a screen. Read shared highlight IDs, sync states, dimensions and base text sizes from [generated tokens](src/contract/tokens.generated.ts). Change those values at [the source](../../spec/tokens.json).

| Role | Size / line | Use |
| --- | --- | --- |
| Display, heading | 36 / 42, 26 / 32 | Library, panel titles. Baskerville on iOS, system serif on Android |
| Title, passage | 21 / 27, 18 / 26 | Book names, headwords, excerpts. Georgia on iOS, system serif on Android |
| Note, folio | 20 / 26, 16 / 21 | Italic personal writing, centered book title and position |
| Body, label | 16 / 23, 14 / 19 | System text for explanations, inputs and actions |
| Meta, kicker | 13 / 18, 11 / 16 | Source and counts, short uppercase section labels with 1.8 tracking |

Use a single column up to 720 wide. The list gutter is 22, the card inset 16, the standard gap 12, and the card radius 12. Use fine rules between rows. Reserve a filled card for information that opens in context. Keep controls at least 44 logical units, transport targets 48, and primary Play 52. Allow labels to wrap or collapse to named icons when text grows. Keep the title centered independently of the controls on each side.

### Ink, paper and contrast

| Role | Light | Dark | Meaning |
| --- | --- | --- | --- |
| Canvas | `#F5F3ED` | `#11161C` | Behind the reading surface |
| Paper | `#FCFBF8` | `#1B2026` | Default app surface |
| Ink | `#252B29` | `#EEF2EF` | Primary text |
| Teal | `#235E59` | `#93D4C6` | Actions |
| Rust | `#A33F26` | `#F5A68D` | Chapter labels, active rules, current tick |

App appearance is System, Light or Dark. Book appearance is Original, Paper, Quiet or Night. [ReadingPaper](src/ui/ReadingPaper.tsx) carries the book surface through the reader controls, status bar, safe areas and player. Returning to a list restores the app theme. Original Markdown and HTML follow the system. Keep the author’s PDF layout and EPUB artwork intact.

Resolve [cardPalette](src/shared/cardPalette.ts) against the current background. Blend eucalyptus (`#469981`) for notes and muted blue (`#6287C8`) for words. Adjust the final opaque colors to keep ink legible, including emphasis inside a sentence. Keep the six saved highlighter IDs and their ordering intact. A pencil, underline, check, taller tick, label or disclosure gives each color cue a second signal.

[Contrast tests](src/ui/tokens.jest.ts) measure unrounded sRGB contrast across app and reading themes, every gray and a color grid. Target at least 4.5:1 for ordinary text and 3:1 for essential graphics. Give controls a spoken name, role and relevant selected or expanded state. Keep controls inside safe areas and reachable above the keyboard.

## Reading and navigation

| Surface | First action | Additional controls |
| --- | --- | --- |
| Library | Resume from a single **Continue reading** row or open a book | Search annotations, filter by format, add or download books, open Words and Settings. Keep connection status, conflicts and updates accessible from the shelf |
| Header | Back returns to the place that opened this book. **Notebook** opens the current book’s annotations | **…** opens Find, Reading appearance, Bookmark page, Add page note and Silent Pacer where supported |
| Page | Tap the center to hide or restore the bars. Hold a word, or hold and drag, for help with it | Tap a highlight, a yellow line or a dot to see what was saved there |
| Footer | Contents or current location opens navigation. **Listen** starts device speech | Keep page jump, history, bookmarks and local and global marks together. Hide progress ticks first when space is tight |
| Playback | The transport replaces the footer and the position moves up | Keep playback available when the bars hide. Preserve Follow, speed, skips and voice recovery. Silent Pacer supports stepping, WPM, Ramp and Spotlight |
| Settings | App appearance, reading defaults and listening | Pairing, storage and conflict recovery, Mac Studio setup and check. HTML stays local |

Draw [cloth covers](src/ui/BookCover.tsx) locally and keep their appearance stable across renames. Put the format and meaningful counts in the subtitle. Separate file transfer and storage errors from ordinary metadata. Use underlined tabs consistently in search, appearance and Notebook.

[Article styles](src/markdown/styles.ts) start at 19 px with 1.54 line spacing and 28 px normal margins. Honor typography controls. Give recognized chapter openings a small rust label, serif heading and drop cap. Keep ordinary headings, code, diagrams, math, tables and embedded images readable. Show loading feedback until the first render or an error.

## Notes, words and tutor

| Notebook · Android | Words · Android |
| --- | --- |
| <img src="design/notebook.png" width="266" alt="Notes grouped by chapter with source passages visible"> | <img src="design/words.png" width="266" alt="The expanded curve row with pronunciation, source sentence, learned action and Open in book"> |

1. **Help opens in the line.** The [viewer](src/viewer/help.ts) moves the text below the selection down and puts the card in the space. The selection decides the help: a word gets its meaning, a sentence plain wording, a longer passage its steps. Never cover the passage being explained, and return the page to its place on closing. Selecting alone never moves the page. The [app](src/reader/help.ts) decides what the card says, so every book format behaves alike.
2. **Three voices.** The book speaks in serif. The tutor has a red edge, and a red ribbon only while it is thinking. The reader’s own words are yellow, in the card and as a line or dot on the page. The primary button is ink. One primary button at a time.
3. **Expand a word in place.** Share [WordBubble](src/ui/WordBubble.tsx) between the library bank and the book’s Words tab. Show the headword and a definition preview. Expand to reveal pronunciation, explanations, each source sentence, learned state and removal. Preserve per-book Markdown export and library Markdown and CSV export. Keep the same word in different books distinct.
4. **Give Back a destination.** Only **Open in book** navigates from a word. Restore the originating list, query, filters, expansion and scroll position on return. Collapse with the row or **Close**. Back from a source in Search or Notebook also restores the originating view. Android system Back follows the visible navigation.
5. **Wait for the reader to ask.** A selection offers help and sends nothing. The reader’s own earlier note comes before the tutor. Never start with a question or a quiz, and never judge what the reader wrote: **Compare** only lists what the passage says. Say when an answer goes beyond the book. Keep unfinished words however the card is left. Keep the dictionary, notes and saved words working offline or without a tutor.

## Motion and regression checks

| Transition | Enter / exit | Behavior |
| --- | --- | --- |
| Opening in the line | 340 ms | Move the text below with the card. In a paginated EPUB, open at once |
| Unfold | 310 / 210 ms | Reveal measured content from the attached edge. Fade in at full text size |
| Slide | 250 / 210 ms | Contents enters from the left. Appearance and Notebook enter from the right. Keep the underlying page still |
| Restore or Reduce Motion | Immediate | Use final geometry while the preference is unknown or enabled. Skip entrance motion for restored word rows |

[CardMotion](src/ui/CardMotion.tsx) cancels stale completions on reversal. Hide closing controls from touch and accessibility as soon as dismissal starts. Keep Follow and Pacer tints transient. Avoid idle motion and layout changes on word ticks.

- Run `Scripts/check.sh mobile` and the local two-client sync test when changing stored locations. Check [card motion](src/ui/cardMotion.jest.tsx), [the card in a real page](src/reader/helpViewer.jest.ts) and [contrast](src/ui/tokens.jest.ts).
- Run [reading-cards](.maestro/reading-cards.yaml) on a disposable install. It clears app data. Take help without a tutor, write and reopen a note, visit Notebook and check Night. Also run playback, notebook, highlight and six-color reopen flows.
- Compare the live chapter with the [prototype](../../docs/tutor-design/screens/reference.png). Check opening and reversing a card, keyboard clearance, long notes, narrow widths, large text, reduced motion, source jumps and Back. Verify stored annotations after reopening the book.
