# Reader mobile design system

[Product](PRODUCT.md) · [Cross-platform spec and original mock](../../docs/tutor-design/PRODUCTION.md) · [Components](src/ui/Paper.tsx) · [Tokens](src/ui/tokens.ts)

**Between the lines** is the default. Open the book at the last passage, keep the page quiet, and open help or the reader’s own writing in the line it belongs to. The book supplies the illustration and chapter structure. The app supplies consistent typography, controls, motion and a route back.

| Library · Android | Reading · Android | Night · iPhone |
| --- | --- | --- |
| <img src="design/library.png" width="246" alt="The Library: the book being read with its last line, then the other books as covers"> | <img src="design/reading.png" width="246" alt="The reader’s own note open between the line it is about and the next"> | <img src="design/night.png" width="246" alt="The same passage at night, with the reader’s earlier note above the offer of help"> |

These captures show the running app on an emulator and simulator. **A Field Guide to Gravity** is a bundled Markdown sample. The note, marks and word in these examples were created during QA. A fresh copy opens unmarked.

## Foundations

Use [Paper](src/ui/Paper.tsx) for typography, page titles, geometry, controls, tabs and fields. Use [Glass](src/ui/Glass.tsx) for what floats over a page on iPhone and iPad. It is tinted with the sheet color, so that its icons stay readable over a white PDF at night. Use [Icon](src/ui/Icon.tsx) for strokes and [PaperSheet](src/ui/PaperSheet.tsx) for panels. Reuse these components when adding a screen. Read shared highlight IDs, sync states, dimensions and base text sizes from [generated tokens](src/contract/tokens.generated.ts). Change those values at [the source](../../spec/tokens.json).

| Role | Size / line | Use |
| --- | --- | --- |
| Display | 33 / 40 bold on iOS, 30 / 38 regular on Android | The name of a place: Library, Notes, Search |
| Heading, title | 20 / 26 or 22 / 28, 17 / 23 | Panel titles, sections. The phone’s own type |
| Book, passage | 19 / 24 bold, 18 / 26 | Book names, ideas, the book’s words. New York on iOS, system serif on Android |
| Body, label | 16 / 23, 14 / 19 | Explanations, inputs, the reader’s notes and actions |
| Meta, kicker | 13 / 18 | Source and counts, small section labels in sentence case |

Serif is for the book: its title, its words and what it is about. Everything else is the phone’s own type.

The three places share [one layout](src/ui/homeLayout.ts): a gutter of 20 on a phone and 48 on a tablet, up to 1000 wide. Elsewhere, use a single column up to 720 wide with a gutter of 22. The card inset is 16, the standard gap 12, and the card radius 12. Use fine rules between rows. Reserve a filled card for information that opens in context. Keep controls at least 44 logical units, transport targets 48, and primary Play 52. Allow labels to wrap or collapse to named icons when text grows. Keep the title centered independently of the controls on each side.

### Ink, paper and contrast

| Role | Light | Dark | Meaning |
| --- | --- | --- | --- |
| Paper | `#FFFFFF` | `#191918` | Default app surface |
| Ink | `#23221F` | `#E9E7E2` | Primary text and actions |
| Muted | `#6B6A66` | `#A6A39D` | Sources, counts, quiet state |
| Red | `#C5391F` | `#FF7C65` | The tutor, and where you are |
| Bar, pill | `#F1EFE9`, `#E2DFD5` | `#211F1D`, `#46433B` | Android’s navigation bar and add button |

App appearance is System, Light or Dark. Book appearance is Original, Paper, Quiet or Night. [ReadingPaper](src/ui/ReadingPaper.tsx) carries the book surface through the reader controls, status bar, safe areas and player. Returning to a list restores the app theme. Original follows the app into the dark in every format, where a PDF’s pages stay white and only the desk around them darkens. Keep the author’s PDF layout and EPUB artwork intact.

Whatever the reader wrote is yellow, everywhere: [ownWords](src/shared/ownWords.ts) has the fill, line and ink for light and dark. A kept word is a plain card with a yellow outline. Keep the six saved highlighter IDs and their ordering intact. An underline, dot, label or disclosure gives each color cue a second signal.

