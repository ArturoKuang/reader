/// <reference lib="dom" />
/** Draws the parts of a help card. It holds no state of its own: every press is reported to the app. */
import type { HelpBlock } from "../shared/helpView";
import { FOLLOW_UP_LIMIT } from "../shared/passageHelp";

type Child = Node | string | null | undefined | false;

// The system UI face in some iOS web views draws boxes in place of
// non-Latin letters. Ask for script fallback only on the affected text.
const otherScript = /[^\p{Script=Latin}\p{Script=Common}\p{Script=Inherited}]/u;

function prepareField(field: HTMLInputElement | HTMLTextAreaElement, value = ""): void {
  field.value = value;
  const update = () => field.toggleAttribute("data-script", otherScript.test(field.value));
  update();
  field.addEventListener("input", update);
}

export function h(tag: string, props: Record<string, unknown> = {}, ...children: Child[]): HTMLElement {
  const element = document.createElement(tag);
  for (const [name, value] of Object.entries(props)) {
    if (value === undefined || value === null || value === false) continue;
    if (typeof value === "function") element.addEventListener(name, value as EventListener);
    else element.setAttribute(name, value === true ? "" : String(value));
  }
  if (children.some((child) => typeof child === "string" && otherScript.test(child))) {
    element.setAttribute("data-script", "");
  }
  element.append(...children.filter((child): child is Node | string => Boolean(child)));
  return element;
}

export function icon(name: "close" | "more" | "send" | "sound", size = 20): Element {
  const paths = {
    close: '<path d="M6 6l12 12M18 6L6 18"/>',
    more: '<g fill="currentColor" stroke="none"><circle cx="5" cy="12" r="1.8"/><circle cx="12" cy="12" r="1.8"/><circle cx="19" cy="12" r="1.8"/></g>',
    send: '<path d="M12 19V6M6 11.5L12 5.5l6 6"/>',
    sound: '<path d="M4 10v4h3.5L12 18V6L7.5 10zM15.5 9a4.2 4.2 0 0 1 0 6M18 6.5a8 8 0 0 1 0 11"/>',
  };
  return svg(`<svg viewBox="0 0 24 24" width="${size}" height="${size}" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${paths[name]}</svg>`);
}

function svg(markup: string): Element {
  const holder = document.createElement("div");
  holder.innerHTML = markup;
  return holder.firstElementChild!;
}

const ribbon = () => svg('<svg class="ribbon" viewBox="0 0 26 36" aria-hidden="true"><path d="M3 0h20v34l-10-7-10 7z"/><g class="eyes"><circle cx="9" cy="12" r="3.6"/><circle cx="17" cy="12" r="3.6"/></g><g class="pupils"><circle cx="9" cy="12.4" r="1.6"/><circle cx="17" cy="12.4" r="1.6"/></g></svg>');
const thinking = (text: string) => h("div", { class: "think", role: "status" }, ribbon(), text);

export interface Hands {
  act(act: string, value?: string): void;
  draft(question: string, words: string): void;
  /** Lights the line a part of the answer is about. */
  show(quote: string): boolean;
  menu(button: HTMLElement): void;
}

export function stepRow(number: number, text: string, press: () => void): HTMLElement {
  return h("button", { class: "step", click: press }, h("i", {}, String(number)), h("span", {}, text));
}

export function button(act: string, label: string, kind: "primary" | "quiet", hands: Hands, disabled = false): HTMLElement {
  return h("button", { class: kind, "data-act": act, disabled, click: () => hands.act(act) }, label);
}

