/// <reference lib="dom" />
/// <reference lib="dom.iterable" />
/**
 * Help in the line of the text. The reader holds a word, or drags on to a sentence or more. An
 * offer floats beside the selection, and only what they ask for opens the page under that line.
 * A window wide enough for a card next to the text shows it there, and no line of text moves apart.
 * The app decides what help says (`shared/helpView.ts`). This decides where it goes.
 */
import type { HelpBlock, HelpMenu, HelpView } from "../shared/helpView";
import { readable, type TextRange } from "../shared/passageText";
import { fill, h, icon, stepRow, type Hands } from "./card";
import { mendFirstLetters } from "./firstLetter";
import { frameOf, type Box, type Flow } from "./flow";
import type { Gap } from "./gaps";
import { helpStyles } from "./styles";

export interface Passage extends TextRange {
  flow: Flow;
}

const rtlLetter = /(?=\p{L})[\p{Script=Arabic}\p{Script=Hebrew}]/u;

/** The logical start and end can both fall inside a line with two writing directions. */
function handlePositions({ flow, start, end }: Passage, first: Box, last: Box) {
  // A vowel mark belongs to the preceding letter. A number can run left to
  // right inside Arabic or Hebrew, so measure the two ends independently.
  let tail = end - 1;
  while (tail > start && /\p{M}/u.test(flow.text[tail]!)) tail -= 1;
  const startRTL = rtlLetter.test(flow.text[start] ?? "");
  const endRTL = rtlLetter.test(flow.text[tail] ?? "");
  if (!startRTL && !endRTL) return { startX: first.left, endX: last.right, startRTL, endRTL };

  const leading = flow.lines(start, start + 1)[0] ?? first;
  const trailing = flow.lines(tail, end).at(-1) ?? last;
  return {
    startX: startRTL ? leading.right : leading.left,
    endX: endRTL ? trailing.left : trailing.right,
    startRTL, endRTL,
  };
}

/** At a line edge the browser can put a caret at the other end of
 * the line, especially in Arabic or Hebrew. Keep the closest printed word. */
export function dragWord(flow: Flow, word: TextRange, row: Box, x: number): TextRange {
  const distance = (box: Box) => Math.max(0, box.left - x, x - box.right);
  let gap = distance(row);
  if (gap <= 4) return word;
  const paragraph = flow.paragraphAt(word.start);
  // Bound layout work on exceptionally long paragraphs.
  const start = Math.max(paragraph.start, word.start - 160);
  const end = Math.min(paragraph.end, word.end + 160);
  const y = (row.top + row.bottom) / 2;
  // Most misses are just outside the margin. Only inspect individual words
  // if the text actually extends closer to the finger on this line.
  const closer = (box: Box) => box.top <= y && y <= box.bottom && distance(box) < gap;
  if (!flow.lines(start, end).some(closer)) return word;
  let closest = word;
  for (const other of flow.words(start, end)) {
    for (const box of flow.lines(other.start, other.end)) {
      if (!closer(box)) continue;
      gap = distance(box);
      closest = other;
      if (!gap) return other;
    }
  }
  return closest;
}

export interface Host {
  /** Holds the cards. It must scroll with the text. */
  parent: HTMLElement;
  scroller: Element;
  /** An EPUB page does not scroll: it is turned. */
  paged?: boolean;
  /** Help sits between strips of a paper page. */
  paper?: boolean;
  /** The text under an element, or null outside the book. */
  flowAt(element: Element): Flow | null;
  /** Where a passage is, in the terms its notes are saved with. */
  place(passage: Passage): Record<string, unknown>;
  /** A saved highlight or note on the page. */
  find(id: string): Passage | null;
  /** A quoted line anywhere in the open text. */
  search(quote: string): Passage | null;
  /** Opens the page after a character. Of two openings at one place, `last` is the lower. */
  open(flow: Flow, index: number, last: boolean): Gap | null;
  /** How much of the window the phone covers at its top and bottom. */
  covered(): { top: number; bottom: number };
  /** The sides of the page, or of the text on it, in window coordinates. */
  column?(flow: Flow): { left: number; right: number };
  /** Moves the page this far to the left, to make room beside it. */
  aside?(distance: number): void;
  /** The bottom of the text on a turned page, in window coordinates. */
  floor?(): number;
  /** Everything is closed and the text is back in place. */
  closed?(): void;
  /** Called while text is moving, with every opening, and once more when it has settled. */
  moved(openings: { top: number; height: number }[], settled: boolean): void;
  /** Before the layout of a turned page changes. */
  steady?(passage: Passage): void;
  /** How much further a turned page must scroll to show all of a card. */
  extend?(bottom: number): void;
  turn?(direction: 1 | -1): void;
  tap(x: number, y: number, target: Element | null, document: Document): void;
  emit(message: Record<string, unknown>): void;
}

interface Opening {
  key: string;
  index: number;
  card: HTMLElement;
  inner: HTMLElement;
  gap: Gap | null;
  beside: boolean;
  viewport?: number;
  height: number;
  from: number;
  goal: number;
  /** How far above its line a card beside the page starts, to be on the screen as a whole. */
  rise: number;
  riseFrom: number;
  riseGoal: number;
  begun: number;
  closing: boolean;
}

/** Instead of a place in the text. */
const BESIDE = -1;

interface StepGroup {
  sentence: TextRange;
  steps: { number: number; text: string }[];
}

const HOLD_MS = 320;
const OPEN_MS = 340;
const PAD = 7;
/** From this width on, help goes beside the page when the page leaves room for it. */
export const WIDE = 1000;
const CARD = 320;
const APART = 26;
/** What a page has to leave free for help beside it, with a little air at both edges of the window. */
export const LANE = APART + CARD + 32;

export class Help {
  private readonly root = document.createElement("reader-help");
  private readonly ui: ShadowRoot;
  private readonly boxes = h("div");
  private readonly hands: Hands;
  private readonly resized: ResizeObserver;
  private readonly calm = window.matchMedia?.("(prefers-reduced-motion: reduce)");
  private passage: Passage | null = null;
  private view: HelpView | null = null;
  /** Which selection the app is answering. A late answer to an earlier one is ignored. */
  private id: string | null = null;
  private count = 0;
  private openings: Opening[] = [];
  private bubble: HTMLElement | null = null;
  private menu: HTMLElement | null = null;
  private handles: HTMLElement[] = [];
  private groups: StepGroup[] | null = null;
  private numbers: { element: HTMLElement; tick: HTMLElement; group: StepGroup }[] = [];
  private folded = new Set<number>();
  private inLine = false;
  private beside = false;
  private readonly aside = { now: 0, from: 0, goal: 0, begun: 0 };
  private wire: SVGElement | null = null;
  private lit: TextRange | null = null;
  private litTimer = 0;
  private finish: HTMLElement | null = null;
  private frame = 0;
  private held: number | null = null;
  private dragging = false;

