# Reader Mobile — Design System (`DESIGN.md`)

Mobile-first design discipline for **Reader** (iOS & Android), unified with the macOS app's **Quiet Editorial Utility ("Editorial Margin Scholar")** aesthetic and `spec/tokens.json`.

## 1. Product & Aesthetic Anchor

- **User & Job:** Serious readers studying PDF, EPUB, and Markdown books on phone and tablet—reading comfortably, highlighting in 6 colors, capturing margin/passage/page notes, looking up words in context, asking grounded AI questions, navigating by TOC/bookmarks/marks/find, listening with Read Aloud, and syncing with Mac.
- **Craft Mode:** *Quiet Editorial Utility* — calm editorial reading surfaces paired with disciplined, flat-typographic utility controls.
- **Primary Viewport Anchor:**
  - **Library:** The reading shelf list (book title, format, reading progress, highlight/note counts) — single scannable column, zero bento-card clutter.
  - **BookReader:** The book surface itself fills the viewport; single slim top bar + thumb-zone bottom bar toggle cleanly on center tap.
  - **Notebook / Words / Search / Ask AI:** Flat typographic marginalia rows separated by `1px` hairlines and `2–3px` left rules (`maxCardNesting <= 1`).

### 4 Aesthetic Coordinates

1. **Density:** *Balanced Editorial Utility* — `15–16px` serif quotes and body prose, `12–13px` tabular metadata (`fontVariant: ["tabular-nums"]`), minimum `44×44pt` touch targets on every control.
2. **Personality:** *Utilitarian / Quiet Editorial* — interface recedes behind the book. Serif headwords & quotes, clean system sans chrome, concrete domain verbs ("Save note", "Undo save", "Save as note", "Export Markdown").
3. **Materiality:** *Flat Typographic* — tonal steps (`canvas` → `paper` → `subtle`), `1px` hairlines, `2–3px` left margin rules, single-layer bottom sheets with grab handles. Zero nested bordered cards, zero heavy drop shadows.
4. **Color Posture:** *Warm Neutral + 1 Surgical Accent* — warm paper canvas (`#F6F5F3` light, `#141416` dark) carries 95% of pixels; surgical accent (`#2563EB` light / `#60A5FA` dark, `>= 4.5:1` contrast) reserved for active controls and primary actions; the 6 contract highlight colors from `spec/tokens.json` appear strictly on highlights and filter dots.

### Reference Anchors & Anti-Goals

- **Borrow:** Reader macOS (`AskAIView`, `LookupCardView`, `TTSPlayerView`) flat marginalia, 2pt margin rules, and reading themes (`Original / Paper / Quiet / Night`); Apple Books / iA Writer mobile thumb-zone ergonomics (tap-to-toggle chrome, single active bottom sheet).
- **Anti-Goals (Banned):**
  1. Zero chat bubbles, bot avatars, or sparkle icons in Ask AI.
  2. Zero nested bordered cards inside cards (`maxCardNesting <= 1`).
  3. Zero duplicate primary CTAs per viewport, zero cramped desktop multi-column sidebars on `390px` screens, zero `<16px` text inputs.

## 2. Semantic Tokens & Contrast Guarantees (WCAG AA >= 4.5:1)

All highlight colors, sync status chips, spacing (`4/8/12/16/24/32`), radii, typography scale, and `44pt` touch target stay locked to `spec/tokens.json`.

| Token | Light (`#F6F5F3` canvas) | Dark (`#141416` canvas) | Usage |
|---|---|---|---|
| `canvas` | `#F6F5F3` | `#141416` | App background |
| `paper` | `#FFFFFF` | `#1E1E22` | Sheets, elevated rows, inputs |
| `subtle` | `#ECEAE5` | `#2A2A30` | Input fields, inactive pills, tracks |
| `ink` | `#1C1C1E` | `#F4F4F6` | Primary text (`>14:1` contrast) |
| `inkSecondary` | `#525258` | `#B4B4BE` | Secondary labels & metadata (`>=6.4:1`) |
| `muted` | `#5E5E64` | `#9E9EA8` | Captions & placeholders (`>=5.4:1`) |
| `line` | `#DFDDD7` | `#32323A` | `1px` hairline dividers |
| `accent` | `#1D63D8` | `#60A5FA` | Primary interactive accent (`>=5.2:1`) |
| `accentInk` | `#FFFFFF` | `#0F172A` | Text on accent fill (`>=5.2:1`) |
| `statusReady` | `#157A42` | `#4ADE80` | Synced / learned / ready |
| `statusWarn` | `#9A5B00` | `#FBBF24` | Conflict / warning |
| `statusError` | `#B91C1C` | `#F87171` | Destructive / error |

### Reading Themes (EPUB & Markdown)

- **Original:** `#FFFFFF` bg, `#1C1C1E` ink, `#525258` secondary
- **Paper:** `#F8F2E4` bg, `#2B2118` ink, `#6B5B4B` secondary
- **Quiet:** `#1F2329` bg, `#D5DAE0` ink, `#8E97A4` secondary
- **Night:** `#121214` bg, `#E6E6EA` ink, `#9898A2` secondary

## 3. Closed Sum-Type UI States

Every stateful surface models mutually exclusive states (`loading | empty | populated | error | offline | extreme-data`) — never overlapping booleans:

- **Library:** `loading` (skeleton rows matching book row geometry), `empty` (clear onboarding prompt + single `Add book` CTA), `populated` (filter/sort bar + reading shelf), `error` (plain-English banner + Retry / Dismiss).
- **BookReader Sheets (single active sheet mutex):** `"none" | "highlight" | "page-note" | "lookup" | "ask-ai" | "navigation" | "appearance" | "marks"`. Opening any sheet cleanly dismisses/flushes the previous one so overlays never stack.
- **Ask AI:** `unconfigured` (direct CTA to Settings → AI), `idle` (context focus + quick prompts), `streaming` (live progress + Stop), `populated` (flat marginalia turns with Copy & Save as Note), `error` (exact provider error + Retry).
- **Word Lookup:** `loading`, `ready` (dictionary + optional AI in-context gloss, sentence quote, Undo Save, Learned toggle, Refresh, Ask AI handoff), `not-found` (clean fallback + Ask AI handoff).

## 4. Mobile Touch Physics & Motion

- Every interactive target `>= 44×44pt`.
- Every `<TextInput>` / `<input>` `>= 16px` font size (prevents mobile zoom and improves legibility).
- Bottom sheets respect `useSafeAreaInsets().bottom` and `KeyboardAvoidingView`.
- High-frequency controls (page turn, filter switch, tab select): `0ms` instant feedback. Occasional sheets/toasts: `150–220ms` compositor-only (`transform`, `opacity`), respecting reduced motion.
