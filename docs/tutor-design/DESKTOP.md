# Reader for Mac

Open a book, underline an idea, and write a thought in the space below it. The page stays visible throughout. **Notebook** brings back everything saved in this book. Asking for help is a separate action.

![A note points to the last line of the highlight. The same thought appears in the open notebook.](screens/mac.png)

These are captures of the running Mac app. The [cross-platform design](PRODUCTION.md) defines the reading experience. The [phone system](../../apps/mobile/DESIGN.md) shares its sample, color roles and motion with the Mac.

## First launch and return

<img src="screens/mac-library.png" alt="Library with the drop target and the illustrated sample book" width="460">

- **Library** puts the last open book first, then recent books. Use the PDF cover where available or draw a stable cover from the book identity. Keep Open, file drop, Settings and update actions available. Offer the same illustrated Gravity chapter as the phone. Create a local copy on first open, keep edits and annotations, and leave it out of sync. Opening an independently imported file with the same title follows the usual storage rules.
- **First open** starts with both sidebars closed. Use the native toolbar for history, highlight, zoom, reading appearance and Listen. Include sync and vault controls where supported. Keep native window state, menus, keyboard shortcuts and the title's edited indicator. Existing books restore their choices. The preference to open the inspector automatically is opt-in.
- **Bottom strip** gives the active pane Contents, a nine-tick progress indicator, Bookmark, the current location and Notebook. Clicking the location opens Go to Page. Below 490 pt, drop the ticks and use the Notebook icon with its accessible name. During playback, the player takes over. Keep voice and speed, audiobook alignment, seeking, Follow Along, Silent Visual Pacer and Stop within their existing playback flows.
- **Navigation** slides in from the left at 180–280 pt. Preserve pages, contents, marks, bookmarks, search results, annotations and contact sheet. **Notebook** slides in from the right at 280–380 pt. Retain a center minimum width of 320 pt. In split views, commands follow the active pane. Back and Forward traverse reading history. Use a disclosure or close button to hide details.

## From a passage to a note

1. Select text to reveal actions. A highlight keeps its saved swatch. Use the pencil, a margin note or Add Note to unfold the native editor.
2. Point the card at the final highlighted line. In single-column Markdown and HTML, reserve measured space below a simple paragraph when the selection ends within 66 CSS pixels of its end. Keep the gap out of saved scroll fractions. Recompute after changes to the viewport, text or theme.
3. Preserve the layout of PDFs, EPUB, columns, complex blocks and passages far from the paragraph end. Float the same editor close to the source and move it above the text near the lower edge. Let long notes scroll. Keep the pointer off a missing anchor.
4. **Save** leaves the note open in compact form. **Edit** or typing restores editing. Keep autosave, six swatches, links, copy, removal and available vault actions. Close with **×** or Escape. A pencil remains beside a saved note. Keep optional margin notes available.
5. **Notebook → Notes** shows all saved notes and highlights. Search, filter, sort or reveal passages in the same panel. Selecting a source returns to its text. Preserve multi-selection, context menus and exports.

## Words and help

![A saved word expands to show the dictionary, its sentence and a direct passage link.](screens/mac-words.png)

- Select a passage and press Return for help. The page moves over and a card opens beside it, joined to the first line by a red line. A word gets its meaning here. A sentence gets its hardest parts in plain words. A longer passage gets the steps of its argument, numbered in the margin. In a narrow pane the card sits under the passage. Selecting alone never moves the page or asks the tutor. Closing puts the page back.
- **In my words** covers the explanation while the reader writes. **Compare** shows what the passage says. **Keep** saves a note headed by the reader's own question. Notes they wrote earlier about the same subject appear before the tutor is asked.
- Look Up begins with the local dictionary. **Keep meaning** saves the word with its source sentence. In **Words**, show a short preview of long entries and offer **Full definition** inside the row. Preserve the complete definition for copying and export. The same disclosure works in the cross-book Words window. Filtering, learning status, bulk actions and explicit source jumps stay available.
- **Ask AI** is available from a selection and the inspector. **Ask About Passage…** on a note pins its source. Keep the question editable until submitted. Show the destination and context, and allow Stop, retry and deliberate saving. Explicit explanation and quick actions may submit their named requests. Opening a document, note, word or panel alone sends nothing.
- Keep General, AI, Vault, Phone and Shortcuts in Settings. Keep existing provider controls, pairing, offline behavior, diagnostics, updates, vault tools and keyboard remapping. The [feature matrix](PRODUCTION.md#production-coverage) covers platform-specific tools.

## Type, color and motion

| Role | Day | Night |
| --- | --- | --- |
| Page | `#FCFBF8` | `#1B2026` |
| Main ink | `#252B29` | `#EEF2EF` |
| Secondary ink | `#555F59` | `#AEBBB9` |
| Actions | `#235E59` | `#93D4C6` |
| Chapter labels and selection rules | `#A33F26` | `#F5A68D` |

![Night appearance with the note and surrounding text clearly separated.](screens/mac-night.png)

Use the Paper roles in ReaderDesign.swift. Set display titles in Baskerville, small serif labels in Georgia and note text in 17 pt Georgia Italic. Reserve system type for controls, metadata and forms. Start Markdown and HTML body text at a scaled 18 CSS pixels. Preserve the reader’s typography settings. Only style a chapter opening when the source has a corresponding label and heading. Leave ordinary headings alone.

Resolve opaque note and word surfaces against the actual paper. Check ink at 4.5 to 1 and essential edges at 3 to 1 against both paper and fill. Preserve the six numbered highlight colors. Support Original, Paper, Quiet and Night independently of system appearance. Combine color with a pencil, a pointer, an underline or a check mark.

Unfold from the top over 310 ms and close over 210 ms. Keep letters at their final size. Slide the sidebars from their own edge over 250 ms and close over 210 ms. Use the system Reduce Motion setting, settle immediately on restoration and keep the page still while idle.

## Acceptance checks

- Open the sample through the Library, save a note spanning two lines, then edit, close, reopen and verify the exact quote in the sidecar. Select across the drop cap and elsewhere in the paragraph. Check that the next paragraph returns to its original position and that the book hash is identical.
- Try the four themes, a narrow pane, split views, a PDF, EPUB, HTML and Markdown. Verify Find, bookmarks, navigation, vocabulary, inline and margin notes, playback and the on-demand tutor. Use isolated providers and sync fixtures.
- Run the hosted design, Library, note, WebKit, shortcut and deallocation tests. Run the repository PR gate. The [verification recipes](../../.claude/skills/verify/features/README.md) describe the interactive checks.
