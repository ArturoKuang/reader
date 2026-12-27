/** How highlights and notes look on the page. A highlight is a wash of color, a note is a yellow line under its words. */
export const MARK_SCRIPT = `
const NOTE_LINE = { light: "#efc441", dark: "#cfa836" };
// The boxes of text in a PDF end right under its letters, so there the line goes below the box.
function decorateMark(mark, highlight, dark, below) {
  const line = dark ? NOTE_LINE.dark : NOTE_LINE.light;
  if (highlight.look === "dot") {
    mark.classList.add("dot");
    mark.style.background = line;
    return;
  }
  if (highlight.look !== "note") mark.style.background = rgba(highlight.hex);
  if (highlight.look === "note" || highlight.hasNote) {
    mark.style.boxShadow = (below ? "0 2px " : "inset 0 -2px ") + line;
    if (below) mark.style.borderRadius = "2px 2px 0 0";
  }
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
// A note on a whole argument would underline every line, so it gets one dot in the margin.
function markRects(highlight, rects) {
  const shown = lineBoxes(rects);
  if (highlight.look !== "dot" || !shown.length) return shown;
  const first = shown[0];
  const left = Math.min(...shown.map((rect) => rect.left));
  const top = first.top + first.height / 2 - 3.5;
  const x = Math.max(2, left - 13);
  return [{ left: x, right: x + 7, top, bottom: top + 7, width: 7, height: 7 }];
}
function highlightIdAtPoint(x, y) {
  let found = null;
  for (const mark of document.querySelectorAll(".mark[data-id]")) {
    const box = mark.getBoundingClientRect();
    const reach = mark.classList.contains("dot") ? 14 : 0;
    if (x >= box.left - reach && x <= box.right + reach && y >= box.top - reach && y <= box.bottom + reach) found = mark.dataset.id;
  }
  return found;
}
`;