function draw(block: HelpBlock, hands: Hands): HTMLElement {
  switch (block.kind) {
    case "mine":
      return h("button", { class: `mine${block.word ? " word" : ""}`, click: () => hands.act("peek", block.id) },
        h("span", {}, block.word && h("b", {}, block.word + ": "), block.text), h("small", {}, block.reason));
    case "think":
      return thinking(block.text);
    case "gloss":
      return h("div", { class: "gloss" },
        h("p", {}, h("b", {}, block.word), block.part && h("span", { class: "dim" }, ` ${block.part}`), block.meaning ? `: ${block.meaning}` : ""),
        block.here && h("p", { class: block.meaning ? "dim" : undefined }, block.here),
        h("button", { class: "say", "aria-label": block.speaking ? "Stop" : `Hear ${block.word}`, click: () => hands.act("say") }, icon("sound", 18), block.said ?? "Listen"));
    case "piece":
      return h("button", { class: "piece", click: () => hands.show(block.quote) }, block.quote && h("q", {}, block.quote), block.plain);
    case "steps":
      return h("div", { class: "steps" }, ...block.steps.map((step, index) => stepRow(index + 1, step.plain, () => hands.show(step.quote))));
    case "turn":
      return h("div", { class: "turn", "aria-live": "polite" },
        block.question && h("p", { class: "asked" }, block.question),
        block.error ? h("p", { class: "notice" }, block.error) : block.text ? h("p", {}, block.text) : thinking("Thinking"),
        block.beyond && h("small", { class: "beyond" }, "Beyond this book"),
        block.source && h("button", { class: "source", click: (event: Event) => {
          // A line on another page is read out here instead.
          if (!hands.show(block.source!)) (event.currentTarget as HTMLElement).replaceWith(h("q", {}, block.source!));
        } }, "Show the line"));
    case "ask": {
      const input = h("input", { "aria-label": "Ask about this passage", placeholder: "Ask about this", maxlength: FOLLOW_UP_LIMIT, enterkeyhint: "send", autocomplete: "off" }) as HTMLInputElement;
      prepareField(input);
      const send = () => input.value.trim() && hands.act("send", input.value.trim());
      input.addEventListener("keydown", (event) => {
        if (event.key === "Enter" && !event.isComposing) {
          event.preventDefault();
          send();
        }
      });
      return h("div", { class: "ask" }, input, h("button", { "aria-label": "Send", click: send }, icon("send")));
    }
    case "write": {
      const question = h("input", { "aria-label": "Your question", placeholder: "Your question, if you have one", autocomplete: "off" }) as HTMLInputElement;
      const words = h("textarea", { rows: 3, "aria-label": "In your own words", placeholder: "In your own words" }) as HTMLTextAreaElement;
      prepareField(question, block.question);
      prepareField(words, block.words);
      const grow = () => {
        words.style.height = "auto";
        words.style.height = `${words.scrollHeight}px`;
      };
      const changed = () => {
        hands.draft(question.value, words.value);
        grow();
      };
      question.addEventListener("input", changed);
      words.addEventListener("input", changed);
      requestAnimationFrame(grow);
      return h("div", { class: "write" }, question, words);
    }
    case "check":
      return h("div", { class: "check" }, h("b", {}, "The passage says"),
        ...block.items.map((item) => h("button", { class: "piece", click: () => hands.show(item.quote) }, item.plain)));
    case "yours":
      return h("div", { class: `yours${block.word ? " word" : ""}` }, block.question && h("div", { class: "q" }, block.question), block.word && h("b", {}, block.word + ": "), block.body);
    case "notice":
      return h("p", { class: "notice", role: "status" }, block.text);
    case "actions":
      return h("div", { class: "actions" },
        block.primary && button(block.primary.act, block.primary.label, "primary", hands, block.primary.disabled),
        ...block.quiet.map((item) => button(item.act, item.label, "quiet", hands, item.disabled)),
        block.menu && h("button", { class: "quiet more", "aria-label": "More", "aria-haspopup": "menu", click: (event: Event) => hands.menu(event.currentTarget as HTMLElement) }, icon("more")));
  }
}

const drawn = new WeakMap<Element, string>();

/** Changes only the parts that differ, so a field being typed in is never touched. */
export function fill(parent: HTMLElement, blocks: readonly HelpBlock[], hands: Hands): void {
  const old = [...parent.children].filter((child) => drawn.has(child)) as HTMLElement[];
  let next: Element | null = parent.firstElementChild;
  for (const block of blocks) {
    const key = block.kind === "ask" || block.kind === "write" ? block.kind : JSON.stringify(block);
    const at = old.findIndex((child) => drawn.get(child) === key);
    const element = at >= 0 ? old.splice(at, 1)[0]! : draw(block, hands);
    drawn.set(element, key);
    while (next && old.includes(next as HTMLElement) && next !== element) {
      const gone = next;
      next = next.nextElementSibling;
      old.splice(old.indexOf(gone as HTMLElement), 1);
      gone.remove();
    }
    if (next === element) next = element.nextElementSibling;
    else parent.insertBefore(element, next);
  }
  for (const child of old) child.remove();
}
