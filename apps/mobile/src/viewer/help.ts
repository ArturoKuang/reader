/// <reference lib="dom" />
/// <reference lib="dom.iterable" />
/**
 * Help in the line of the text. The reader holds a word, or drags on to a sentence or more. An
 * offer floats beside the selection, and only what they ask for opens the page under that line.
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
  height: number;
  from: number;
  goal: number;
  begun: number;
  closing: boolean;
}

interface StepGroup {
  sentence: TextRange;
  steps: { number: number; text: string }[];
}

const HOLD_MS = 320;
const OPEN_MS = 340;
const PAD = 7;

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
      this.keepFieldInView();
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
    this.render();
  }

  /** Closes help and puts the reader's line back where it was, unless they have scrolled since. */
  close(): void {
    if (!this.passage && !this.view) return;
    const { held } = this;
    this.drop();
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
    for (const line of passage.flow.lines(passage.start, passage.end)) {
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
      const near = flow.lines(word.start, word.end).some((line) =>
        x + frame.left > line.left - slack.x && x + frame.left < line.right + slack.x &&
        y + frame.top > line.top - slack.y && y + frame.top < line.bottom + slack.y);
      if (near) return word;
    }
    return null;
  }

  private showHandles(): void {
    this.hideHandles();
    if (!this.passage) return;
    this.handles = (["a", "z"] as const).map((end) => {
      const handle = h("div", { class: `ui hnd ${end}`, "aria-hidden": "true" });
      let range: Passage | null = null;
      handle.addEventListener("pointerdown", (event) => {
        event.preventDefault();
        handle.setPointerCapture(event.pointerId);
        range = this.passage && { ...this.passage };
        this.dragging = true;
        this.boxes.classList.add("busy");
        this.closeBubble();
      });
      handle.addEventListener("pointermove", (event) => {
        if (!range) return;
        const frame = frameOf(range.flow.document);
        const word = this.wordAt(range.flow.document, event.clientX - frame.left, event.clientY - frame.top - (end === "z" ? 16 : -12), range.flow);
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
    this.readSteps(view);
    const blocks = view.blocks.filter((block) => !(this.inLine && block.kind === "steps")).map((block): HelpBlock => {
      if (block.kind !== "actions" || !this.inLine || !this.groups) return block;
      const open = this.groups.some((group) => !this.folded.has(group.sentence.start));
      return { ...block, quiet: [{ act: "fold", label: open ? "Fold steps" : "Open steps" }, ...block.quiet] };
    });
    const fresh = this.openings.length === 0 || this.openings.every((opening) => opening.closing);
    if (passage) this.host.steady?.(passage);
    if (this.inLine && this.groups) this.openSteps();
    const thinking = view.blocks.some((block) => block.kind === "think");
    const index = passage ? (thinking || this.host.paged ? this.lastInView(passage) : passage.end) : 0;
    const main = this.opening("main", index, "ui card");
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
      if (this.groups && !view.blocks.some((item) => item.kind === "write")) {
        this.groups = null;
        this.inLine = false;
        this.clearNumbers();
        for (const opening of this.openings) if (opening.key !== "main") this.shut(opening);
      }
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
    this.inLine = !missing && groups.length > 0 && this.hasRoom(groups);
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

  private hasRoom(groups: StepGroup[]): boolean {
    if (!this.host.paged || !this.passage) return true;
    const { flow, start, end } = this.passage;
    const lines = flow.lines(start, end);
    // All of the passage must be on this page, and stay on it.
    if (lines.some((line) => line.left < 0 || line.left >= window.innerWidth)) return false;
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
    const gap = this.passage ? this.host.open(this.passage.flow, index, key === "main") : null;
    card.classList.toggle("lifted", !gap);
    this.ui.append(card);
    const opening = { key, index, card, inner, gap, height: 0, from: 0, goal: 0, begun: 0, closing: false };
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
      if (Math.abs(goal - opening.goal) < 0.5) continue;
      Object.assign(opening, { from: opening.height, goal, begun: performance.now() });
    }
    this.run();
    this.keepFieldInView();
  }

  private fit(opening: Opening): void {
    const origin = this.root.getBoundingClientRect();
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
    if (this.host.paged || this.calm?.matches) {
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
    for (const opening of [...this.openings]) {
      const time = now === Infinity ? 1 : Math.min(1, Math.max(0, (now - opening.begun) / OPEN_MS));
      const next = opening.from + (opening.goal - opening.from) * (1 - (1 - time) ** 3.4);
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
    this.host.moved(this.openings.filter((opening) => opening.gap).map((opening) => ({ top: opening.gap!.top() - origin.top, height: opening.height })), !moving);
    this.sync();
    if (moving) this.frame = requestAnimationFrame((later) => this.advance(later));
  }

  private settle(): void {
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
      const lines = passage.flow.lines(passage.start, passage.end);
      for (const line of lines) this.boxes.prepend(this.box(line, origin, "box sel"));
      const first = lines[0];
      const last = lines[lines.length - 1];
      if (first && last && this.handles.length) {
        place(this.handles[0]!, first.left - 1, first.top, first.bottom - first.top);
        place(this.handles[1]!, last.right - 1, last.top, last.bottom - last.top);
      }
      if (this.lit) for (const line of passage.flow.lines(this.lit.start, this.lit.end)) this.boxes.prepend(this.box(line, origin, "box lit"));
      this.placeNumbers(origin);
    }
    let bottom = 0;
    for (const opening of this.openings) {
      const top = opening.gap ? opening.gap.top() + PAD : this.liftedTop(opening);
      opening.card.style.top = `${top - origin.top}px`;
      const settled = Math.abs(opening.height - opening.goal) < 0.5;
      opening.card.style.height = settled && !opening.closing ? "" : `${Math.max(0, opening.height - PAD * 2)}px`;
      opening.card.style.opacity = opening.closing ? String(opening.height / (opening.from || 1)) : "";
      if (!opening.closing) bottom = Math.max(bottom, top - origin.top + opening.goal);
    }
    if (this.openings.length) this.host.extend?.(bottom);

    function place(element: HTMLElement, left: number, top: number, height: number) {
      Object.assign(element.style, { left: `${left - origin.left}px`, top: `${top - origin.top}px`, height: `${height}px` });
    }
  }

  private box(line: Box, origin: { left: number; top: number }, name: string): HTMLElement {
    return h("div", { class: name.includes("box") ? name : `box ${name}`, style:
      `left:${line.left - origin.left - 1}px;top:${line.top - origin.top}px;width:${line.right - line.left + 2}px;height:${line.bottom - line.top}px` });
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
      const line = flow.lines(group.sentence.start, group.sentence.start + 1)[0];
      if (!line) continue;
      const left = Math.min(...flow.lines(part.start, part.end).filter((other) => Math.abs(other.left - line.left) < window.innerWidth).map((other) => other.left));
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

  private showBubble(blocks: readonly HelpBlock[]): void {
    this.closeMenu();
    this.bubble ??= this.ui.appendChild(h("div", { class: "ui bub" }));
    fill(this.bubble, blocks, this.hands);
    if (!this.handles.length && this.passage) this.showHandles();
    const origin = this.root.getBoundingClientRect();
    const lines = this.passage?.flow.lines(this.passage.start, this.passage.end).filter((line) => line.left < window.innerWidth && line.right > 0) ?? [];
    const { offsetHeight: tall, offsetWidth: wide } = this.bubble;
    const first = lines[0]?.top ?? window.innerHeight / 2;
    const last = lines[lines.length - 1]?.bottom ?? first;
    const left = lines.length ? Math.min(...lines.map((line) => line.left)) - 8 : 8;
    const above = first - tall - 22;
    const { top, bottom } = this.host.covered();
    const below = Math.min(last + 26, window.innerHeight - bottom - tall - 12);
    Object.assign(this.bubble.style, {
      top: `${(above > top + 8 ? above : below) - origin.top}px`,
      left: `${Math.max(8, Math.min(left, window.innerWidth - wide - 8)) - origin.left}px`,
    });
  }

  private closeBubble(): void {
    this.closeMenu();
    this.bubble?.remove();
    this.bubble = null;
  }

  private toggleMenu(button: HTMLElement): void {
    if (this.menu) return this.closeMenu();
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
    const tall = this.menu.offsetHeight;
    const covered = this.host.covered();
    const top = at.bottom + 8 + tall < window.innerHeight - covered.bottom ? at.bottom + 8 : Math.max(covered.top + 8, at.top - tall - 8);
    const left = Math.max(8, Math.min(at.right - this.menu.offsetWidth, window.innerWidth - this.menu.offsetWidth - 8));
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
    let low = 0;
    let high = words.length;
    while (low < high) {
      const middle = (low + high) >> 1;
      const line = passage.flow.lines(words[middle]!.start, words[middle]!.end)[0];
      if (line && line.left < window.innerWidth && line.bottom < limit) low = middle + 1;
      else high = middle;
    }
    return low === words.length ? passage.end : words[Math.max(0, low - 1)]?.end ?? passage.end;
  }

  private reveal(opening: Opening): void {
    const top = opening.gap ? opening.gap.top() : opening.card.getBoundingClientRect().top;
    const over = top + opening.goal + 8 - this.lowest();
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
    const field = this.ui.activeElement;
    const opening = field?.matches("input,textarea") && this.openings.find((item) => !item.closing && item.card.contains(field));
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
      if (this.host.paged && !flow.lines(here.start, here.end).some((line) => line.left >= 0 && line.left < window.innerWidth)) return false;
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
