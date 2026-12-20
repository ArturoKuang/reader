# Reader mobile design

[Product context](PRODUCT.md) · [Implementation tokens](src/ui/tokens.ts)

## Library

Use a single column with the book title as the strongest signal in each row. A colored spine, serif initial and format distinguish files without downloading cover art. Pick a deterministic color from the book fingerprint. Keep the actual format in the subtitle for screen readers. Give the latest unfinished local book a Continue reading label in place, with no duplicate row.

Pair the primary Add book action with connection status. Keep search visible and format filters underlined. Use the same tab treatment for notebook and search filters. Keep book titles to two lines on the shelf. Use system text for controls and metadata, tabular digits for progress, and a serif for quotations and headwords.

## Reading

The title and position share a compact header. The document gets the remaining space between header and tools. Center tap hides reading chrome. Keep Listen and Pace adjacent and label both. When either is active, replace the toolbar with its transport dock, respecting the bottom inset. Give Play the strongest contrast, keep Close accessible and wrap controls on narrow screens. Playback controls stay available when reading chrome is hidden.

A translucent green wash marks a spoken passage or paced sentence. A stronger tint indicates the paced word. Spotlight dims the area above and below the sentence. These effects are temporary and separate from saved highlights. Keep motion tied to actual progress. Avoid continuous animations, polling and layout changes on word ticks.

## Color and controls

| Role | Day | Night |
| --- | --- | --- |
| Canvas | `#F4F8F6` | `#101A1B` |
| Paper | `#FFFFFF` | `#192729` |
| Primary text | `#132F2D` | `#F4F4F6` |
| Actions and selection | `#006B58` | `#6BE3C2` |

Reading themes Original, Paper, Quiet and Night remain independent of app chrome. Keep the six saved highlight colors and the sync status contract from `spec/tokens.json`. Use the shared touch target minimum of 44 points, with at least 48 for playback controls and 52 for Play. Inputs use at least 16-point text. Use a consistent rounded stroke for navigation and player icons and meaningful accessibility labels.

## Study tools

Keep notes and vocabulary in readable rows with subtle separators. Show the selected passage above its actions. Keep one editing sheet in focus at a time. Use plain recovery instructions for missing voices, failed imports and unavailable services.
