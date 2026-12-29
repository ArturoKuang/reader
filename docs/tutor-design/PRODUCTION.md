# Reader · Production design

**Decision**  Unfold cards vertically. Slide navigation and inspector sidebars from their physical edge. Keep the reading surface still at rest. Use one motion vocabulary throughout the app, with system Reduce Motion taking priority.

## Chosen design

Use **Between the lines** as the default. The passage is the starting point, and the note stays attached to it. **In the margin** informs the optional Mac margin and the sliding notebook. **By ear** informs the player and Follow Along. These are ways to use the same book. There is no mode picker.

| Chosen mock | Android emulator | iPhone simulator |
| --- | --- | --- |
| <img src="screens/reference.png" width="264" alt="The selected Between the lines prototype"> | <img src="../../apps/mobile/design/reading.png" width="264" alt="The same chapter in the running Android app, with a saved note"> | <img src="../../apps/mobile/design/night.png" width="264" alt="The chapter and saved note in the iPhone app using Night"> |

The [mobile design system](../../apps/mobile/DESIGN.md) defines the components, typography, themes, navigation, motion and acceptance checks for every phone screen.

![Running Mac app with the prototype passage, a pointer below the green highlight and the same saved note in the inspector.](screens/mac.png)

Open **A Field Guide to Gravity** from either Library. It supplies the orbital illustration and chapter text. Preserve real documents’ artwork and the reader’s appearance choices. Keep prototype comparison controls outside the app. On the phone, notes and help open in the line in every format, and the text returns to its place when they close. On Mac, single-column Markdown and HTML can make room for the note below a nearby paragraph. PDF, paginated EPUB and constrained layouts keep a floating card to preserve locations. On Mac, keep autosave and use **Save** to finish editing while the card stays open. On the phone use **Edit** and **Keep**. See the [Mac design system](DESKTOP.md) for desktop layout, typography and native controls.

### Details to check against the reference

- Center the phone title in italic serif type and separate it from location metadata. Show a nine-tick progress indicator when the viewer reports a position and there's room. Keep the current tick taller so it can be identified without color. Hide the ticks first on narrow screens or at large text sizes. Notebook can collapse to its labeled icon. Keep Back, Find and Bookmark within reach.
- On Mac, give notes an edge and pointer that follow the selected line. Keep the pointer away from the rounded corners. Use a pencil, a location and an explicit close button. On the phone, the note sits directly under its line in yellow and needs no pointer. Preserve the six-color editor and the existing sharing, lookup and removal actions. A missing anchor gets no pointer.
- Keep Contents, location and Listen in the phone footer. The menu beside Back holds Find, Reading appearance, Bookmark page, Add page note and Silent Pacer. Opening a document must not turn on a tutor, start narration or submit a question. Hide unsupported actions for individual formats.
- Reserve the blue disclosure rows for vocabulary. The expanded row keeps the word visible, makes its sentence selectable where supported and separates a source jump from closing the row. Back from a source restores the notebook, its filters, scroll and expansion.

## A reading session

1. Resume a book from the library, a link or a mark. Restore the active page, reading appearance, zoom, panes and visible inspector without an entrance animation. The book title and position orient the reader. Keep toolbar commands reachable at narrow widths and retain the phone's tap-to-hide behavior.
2. Select text to be offered help. **Note** opens a blank note directly from the selection. The ⋯ menu still offers highlight colors, notes, listening and copying. A saved highlight with a note also has an affordance to open that note. Never run a tutor just because a selection, highlight or page appeared.
3. Open the note directly below the highlight. A persistent card has a pencil, a readable body, an explicit close control and the existing edit/save path. Close hides the card without deleting content. An open card must not dismiss in response to a timer. Keep a draft when a request fails. Use existing save, cancel, conflict and undo semantics.
4. Look up a word from the selection. Show the dictionary's first meaning, then what the word means here once the reader asks. Save it only when they choose Keep meaning. Each saved word is a disclosure row. Expand it in place, including on a phone. Page links are explicit navigation. A Back control returns to the previous reading position or the originating list and query. Closing a disclosure never adds a history entry.
5. When the reader asks for help, keep the passage visible or quoted and the response selectable. Make the source, active provider or Mac Studio destination, progress, Stop, retry and save choices legible. Only a deliberate save becomes a note. Closing returns to the book. There is no new Practice destination.