  constructor(private readonly host: Host) {
    this.ui = this.root.attachShadow({ mode: "open" });
    this.ui.append(h("style", {}, helpStyles), this.boxes);
    if (/Android/i.test(navigator.userAgent)) this.root.dataset.android = "";
    if (host.paper) this.root.dataset.paper = "";
    host.parent.append(this.root);
    // On Android a tapped button takes the cursor out of the words being written.
    this.ui.addEventListener("mousedown", (event) => {
      if (this.ui.activeElement?.matches("input,textarea") && (event.target as Element).closest("button")) event.preventDefault();
    });
    this.hands = {
      act: (act, value) => this.act(act, value),
      draft: (question, words) => host.emit({ type: "help-draft", id: this.view?.id ?? "", question, words }),
      show: (quote) => this.showLine(quote),
      menu: (button) => this.toggleMenu(button),
    };
    this.resized = new ResizeObserver(() => this.measure());
    window.addEventListener("resize", () => this.refresh());
    window.visualViewport?.addEventListener("resize", () => {
      if (this.openings.length) this.sync();
      if (this.beside) this.measure();
      else this.keepFieldInView();
    });
    host.scroller.addEventListener("scroll", () => this.updateFinish(), { passive: true });
    window.addEventListener("scroll", () => this.updateFinish(), { passive: true });
  }

  get active(): boolean {
    return this.passage !== null;
  }

  setColors(colors: { background: string; ink: string; dark: boolean }): void {
    this.root.toggleAttribute("data-dark", colors.dark);
    const { style } = this.root;
    if (this.host.paper) return;
    // A card is the page's own color, a shade apart from it.
    style.setProperty("--soft", mix(colors.background, colors.ink, colors.dark ? 0.06 : 0.045));
    style.setProperty("--panel", mix(colors.background, "#ffffff", colors.dark ? 0.09 : 0.65));
  }

  // MARK: - What the app asks for

  show(view: HelpView | null, saved?: string): void {
    if (!view) return this.close();
    if (saved && view.id !== this.id) {
      this.drop();
      this.passage = this.host.find(saved);
      this.id = view.id;
    }
    if (view.id !== this.id) return;
    if (!this.view) this.held = this.host.scroller.scrollTop;
    this.view = view;
    // An earlier note can arrive while the reader is picking a color. Leave the menu
    // and its focus in place until they return to this offer.
    if (view.offer && this.menu && this.bubble) return;
    this.render();
  }

  /** Closes help and puts the reader's line back where it was, unless they have scrolled since. */
  close(): void {
    if (!this.passage && !this.view) return;
    const { held } = this;
    this.drop();
    this.slide(0);
    this.host.extend?.(0);
    if (held !== null && Math.abs(this.host.scroller.scrollTop - held) > 1) {
      this.host.scroller.scrollTo({ top: held, behavior: this.calm?.matches ? "auto" : "smooth" });
    }
  }

  /** Closes help because of something the reader did on the page. */
  dismiss(): void {
    if (!this.active && !this.view) return;
    if (this.view) this.host.emit({ type: "help-action", id: this.view.id, act: "close" });
    this.close();
  }

  /** Call after the text has been laid out again. */
  refresh(): void {
    if (this.active) this.settle();
  }

  glow(id: string): void {
    const passage = this.host.find(id);
    if (passage) this.shine(passage);
  }

  /** Shows the reader which line they were brought to. */
  point(flow: Flow, words: Range): void {
    const start = flow.indexOf(words.startContainer, words.startOffset);
    const end = flow.indexOf(words.endContainer, words.endOffset);
    if (start !== null && end !== null) this.shine({ flow, start, end });
  }

  private shine(passage: Passage): void {
    const origin = this.root.getBoundingClientRect();
    for (const line of passage.flow.lines(passage.start, passage.end, "selection")) {
      const box = this.box(line, origin, "fresh");
      this.boxes.append(box);
      box.addEventListener("animationend", () => box.remove());
      setTimeout(() => box.remove(), 2400);
    }
  }

  private act(act: string, value?: string): void {
    this.closeMenu();
    if (act === "close") return this.dismiss();
    if (act === "fold") return this.foldAll();
    if (act === "paragraph" && this.passage) {
      const parts = this.passage.flow.paragraphsIn(this.passage.start, this.passage.end);
      return this.select({ flow: this.passage.flow, ...trimmed(this.passage.flow, { start: parts[0]!.start, end: parts[parts.length - 1]!.end }) });
    }
    if (act === "copy") value = this.copy() ? "copied" : "";
    if (this.view) this.host.emit({ type: "help-action", id: this.view.id, act, ...(value === undefined ? {} : { value }) });
  }

  // MARK: - Selecting

  /** The words being read aloud, as if the reader had selected their sentence and asked about it. */
  explain(flow: Flow, words: Range): void {
    const start = flow.indexOf(words.startContainer, words.startOffset);
    const end = flow.indexOf(words.endContainer, words.endOffset);
    if (start !== null && end !== null) this.select({ flow, ...snapped(flow, start, end, true) }, true);
  }

  /** Reports a selection. The app answers with an offer, or with help when the reader has already asked. */
  select(passage: Passage, ask = false): void {
    this.drop();
    this.passage = passage;
    this.id = `${Date.now()}-${++this.count}`;
    this.sync();
    this.showHandles();
    const { flow, start, end } = passage;
    const paragraphs = flow.paragraphsIn(start, end);
    this.host.emit({
      type: "selection",
      id: this.id,
      quote: flow.text.slice(start, end),
      before: flow.text.slice(Math.max(0, start - 4000), start),
      after: flow.text.slice(end, end + 4000),
      sentence: this.sentenceOf(passage),
      rects: [],
      ...(ask ? { ask } : {}),
      whole: paragraphs.every((part) => {
        const inner = trimmed(flow, part);
        return inner.start >= start && inner.end <= end;
      }),
      ...this.host.place(passage),
    });
  }

  /** What a saved word is shown in. */
  private sentenceOf({ flow, start, end }: Passage): string {
    const sentences = flow.sentencesIn(start, end);
    const first = sentences[0];
    const last = sentences[sentences.length - 1];
    return readable(first && last ? flow.text.slice(first.start, last.end) : flow.text.slice(start, end));
  }

  /** Copying is only allowed while the reader's press is being handled, so it cannot wait for the app. */
  private copy(): boolean {
    if (!this.passage) return false;
    const { flow, start, end } = this.passage;
    const field = h("textarea", { readonly: true, class: "clip", "aria-hidden": "true" }) as HTMLTextAreaElement;
    field.value = readable(flow.text.slice(start, end));
    this.ui.append(field);
    field.focus({ preventScroll: true });
    field.setSelectionRange(0, field.value.length);
    const copied = document.execCommand("copy");
    field.remove();
    return copied;
  }

