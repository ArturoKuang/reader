/** @jest-environment jsdom */
import { execFileSync } from "node:child_process";
import { join } from "node:path";
import { beforeEach, describe, expect, it, jest } from "@jest/globals";
import { parseMarkdown, renderMarkdownArticle } from "../markdown";
import type { HelpBlock } from "../shared/helpView";
import { parseViewerMessage, type HostToViewer } from "./bridge";
import { stubLayout } from "./domStubs";
import { markdownViewerHtml } from "./viewerHtml";

const source = "# Growth\n\nA quantity that doubles **looks calm** at first. Nobody sees the difference early.\n\nA second paragraph follows.";
const actions: HelpBlock = { kind: "actions", primary: { act: "keep-word", label: "Keep meaning" }, quiet: [{ act: "ask", label: "Ask" }] };
const gloss: HelpBlock = { kind: "gloss", word: "calm", meaning: "Not <b>excited</b>.", here: "The numbers look small." };

type Message = NonNullable<ReturnType<typeof parseViewerMessage>>;
let messages: Message[];
let send: (message: HostToViewer) => Promise<void>;

const of = <T extends Message["type"]>(type: T) => messages.filter((message) => message.type === type) as Extract<Message, { type: T }>[];
const card = () => document.querySelector("reader-help")!.shadowRoot!;
const article = () => document.getElementById("reader-md-article")!;
const show = (id: string, blocks: HelpBlock[], offer = false) =>
  send({ type: "help", view: { id, offer, size: "word", voice: "tutor", blocks } });

const resize = (width: number) => {
  Object.assign(window, { innerWidth: width });
  window.dispatchEvent(new Event("resize"));
};

beforeEach(async () => {
  stubLayout();
  resize(390);
  messages = [];
  const line = { top: 100, bottom: 120, left: 10, right: 60, x: 10, y: 100, width: 50, height: 20 };
  const lines = () => [line] as unknown as DOMRectList;
  Object.assign(Range.prototype, { getClientRects: lines, getBoundingClientRect: () => line as DOMRect });
  jest.spyOn(HTMLElement.prototype, "getBoundingClientRect").mockReturnValue(line as DOMRect);
  HTMLElement.prototype.scrollIntoView = jest.fn();
  HTMLElement.prototype.scrollTo = jest.fn() as unknown as typeof HTMLElement.prototype.scrollTo;
  HTMLElement.prototype.scrollBy = jest.fn() as unknown as typeof HTMLElement.prototype.scrollBy;
  // jsdom has no writing direction, and takes some inline elements for blocks.
  const computed = window.getComputedStyle.bind(window);
  window.getComputedStyle = ((element: Element, pseudo?: string) => new Proxy(computed(element, pseudo), {
    get: (style, name) => (name === "writingMode" ? "horizontal-tb"
      : name === "display" && /^(STRONG|EM|A|CODE)$/.test(element.tagName) ? "inline" : Reflect.get(style, name, style)),
  })) as typeof window.getComputedStyle;
  // Openings take their final height at once.
  window.matchMedia = ((query: string) => ({ matches: query.includes("reduce"), addEventListener() {}, removeEventListener() {} })) as unknown as typeof window.matchMedia;
  const host = Object.assign(window, {
    ReactNativeWebView: { postMessage: (raw: string) => messages.push(parseViewerMessage(raw)!) },
    __hostMessage: async (_raw: string) => {},
  });
  const page = markdownViewerHtml();
  document.body.innerHTML = page.slice(page.indexOf("<body"), page.indexOf("<script>"));
  new Function(page.slice(page.indexOf("<script>") + 8, page.lastIndexOf("</script>")))();
  send = async (message) => {
    await host.__hostMessage(JSON.stringify(message));
    expect(of("error")).toEqual([]);
  };
  await send({ type: "open-markdown", title: "Growth", html: renderMarkdownArticle(parseMarkdown(source, "growth.md")) });
});

