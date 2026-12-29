/** @jest-environment jsdom */
import { expect, jest, test } from "@jest/globals";
import { parseMarkdown, renderMarkdownArticle } from "../markdown";
import { parseViewerMessage, type HostToViewer } from "./bridge";
import { stubLayout } from "./domStubs";
import { markdownViewerHtml } from "./viewerHtml";

test("local returns keep the scroll position within a section and named jumps still go to its heading", async () => {
  stubLayout();
  const messages: ReturnType<typeof parseViewerMessage>[] = [];
  const page = markdownViewerHtml();
  document.body.innerHTML = page.slice(page.indexOf("<body"), page.indexOf("<script>"));
  const host = Object.assign(window, {
    ReactNativeWebView: { postMessage: (raw: string) => messages.push(parseViewerMessage(raw)) },
    __hostMessage: async (_raw: string) => {},
  });
  const send = async (message: HostToViewer) => {
    await host.__hostMessage(JSON.stringify(message));
    expect(messages.filter((m) => m?.type === "error")).toEqual([]);
  };
  const scrollTo = jest.fn((_x: number, y: number) => { Object.assign(window, { scrollY: y }); });
  Object.assign(window, { scrollTo });
  Object.defineProperty(document.documentElement, "scrollHeight", { value: window.innerHeight + 4000 });
  new Function(page.slice(page.indexOf("<script>") + 8, page.lastIndexOf("</script>")))();
  const model = parseMarkdown("# One\n\nFirst.\n\n# Two\n\nSecond.", "Book.md");
  await send({ type: "open-markdown", title: "Book", html: renderMarkdownArticle(model) });
  const sections = Array.from(document.querySelectorAll<HTMLElement>("section[data-section-index]"));
  expect(sections).toHaveLength(2);
  sections.forEach((section, index) => {
    const y = index * 2000 + 60;
    section.getBoundingClientRect = () => ({ top: y - window.scrollY }) as DOMRect;
    section.scrollIntoView = () => scrollTo(0, y);
  });
  const first = "mdloc(s=0,a=one)";
  const second = "mdloc(s=1,a=two)";
  await send({ type: "goto", anchor: second, progression: 0.85, restoreScroll: true });
  expect(window.scrollY).toBe(3400);
  expect(messages.at(-1)).toMatchObject({ type: "location", anchor: second, progression: 0.85 });
  await send({ type: "goto", anchor: first, progression: 0, restoreScroll: true });
  expect(window.scrollY).toBe(0);
  await send({ type: "goto", anchor: second, progression: 0.85 });
  expect(window.scrollY).toBe(2060);
  // Reflow put the old fraction in another chapter. Keep the heading instead.
  await send({ type: "goto", anchor: first, progression: 0.85, restoreScroll: true });
  expect(window.scrollY).toBe(60);
  await send({ type: "goto", anchor: second, restoreScroll: true });
  expect(window.scrollY).toBe(2060);
});