  /** Watches one document. Each EPUB chapter has its own. */
  watch(document: Document): void {
    const view = document.defaultView!;
    if (!this.host.paper) mendFirstLetters(document);
    let press: { x: number; y: number; target: Element | null; moved: boolean; ours: boolean } | null = null;
    let timer = 0;
    let drag: { flow: Flow; word: TextRange; start: number; end: number } | null = null;
    let scroll = 0;
    const point = { x: 0, y: 0 };

    const extend = () => {
      const word = drag && this.wordAt(document, point.x, point.y, drag.flow);
      if (!drag || !word) return;
      const start = Math.min(drag.word.start, word.start);
      const end = Math.max(drag.word.end, word.end);
      if (start === drag.start && end === drag.end) return;
      Object.assign(drag, { start, end });
      this.passage = { flow: drag.flow, start, end };
      this.sync();
    };
    const pull = () => {
      scroll = 0;
      if (!drag || this.host.paged) return;
      const { top, bottom } = this.host.covered();
      const [first, last] = [top + 54, window.innerHeight - bottom - 54];
      const step = point.y < first ? point.y - first : point.y > last ? point.y - last : 0;
      if (step) {
        this.host.scroller.scrollBy(0, Math.max(-14, Math.min(14, step / 3)));
        extend();
      }
      scroll = requestAnimationFrame(pull);
    };
    const down = (x: number, y: number, event: Event) => {
      const path = event.composedPath();
      window.clearTimeout(timer);
      press = { x, y, target: path[0] instanceof (view as unknown as typeof globalThis).Element ? path[0] : null, moved: false, ours: path.includes(this.root) };
      drag = null;
      if (press.ours) return;
      timer = window.setTimeout(() => {
        const element = document.elementFromPoint(x, y);
        const flow = element && this.host.flowAt(element);
        const word = flow && this.wordAt(document, x, y, flow, true);
        if (!flow || !word) return;
        if (this.view) this.host.emit({ type: "help-action", id: this.view.id, act: "close" });
        this.drop();
        drag = { flow, word, ...word };
        this.dragging = true;
        Object.assign(point, { x, y });
        this.passage = { flow, ...word };
        this.sync();
        navigator.vibrate?.(8);
        scroll = requestAnimationFrame(pull);
      }, HOLD_MS);
    };
    const move = (x: number, y: number, event: Event) => {
      if (!press) return;
      if (drag) {
        Object.assign(point, { x, y });
        if (event.cancelable) event.preventDefault();
        event.stopImmediatePropagation();
        extend();
        return;
      }
      if (!press.moved && Math.hypot(x - press.x, y - press.y) > 9) {
        press.moved = true;
        window.clearTimeout(timer);
        if (this.view && !press.ours) this.held = null; // The reader is moving the page themselves.
      }
      if (this.active && this.host.paged) event.stopImmediatePropagation();
    };
    const up = (x: number, y: number, event: Event, cancelled = false) => {
      window.clearTimeout(timer);
      cancelAnimationFrame(scroll);
      const was = press;
      press = null;
      if (drag) {
        const { flow, word, start, end } = drag;
        drag = null;
        this.dragging = false;
        if (event.cancelable) event.preventDefault();
        event.stopImmediatePropagation();
        this.select({ flow, ...snapped(flow, start, end, start !== word.start || end !== word.end) });
        return;
      }
      if (!was || cancelled) return;
      const across = x - was.x;
      const swiped = was.moved && Math.abs(across) > 44 && Math.abs(across) > Math.abs(y - was.y) * 1.3;
      // The card can fill most of a turned page, so a swipe over it still turns the page.
      if (was.ours && !(swiped && this.host.paged && !was.target?.closest(".hnd,input,textarea"))) return;
      if (this.active) {
        if (this.host.paged) event.stopImmediatePropagation();
        if (!was.moved || (swiped && this.host.paged)) {
          if (event.cancelable) event.preventDefault();
          this.dismiss();
        }
        if (swiped) this.host.turn?.(across < 0 ? 1 : -1);
        return;
      }
      if (!was.moved) this.host.tap(was.x, was.y, was.target, document);
    };

    const first = (event: Event) => (event as TouchEvent).changedTouches[0];
    view.addEventListener("touchstart", (event) => {
      if (event.touches.length > 1) return up(0, 0, event, true);
      const touch = first(event);
      if (touch) down(touch.clientX, touch.clientY, event);
      if (this.active && this.host.paged && !press?.ours) event.stopImmediatePropagation();
    }, { capture: true, passive: true });
    view.addEventListener("touchmove", (event) => {
      const touch = first(event);
      if (touch && event.touches.length === 1) move(touch.clientX, touch.clientY, event);
    }, { capture: true, passive: false });
    view.addEventListener("touchend", (event) => {
      const touch = first(event);
      if (touch) up(touch.clientX, touch.clientY, event);
    }, { capture: true, passive: false });
    view.addEventListener("touchcancel", (event) => up(0, 0, event, true), true);
    // A mouse or trackpad on a tablet.
    view.addEventListener("pointerdown", (event) => event.pointerType !== "touch" && down(event.clientX, event.clientY, event), true);
    view.addEventListener("pointermove", (event) => event.pointerType !== "touch" && move(event.clientX, event.clientY, event), true);
    view.addEventListener("pointerup", (event) => event.pointerType !== "touch" && up(event.clientX, event.clientY, event), true);
    view.addEventListener("pointercancel", (event) => event.pointerType !== "touch" && up(0, 0, event, true), true);

    // The system's own selection would fight ours.
    const style = document.createElement("style");
    style.textContent = "html,body,body *{-webkit-user-select:none!important;user-select:none!important;-webkit-touch-callout:none!important}";
    (document.head ?? document.documentElement).append(style);
    for (const name of ["contextmenu", "selectstart"]) {
      document.addEventListener(name, (event) => !event.composedPath().includes(this.root) && event.preventDefault());
    }
  }

  /** The word under a finger. A hold must land on one. A drag may be a little off the line. */
  private wordAt(document: Document, x: number, y: number, flow: Flow, exact = false): TextRange | null {
    const frame = frameOf(document);
    for (const nudge of exact ? [0, -6, 6] : [0, -8, 8, -18]) {
      const caret = document.caretRangeFromPoint?.(x, y + nudge);
      const index = caret && flow.indexOf(caret.startContainer, caret.startOffset);
      if (index === null || index === undefined) continue;
      const word = flow.wordAt(index) ?? flow.wordAt(index - 1);
      if (!word) continue;
      const slack = exact ? { x: 16, y: 10 } : { x: Infinity, y: 30 };
      const px = x + frame.left;
      const py = y + frame.top;
      const lines = flow.lines(word.start, word.end);
      const row = lines.find((line) =>
        px > line.left - slack.x && px < line.right + slack.x &&
        py > line.top - slack.y && py < line.bottom + slack.y);
      if (row) return exact || lines.length > 1 ? word : dragWord(flow, word, row, px);
    }
    return null;
  }