describe("help inside the page", () => {
  it("ships the bundle its source builds", () => {
    execFileSync(process.execPath, [join(__dirname, "../../scripts/build-viewer.mjs"), "--check"], { stdio: "pipe" });
  });

  it("reports a selection with the text around it and its sentence, across formatting", async () => {
    await send({ type: "select-quote", quote: "doubles looks calm" });
    expect(of("selection")).toMatchObject([{
      quote: "doubles looks calm", sentence: "A quantity that doubles looks calm at first.", rects: [], section: "Growth",
    }]);
    const { before, after, cfi } = of("selection")[0]!;
    expect(before.endsWith("A quantity that ")).toBe(true);
    expect(after.startsWith(" at first. Nobody sees")).toBe(true);
    expect(cfi).toMatch(/^mdloc\(/);
  });

  it.each(["forward", "reverse", "interleaved"])("leaves gaps between selected words clear in %s order", async (order) => {
    const quote = "near the נחל קטן";
    const text = "# Field notes\n\nseen near the נחל קטן היום";
    await send({ type: "open-markdown", title: "Field notes", html: renderMarkdownArticle(parseMarkdown(text, "field.md")) });
    // The last word in the paragraph is outside the quote but is physically
    // between the Latin and Hebrew runs. The Latin fragments touch.
    const runs = [[26, 72], [72, 118], [158, 201]] as const;
    const boxes = runs.map(([left, right]) => ({ left, right, width: right - left, top: 110, bottom: 130, height: 20 }));
    if (order === "reverse") boxes.reverse();
    if (order === "interleaved") boxes.push(...boxes.splice(1, 1));
    const rects = jest.spyOn(Range.prototype, "getClientRects").mockReturnValue(boxes as unknown as DOMRectList);
    try {
      await send({ type: "select-quote", quote });
      expect(of("selection").at(-1)?.quote).toBe(quote);
      const origin = document.querySelector("reader-help")!.getBoundingClientRect();
      const shaded = Array.from(card().querySelectorAll<HTMLElement>(".box.sel"), (element) => {
        const left = origin.left + parseFloat(element.style.left);
        return [left, left + parseFloat(element.style.width)];
      });
      expect(shaded.sort((a, b) => a[0]! - b[0]!)).toEqual([[25, 119], [157, 202]]);
    } finally {
      rects.mockRestore();
    }
  });

  it("keeps the cursor in the words being written when a button is pressed", async () => {
    await send({ type: "select-quote", quote: "calm" });
    await show(of("selection")[0]!.id, [{ kind: "write", question: "", words: "" }, actions]);
    const press = (target: Element) => target.dispatchEvent(new MouseEvent("mousedown", { bubbles: true, cancelable: true }));
    const [field, button] = [card().querySelector("textarea")!, card().querySelector(".card button")!];
    expect(card().activeElement).toBe(field);
    expect([press(button), press(field)]).toEqual([false, true]);
    field.blur();
    expect(press(button)).toBe(true);
  });

  it.each([230, 510])("keeps a %i px offer clear of both columns of a selection", async (width) => {
    resize(812);
    await send({ type: "select-quote", quote: "calm" });
    const spans = [
      { left: 90, right: 350, top: 32, bottom: 62 },
      { left: 90, right: 350, top: 65, bottom: 95 },
      { left: 460, right: 705, top: 32, bottom: 62 },
    ];
    const rects = jest.spyOn(Range.prototype, "getClientRects").mockReturnValue(
      spans.map((line) => ({ ...line, width: line.right - line.left, height: 30 })) as unknown as DOMRectList,
    );
    const height = jest.spyOn(HTMLElement.prototype, "offsetHeight", "get").mockReturnValue(58);
    const size = jest.spyOn(HTMLElement.prototype, "offsetWidth", "get").mockReturnValue(width);
    try {
      await show(of("selection")[0]!.id, [actions], true);
      const bubble = card().querySelector<HTMLElement>(".bub")!;
      const origin = document.querySelector("reader-help")!.getBoundingClientRect();
      const left = parseFloat(bubble.style.left) + origin.left;
      const top = parseFloat(bubble.style.top) + origin.top;
      expect(left).toBeGreaterThanOrEqual(8);
      expect(left + width).toBeLessThanOrEqual(804);
      for (const line of spans) {
        expect(top >= line.bottom || top + 58 <= line.top || left >= line.right || left + width <= line.left).toBe(true);
      }
    } finally {
      size.mockRestore();
      height.mockRestore();
      rects.mockRestore();
    }
  });

  it("keeps More open and focused when an earlier note arrives for the selection", async () => {
    const offer: HelpBlock = {
      kind: "actions", primary: { act: "start", label: "What it means here" },
      quiet: [{ act: "write", label: "Note" }],
      menu: { colors: [], rows: [{ act: "write", label: "Write a note" }] },
    };
    await send({ type: "select-quote", quote: "calm" });
    const { id } = of("selection")[0]!;
    await show(id, [offer], true);
    const more = card().querySelector<HTMLButtonElement>(".more")!;
    more.click();
    const item = card().querySelector<HTMLButtonElement>('[role="menuitem"]')!;
    item.focus();
    await show(id, [{ kind: "mine", id: "n1", reason: "Growth", text: "An earlier thought" }, offer], true);
    expect(card().activeElement).toBe(item);
    expect(more.getAttribute("aria-expanded")).toBe("true");
    more.click();
    expect(card().querySelector(".menu")).toBeNull();
    expect(card().querySelector(".mine")?.textContent).toContain("An earlier thought");
    card().querySelector<HTMLButtonElement>('.bub [data-act="write"]')!.click();
    expect(of("help-action")).toEqual([{ type: "help-action", id, act: "write" }]);
  });

  it("opens under the line, reports what is pressed, and leaves the text as it was", async () => {
    const [text, html] = [article().textContent, article().innerHTML];
    await send({ type: "select-quote", quote: "calm" });
    const { id } = of("selection")[0]!;
    await show(id, [actions], true);
    expect(article().innerHTML).toBe(html);
    await show(id, [gloss, actions]);
    expect(article().querySelector("reader-gap")).toBeTruthy();
    expect(article().textContent).toBe(text);
    // What help says is text, never markup.
    expect(card().textContent).toContain("Not <b>excited</b>.");
    card().querySelector<HTMLButtonElement>("[data-act=ask]")!.click();
    expect(of("help-action")).toEqual([{ type: "help-action", id, act: "ask" }]);
    await send({ type: "help", view: null });
    expect(article().innerHTML.replace(' style=""', "")).toBe(html);
    expect(card().textContent).not.toContain("excited");
  });

  it("goes beside the text in a wide window, and back into it in a narrow one", async () => {
    const html = article().innerHTML;
    const wrap = document.getElementById("article-wrap")!;
    const opened = () => [card().querySelectorAll(".card.beside").length, card().querySelectorAll("[class=wire]").length, article().querySelectorAll("reader-gap").length];
    resize(1180);
    await send({ type: "select-quote", quote: "calm" });
    const { id } = of("selection")[0]!;
    await show(id, [actions], true);
    expect(wrap.style.left).toBe(""); // Selecting never moves the page.
    await show(id, [gloss, actions]);
    expect(opened()).toEqual([1, 1, 0]);
    expect(article().innerHTML).toBe(html);
    resize(820);
    expect(opened()).toEqual([0, 0, 1]);
    expect(card().querySelectorAll(".gloss")).toHaveLength(1);
    resize(1180);
    expect(opened()).toEqual([1, 1, 0]);
    await send({ type: "help", view: null });
    expect(opened()).toEqual([0, 0, 0]);
    expect(wrap.style.left).toBe("");
  });

  it("ignores an answer for a passage the reader has left", async () => {
    await send({ type: "select-quote", quote: "calm" });
    await send({ type: "select-quote", quote: "early" });
    const [first, second] = of("selection");
    expect(first!.id).not.toBe(second!.id);
    await show(first!.id, [gloss, actions]);
    expect(card().textContent).not.toContain("excited");
    await show(second!.id, [gloss, actions]);
    expect(card().textContent).toContain("excited");
  });

  it("sends what the reader types, and opens again on a saved line", async () => {
    await send({ type: "restore", highlights: [{ id: "n1", color: 1, hex: "#F2C94C", opacity: 0.35, quote: "Nobody sees", prefix: "at first. ", suffix: " the difference", rects: [], look: "note" }] });
    expect(document.querySelectorAll("#marks [data-id=n1]").length).toBeGreaterThan(0);
    await send({ type: "help", saved: "n1", view: { id: "n1-1", offer: false, size: "sentence", voice: "you", blocks: [{ kind: "write", question: "Why?", words: "" }, actions] } });
    const field = card().querySelector<HTMLTextAreaElement>(".write textarea")!;
    field.value = "It is slow at first.";
    field.dispatchEvent(new Event("input", { bubbles: true }));
    expect(of("help-draft").at(-1)).toEqual({ type: "help-draft", id: "n1-1", question: "Why?", words: "It is slow at first." });
  });
});
