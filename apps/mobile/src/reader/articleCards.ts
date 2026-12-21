/** Native cards need a gap in scrollable prose. Change layout only, so saved
 * offsets, Find, spoken text and the author's book all keep the same content. */
export const ARTICLE_CARDS = `
const paragraphById = new Map();
let cardGap = null;
function rememberParagraph(id, range) {
  const start = range.startContainer?.parentElement?.closest("p");
  const end = range.endContainer?.parentElement?.closest("p");
  if (start && start === end && start.matches("section[data-section-index] > p")) {
    paragraphById.set(id, start);
  }
}
function articleAnchor(id) {
  const mark = paintedAnchor(id);
  const paragraph = paragraphById.get(id);
  const viewport = window.visualViewport;
  if (!mark || !paragraph?.isConnected || (viewport && viewport.scale !== 1)) return mark;
  const height = viewport?.height || window.innerHeight;
  const gap = cardGap?.paragraph === paragraph ? cardGap.height : 0;
  const edge = paragraph.getBoundingClientRect().bottom - gap - (viewport?.offsetTop || 0);
  // Fall back to the selected line in long paragraphs or at a clipped edge.
  if (edge < mark.bottom * height - 1 || edge > height - 170 || edge - mark.bottom * height > 90) return mark;
  return { ...mark, bottom: Math.max(mark.bottom, edge / height), inline: true };
}
function setCardSpace(id, requested, reduced) {
  if (id !== watchedCard?.id || !Number.isFinite(requested)) return;
  const paragraph = paragraphById.get(id);
  const amount = paragraph?.isConnected ? Math.min(500, Math.max(0, requested)) : 0;
  const previous = cardGap;
  if (!amount && !previous) return;
  if (previous?.paragraph === paragraph && previous.height === amount) return;
  const element = previous?.paragraph || paragraph;
  const delta = amount - (previous?.height || 0);
  const edge = element.getBoundingClientRect().bottom;
  const article = document.getElementById("article-wrap");
  const before = article.offsetHeight;
  if (previous) previous.paragraph.style.removeProperty("padding-bottom");
  cardGap = amount ? { paragraph, height: amount, reduced } : null;
  if (amount) paragraph.style.paddingBottom = amount + "px";
  if (edge <= 0 && article.offsetHeight !== before) window.scrollBy(0, article.offsetHeight - before);
  repaintAll();
  // Move subsequent prose and its ink together without relaying out each frame.
  if (reduced || edge <= 0 || !element.animate || passage || findMarks.length || pacer.active) return;
  const motion = { duration: delta > 0 ? 310 : 210, easing: delta > 0 ?
    "cubic-bezier(.22,.75,.2,1)" : "cubic-bezier(.36,0,.5,1)" };
  const shift = [{ transform: "translateY(" + (-delta) + "px)" }, { transform: "translateY(0)" }];
  function moveFollowing(block) {
    for (let node = block.nextElementSibling; node; node = node.nextElementSibling) {
      if (node.getBoundingClientRect().top > window.innerHeight + Math.abs(delta)) break;
      node.animate(shift, motion);
    }
  }
  moveFollowing(element);
  moveFollowing(element.parentElement);
  for (const mark of document.querySelectorAll("#marks .mark")) {
    if (mark.getBoundingClientRect().top >= edge + delta - 1) mark.animate(shift, motion);
  }
}
function followArticleCard(id, word) {
  if (cardGap && id !== watchedCard?.id) setCardSpace(watchedCard.id, 0, cardGap.reduced);
  watchCard(id, () => articleAnchor(id), word);
}
function readingOffset(value) {
  if (!cardGap) return value;
  const top = cardGap.paragraph.getBoundingClientRect().bottom + window.scrollY - cardGap.height;
  return value - Math.min(cardGap.height, Math.max(0, value - top));
}
`;