  private showHandles(): void {
    this.hideHandles();
    if (!this.passage) return;
    this.handles = (["a", "z"] as const).map((end) => {
      const handle = h("div", { class: `ui hnd ${end}`, "aria-hidden": "true" });
      let range: Passage | null = null;
      let grabX = 0;
      let grabY = 0;
      handle.addEventListener("pointerdown", (event) => {
        event.preventDefault();
        handle.setPointerCapture(event.pointerId);
        // Keep the same distance from the text as the finger had when it grabbed
        // the handle, whichever side of the line the handle is on.
        const line = handle.getBoundingClientRect();
        grabX = event.clientX - (line.left + 1);
        grabY = event.clientY - (line.top + line.bottom) / 2;
        range = this.passage && { ...this.passage };
        this.dragging = true;
        this.boxes.classList.add("busy");
        this.closeBubble();
      });
      handle.addEventListener("pointermove", (event) => {
        if (!range) return;
        const frame = frameOf(range.flow.document);
        const word = this.wordAt(range.flow.document, event.clientX - frame.left - grabX, event.clientY - frame.top - grabY, range.flow);
        if (!word) return;
        if (end === "a") range.start = Math.min(word.start, range.flow.words(range.start, range.end).at(-1)?.start ?? word.start);
        else range.end = Math.max(word.end, range.flow.words(range.start, range.end)[0]?.end ?? word.end);
        this.passage = { ...range };
        this.sync();
      });
      const done = () => {
        if (!range) return;
        const { flow, start, end: last } = range;
        range = null;
        this.dragging = false;
        this.boxes.classList.remove("busy");
        // A handle is for choosing exact words, so nothing is added to them.
        this.select({ flow, ...trimmed(flow, { start, end: last }) });
      };
      handle.addEventListener("pointerup", done);
      handle.addEventListener("pointercancel", done);
      handle.addEventListener("touchmove", (event) => event.preventDefault(), { passive: false });
      this.boxes.append(handle);
      return handle;
    });
    this.sync();
  }

  private hideHandles(): void {
    for (const handle of this.handles) handle.remove();
    this.handles = [];
  }

  // MARK: - Drawing

  private render(): void {
    const { view, passage } = this;
    if (!view) return;
    this.root.classList.toggle("soft", view.size === "argument" && !view.offer);
    this.boxes.classList.toggle("soft", view.size === "argument" && !view.offer);
    if (view.offer) {
      for (const opening of this.openings) this.shut(opening);
      this.clearNumbers();
      this.showBubble(view.blocks);
      return;
    }
    this.closeBubble();
    this.hideHandles();
    this.beside = this.makeRoom();
    this.readSteps(view);
    const blocks = view.blocks.filter((block) => !(this.inLine && block.kind === "steps")).map((block): HelpBlock => {
      if (block.kind !== "actions" || !this.inLine || !this.groups) return block;
      const open = this.groups.some((group) => !this.folded.has(group.sentence.start));
      return { ...block, quiet: [{ act: "fold", label: open ? "Fold steps" : "Open steps" }, ...block.quiet] };
    });
    const fresh = this.openings.length === 0 || this.openings.every((opening) => opening.closing);
    if (passage && !this.beside) this.host.steady?.(passage);
    if (this.inLine && this.groups) this.openSteps();
    const thinking = view.blocks.some((block) => block.kind === "think");
    const index = passage ? (thinking || this.host.paged ? this.lastInView(passage) : passage.end) : 0;
    const main = this.opening("main", this.beside ? BESIDE : index, "ui card");
    main.card.classList.toggle("tutor", view.voice === "tutor");
    main.inner.setAttribute("aria-live", "polite");
    fill(main.inner, blocks, this.hands);
    if (!main.inner.querySelector(".shut")) {
      main.inner.append(h("button", { class: "shut", "aria-label": "Close", click: () => this.dismiss() }, icon("close", 18)));
    }
    this.measure();
    const field = main.inner.querySelector<HTMLElement>(view.blocks.some((block) => block.kind === "write") ? "textarea" : ".ask input");
    if (field && this.ui.activeElement !== field && !field.dataset.met) {
      field.dataset.met = "";
      field.focus({ preventScroll: true });
    }
    if (this.inLine && fresh === false && this.groups && !this.finish) this.showStart();
    else if (!this.inLine || view.blocks.some((block) => block.kind === "write" || block.kind === "ask" || block.kind === "turn")) this.reveal(main);
    this.showFinish();
  }

  /** Steps open under their own sentences when each one can be found and the page has room. */
  private readSteps(view: HelpView): void {
    const block = view.blocks.find((item) => item.kind === "steps");
    if (!block || !this.passage) {
      if (this.groups && !view.blocks.some((item) => item.kind === "write")) this.clearSteps();
      return;
    }
    if (this.groups) return;
    const { flow, start, end } = this.passage;
    const groups: StepGroup[] = [];
    let missing = false;
    block.steps.forEach((step, index) => {
      const found = step.quote ? flow.find(step.quote, { start, end }) : null;
      const sentence = found && flow.sentencesIn(found.start, found.start + 1)[0];
      if (!sentence) {
        missing = true;
        return;
      }
      const row = { number: index + 1, text: step.plain };
      const group = groups.find((item) => item.sentence.start === sentence.start);
      if (group) group.steps.push(row);
      else groups.push({ sentence, steps: [row] });
    });
    groups.sort((a, b) => a.sentence.start - b.sentence.start);
    this.groups = groups;
    this.inLine = !this.beside && !missing && groups.length > 0 && this.hasRoom(groups);
    this.numbers = groups.map((group, order) => {
      const element = h("button", {
        class: "ui num", style: `animation-delay:${order * 90}ms`, "aria-label": `Step ${group.steps[0]!.number}`,
        "aria-expanded": this.inLine ? "true" : undefined, click: () => this.toggleStep(group),
      }, String(group.steps[0]!.number));
      const tick = h("i", { class: "tick" });
      this.boxes.append(element, tick);
      return { element, tick, group };
    });
  }

  private clearSteps(): void {
    this.groups = null;
    this.inLine = false;
    this.clearNumbers();
    for (const opening of this.openings) if (opening.key !== "main") this.shut(opening);
  }

  private hasRoom(groups: StepGroup[]): boolean {
    if (!this.host.paged || !this.passage) return true;
    const { flow, start, end } = this.passage;
    const lines = flow.lines(start, end);
    // All of the passage must be on this page, and stay on it.
    if (this.seen(lines).length < lines.length) return false;
    const width = window.innerWidth - 60;
    const tall = groups.flatMap((group) => group.steps).reduce((sum, step) => sum + 26 + Math.ceil((step.text.length * 7.4) / width) * 23, 0);
    return lines[lines.length - 1]!.bottom + tall + 90 < (this.host.floor?.() ?? window.innerHeight);
  }

  private openSteps(): void {
    for (const group of this.groups ?? []) {
      const key = `step${group.sentence.start}`;
      if (this.folded.has(group.sentence.start)) {
        const open = this.openings.find((item) => item.key === key && !item.closing);
        if (open) this.shut(open);
        continue;
      }
      const opening = this.opening(key, group.sentence.end, "ui card strip");
      if (opening.inner.childElementCount) continue;
      opening.inner.append(...group.steps.map((step) => stepRow(step.number, step.text, () => this.toggleStep(group))));
    }
    for (const { element, group } of this.numbers) element.setAttribute("aria-expanded", String(!this.folded.has(group.sentence.start)));
  }

