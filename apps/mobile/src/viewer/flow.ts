/// <reference lib="dom" />
/// <reference lib="dom.iterable" />
/** The text of a page or chapter as a reader sees it: paragraphs, lines and words, each tied to its place in the document. */
import { lettersOf, looseQuoteRange, sentenceRanges, type Letters, type TextRange } from "../shared/passageText";

interface Span {
  node: Text;
  /** Where the node's text starts in `Flow.text`, and in the text notes are anchored to. */
  at: number;
  plain: number;
  length: number;
}

export interface Box {
  left: number;
  top: number;
  right: number;
  bottom: number;
}

interface Page {
  /** PDF text has no paragraphs, only fragments placed on a page. */
  pdf?: boolean;
  /** Text the reader never sees as part of the book, such as our own controls. */
  skip?: (node: Node) => boolean;
}

const space = /\s/;
const wordCharacter = /[\p{L}\p{N}]/u;

export class Flow {
  text = "";
  plain = "";
  paragraphs: TextRange[] = [];
  private spans: Span[] = [];
  private places = new Map<Node, Span>();
  private folded: Letters | null = null;

  constructor(readonly root: HTMLElement, private readonly page: Page = {}) {
    this.read();
  }

  get document(): Document {
    return this.root.ownerDocument;
  }

  /** Opening the page splits text nodes. The text itself never changes. */
  read(): void {
    this.text = "";
    this.plain = "";
    this.paragraphs = [];
    this.spans = [];
    this.places.clear();
    this.folded = null;
    if (this.page.pdf) this.readPage();
    else this.readProse();
  }

  private add(node: Text, value: string, separator: "" | "\n" | "\n\n"): void {
    if (separator === "\n\n" || !this.paragraphs.length) {
      if (this.text) this.text += "\n\n";
      this.paragraphs.push({ start: this.text.length, end: this.text.length });
    } else {
      this.text += separator;
    }
    const span = { node, at: this.text.length, plain: this.plain.length, length: value.length };
    this.spans.push(span);
    this.places.set(node, span);
    this.text += value;
    this.plain += value;
    this.paragraphs[this.paragraphs.length - 1]!.end = this.text.length;
  }

  private readProse(): void {
    const walker = this.document.createTreeWalker(this.root, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
    let block: Element | null = null;
    let broken = false;
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      if (node.nodeType !== Node.TEXT_NODE) {
        if (node.nodeName === "BR") broken = true;
        continue;
      }
      const value = node.nodeValue ?? "";
      if (!value || this.page.skip?.(node)) continue;
      const home = blockOf(node.parentElement!);
      if (!home || (home !== block && !value.trim())) {
        this.plain += value;
        continue;
      }
      this.add(node as Text, value, home !== block ? "\n\n" : broken ? "\n" : "");
      block = home;
      broken = false;
    }
  }

