import { cardPalette } from "../shared/cardPalette";
import { ORIGINAL_ARTICLE_DARK_BACKGROUND, readingThemes } from "../shared/readingThemes";

function inks(background: string) {
  const { noteInk, wordInk } = cardPalette(background);
  return { noteInk, wordInk };
}

const passageInks = Object.fromEntries([
  ...Object.values(readingThemes).map((theme) => [theme.id, inks(theme.background)]),
  ["articleDark", inks(ORIGINAL_ARTICLE_DARK_BACKGROUND)],
]);

/** Positions a native card relative to the live passage, outside the document text index. */
export const CARD_ANCHOR_SCRIPT = `
const passageInks = ${JSON.stringify(passageInks)};
// Leave enough contrast for text under the SVG/PDF overlay on dark pages.
const wordTintOpacity = 0.2;
function decorateMark(mark, highlight, theme) {
  const colors = passageInks[theme] || passageInks.original;
  const word = watchedCard?.word && watchedCard.id === highlight.id;
  mark.style.background = word ? rgba(colors.wordInk, wordTintOpacity) : rgba(highlight.hex);
  if (word || highlight.hasNote) mark.style.boxShadow = "inset 0 -2px " + (word ? colors.wordInk : colors.noteInk);
}
function cardAnchor(rects, frame) {
  const viewport = window.visualViewport;
  const width = viewport?.width || window.innerWidth;
  const height = viewport?.height || window.innerHeight;
  const dx = (frame?.left || 0) - (viewport?.offsetLeft || 0);
  const dy = (frame?.top || 0) - (viewport?.offsetTop || 0);
  let anchor;
  for (const rect of rects) {
    const left = Math.max(0, rect.left + dx);
    const right = Math.min(width, rect.right + dx);
    const top = Math.max(0, rect.top + dy);
    const bottom = Math.min(height, rect.bottom + dy);
    if (!(right > left && bottom > top)) continue;
    if (!anchor) anchor = { top: top / height, bottom: 0, x: 0 };
    anchor.top = Math.min(anchor.top, top / height);
    if (bottom / height >= anchor.bottom) {
      anchor.bottom = bottom / height;
      anchor.x = (left + right) / (2 * width);
    }
  }
  return anchor;
}
function rangeAnchor(range) {
  if (!range?.getClientRects) return;
  const frame = range.startContainer?.ownerDocument?.defaultView?.frameElement;
  return cardAnchor(range.getClientRects(), frame?.getBoundingClientRect());
}
function paintedAnchor(id) {
  const nodes = document.querySelectorAll('.mark[data-id="' + escapeAttrValue(id) + '"]');
  return cardAnchor(Array.from(nodes, node => node.getBoundingClientRect()));
}
// Coalesce reflow and scroll into one measurement per frame. No polling or
// messages when the passage is out of view or the card has been dismissed.
let watchedCard = null;
let cardFrame = 0;
function refreshCard() {
  if (!watchedCard || cardFrame) return;
  cardFrame = requestAnimationFrame(() => {
    cardFrame = 0;
    const card = watchedCard;
    if (!card) return;
    let anchor = null;
    try { anchor = card.measure() || null; }
    catch { /* EPUB may have already unloaded this chapter. */ }
    const key = JSON.stringify(anchor);
    if (card.last === key) return;
    card.last = key;
    emit({ type: "card-position", id: card.id, anchor });
  });
}
function watchCard(id, measure, word = false) {
  const previousWord = watchedCard?.word ? watchedCard.id : null;
  watchedCard = id ? { id, measure, word, last: null } : null;
  // Blue ink lasts only for the lookup. Never change the user's swatch.
  if (previousWord && highlights.has(previousWord)) paint(highlights.get(previousWord));
  if (word && id && highlights.has(id)) paint(highlights.get(id));
  for (const target of [window, window.visualViewport]) {
    if (!target) continue;
    for (const event of ["resize", "scroll"]) {
      if (id) target.addEventListener(event, refreshCard, { passive: true });
      else target.removeEventListener(event, refreshCard);
    }
  }
  refreshCard();
}
`;