  private toggleStep(group: StepGroup): void {
    const { start } = group.sentence;
    if (!this.inLine) return this.light(group.sentence);
    if (!this.folded.delete(start)) this.folded.add(start);
    this.render();
  }

  private foldAll(): void {
    const starts = (this.groups ?? []).map((group) => group.sentence.start);
    if (starts.some((start) => !this.folded.has(start))) for (const start of starts) this.folded.add(start);
    else this.folded.clear();
    this.render();
    this.showStart();
  }

  private clearNumbers(): void {
    for (const { element, tick } of this.numbers) {
      element.remove();
      tick.remove();
    }
    this.numbers = [];
  }

  // MARK: - Opening and closing the page

  private opening(key: string, index: number, name: string): Opening {
    const existing = this.openings.find((item) => item.key === key && !item.closing);
    if (existing?.index === index) return existing;
    const inner = h("div", { class: "in" });
    const card = h("div", { class: name }, inner);
    if (existing) {
      // The card moves to another line. What it holds goes with it.
      inner.append(...existing.inner.children);
      this.shut(existing);
    }
    const beside = index === BESIDE;
    const gap = this.passage && !beside ? this.host.open(this.passage.flow, index, key === "main") : null;
    card.classList.toggle("beside", beside);
    card.classList.toggle("lifted", !gap && !beside);
    this.ui.append(card);
    const opening = { key, index, card, inner, gap, beside, height: 0, from: 0, goal: 0, rise: 0, riseFrom: 0, riseGoal: 0, begun: 0, closing: false };
    this.openings.push(opening);
    this.resized.observe(inner);
    return opening;
  }

  private shut(opening: Opening): void {
    if (opening.closing) return;
    opening.closing = true;
    opening.card.style.pointerEvents = "none";
    this.resized.unobserve(opening.inner);
    Object.assign(opening, { from: opening.height, goal: 0, begun: performance.now() });
    this.run();
  }

  /** Every opening is as tall as its card. */
  private measure(): void {
    for (const opening of this.openings) {
      if (opening.closing) continue;
      this.fit(opening);
      const goal = opening.inner.offsetHeight + PAD * 2;
      const rise = opening.beside ? this.riseOf(opening, goal - PAD * 2) : 0;
      if (Math.abs(goal - opening.goal) < 0.5 && Math.abs(rise - opening.riseGoal) < 0.5) continue;
      // A card beside the page comes in whole. After that it grows with what it says.
      if (opening.beside && !opening.goal) Object.assign(opening, { height: goal, rise });
      Object.assign(opening, { from: opening.height, goal, riseFrom: opening.rise, riseGoal: rise, begun: performance.now() });
    }
    this.run();
    this.keepFieldInView();
  }

  /** Moves the page over when that leaves room for a card. Otherwise the text opens for it. */
  private makeRoom(): boolean {
    const column = this.passage && window.innerWidth >= WIDE ? this.host.column?.(this.passage.flow) : null;
    const spare = column ? window.innerWidth - (column.right - column.left) - APART - CARD : 0;
    const fits = spare >= 24;
    this.slide(column && fits ? Math.max(0, column.left + this.aside.now - spare / 2) : 0);
    return fits;
  }

  private slide(goal: number): void {
    if (Math.abs(goal - this.aside.goal) < 1) return;
    Object.assign(this.aside, { from: this.aside.now, goal, begun: performance.now() });
    this.run();
  }

  /** The lines on this page. A turned page has the rest of its chapter lying to the left and right of it. */
  private seen(lines: readonly Box[]): readonly Box[] {
    const page = this.host.paged && this.passage ? this.host.column?.(this.passage.flow) : null;
    return page ? lines.filter((line) => line.left < page.right && line.right > page.left) : lines;
  }

  private passageLines(): readonly Box[] {
    return this.passage ? this.seen(this.passage.flow.lines(this.passage.start, this.passage.end)) : [];
  }

  private riseOf(opening: Opening, tall: number): number {
    const { top, bottom } = this.host.covered();
    const lines = this.passageLines();
    // A reader who has moved on is not followed by the card.
    if (!lines.some((line) => line.bottom > top && line.top < window.innerHeight - bottom)) return opening.riseGoal;
    const wanted = lines[0]!.top - 8 - this.ahead(lines);
    // Of a card too tall for the screen, the start is shown, or the field someone is writing in.
    const field = this.writing();
    const over = field && opening.card.contains(field) ? Math.max(0, field.getBoundingClientRect().top - opening.card.getBoundingClientRect().top - 10) : 0;
    return wanted - Math.max(top + 14 - over, Math.min(wanted, this.lowest() - tall - 14));
  }

  private writing(): Element | null {
    const field = this.ui.activeElement;
    return field?.matches("input,textarea") ? field : null;
  }

  /** How much further the page scrolls, so that someone writing beside it sees the passage above the keyboard. */
  private ahead(lines: readonly Box[]): number {
    const [first, last] = [lines[0], lines[lines.length - 1]];
    if (!first || !last || !this.writing()) return 0;
    const { scrollHeight, clientHeight, scrollTop } = this.host.scroller;
    const wanted = Math.min(last.bottom + 14 - this.lowest(), first.top - this.host.covered().top - 40);
    return Math.max(0, Math.min(wanted, scrollHeight - clientHeight - scrollTop));
  }

  private fit(opening: Opening): void {
    const origin = this.root.getBoundingClientRect();
    if (opening.beside) {
      const column = this.passage && this.host.column?.(this.passage.flow);
      // Where the page will be once it has moved, so the card itself stays in one place.
      const left = column ? column.right + this.aside.now - this.aside.goal + APART - origin.left : 0;
      if (column) Object.assign(opening.card.style, { width: `${CARD}px`, left: `${left}px` });
      return;
    }
    // Opening room in a paginated paragraph moves the lines after the
    // selection. Measuring those lines again can change the card width
    // and send them back, alternating layouts on every frame.
    if (this.host.paged && opening.gap) {
      if (opening.viewport === window.innerWidth) return;
      opening.viewport = window.innerWidth;
    }
    let width = window.innerWidth - 16;
    let left = 8;
    if (this.passage && (this.host.paged || window.innerWidth > 720)) {
      // As wide as the column it opens in.
      const { flow, end } = this.passage;
      const part = flow.paragraphAt(end - 1);
      const lines = flow.lines(part.start, part.end);
      const near = flow.lines(end - 1, end)[0]; // The rest of the paragraph may be on the next page.
      const column = lines.filter((line) => near && line.left < near.right && line.right > near.left);
      if (near) {
        const from = Math.min(...column.map((line) => line.left));
        const wide = Math.max(...column.map((line) => line.right)) - from;
        width = Math.min(window.innerWidth - 16, Math.max(this.host.paged ? 300 : 420, Math.min(680, wide + 36)));
        left = Math.max(8, Math.min(window.innerWidth - width - 8, from - 18));
      }
    }
    Object.assign(opening.card.style, { width: `${width}px`, left: `${left - origin.left}px` });
  }

