/**
 * How highlights and notes look on the page. A highlight is a wash of color, a note or a kept word
 * is a yellow line under its words, and an earlier note that comes up again is a hollow square.
 */
export const MARK_SCRIPT = `
const NOTE_LINE = { light: "#efc441", dark: "#cfa836" };
// The boxes of text in a PDF end right under its letters, so there the line goes below the box.
function decorateMark(mark, highlight, dark, below) {
  const line = dark ? NOTE_LINE.dark : NOTE_LINE.light;
  if (inMargin(highlight)) {
    mark.classList.add("margin");
    mark.style.cssText += highlight.look === "dot" ? ";border-radius:50%;background:" + line
      : ";box-sizing:border-box;border-radius:3px;border:2px solid var(--reader-echo," + line + ")";
    return;
  }
  if (highlight.look !== "note") mark.style.background = rgba(highlight.hex);
  if (highlight.look === "note" || highlight.hasNote) {
    mark.style.boxShadow = (below ? "0 2px " : "inset 0 -2px ") + line;
    if (below) mark.style.borderRadius = "2px 2px 0 0";
  }
}
function inMargin(highlight) {
  return highlight.look === "dot" || highlight.look === "echo";
}
function hideEchoes(hidden) {
  if (hidden) document.documentElement.style.setProperty("--reader-echo", "transparent");
  else document.documentElement.style.removeProperty("--reader-echo");
}
// The browser lists an element and the words in it separately. One box for each line keeps the wash even.
function lineBoxes(rects) {
  const lines = [];
  for (const { left, right, top, bottom, width, height } of rects) {
    if (!(width > 0 && height > 0)) continue;
    const line = lines[lines.length - 1];
    const shared = line ? Math.min(line.bottom, bottom) - Math.max(line.top, top) : 0;
    if (line && shared > 0.5 * Math.min(line.height, height) && left - line.right < height && line.left - right < height) {
      line.left = Math.min(line.left, left);
      line.right = Math.max(line.right, right);
      line.top = Math.min(line.top, top);
      line.bottom = Math.max(line.bottom, bottom);
      line.width = line.right - line.left;
      line.height = line.bottom - line.top;
    } else {
      lines.push({ left, right, top, bottom, width, height });
    }
  }
  return lines;
}
// A note on a whole argument would underline every line, so it gets one dot in the margin instead.
function markRects(highlight, rects) {
  const shown = lineBoxes(rects);
  if (!inMargin(highlight) || !shown.length) return shown;
  const size = highlight.look === "dot" ? 7 : 10;
  const first = shown[0];
  const left = Math.min(...shown.map((rect) => rect.left));
  const top = first.top + (first.height - size) / 2;
  const x = Math.max(2, left - size - 6);
  return [{ left: x, right: x + size, top, bottom: top + size, width: size, height: size }];
}
// Small print is hard to hit, so a tap just beside a mark counts. The nearest one wins.
function markAt(marks, x, y) {
  let found = null;
  let best = Infinity;
  for (const { id, box, margin } of marks) {
    const away = Math.max(0, box.left - x, x - box.right, box.top - y, y - box.bottom);
    if (away > (margin ? 14 : 8) || away > best) continue;
    found = id;
    best = away;
  }
  return found;
}
function highlightIdAtPoint(x, y) {
  return markAt(Array.from(document.querySelectorAll(".mark[data-id]"), (mark) =>
    ({ id: mark.dataset.id, box: mark.getBoundingClientRect(), margin: mark.classList.contains("margin") })), x, y);
}
`;