[Contrast tests](src/ui/tokens.jest.ts) measure unrounded sRGB contrast on every app surface. Target at least 4.5:1 for ordinary text and 3:1 for essential graphics. Give controls a spoken name, role and relevant selected or expanded state. Keep controls inside safe areas and reachable above the keyboard.

## Reading and navigation

| Surface | First action | Additional controls |
| --- | --- | --- |
| Library | Go on with the book being read, shown with its last line and place | The other books as covers. Add a book, Settings. Everyday sync state and updates wait at the end of the page and move to the top only when they need the reader |
| Notes | Read what you wrote and kept, **By idea** or **By book** | Tap a note to read it whole and go to its place. **Words** opens the word bank |
| Search | One field over notes, the text of books and titles | A line opens the book there and lights it up. Back returns to the results |
| Page | It has the whole screen. The controls show when a book opens and leave by themselves, or as soon as the reader moves on. Tap the center to bring them back. Hold a word, or hold and drag, for help with it | Tap a highlight, a yellow line or a dot to see what was saved there |
| [Controls](src/ui/reader/ReaderChrome.tsx) | Back, then **Contents**, **Listen**, **Text size and theme** and **Notes in this book** | On an iPhone a round glass Back and a glass dock, on an iPad glass along the top with the title for Contents, on Android a top bar and a bottom bar. The place shows above the dock |
| [Sheets](src/ui/PaperSheet.tsx) | They rise from the bottom. On an iPad they float at the right beside the page | **Contents** also has Find, bookmarks, marks, page jump and history. **Notes in this book** has page notes and the full notebook. **Text size and theme** has Silent Pacer and leaves the page in view while it changes |
| Playback | The player takes the place of the dock and stays when the controls hide | Preserve Follow, speed, steps by sentence, **Explain this** and voice recovery. Silent Pacer supports stepping, WPM, Ramp and Spotlight |
| After a jump | **Back to where you were** stays for 12 seconds | Undo takes its place, and never the other way around |
| Settings | App appearance, reading defaults and listening | Pairing, storage and conflict recovery, Mac Studio setup and check. HTML stays local |

Each platform keeps the three places where it always does: [floating glass](src/ui/HomeTabs.tsx) at the bottom of an iPhone with search as its own button, glass at the top of an iPad, and a navigation bar with a round add button on Android. A place keeps its scrolling and its search while another one, or a book, is open.

Draw [cloth covers](src/ui/BookCover.tsx) for books not opened yet. A PDF then shows its first page and an EPUB its own cover. Put one short fact under a title: how far, or where the file is. Separate file transfer and storage errors from ordinary metadata. Use underlined tabs in Notebook, and [segments](src/ui/Segments.tsx) to switch what one page or sheet lists.

[Article styles](src/markdown/styles.ts) start at 19 px with 1.54 line spacing and 28 px normal margins. Honor typography controls. Give recognized chapter openings a small rust label, serif heading and drop cap. Keep ordinary headings, code, diagrams, math, tables and embedded images readable. Show loading feedback until the first render or an error.

## Notes, words and tutor

| Notebook · Android | Words · Android |
| --- | --- |
| <img src="design/notebook.png" width="266" alt="Notes grouped by chapter with source passages visible"> | <img src="design/words.png" width="266" alt="The expanded curve row with pronunciation, source sentence, learned action and Open in book"> |