  private run(): void {
    // Laying out a turned page again and again is slow, so it opens at once.
    if (this.calm?.matches || (this.host.paged && this.openings.some((opening) => opening.gap))) {
      cancelAnimationFrame(this.frame);
      this.frame = 0;
      this.advance(Infinity);
      return;
    }
    this.frame ||= requestAnimationFrame((now) => this.advance(now));
  }

  private advance(now: number): void {
    this.frame = 0;
    let moving = false;
    const timeOf = (begun: number) => (now === Infinity ? 1 : Math.min(1, Math.max(0, (now - begun) / OPEN_MS)));
    const between = (from: number, goal: number, time: number) => from + (goal - from) * (1 - (1 - time) ** 3.4);
    const { aside } = this;
    const moved = between(aside.from, aside.goal, timeOf(aside.begun));
    if (moved !== aside.now) {
      aside.now = moved;
      this.host.aside?.(moved);
    }
    if (moved !== aside.goal) moving = true;
    for (const opening of [...this.openings]) {
      const time = timeOf(opening.begun);
      const next = between(opening.from, opening.goal, time);
      opening.rise = between(opening.riseFrom, opening.riseGoal, time);
      if (next !== opening.height) {
        opening.height = next;
        opening.gap?.set(next);
      }
      if (time < 1) moving = true;
      else if (opening.closing) {
        this.openings.splice(this.openings.indexOf(opening), 1);
        opening.gap?.remove();
        opening.card.remove();
      }
    }
    const origin = this.root.getBoundingClientRect();
    const open = this.openings.filter((opening) => opening.gap).map((opening) => ({ top: opening.gap!.top() - origin.top, height: opening.height }));
    if (open.length || !moving) this.host.moved(open, !moving);
    this.sync();
    if (moving) this.frame = requestAnimationFrame((later) => this.advance(later));
  }

  private settle(): void {
    if (!this.view || this.view.offer) this.slide(0);
    else if (this.makeRoom() !== this.beside) {
      // The window was turned, or shares the screen now.
      this.clearSteps();
      this.render();
    }
    if (this.host.paged) for (const opening of this.openings) opening.height = -1; // The room on the page may have changed.
    this.measure();
    this.advance(Infinity);
    if (this.view?.offer) this.showBubble(this.view.blocks);
  }

  /** Puts everything we draw where its words are now. */
  private sync(): void {
    const origin = this.root.getBoundingClientRect();
    for (const box of this.boxes.querySelectorAll(".box")) box.remove();
    const { passage } = this;
    if (passage) {
      const lines = passage.flow.lines(passage.start, passage.end, "selection");
      const seen = this.seen(lines);
      const first = lines[0];
      const last = lines[lines.length - 1];
      if (first && last && this.handles.length) {
        const { startX, endX, startRTL, endRTL } = handlePositions(passage, first, last);
        place(this.handles[0]!, startX - 1, first.top, first.bottom - first.top);
        place(this.handles[1]!, endX - 1, last.top, last.bottom - last.top);
        this.handles[0]!.hidden = !seen.includes(first);
        this.handles[1]!.hidden = !seen.includes(last);
        // Android normally puts both grips below the line. Move the first up if
        // it would cover the next selected line or touch the other grip.
        if (this.root.hasAttribute("data-android")) {
          this.handles[0]!.classList.toggle("rtl", startRTL);
          this.handles[1]!.classList.toggle("rtl", endRTL);
          const left = startRTL ? startX : startX - 44;
          const overlaps = seen.some((line) => line.top >= first.bottom && line.top < first.bottom + 21 &&
            line.left < left + 44 && line.right > left);
          this.handles[0]!.classList.toggle("above", overlaps && first.top >= this.host.covered().top + 22);
        }
      }
      for (const line of seen) this.boxes.prepend(this.box(line, origin, "box sel"));
      if (this.lit) for (const line of this.seen(passage.flow.lines(this.lit.start, this.lit.end, "selection"))) this.boxes.prepend(this.box(line, origin, "box lit"));
      this.placeNumbers(origin);
    }
    let bottom = 0;
    for (const opening of this.openings) {
      const { card, gap, closing } = opening;
      card.style.opacity = closing ? String(opening.height / (opening.from || 1)) : "";
      if (closing && !gap) continue; // It fades where it is.
      const top = gap ? gap.top() + PAD : opening.beside ? this.besideTop(opening) : this.liftedTop(opening);
      card.style.top = `${top - origin.top}px`;
      const settled = Math.abs(opening.height - opening.goal) < 0.5;
      card.style.height = settled && !closing ? "" : `${Math.max(0, opening.height - PAD * 2)}px`;
      if (!closing) bottom = Math.max(bottom, top + opening.rise - opening.riseGoal - origin.top + this.tall(opening));
    }
    this.drawWire(origin);
    if (this.openings.length) this.host.extend?.(bottom);

    function place(element: HTMLElement, left: number, top: number, height: number) {
      Object.assign(element.style, { left: `${left - origin.left}px`, top: `${top - origin.top}px`, height: `${height}px` });
    }
  }

  private box(line: Box, origin: { left: number; top: number }, name: string): HTMLElement {
    return h("div", { class: name.includes("box") ? name : `box ${name}`, style:
      `left:${line.left - origin.left - 1}px;top:${line.top - origin.top}px;width:${line.right - line.left + 2}px;height:${line.bottom - line.top}px` });
  }

  /** The room an open card takes. In the text that includes the air around it. */
  private tall(opening: Opening): number {
    return opening.goal - (opening.beside ? PAD * 2 : 0);
  }

  private besideTop(opening: Opening, rise = opening.rise): number {
    const line = this.passageLines()[0];
    return line ? line.top - 8 - rise : opening.card.getBoundingClientRect().top;
  }

  /** A thin line from the passage to the card beside the page. */
  private drawWire(origin: { left: number; top: number }): void {
    const main = this.openings.find((opening) => opening.beside && !opening.closing);
    const first = main && this.passageLines()[0];
    if (!main || !first || !this.passage) {
      this.wire?.remove();
      this.wire = null;
      return;
    }
    if (!this.wire) {
      this.wire = document.createElementNS("http://www.w3.org/2000/svg", "svg");
      const path = document.createElementNS("http://www.w3.org/2000/svg", "path");
      path.setAttribute("pathLength", "1");
      this.wire.append(path);
      this.wire.setAttribute("aria-hidden", "true");
      this.boxes.after(this.wire);
    }
    // It leaves from where the printed line ends, so it crosses no words.
    const { flow, start } = this.passage;
    const part = flow.paragraphAt(start);
    const middle = (first.top + first.bottom) / 2;
    const beside = this.seen(flow.lines(part.start, part.end)).filter((line) => line.top < middle && line.bottom > middle);
    const from = { x: Math.max(first.right, ...beside.map((line) => line.right)) + 5 - origin.left, y: middle - origin.top };
    const to = { x: parseFloat(main.card.style.left), y: parseFloat(main.card.style.top) + 24 };
    const half = (from.x + to.x) / 2;
    this.wire.setAttribute("class", this.view?.voice === "you" ? "wire you" : "wire");
    this.wire.firstElementChild!.setAttribute("d", `M${from.x} ${from.y}C${half} ${from.y} ${half} ${to.y} ${to.x} ${to.y}`);
  }