  private readPage(): void {
    interface Line extends Box { size: number; text: string; parts: Text[] }
    const lines: Line[] = [];
    const walker = this.document.createTreeWalker(this.root, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
    let broken = true;
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      if (node.nodeType !== Node.TEXT_NODE) {
        if (node.nodeName === "BR") broken = true;
        continue;
      }
      const value = node.nodeValue ?? "";
      if (!value) continue;
      const box = node.parentElement!.getBoundingClientRect();
      const line = lines[lines.length - 1];
      const middle = (box.top + box.bottom) / 2;
      const moved = line && value.trim() && Math.abs(middle - (line.top + line.bottom) / 2) > line.size * 0.7;
      if (!line || broken || moved) {
        lines.push({ left: box.left, right: box.right, top: box.top, bottom: box.bottom, size: box.height, text: value, parts: [node as Text] });
      } else {
        line.parts.push(node as Text);
        line.text += value;
        if (value.trim()) {
          line.left = Math.min(line.left, box.left);
          line.right = Math.max(line.right, box.right);
          line.top = Math.min(line.top, box.top);
          line.bottom = Math.max(line.bottom, box.bottom);
          line.size = Math.max(line.size, box.height);
        }
      }
      broken = false;
    }
    const written = lines.filter((line) => line.text.trim());
    const steps = written.slice(1).map((line, index) => line.top - written[index]!.top).filter((step) => step > 1).sort((a, b) => a - b);
    const pitch = steps[steps.length >> 1] ?? 0;
    const left = common(written.map((line) => line.left));
    const right = Math.max(...written.map((line) => line.right));
    let previous: Line | null = null;
    for (const line of lines) {
      let separator: "" | "\n" | "\n\n" = previous ? "\n" : "\n\n";
      if (previous && line.text.trim() && startsParagraph(previous, line)) separator = "\n\n";
      for (const node of line.parts) {
        this.add(node, node.nodeValue ?? "", separator);
        separator = "";
      }
      if (line.text.trim()) previous = line;
    }

    function startsParagraph(above: Line, line: Line): boolean {
      const ended = /[.!?…:]["'”’)\]]*\s*$/.test(above.text);
      if (Math.abs(above.size - line.size) > 0.16 * Math.max(above.size, line.size)) return true;
      const step = line.top - above.top;
      if (step <= 0) return ended; // The next column or a stray fragment.
      if (step > pitch * 1.45) return true;
      const indent = line.left - left;
      const indented = indent > line.size * 0.6 && indent < line.size * 5;
      if (indented && (ended || above.left - left < line.size * 0.4)) return true;
      return ended && above.right < right - line.size * 3;
    }
  }

  get letters(): Letters {
    this.folded ??= lettersOf(this.text);
    return this.folded;
  }

  /** The place in the text of a point in the document, or null outside the book. */
  indexOf(node: Node, offset: number): number | null {
    const span = this.places.get(node);
    return span ? span.at + Math.min(offset, span.length) : null;
  }

  /** The index a note's own text position has here. */
  fromPlain(position: number, end = false): number {
    let found = 0;
    for (const span of this.spans) {
      if (span.plain > position || (end && span.plain === position && found)) break;
      found = span.at + Math.min(position - span.plain, span.length);
    }
    return found;
  }

  toPlain(index: number): number {
    let found = 0;
    for (const span of this.spans) {
      if (span.at > index) break;
      found = span.plain + Math.min(index - span.at, span.length);
    }
    return found;
  }

  private spansIn(start: number, end: number): Span[] {
    return this.spans.filter((span) => span.at < end && span.at + span.length > start);
  }

  /** The text node and offset just after the character before `index`. */
  after(index: number): { node: Text; offset: number } | null {
    const span = this.spansIn(index - 1, index)[0];
    return span ? { node: span.node, offset: index - span.at } : null;
  }

  range(start: number, end: number): Range | null {
    const spans = this.spansIn(start, end);
    const first = spans[0];
    const last = spans[spans.length - 1];
    if (!first || !last) return null;
    const range = this.document.createRange();
    range.setStart(first.node, Math.max(0, start - first.at));
    range.setEnd(last.node, Math.min(last.length, end - last.at));
    return range;
  }

  /** Text bounds in window coordinates. Painting a selection can need several boxes on one line. */
  lines(start: number, end: number, purpose: "layout" | "selection" = "layout"): Box[] {
    // A line can switch writing directions. Leave gaps for unselected words
    // between the selected runs. PDF text layers position their own fragments.
    const preserveGaps = purpose === "selection" && !this.page.pdf;
    const frame = frameOf(this.document);
    const lines: Box[] = [];
    const range = this.document.createRange();
    for (const span of this.spansIn(start, end)) {
      range.setStart(span.node, Math.max(0, start - span.at));
      range.setEnd(span.node, Math.min(span.length, end - span.at));
      for (const rect of range.getClientRects()) {
        if (rect.width < 0.5 || rect.height < 0.5) continue;
        const box = { left: rect.left + frame.left, right: rect.right + frame.left, top: rect.top + frame.top, bottom: rect.bottom + frame.top };
        // Formatted runs can arrive out of screen order. Check the rest
        // of this row before painting so adjacent runs share one overlay.
        for (let i = lines.length - 1; i >= 0; i -= 1) {
          const line = lines[i]!;
          const overlap = Math.min(line.bottom, box.bottom) - Math.max(line.top, box.top);
          if (overlap <= 0.5 * Math.min(line.bottom - line.top, box.bottom - box.top)) break;
          const gap = box.left - line.right;
          if (preserveGaps) {
            // Each end of the painted box extends one pixel past the text.
            if (Math.max(gap, line.left - box.right) >= 2) continue;
            lines.splice(i, 1);
          } else {
            if (gap >= 200) break;
            lines.pop();
          }
          box.left = Math.min(line.left, box.left);
          box.right = Math.max(line.right, box.right);
          box.top = Math.min(line.top, box.top);
          box.bottom = Math.max(line.bottom, box.bottom);
          if (!preserveGaps) break;
        }
        lines.push(box);
      }
    }
    return lines;
  }

  paragraphAt(index: number): TextRange {
    return this.paragraphs.find((part) => index < part.end) ?? this.paragraphs[this.paragraphs.length - 1] ?? { start: 0, end: 0 };
  }

  paragraphsIn(start: number, end: number): TextRange[] {
    return this.paragraphs.filter((part) => part.start < end && part.end > start);
  }

  sentencesIn(start: number, end: number): TextRange[] {
    return this.paragraphsIn(start, end)
      .flatMap((part) => sentenceRanges(this.text.slice(part.start, part.end))
        .map((sentence) => ({ start: sentence.start + part.start, end: sentence.end + part.start })))
      .filter((sentence) => sentence.start < end && sentence.end > start);
  }

  /** The word at an index, with both halves of one split over two lines. Null in blank space. */
  wordAt(index: number): TextRange | null {
    const { text } = this;
    const { start: first, end: last } = this.paragraphAt(index);
    if (index < first || index >= last || space.test(text[index]!)) return null;
    let start = index;
    let end = index + 1;
    for (;;) {
      if (start > first && !space.test(text[start - 1]!) && text[start - 1] !== "—") start -= 1;
      else if (start > first + 2 && text[start - 1] === "\n" && text[start - 2] === "-" && /\p{Ll}/u.test(text[start]!)) start -= 2;
      else break;
    }
    for (;;) {
      if (text[end - 1] === "—") break;
      if (end < last && !space.test(text[end]!)) end += 1;
      else if (end + 1 < last && text[end] === "\n" && text[end - 1] === "-" && /\p{Ll}/u.test(text[end + 1]!)) end += 1;
      else break;
    }
    return { start, end };
  }

  words(start: number, end: number): TextRange[] {
    const found: TextRange[] = [];
    for (let at = start; at < end; ) {
      const word = this.wordAt(at);
      if (word) found.push(word);
      at = word ? word.end : at + 1;
    }
    return found;
  }

  /** Leaves off the punctuation around a word or a phrase. */
  trim({ start, end }: TextRange): TextRange {
    while (start < end && !wordCharacter.test(this.text[start]!)) start += 1;
    while (end > start && !wordCharacter.test(this.text[end - 1]!)) end -= 1;
    return { start, end };
  }

  /** Where a phrase the tutor quoted is, inside the passage it was asked about. */
  find(quote: string, { start, end }: TextRange): TextRange | null {
    const found = looseQuoteRange(quote, this.letters, start);
    return found && found.end <= end + 1 ? found : null;
  }
}

function common(values: number[]): number {
  const counts = new Map<number, number>();
  for (const value of values) counts.set(Math.round(value), (counts.get(Math.round(value)) ?? 0) + 1);
  let best = values[0] ?? 0;
  for (const [value, count] of counts) if (count > (counts.get(Math.round(best)) ?? 0)) best = value;
  return best;
}

/** Where a chapter's frame sits in the window. */
export function frameOf(document: Document): { left: number; top: number } {
  const frame = document.defaultView?.frameElement;
  return frame ? frame.getBoundingClientRect() : { left: 0, top: 0 };
}

const blocks = new WeakMap<Element, Element | null>();

/** The paragraph an element belongs to. Formulas and other boxes inside a line belong to that line. */
export function blockOf(element: Element): Element | null {
  const known = blocks.get(element);
  if (known !== undefined) return known;
  const parent = element.parentElement;
  const { display } = element.ownerDocument.defaultView!.getComputedStyle(element);
  const block = display === "none" ? null
    : !parent ? element
    : /^(inline|ruby|contents)/.test(display) || insideLine(parent) ? blockOf(parent)
    : element;
  blocks.set(element, block);
  return block;
}

function insideLine(element: Element): boolean {
  for (let at: Element | null = element; at; at = at.parentElement) {
    if (/^inline-/.test(at.ownerDocument.defaultView!.getComputedStyle(at).display)) return true;
    if (blocks.get(at) === at) return false;
  }
  return false;
}
