/** Runs inside the viewer. Keep one text index and one overlay per active passage.
 * PDF text layers and Foliate section text stay stable for the life of the root.
 * Markdown Find edits text nodes, so it supplies its own fresh range instead.
 */
export const PLAYBACK_SCRIPT = `
function pdfPlaybackText(root) {
  let text = "";
  const walker = root.ownerDocument.createTreeWalker(root, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
  let node;
  while ((node = walker.nextNode())) text += node.nodeName === "BR" ? " " : node.nodeValue || "";
  return text;
}
let indexedRoot;
let spans = [];
function playbackRange(root, start, end) {
  const doc = root.ownerDocument;
  if (root !== indexedRoot) {
    indexedRoot = root;
    spans = [];
    let offset = 0;
    const pdf = root.classList.contains("textLayer");
    const walker = doc.createTreeWalker(root, NodeFilter.SHOW_TEXT | (pdf ? NodeFilter.SHOW_ELEMENT : 0));
    let node;
    while ((node = walker.nextNode())) {
      if (node.nodeName === "BR") offset++;
      if (node.nodeType !== 3 || !node.length) continue;
      spans.push({ node, offset });
      offset += node.length;
    }
  }
  function spanAt(position) {
    let low = 0, high = spans.length;
    while (low < high) {
      const mid = (low + high) >>> 1;
      if (spans[mid].offset <= position) low = mid + 1;
      else high = mid;
    }
    return spans[low - 1];
  }
  const a = spanAt(start), b = spanAt(end - 1);
  if (!a || !b || end > b.offset + b.node.length) return null;
  const range = doc.createRange();
  range.setStart(a.node, start - a.offset);
  range.setEnd(b.node, end - b.offset);
  return range;
}

let passage;
let followGeneration = 0;
function clearPassage() {
  followGeneration++;
  if (passage) {
    passage.layer.remove();
    updateSpotlightVeils(passage.doc, false, null);
    passage = null;
  }
  indexedRoot = null;
  spans = [];
}
function revealPassage(rect) {
  if (rect && (rect.top < 0 || rect.bottom > window.innerHeight * 0.92)) {
    window.scrollBy({ top: rect.top - window.innerHeight * 0.3, behavior: "instant" });
  }
}
function paintPassage(root, item, word, spotlight, container, reveal, customRange) {
  const doc = root.ownerDocument;
  const fresh = !passage || passage.item !== item || passage.root !== root;
  const sentence = fresh ? customRange || playbackRange(root, item.start, item.end) : passage.range;
  if (!sentence) return;
  const current = word && playbackRange(root, word.start, word.end);
  // Read geometry before writing any styles. Keep the sentence in place between ticks.
  const refreshSpotlight = fresh || passage.spotlight !== spotlight;
  const rects = refreshSpotlight ? Array.from(sentence.getClientRects()) : [];
  const words = current ? Array.from(current.getClientRects()) : [];
  const origin = container ? container.getBoundingClientRect() : { top: 0, left: 0 };
  const anchor = words[0] || rects[0];
  const frame = doc.defaultView?.frameElement?.getBoundingClientRect();
  const scale = container && container.offsetWidth ? origin.width / container.offsetWidth : 1;
  if (fresh) {
    if (passage) {
      passage.layer.remove();
      if (passage.doc !== doc) updateSpotlightVeils(passage.doc, false, null);
    }
    const layer = doc.createElement("div");
    layer.style.cssText = "position:" + (container ? "absolute" : "fixed") + ";inset:0;pointer-events:none;z-index:2147482999;";
    passage = { doc, root, item, range: sentence, layer, boxes: [] };
  }
  function draw(boxes, lines, alpha) {
    while (boxes.length > lines.length) boxes.pop().remove();
    lines.forEach((r, i) => {
      if (!boxes[i]) {
        const box = doc.createElement("div");
        box.style.cssText = "position:absolute;border-radius:3px;pointer-events:none;background:rgba(30,155,131," + alpha + ");";
        boxes.push(box);
        passage.layer.append(box);
      }
      const style = boxes[i].style;
      style.transform = "translate(" + ((r.left - origin.left) / scale) + "px," + ((r.top - origin.top) / scale) + "px)";
      style.width = r.width / scale + "px";
      style.height = r.height / scale + "px";
    });
  }
  if (fresh) draw([], rects, word ? 0.15 : 0.28);
  draw(passage.boxes, words, 0.38);
  if (fresh) (container || doc.body).append(passage.layer);
  if (refreshSpotlight) updateSpotlightVeils(doc, spotlight, rects);
  passage.spotlight = spotlight;
  if (reveal) reveal(anchor, current || sentence, frame);
}
`;

/** Rasterize close to the viewport. Retain searchable text, release offscreen pixels. */
export const PDF_RASTER_SCRIPT = `
function observePdfPages() {
  const records = new WeakMap();
  const pending = new Set();
  let busy = false;
  async function drain() {
    if (busy) return;
    busy = true;
    try {
      for (const record of pending) {
        pending.delete(record);
        if (!record.near || record.task || record.canvas.width) continue;
        try {
          await raster(record);
        } catch (error) {
          if (error.name !== "RenderingCancelledException") emit({ type: "error", message: String(error) });
        }
      }
    } finally {
      busy = false;
    }
  }
  async function raster(record) {
    const { canvas, viewport, pdfPage } = record;
    const ratio = Math.min(window.devicePixelRatio || 1, Math.sqrt(4000000 / (viewport.width * viewport.height)));
    // PDF.js clears to white before it starts painting the page.
    canvas.style.visibility = "hidden";
    canvas.width = Math.floor(viewport.width * ratio);
    canvas.height = Math.floor(viewport.height * ratio);
    try {
      record.task = pdfPage.render({ canvasContext: canvas.getContext("2d"), viewport, canvas,
        transform: ratio === 1 ? undefined : [ratio, 0, 0, ratio, 0, 0] });
      await record.task.promise;
      canvas.style.visibility = "visible";
    } catch (error) {
      canvas.width = canvas.height = 0;
      throw error;
    } finally {
      record.task = null;
      if (!record.near) release(record);
    }
  }
  function release(record) {
    record.canvas.width = record.canvas.height = 0;
    record.pdfPage.cleanup();
  }
  const observer = new IntersectionObserver((entries) => {
    for (const entry of entries) {
      const record = records.get(entry.target);
      record.near = entry.isIntersecting;
      if (record.near) pending.add(record);
      else {
        pending.delete(record);
        if (record.task) record.task.cancel();
        else release(record);
      }
    }
    void drain();
  }, { rootMargin: "80% 0px" });
  return async (element, canvas, pdfPage, viewport, first) => {
    const record = { canvas, pdfPage, viewport, near: first, task: null };
    records.set(element, record);
    if (first) await raster(record);
    observer.observe(element);
  };
}
`;
