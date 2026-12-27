/** @jest-environment jsdom */
import { afterEach, expect, jest, test } from "@jest/globals";
import { parseMarkdown, renderMarkdownArticle } from "../markdown";
import { buildTtsPlan } from "../shared/ttsPlanner";
import { parseViewerMessage, type HostToViewer } from "./bridge";
import { stubLayout } from "./domStubs";
import { markdownViewerHtml } from "./viewerHtml";

afterEach(() => {
  jest.useRealTimers();
  jest.restoreAllMocks();
});

test("Markdown Listen and Pace follow the selected section across formatting, Find and hidden text", async () => {
  jest.useFakeTimers();
  const messages: ReturnType<typeof parseViewerMessage>[] = [];
  const painted: string[] = [];
  stubLayout();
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
  const rect = { top: 100, bottom: 120, left: 10, width: 50, height: 20 };
  window.scrollBy = jest.fn();
  Range.prototype.getClientRects = function () {
    painted.push(this.toString());
    const lines = this.toString() === "Green bird." ? [rect, { ...rect, bottom: window.innerHeight }] : [rect];
    return lines as unknown as DOMRectList;
  };
  HTMLElement.prototype.scrollIntoView = jest.fn();
  jest.spyOn(HTMLElement.prototype, "getBoundingClientRect").mockReturnValue(rect as DOMRect);
  new Function(page.slice(page.indexOf("<script>") + 8, page.lastIndexOf("</script>")))();
  const model = parseMarkdown([
    "---", "title: Hidden", "---", "# Earlier", "Skip me.", "## Later",
    "First[^1]. **Green** bird.", "## End", "Goodbye.", "", "[^1]: Hidden.",
  ].join("\n"), "notes.md");
  await send({ type: "open-markdown", title: "Notes", html: renderMarkdownArticle(model) });
  const corpus = messages.find((m) => m?.type === "corpus");
  if (corpus?.type !== "corpus") throw new Error("Missing corpus");
  const chunks = buildTtsPlan(corpus.slices);
  expect(chunks.map((c) => c.text)).toEqual(["Earlier", "Skip me.", "Later", "First.", "Green bird.", "End", "Goodbye."]);
  // Once the page rests, the library learns where the reader is.
  jest.advanceTimersByTime(250);
  expect(messages.at(-1)).toEqual({ type: "place", markdownSection: 0, offset: 0 });
  await send({ type: "goto", anchorId: "later" });
  await send({ type: "tts-position" });
  expect(messages.at(-1)).toEqual({ type: "tts-position", markdownSection: 1, offset: 0 });
  jest.advanceTimersByTime(250);
  const { markdownSection, start, end } = chunks[4];
  await send({ type: "tts-follow", markdownSection, start, end });
  expect(painted.at(-1)).toBe("Green bird.");
  expect(window.scrollBy).toHaveBeenCalledTimes(1);
  await send({ type: "tts-stop" });

  const config = { wpm: 320, spotlight: true, rampEnabled: false, rampTargetWpm: 450 };
  await send({ type: "pacer-start", ...config });
  expect(messages.at(-1)).toMatchObject({ playing: true, sentenceIndex: 2, sentenceCount: 7 });
  expect(document.getElementById("reader-pacer-spotlight")).toBeTruthy();
  await send({ type: "pacer-pause" });
  await send({ type: "pacer-step", delta: 1 });
  await send({ type: "pacer-step", delta: 1 });
  expect(painted.slice(-2)).toEqual(["Green bird.", "Green"]);
  await send({ type: "find", query: "bird" });
  await send({ type: "find-clear" });
  await send({ type: "pacer-config", ...config, spotlight: false, wpm: 400 });
  expect(document.getElementById("reader-pacer-spotlight")).toBeNull();
  await send({ type: "pacer-resume" });
  jest.advanceTimersToNextTimer();
  expect(painted.at(-1)).toBe("bird.");
  jest.advanceTimersToNextTimer();
  expect(painted.at(-1)).toBe("End");
  await send({ type: "pacer-stop" });
  expect(messages.at(-1)).toMatchObject({ active: false, playing: false });
  expect(jest.getTimerCount()).toBe(0);
  expect(document.getElementById("article-wrap")?.childElementCount).toBe(2);
});
