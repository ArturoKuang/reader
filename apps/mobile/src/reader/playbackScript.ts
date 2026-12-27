/** Runs inside the viewer. Keep one text index and one overlay per active passage.
 * Markdown Find invalidates the index whenever it edits text nodes.
 */
export const PLAYBACK_SCRIPT = `
function pdfPlaybackText(root) {
  let text = "";
  const walker = root.ownerDocument.createTreeWalker(root, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
  let node;
  while ((node = walker.nextNode())) text += node.nodeName === "BR" ? "\\n" : node.nodeValue || "";
  return text;
}
let indexedRoot;
let spans = [];
function playbackRange(root, start, end, exclude) {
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
      if (node.nodeType !== 3 || !node.length || exclude?.(node)) continue;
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
// How much of the page the player covers.
const PLAYER = 96;
function revealPassage(rect) {
  if (rect && (rect.top < room.top || rect.bottom > window.innerHeight - room.bottom - PLAYER)) {
    window.scrollBy({ top: rect.top - window.innerHeight * 0.3, behavior: "instant" });
  }
}
/** The lines of a range. WebKit also gives the box around a line, which would shade it twice. */
function rangeLines(range) {
  const all = Array.from(range.getClientRects());
  const within = (a, b) => a.left >= b.left - 1 && a.left + a.width <= b.left + b.width + 1
    && Math.abs(a.top + a.height / 2 - b.top - b.height / 2) < b.height / 2;
  return all.filter((box, i) => !all.some((other, j) => i !== j && within(other, box) && (j > i || !within(box, other))));
}
function paintPassage(root, item, word, spotlight, container, reveal, exclude) {
  const doc = root.ownerDocument;
  const fresh = !passage || passage.item !== item || passage.root !== root;
  const sentence = fresh ? playbackRange(root, item.start, item.end, exclude) : passage.range;
  if (!sentence) return;
  const current = word && playbackRange(root, word.start, word.end, exclude);
  // Read geometry before writing any styles. Keep the sentence in place between ticks.
  const refreshSpotlight = fresh || passage.spotlight !== spotlight;
  const rects = refreshSpotlight ? rangeLines(sentence) : [];
  const words = current ? rangeLines(current) : [];
  const origin = container ? container.getBoundingClientRect() : { top: 0, left: 0 };
  // In a scrolling document, keep the last line of the utterance above the dock too.
  const anchor = !word && container && rects.length > 1
    ? { top: rects[0].top, bottom: rects[rects.length - 1].bottom }
    : words[0] || rects[0];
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
        box.style.cssText = "position:absolute;border-radius:3px;pointer-events:none;background:rgba(128,124,116," + alpha + ");";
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

/** PDF pages and Markdown sections are available together in one continuous document.
 * Each viewer supplies buildPacerPlan() and paintPacer(). EPUB loads one chapter at a time.
 */
export const CONTINUOUS_PACER_SCRIPT = `
const pacer = {
  finished: false,
  active: false,
  playing: false,
  wpm: 320,
  spotlight: true,
  rampEnabled: false,
  rampTargetWpm: 450,
  elapsedSec: 0,
  lastTickMs: 0,
  timer: 0,
  sentences: [],
  sentenceIndex: 0,
  wordIndex: 0,
};
function emitPacerState() {
  const eff = pacerEffectiveWpm(pacer.wpm, pacer.elapsedSec, pacer.rampEnabled, pacer.rampTargetWpm);
  emit({
    type: "pacer-state",
    active: pacer.active,
    playing: pacer.playing,
    wpm: pacer.wpm,
    effectiveWpm: eff,
    spotlight: pacer.spotlight,
    rampEnabled: pacer.rampEnabled,
    sentenceIndex: pacer.sentenceIndex,
    sentenceCount: pacer.sentences.length,
  });
}
function schedulePacerTick() {
  if (pacer.timer) {
    clearTimeout(pacer.timer);
    pacer.timer = 0;
  }
  if (!pacer.active || !pacer.playing) return;
  const item = pacer.sentences[pacer.sentenceIndex];
  if (!item) {
    pacer.playing = false;
    emitPacerState();
    return;
  }
  const word = item.words[pacer.wordIndex];
  const now = perfNow();
  if (pacer.lastTickMs > 0) {
    pacer.elapsedSec += Math.max(0, (now - pacer.lastTickMs) / 1000);
  }
  pacer.lastTickMs = now;
  const effWpm = pacerEffectiveWpm(pacer.wpm, pacer.elapsedSec, pacer.rampEnabled, pacer.rampTargetWpm);
  const delay = word
    ? pacerWordDwellMs(word.word, word.trailing, pacer.wordIndex === item.words.length - 1, effWpm)
    : 220;
  pacer.timer = setTimeout(() => {
    pacer.timer = 0;
    if (!pacer.active || !pacer.playing) return;
    if (pacer.wordIndex + 1 < item.words.length) {
      pacer.wordIndex += 1;
      paintPacer();
    } else if (pacer.sentenceIndex + 1 < pacer.sentences.length) {
      pacer.sentenceIndex += 1;
      pacer.wordIndex = 0;
      paintPacer();
      emitPacerState();
    } else {
      pacer.finished = true;
      pacer.playing = false;
      emitPacerState();
      return;
    }
    schedulePacerTick();
  }, delay);
}
function startPacer(config) {
  stopPacer(false);
  pacer.wpm = clampPacerWpm(config.wpm);
  pacer.spotlight = Boolean(config.spotlight);
  pacer.rampEnabled = Boolean(config.rampEnabled);
  pacer.rampTargetWpm = clampPacerWpm(config.rampTargetWpm);
  pacer.elapsedSec = 0;
  pacer.lastTickMs = perfNow();
  const plan = buildPacerPlan();
  pacer.sentences = plan.sentences;
  if (!pacer.sentences.length) {
    emitPacerState();
    return;
  }
  pacer.sentenceIndex = Math.max(0, plan.first);
  pacer.wordIndex = 0;
  pacer.active = true;
  pacer.playing = true;
  paintPacer();
  emitPacerState();
  schedulePacerTick();
}
function pausePacer() {
  if (!pacer.active) return;
  if (pacer.timer) { clearTimeout(pacer.timer); pacer.timer = 0; }
  pacer.playing = false;
  pacer.lastTickMs = 0;
  emitPacerState();
}
function resumePacer() {
  if (!pacer.active) return;
  if (pacer.finished) {
    pacer.finished = false;
    pacer.sentenceIndex = 0;
    pacer.wordIndex = 0;
    pacer.elapsedSec = 0;
  }
  pacer.playing = true;
  pacer.lastTickMs = perfNow();
  paintPacer();
  emitPacerState();
  schedulePacerTick();
}
function stopPacer(shouldEmit) {
  if (pacer.timer) { clearTimeout(pacer.timer); pacer.timer = 0; }
  pacer.finished = false;
  pacer.active = false;
  pacer.playing = false;
  pacer.sentences = [];
  pacer.sentenceIndex = 0;
  pacer.wordIndex = 0;
  pacer.elapsedSec = 0;
  pacer.lastTickMs = 0;
  clearPassage();
  if (shouldEmit !== false) emitPacerState();
}
function stepPacer(delta) {
  if (!pacer.active || !pacer.sentences.length) return;
  if (pacer.timer) { clearTimeout(pacer.timer); pacer.timer = 0; }
  pacer.finished = false;
  pacer.sentenceIndex = Math.min(pacer.sentences.length - 1, Math.max(0, pacer.sentenceIndex + delta));
  pacer.wordIndex = 0;
  paintPacer();
  emitPacerState();
  if (pacer.playing) schedulePacerTick();
}
function configurePacer(config) {
  const prevWpm = pacer.wpm;
  pacer.wpm = clampPacerWpm(config.wpm);
  pacer.spotlight = Boolean(config.spotlight);
  pacer.rampEnabled = Boolean(config.rampEnabled);
  pacer.rampTargetWpm = clampPacerWpm(config.rampTargetWpm);
  if (pacer.wpm !== prevWpm || !pacer.rampEnabled) {
    pacer.elapsedSec = 0;
    pacer.lastTickMs = pacer.playing ? perfNow() : 0;
  }
  if (pacer.active) {
    paintPacer();
    emitPacerState();
    if (pacer.playing) schedulePacerTick();
  }
}
function handlePacerMessage(message) {
  if (message.type === "pacer-start") startPacer(message);
  else if (message.type === "pacer-pause") pausePacer();
  else if (message.type === "pacer-resume") resumePacer();
  else if (message.type === "pacer-stop") stopPacer(true);
  else if (message.type === "pacer-step") stepPacer(message.delta);
  else if (message.type === "pacer-config") configurePacer(message);
}
`;