  /** Where the page cannot open, such as inside a table, the card lies over it. */
  private liftedTop(opening: Opening): number {
    const lines = this.passage?.flow.lines(this.passage.start, this.passage.end) ?? [];
    const last = lines[lines.length - 1];
    const tall = opening.inner.offsetHeight;
    const { top, bottom } = this.host.covered();
    if (!last) return Math.max(top + 12, (window.innerHeight - tall) / 2);
    const below = last.bottom + 10;
    if (this.host.scroller.scrollHeight > this.host.scroller.clientHeight || below + tall < window.innerHeight - bottom) return below;
    return Math.max(top + 8, Math.min(below, lines[0]!.top - tall - 10));
  }

  /** Numbers sit in the margin beside the line where a step starts, never on a word. */
  private placeNumbers(origin: { left: number; top: number }): void {
    if (!this.passage) return;
    let last = -Infinity;
    for (const { element, tick, group } of this.numbers) {
      const { flow } = this.passage;
      const part = flow.paragraphAt(group.sentence.start);
      const line = this.seen(flow.lines(group.sentence.start, group.sentence.start + 1))[0];
      element.hidden = !line;
      tick.hidden = true;
      if (!line) continue;
      const left = Math.min(line.left, ...this.seen(flow.lines(part.start, part.end)).map((other) => other.left));
      const midway = line.left > left + 20;
      const twin = Math.abs(last - line.top) < 6;
      last = line.top;
      const middle = (line.top + line.bottom) / 2;
      const x = twin ? line.left - 9 : Math.max(1, left - 21);
      Object.assign(element.style, { left: `${x - origin.left}px`, top: `${(twin ? line.top - 11 : middle - 8.5) - origin.top}px` });
      tick.hidden = !midway;
      Object.assign(tick.style, { left: `${line.left - 3 - origin.left}px`, top: `${line.top + 2 - origin.top}px`, height: `${line.bottom - line.top - 4}px` });
    }
  }

  // MARK: - The offer

  /** A wide document or the previous position of an overlay can inflate innerWidth. */
  private overlayBounds() {
    const { top, bottom } = this.host.covered();
    return {
      top: top + 8,
      bottom: (document.documentElement.clientHeight || window.innerHeight) - bottom - 8,
      right: (document.documentElement.clientWidth || window.innerWidth) - 8,
    };
  }

  private showBubble(blocks: readonly HelpBlock[]): void {
    this.closeMenu();
    this.bubble ??= this.ui.appendChild(h("div", { class: "ui bub" }));
    this.bubble.style.left = "0px";
    this.bubble.classList.remove("brief", "tight");
    fill(this.bubble, blocks, this.hands);
    if (!this.handles.length && this.passage) this.showHandles();
    const origin = this.root.getBoundingClientRect();
    const lines = this.passageLines();
    const bounds = this.overlayBounds();
    // In a two-page spread the next line in reading order can be above
    // the previous one. Clear the entire selection, even for a wide offer.
    let topLine: Box | undefined;
    let bottomLine: Box | undefined;
    for (const line of lines) {
      if (!topLine || line.top < topLine.top) topLine = line;
      if (!bottomLine || line.bottom > bottomLine.bottom) bottomLine = line;
    }
    const first = topLine?.top ?? window.innerHeight / 2;
    const last = bottomLine?.bottom ?? first;
    const above = first - 22 - bounds.top;
    const below = bounds.bottom - last - 26;
    // Keep the full preview when it fits. In a short window, try one line
    // and then put that line beside the actions to leave the passage clear.
    if (this.bubble.querySelector(".mine")) {
      const space = Math.max(above, below);
      if (this.bubble.offsetHeight > space) this.bubble.classList.add("brief");
      if (this.bubble.offsetHeight > space) this.bubble.classList.add("tight");
    }
    const { offsetHeight: tall, offsetWidth: wide } = this.bubble;
    const useTop = above >= tall || (below < tall && above >= below);
    const left = ((useTop ? topLine : bottomLine)?.left ?? 16) - 8;
    const y = useTop ? first - 22 - tall : last + 26;
    Object.assign(this.bubble.style, {
      top: `${Math.max(bounds.top, Math.min(y, bounds.bottom - tall)) - origin.top}px`,
      left: `${Math.max(8, Math.min(left, bounds.right - wide)) - origin.left}px`,
    });
  }

  private closeBubble(): void {
    this.closeMenu();
    this.bubble?.remove();
    this.bubble = null;
  }

  private toggleMenu(button: HTMLElement): void {
    if (this.menu) {
      this.closeMenu();
      if (this.view?.offer) this.showBubble(this.view.blocks);
      return;
    }
    const actions = this.view?.blocks.find((block) => block.kind === "actions");
    const content: HelpMenu | undefined = actions?.kind === "actions" ? actions.menu : undefined;
    if (!content) return;
    button.setAttribute("aria-expanded", "true");
    this.menu = h("div", { class: "ui menu", role: "menu" },
      content.colors.length > 0 && h("div", { class: "dots" }, ...content.colors.map((color) => h("button", {
        "aria-label": `Highlight ${color.name.toLowerCase()}`, "aria-pressed": color.id === content.color ? "true" : "false", click: () => this.act("color", String(color.id)),
      }, h("i", { style: `background:${color.hex}` })))),
      ...content.rows.map((row) => h("button", { class: "row", role: "menuitem", click: () => this.act(row.act) }, row.label)));
    this.ui.append(this.menu);
    const origin = this.root.getBoundingClientRect();
    const at = button.getBoundingClientRect();
    const bounds = this.overlayBounds();
    const above = at.top - 8 - bounds.top;
    const below = bounds.bottom - at.bottom - 8;
    // Leave More reachable to dismiss the menu, even when the menu needs to scroll.
    this.menu.style.maxHeight = Math.floor(Math.max(44, above, below)) + "px";
    const tall = this.menu.offsetHeight;
    const top = below >= tall ? at.bottom + 8 : Math.max(bounds.top, at.top - tall - 8);
    const left = Math.max(8, Math.min(at.right - this.menu.offsetWidth, bounds.right - this.menu.offsetWidth));
    Object.assign(this.menu.style, { top: `${top - origin.top}px`, left: `${left - origin.left}px` });
  }

  private closeMenu(): void {
    this.menu?.remove();
    this.menu = null;
    this.ui.querySelector("[aria-expanded=true].more")?.setAttribute("aria-expanded", "false");
  }

  // MARK: - Keeping the reader's place

