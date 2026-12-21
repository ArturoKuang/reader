/** @jest-environment jsdom */
import { afterEach, expect, jest, test } from "@jest/globals";
import { createHash } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { parseMarkdown, renderMarkdownArticle } from "../markdown";
import { type HostToViewer, parseViewerMessage } from "./bridge";
import catalog from "../../assets/samples/catalog.json";
import { markdownViewerHtml } from "./viewerHtml";

afterEach(() => {
  jest.useRealTimers();
  jest.restoreAllMocks();
});

test("a note makes space only in its own paragraph, leaving text, marks and locators intact", async () => {
  jest.useFakeTimers();
  const messages: ReturnType<typeof parseViewerMessage>[] = [];
  const page = markdownViewerHtml();
  document.body.innerHTML = page.slice(page.indexOf("<body"), page.indexOf("<script>"));
  const host = Object.assign(window, {
    ReactNativeWebView: { postMessage: (raw: string) => messages.push(parseViewerMessage(raw)) },
    __hostMessage: async (_raw: string) => {},
  });
  const send = async (message: HostToViewer) => {
    await host.__hostMessage(JSON.stringify(message));
    jest.advanceTimersByTime(30);
    expect(messages.filter((m) => m?.type === "error")).toEqual([]);
  };
  const rect = { top: 120, bottom: 142, left: 34, right: 204, width: 170, height: 22 };
  Range.prototype.getClientRects = () => [rect] as unknown as DOMRectList;
  jest.spyOn(HTMLElement.prototype, "getBoundingClientRect").mockImplementation(function (this: HTMLElement) {
    if (this.tagName === "P") return { ...rect, bottom: 149 + (parseInt(this.style.paddingBottom, 10) || 0) } as DOMRect;
    return (this.id === "article-wrap" ? { top: 0, left: 0 } : rect) as DOMRect;
  });
  new Function(page.slice(page.indexOf("<script>") + 8, page.lastIndexOf("</script>")))();
  const source = fs.readFileSync(path.resolve(__dirname, "../../assets/samples/gravity.md"), "utf8");
  expect(catalog.markdown.fingerprint).toBe("sha256:" + createHash("sha256").update(source).digest("hex"));
  expect(catalog.markdown.size).toBe(Buffer.byteLength(source));
  const html = renderMarkdownArticle(parseMarkdown(source, "gravity.md"));
  await send({ type: "open-markdown", title: "Gravity", html });
  const article = document.querySelector("#reader-md-article")!;
  const originalText = article.textContent;
  const paragraph = article.querySelector<HTMLElement>(".chapter-opening > h1 + p")!;
  expect(article.querySelector("img")?.src).toContain("data:image/svg+xml");
  expect(paragraph.textContent).toContain("With each throw");
  const highlight = { id: "h_1", quote: "With each throw", prefix: "", suffix: "",
    color: 2, rects: [], opacity: 0.38, hex: "#6FCF97", hasNote: true };
  await send({ type: "paint", highlight });
  await send({ type: "follow-card", id: highlight.id });
  expect(messages.at(-1)).toMatchObject({ type: "card-position", id: highlight.id, anchor: { inline: true } });
  await send({ type: "card-space", id: highlight.id, height: 138, reduced: true });
  expect(paragraph.style.paddingBottom).toBe("138px");
  expect(document.querySelectorAll(".note-cue")).toHaveLength(1);
  await send({ type: "card-space", id: "stale", height: 222, reduced: false });
  expect(paragraph.style.paddingBottom).toBe("138px");
  expect(article.textContent).toBe(originalText);
  await send({ type: "follow-card", id: null });
  expect(paragraph.style.paddingBottom).toBe("");
  await send({ type: "card-space", id: highlight.id, height: 200, reduced: true });
  expect(paragraph.style.paddingBottom).toBe("");
  expect(article.textContent).toBe(originalText);
  expect(document.querySelectorAll(".mark")).toHaveLength(1);
});
