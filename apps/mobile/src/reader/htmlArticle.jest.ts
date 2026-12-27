/** @jest-environment jsdom */
import { describe, expect, it } from "@jest/globals";
import { parseViewerMessage } from "./bridge";
import { stubLayout } from "./domStubs";
import { markdownViewerHtml } from "./viewerHtml";

function openHtml(source: string) {
  const messages: ReturnType<typeof parseViewerMessage>[] = [];
  stubLayout();
  const page = markdownViewerHtml();
  document.body.innerHTML = page.slice(page.indexOf("<body"), page.indexOf("<script>"));
  const script = page.slice(page.indexOf("<script>") + 8, page.lastIndexOf("</script>"));
  const host = Object.assign(window, {
    ReactNativeWebView: { postMessage: (raw: string) => messages.push(parseViewerMessage(raw)) },
    __hostMessage: async (_raw: string) => {},
  });
  // Exercise the bundled viewer and its real bridge. The source is passed as data.
  new Function(script)();
  void host.__hostMessage(JSON.stringify({ type: "open-html", source, title: "Article" }));
  expect(messages.some((msg) => msg?.type === "error")).toBe(false);
  return messages;
}

describe("static HTML in the article viewer", () => {
  it("builds navigable sections for nested headings and keeps only safe reading content", () => {
    const messages = openHtml([
      '<title>Sea &amp; Sky</title><style>p { display:none }</style><script>bad()</script>',
      '<main>Intro<section><h1 id="Dawn">Early <em>light</em></h1>',
      '<p onclick="bad()">Café <b>notes</b></p><a href="#Dawn">Top</a>',
      '<iframe src="https://example.org"></iframe><a href="https://example.org">Outside</a>',
      '<h2>Sea</h2><p hidden>secret</p><img src="https://example.org" onerror="bad()">',
      '<table><tr><td>One</td></tr></table></section></main>',
    ].join(""));
    expect(document.title).toBe("Sea & Sky");
    expect(messages).toContainEqual({ type: "toc", items: [
      { id: "reader-html-1", anchorId: "reader-html-1", label: "Early light", level: 1 },
      { id: "reader-html-2", anchorId: "reader-html-2", label: "Sea", level: 2 },
    ] });
    expect(messages.find((msg) => msg?.type === "corpus")).toMatchObject({ slices: [
      { markdownSection: 0, text: "Intro" },
      { markdownSection: 1, text: expect.stringContaining("Café notes") },
      { markdownSection: 2, anchorID: "reader-html-2", text: expect.stringContaining("One") },
    ] });
    const article = document.querySelector("article")!;
    expect(article.querySelector("script,style,iframe,[src],[onclick],[onerror],a[href^=http]")).toBeNull();
    expect(article.textContent).not.toContain("secret");
    expect(article.querySelector("a")?.getAttribute("href")).toBe("#html-fragment-Dawn");
    expect(article.querySelector("#html-fragment-Dawn em")?.textContent).toBe("light");
    expect(article.querySelector("td")?.textContent).toBe("One");
  });

  it("handles fragments without a title or headings", () => {
    const messages = openHtml("<p>Snow &amp; ice ❄️");
    expect(document.title).toBe("Article");
    expect(messages.find((msg) => msg?.type === "corpus")).toMatchObject({
      slices: [{ markdownSection: 0, anchorID: "reader-html-0", text: "Snow & ice ❄️\n" }],
    });
  });
});