  private lastInView(passage: Passage): number {
    const words = passage.flow.words(passage.start, passage.end);
    const limit = this.host.paged ? window.innerHeight : window.innerHeight - 110;
    const edge = (this.host.paged && this.host.column?.(passage.flow).right) || window.innerWidth;
    let low = 0;
    let high = words.length;
    while (low < high) {
      const middle = (low + high) >> 1;
      const line = passage.flow.lines(words[middle]!.start, words[middle]!.end)[0];
      if (line && line.left < edge && line.bottom < limit) low = middle + 1;
      else high = middle;
    }
    return low === words.length ? passage.end : words[Math.max(0, low - 1)]?.end ?? passage.end;
  }

  private reveal(opening: Opening): void {
    const top = opening.gap ? opening.gap.top() : opening.beside ? this.besideTop(opening, opening.riseGoal) : opening.card.getBoundingClientRect().top;
    const over = top + this.tall(opening) + 8 - this.lowest();
    // The line it belongs to stays on the screen.
    this.scrollBy(Math.min(over, top - this.host.covered().top - 72));
  }

  private showStart(): void {
    const first = this.passage?.flow.lines(this.passage.start, this.passage.end)[0];
    if (!first) return;
    const { top } = this.host.covered();
    const gap = first.top - top - 40;
    if (first.top < top + 30 || first.top > window.innerHeight * 0.35) this.scrollBy(gap, true);
  }

  private scrollBy(distance: number, back = false): void {
    if (!back && distance <= 0) return;
    this.host.scroller.scrollBy({ top: distance, behavior: this.calm?.matches ? "auto" : "smooth" });
  }

  /** Someone writing also sees the buttons under the field, as long as the field itself stays on the screen. */
  private keepFieldInView(): void {
    if (this.beside) return this.scrollBy(this.ahead(this.passageLines()));
    const field = this.writing();
    const opening = field && this.openings.find((item) => !item.closing && item.card.contains(field));
    if (!field || !opening) return;
    const over = opening.card.getBoundingClientRect().top + opening.goal + 8 - this.lowest();
    this.scrollBy(Math.min(over, field.getBoundingClientRect().top - this.host.covered().top - 24));
  }

  /** The bottom of what can be seen, above the home bar or the keyboard. */
  private lowest(): number {
    const { innerHeight, visualViewport } = window;
    return Math.min(visualViewport?.height ?? innerHeight, innerHeight - this.host.covered().bottom);
  }

  /** While the end of a long explanation is off the screen, this closes it from anywhere. */
  private showFinish(): void {
    if (!this.inLine) {
      this.finish?.remove();
      this.finish = null;
      return;
    }
    this.finish ??= this.ui.appendChild(h("button", { class: "ui fin", hidden: true, click: () => this.dismiss() }, icon("close", 18), "Close"));
    this.updateFinish();
  }

  private updateFinish(): void {
    const main = this.openings.find((opening) => opening.key === "main" && !opening.closing);
    if (!this.finish || !main) return;
    const box = main.card.getBoundingClientRect();
    this.finish.hidden = box.top < window.innerHeight - 40 && box.bottom > this.host.covered().top;
  }

  /** False when the line is not on this page. */
  private showLine(quote: string): boolean {
    if (!quote || !this.passage) return false;
    const { flow, start, end } = this.passage;
    const here = flow.find(quote, { start, end }) ?? flow.find(quote, { start: 0, end: flow.text.length });
    if (here) {
      if (!this.seen(flow.lines(here.start, here.end)).length) return false;
      this.light(here);
      return true;
    }
    const elsewhere = this.host.search(quote);
    if (!elsewhere) return false;
    const line = elsewhere.flow.lines(elsewhere.start, elsewhere.end)[0];
    if (line) this.scrollBy(line.top - window.innerHeight / 3, true);
    const origin = this.root.getBoundingClientRect();
    const boxes = elsewhere.flow.lines(elsewhere.start, elsewhere.end).map((item) => this.box(item, origin, "lit"));
    for (const box of boxes) box.classList.remove("box");
    for (const box of boxes) {
      box.style.position = "absolute";
      box.style.background = "var(--lit)";
      this.boxes.append(box);
      setTimeout(() => box.remove(), 2600);
    }
    return true;
  }

  private light(range: TextRange): void {
    window.clearTimeout(this.litTimer);
    this.lit = range;
    this.sync();
    const line = this.passage?.flow.lines(range.start, range.end)[0];
    if (line && !this.host.paged && (line.top < this.host.covered().top + 24 || line.bottom > this.lowest() - 24)) this.scrollBy(line.top - window.innerHeight / 3, true);
    this.litTimer = window.setTimeout(() => {
      this.lit = null;
      this.sync();
    }, 1800);
  }

  /** Takes everything down at once. The page closes behind it. */
  private drop(): void {
    const open = this.passage !== null;
    window.clearTimeout(this.litTimer);
    this.lit = null;
    this.passage = null;
    this.view = null;
    this.id = null;
    this.held = null;
    this.groups = null;
    this.inLine = false;
    this.beside = false;
    this.folded.clear();
    this.closeBubble();
    this.hideHandles();
    this.clearNumbers();
    this.finish?.remove();
    this.finish = null;
    for (const opening of [...this.openings]) this.shut(opening);
    this.sync();
    if (open) this.host.closed?.();
  }
}

function trimmed(flow: Flow, range: TextRange): TextRange {
  let { start, end } = range;
  while (start < end && /\s/.test(flow.text[start]!)) start += 1;
  while (end > start && /\s/.test(flow.text[end - 1]!)) end -= 1;
  // The comma after a word or a short phrase is not part of it.
  const words = flow.words(start, end).length;
  if (words <= 2) return flow.trim({ start, end });
  while (end > start && /[,;:—]/.test(flow.text[end - 1]!)) end -= 1;
  return { start, end };
}

/** A finger is not precise, so a drag over most of a sentence means the sentence. */
export function snapped(flow: Flow, start: number, end: number, dragged: boolean): TextRange {
  if (!dragged) return flow.trim({ start, end });
  let sentences = flow.sentencesIn(start, end);
  const covered = (sentence: TextRange) => flow.words(Math.max(start, sentence.start), Math.min(end, sentence.end)).length;
  // Brushing one word of the next sentence does not ask for all of it.
  if (sentences.length > 1) {
    const kept = sentences.filter((sentence) => covered(sentence) > 1 || flow.words(sentence.start, sentence.end).length <= 2);
    if (kept.length) sentences = kept;
  }
  const first = sentences[0];
  const last = sentences[sentences.length - 1];
  if (!first || !last) return trimmed(flow, { start, end });
  if (sentences.length === 1 && covered(first) < 4 && covered(first) < flow.words(first.start, first.end).length) return trimmed(flow, { start, end });
  return { start: first.start, end: last.end };
}

function mix(from: string, to: string, amount: number): string {
  const channel = (color: string, at: number) => parseInt(color.slice(at, at + 2), 16);
  return `rgb(${[1, 3, 5].map((at) => Math.round(channel(from, at) + (channel(to, at) - channel(from, at)) * amount)).join(",")})`;
}
