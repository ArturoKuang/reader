# Reader · Production design

**Decision**  Unfold cards vertically. Slide navigation and inspector sidebars from their physical edge. Keep the reading surface still at rest. Use one motion vocabulary throughout the app, with system Reduce Motion taking priority.

## A reading session

1. Resume a book from the library, a link or a mark. Restore the active page, reading appearance, zoom, panes and visible inspector without an entrance animation. The book title and position orient the reader. Keep toolbar commands reachable at narrow widths and retain the phone's tap-to-hide behavior.
2. Select text to reveal the existing actions. A saved highlight with a note also has an affordance to open that note. Never run a tutor just because a selection, highlight or page appeared.
3. Open the note directly below the highlight. A persistent card has a pencil, a readable body, an explicit close control and the existing edit/save path. Close hides the card without deleting content. An open card must not dismiss in response to a timer. Keep a draft when a request fails. Use existing save, cancel, conflict and undo semantics.
4. Look up a word from the selection. Present its meaning, provenance and sentence together. Show a cached explanation when available. On Mac, offer Explain in context to ask the configured lookup provider explicitly. On mobile, offer the same action to open the Studio question card. Each saved word is a disclosure row. Expand it in place, including on a phone. Page links are explicit navigation. A Back control returns to the previous reading position or the originating list and query. Closing a disclosure never adds a history entry.
5. When the reader asks for help, keep the passage visible or quoted and the response selectable. Make the source, active provider or Mac Studio destination, progress, Stop, retry and save choices legible. Only a deliberate save becomes a note. Closing returns to the book. There is no new Practice destination.

## Layout and rendering

- **Mac** uses the active document pane as the anchor. Keep native window traffic lights, title, edited indicator, toolbar tracking separators and window restoration. Left navigation remains resizable at 180–280 pt, center at least 320 pt, right inspector 280–380 pt. Use the existing system split-view collapse model for both edges. The inspector is the current book's notebook with counts, search and an on-demand Ask AI tab. Preserve both the menu commands and the keyboard route to the same actions.
- **Phone and tablet** share one hierarchy. Library → book → local tools. A compact title and location sit above the reader. Chrome stays outside the text and the active playback dock owns the bottom safe area. A contextual card remains in the reader. Keep mobile navigation and settings panels dismissible without leaving the book. Respect safe areas, keyboard, rotation, large text and narrow widths. Minimum target 44 pt, transport 48 pt, primary play 52 pt.
- **Selection geometry** uses the end of the painted range in document coordinates converted to the pane. Prefer the space beneath it. Reposition or clamp at a clipped edge and let long content scroll. Avoid changing book offsets, PDF pagination, EPUB CFI or speech ranges. Native and paginated surfaces can overlay rather than inserting nodes in the book. Resolve the anchor again after layout or zoom. Page notes without a quote use the active page. A missing or stale anchor must never silently attach to a different passage.
- **Hierarchy** uses a serif for quoted text, headwords and personal writing, system sans for actions and metadata, tabular page counts, 12 pt corner radii, 8–16 pt internal spacing, restrained edges, no idle ornaments. Color follows reading paper on the page and the app appearance in chrome. Eucalyptus (#469981) identifies notes and muted blue (#6287C8) identifies vocabulary. Blend onto opaque paper, adjust text luminance for the actual fill. Use a pencil, underline, disclosure chevron, text or check in addition to color. Existing six saved highlighter IDs, ordering, sync colors and user selections remain unchanged.
- **Contrast** targets at least 4.5:1 for normal ink and 3:1 for essential graphical cues, using unrounded relative luminance. Test both appearances, Original, Paper, Quiet and Night and middle tones. Preserve keyboard focus outlines, VoiceOver and TalkBack names, roles, expanded state and source order. See [text contrast](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html), [non-text contrast](https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html) and [use of color](https://www.w3.org/WAI/WCAG22/Understanding/use-of-color.html).

## Motion contract

| Event | Geometry | Timing and interruption |
| --- | --- | --- |
| Unfold note, definition, saved word or answer details | Reveal from the top edge, clip the body to the visible height, fade the contents. Leave type at its final size. | 310 ms in, 210 ms out. Ease out to rest. |
| Slide navigation or inspector | From the originating edge. The center resizes through the existing split view. Use a native drawer where appropriate. | Mac uses a 250 ms native transition. Phone slides in over 250 ms and out over 210 ms. Reverse from the current state. |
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
