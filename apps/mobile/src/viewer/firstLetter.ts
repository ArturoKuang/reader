/// <reference lib="dom" />
/**
 * WebKit on iOS measures a paragraph with a styled first letter as if that letter were not there.
 * Every box comes one letter late, and so does the letter found under a finger. This puts both
 * right in one document, for everything that measures text there.
 */
import { blockOf } from "./flow";

/** What the engine takes as the first letter: marks around it belong to it, as in “I. */
const opening = /^\s*(?:[\p{Ps}\p{Pe}\p{Pi}\p{Pf}\p{Po}]\s*)*(?:\P{M}\p{M}*)[\p{Ps}\p{Pe}\p{Pi}\p{Pf}\p{Po}]*/u;
const looks = ["fontSize", "float", "color", "fontFamily", "fontWeight", "fontStyle", "lineHeight", "textTransform"] as const;

export function mendFirstLetters(document: Document): void {
  const view = document.defaultView as (Window & typeof globalThis) | null;
  if (!view || !document.body || !measuresLate(document)) return;
  const { getClientRects, getBoundingClientRect } = view.Range.prototype;
  const { caretRangeFromPoint } = view.Document.prototype;
  const known = new WeakMap<Node, number>();

  const shiftOf = (node: Node): number => {
    if (node.nodeType !== view.Node.TEXT_NODE) return 0;
    let shift = known.get(node);
    if (shift === undefined) known.set(node, shift = styledOpening(node as Text, view));
    return shift;
  };
  const mended = (range: Range): Range => {
    const start = shiftOf(range.startContainer);
    const end = shiftOf(range.endContainer);
    if (!start && !end) return range;
    const copy = document.createRange();
    copy.setStart(range.startContainer, Math.max(0, range.startOffset - start));
    copy.setEnd(range.endContainer, Math.max(0, range.endOffset - end));
    return copy;
  };
  view.Range.prototype.getClientRects = function () {
    return getClientRects.call(mended(this));
  };
  view.Range.prototype.getBoundingClientRect = function () {
    return getBoundingClientRect.call(mended(this));
  };
  view.Document.prototype.caretRangeFromPoint = function (x, y) {
    const found = caretRangeFromPoint.call(this, x, y);
    const node = found?.startContainer;
    const shift = node ? shiftOf(node) : 0;
    if (found && node && shift) {
      found.setStart(node, Math.min(found.startOffset + shift, (node as Text).length));
      found.collapse(true);
    }
    return found;
  };
}

/** Whether this engine leaves the last letter of such a paragraph without a box. */
function measuresLate(document: Document): boolean {
  const probe = document.createElement("div");
  probe.id = "reader-letter-probe";
  probe.style.cssText = "position:absolute;visibility:hidden;font-size:20px";
  probe.textContent = "MM";
  const style = document.createElement("style");
  style.textContent = "#reader-letter-probe::first-letter{font-size:30px}";
  probe.append(style);
  document.body.append(probe);
  try {
    const range = document.createRange();
    range.setStart(probe.firstChild!, 1);
    range.setEnd(probe.firstChild!, 2);
    return range.getBoundingClientRect().width < 1;
  } catch {
    return false;
  } finally {
    probe.remove();
  }
}

/** How many characters at the start of a text node have a style of their own. */
function styledOpening(node: Text, view: Window): number {
  for (let at = blockOf(node.parentElement!); at; at = at.parentElement) {
    if (firstText(at) !== node) return 0;
    const letter = view.getComputedStyle(at, "::first-letter");
    const rest = view.getComputedStyle(at);
    if (looks.some((name) => letter[name] !== rest[name])) return opening.exec(node.data)?.[0].length ?? 0;
  }
  return 0;
}

function firstText(element: Element): Node | null {
  const walker = element.ownerDocument.createTreeWalker(element, NodeFilter.SHOW_TEXT);
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    if (node.nodeValue?.trim()) return node;
  }
  return null;
}