1. **Help opens in the line.** The [viewer](src/viewer/help.ts) moves the text below the selection down and puts the card in the space. The selection decides the help: a word gets its meaning, a sentence plain wording, a longer passage its steps. Never cover the passage being explained, and return the page to its place on closing. Selecting alone never moves the page. **From 1000 points on it goes beside the page**, as on the Mac: the page moves aside, a thin line leads from the passage to a floating card, and no line of text moves apart. The steps stay in the card, and their numbers in the margin light up the sentence. A window that wide shows one EPUB page, and a PDF page that leaves room for the card when its print stays easy to read. Where the card does not fit, as beside a page zoomed in, help opens in the line. The [app](src/reader/help.ts) decides what the card says, so every book format behaves alike.
2. **Three voices.** The book speaks in serif. The tutor has a red edge, and a red ribbon only while it is thinking. The reader’s own words are yellow, in the card and as a line or dot on the page. The primary button is ink. One primary button at a time.
3. **Expand a word in place.** Share [WordBubble](src/ui/WordBubble.tsx) between the library bank and the book’s Words tab. Show the headword and a definition preview. Expand to reveal pronunciation, explanations, each source sentence, learned state and removal. Preserve per-book Markdown export and library Markdown and CSV export. Keep the same word in different books distinct.
4. **Give Back a destination.** Only **Open in book** navigates from a word. Restore the originating list, query, filters, expansion and scroll position on return. Collapse with the row or **Close**. Back from a source in Search or Notebook also restores the originating view. Android system Back follows the visible navigation.
5. **Wait for the reader to ask.** A selection offers help and sends nothing. The reader’s own earlier note comes before the tutor. Never start with a question or a quiz, and never judge what the reader wrote: **Compare** only lists what the passage says. Say when an answer goes beyond the book. Keep unfinished words however the card is left. Keep the dictionary, notes and saved words working offline or without a tutor.

**Selecting text** keeps the passage in place. **Note** opens the editor without a tutor request. The ⋯ menu keeps its writing action and all six colors. If an earlier note arrives while the menu is open, show it when the reader closes the menu so the action under their finger stays put.

## Reviewing a note or word

Keep **Notebook** and **All notes** visible below the scrolling notes. Allow a second row when the labels need it. In Notebook use a shorter book heading at large text sizes so the reader can still scroll the entries. Keep the review action inside the note’s divider or word’s border and separate from the tap that opens the source. Give the action a spoken name that identifies the entry.

In Library, present the due count and books together so a book stays under the reader’s finger as the shelf loads. With nothing due, leave that space to the books.

Use the saved question, or the source line when a question is missing. Keep the answer hidden until requested. The draft, confidence and current step stay put on a trip to the book and back. After reveal, keep the two answers distinct. Keep all four ratings and their next intervals together. Pin them only with room to read the answer. On short screens or at large type sizes, **Grades** moves to them in one tap. The largest text sizes can use a single column.

Check the last line of a long answer above the software keyboard, including on a small iPhone with large text. Check a rapid second rating tap, an unavailable schedule and a failed save. Only a successful change should advance the queue.

## Motion and regression checks

| Transition | Enter / exit | Behavior |
| --- | --- | --- |
| Opening in the line | 340 ms | Move the text below with the card. In a paginated EPUB, open at once |
| Opening beside the page | 340 ms | Move the page over while the card comes in from the right and the line is drawn to it. The card grows with what it says, and stays above the keyboard |
| Unfold | 310 / 210 ms | Reveal measured content from the attached edge. Fade in at full text size |
| Slide | 250 / 210 ms | Notebook enters from the right. Keep the underlying page still |
| Controls | 260 ms | Fade, from 10 above and 16 below. With a screen reader on, they never leave |
| Sheet | 380 / 260 ms | Rise with the scrim. Follow a finger that pulls the sheet down, and close after 90 or a flick. A sheet opened from another takes its place without rising again |
| Restore or Reduce Motion | Immediate | Use final geometry while the preference is unknown or enabled. Skip entrance motion for restored word rows |

[CardMotion](src/ui/CardMotion.tsx) cancels stale completions on reversal. Hide closing controls from touch and accessibility as soon as dismissal starts. Keep Follow and Pacer tints transient. Avoid idle motion and layout changes on word ticks.

- Run `Scripts/check.sh mobile` and the local two-client sync test when changing stored locations. Check [card motion](src/ui/cardMotion.jest.tsx), [the card in a real page](src/reader/helpViewer.jest.ts) and [contrast](src/ui/tokens.jest.ts).
- Run [reading-cards](.maestro/reading-cards.yaml) on a disposable install. It clears app data. Take help without a tutor, write and reopen a note, visit Notebook and check Night. A flow brings the controls back with [show-controls](.maestro/common/show-controls.yaml). Also run playback, notebook, highlight and six-color reopen flows.
- Compare the live chapter with the [prototype](../../docs/tutor-design/screens/reference.png). Check opening and reversing a card, keyboard clearance, long notes, narrow widths, large text, reduced motion, source jumps and Back. Verify stored annotations after reopening the book.