## Layout and rendering

- **Mac** uses the active document pane as the anchor. Keep native window traffic lights, title, edited indicator, toolbar tracking separators and window restoration. Left navigation remains resizable at 180–280 pt, center at least 320 pt, right inspector 280–380 pt. Use the existing system split-view collapse model for both edges. The inspector is the current book's notebook with counts, search and an on-demand Ask AI tab. Preserve both the menu commands and the keyboard route to the same actions.
- **Phone and tablet** share one hierarchy. Library → book → local tools. Center the title above the reader. Put the current location in the footer and move it to the header during playback. Chrome stays outside the text and the active playback dock owns the bottom safe area. A contextual card remains in the reader. Keep mobile navigation and settings panels dismissible without leaving the book. Respect safe areas, keyboard, rotation, large text and narrow widths. Minimum target 44 pt, transport 48 pt, primary play 52 pt.
- **Selection geometry** uses the end of the painted range in document coordinates converted to the pane. Prefer the space beneath it. Reposition or clamp at a clipped edge and let long content scroll. Avoid changing book offsets, PDF pagination, EPUB CFI or speech ranges. Native and paginated surfaces can overlay rather than inserting nodes in the book. Resolve the anchor again after layout or zoom. Page notes without a quote use the active page. A missing or stale anchor must never silently attach to a different passage.
- **Hierarchy** uses a serif for quoted text, headwords and personal writing, system sans for actions and metadata, tabular page counts, 12 pt corner radii, 8–16 pt internal spacing, restrained edges, no idle ornaments. Carry the active reading paper through the phone’s bars and safe areas. Restore app appearance when leaving the reader. Eucalyptus (#469981) identifies notes and muted blue (#6287C8) identifies vocabulary. Blend onto opaque paper, adjust text luminance for the actual fill. Use a pencil, underline, disclosure chevron, text or check in addition to color. Existing six saved highlighter IDs, ordering, sync colors and user selections remain unchanged.
- **Contrast** targets at least 4.5:1 for normal ink and 3:1 for essential graphical cues, using unrounded relative luminance. Test both appearances, Original, Paper, Quiet and Night and middle tones. Preserve keyboard focus outlines, VoiceOver and TalkBack names, roles, expanded state and source order. See [text contrast](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html), [non-text contrast](https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html) and [use of color](https://www.w3.org/WAI/WCAG22/Understanding/use-of-color.html).

## Motion contract

| Event | Geometry | Timing and interruption |
| --- | --- | --- |
| Unfold note, definition, saved word or answer details | Reveal from the top edge, clip the body to the visible height, fade the contents. Leave type at its final size. | 310 ms in, 210 ms out. Ease out to rest. |
| Slide navigation or inspector | From the originating edge. The center resizes through the existing split view. Use a native drawer where appropriate. | Use a native split view on Mac. Both platforms slide in over 250 ms and out over 210 ms. Reverse from the current state. |
| Selection, progress, speech and pacing | Only update the affected item or range. | No looping pulse, no animation on every chunk or word. |
| Reduce Motion, initial restoration, nonvisible window | Set the final geometry directly. | No timed delay to make controls available. |

A second tap may interrupt a transition. Prevent hidden controls from remaining interactive. Never animate font size or scale the book. Do not update storage or history for intermediate animation frames.

## Production coverage

| Surface | Mac | Phone and tablet |
| --- | --- | --- |
| Open, resume and recovery | Welcome, recents, Finder, drag and drop, deep links, paired sidecars, missing/moved files and re-anchor warnings | Library, import and Open With, local and synced shelf, search, filters, continue reading, resume offers, failed transfers and removal |
| Document | PDFKit, EPUB, Markdown and static HTML. Keep diagrams and source, callouts, math, local assets, wiki and external links, image lightbox and live reload | PDF.js, foliate, Markdown and local HTML. Preserve offline diagrams, source, links, tables, math, image behavior and import restrictions |
| Navigation | Contents, thumbnails, continuous/single/two-page, contact sheet, slideshow, page jump, zoom/fit, rotate, find/results, Back/Forward, bookmarks, local/global marks, split panes, active-pane keyboard focus | Contents, find and stepping, jump, history, marks, bookmarks, pinch, rotate, PDF layout, appearance and reading typography |
| Annotation | Selection bar, six colors, anchored and page notes, margin controls, search/sort/filter, batch edits, Markdown and deep-link copy, open in another pane, export, vault concepts and reveal | Selection, recolor, page and passage notes, undo, per-book and library notebooks, search, sort, filter and share |
| Words | Cache, dictionary, contextual explanation, refresh, save/undo, source jumps, counts, learned, batch selection/delete, per-book and library search and Markdown/CSV export | Dictionary with saved sentence, undo, synced explanations, expandable rows, learned state, book jump, book and library filters and exports |
| Listening | System voice, Kokoro, audiobook discovery, matching and recovery, seek, speed, Follow Along, skip headers/footers, silent pacing, Ramp, Spotlight | Listen, device voices and unavailable voice recovery, pause/resume, speed, estimated skip, Follow, Pace, WPM, step, Ramp, Spotlight, background interruption |
| Tutor and study | Ask AI, context, history, cancellation, provider override/settings/diagnostics, chapter brief, unpack, recall checkpoints, saved notes, vault Learn/Review/Wrap | Selection or word → Mac Studio tutor. Preserve dictionary without a connection. Keep synced Mac notes and explanations. No provider credentials on device. |
| Infrastructure | Sidecar, fallback, vault, external edit/conflict handling, QR pairing, sync states, settings, shortcuts, updates | TailDrive pairing and conflicts, storage notices, offline operation, local-only HTML, app and page themes, settings, Android updates, iOS delivery |

Existing feature limitations stay explicit. For example, HTML remains local to each device and retains static import restrictions. Appearance choices never overwrite author files. A local-only book is never automatically uploaded. User-invoked tutor requests are separate from sync.

## Phone tutor

Use [the private Studio service](../../Scripts/studio/README.md). A user-configured Tailscale HTTPS origin belongs to this device. Keep it separate from the sync server, keys and the book. Show a short description of what will be sent before submission. Send only bounded title, location, selection, nearby text, question and limited conversational context on explicit request. The Mac Studio bridge accepts a narrow JSON request from its configured Tailscale identity and invokes a fixed, tool-restricted router command in a temporary directory. The phone cannot choose shell arguments, tools, local paths or arbitrary routes. No automatic provider fallback on the phone. Keep generated text as text. Cancel and stale responses cannot replace another card. Explain unavailable, unconfigured, busy, denied and timed-out states. Saving starts a normal editable note at the source.

## Verification before release

- Exercise the native Mac app in isolated test mode. Check both edges, creation, edits, close/reopen, notebook, source navigation and word disclosure. Save, inspect the sidecar, compare the original book hash and tear down the scratch instance.
- Exercise mobile selection and word cards, navigation, lists, keyboard, reduced motion and themes. Test the tutor transport and router with synthetic excerpts and fake responses, including rejected requests, cancellation, errors and retry. Keep real paid providers outside automated tests.
- Run the repository PR gate and hosted tests including storage, playback, provider fakes and deallocation. Record actual device, simulator, automation and deployment coverage separately from this acceptance plan.
