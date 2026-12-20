// Executed in the article viewer. Only the nodes constructed here enter the live document.
export const HTML_ARTICLE_SCRIPT = String.raw`
function htmlArticle(source, fallbackTitle) {
  const template = document.createElement("template");
  template.innerHTML = source;
  const root = template.content;
  const title = root.querySelector("title")?.textContent.trim() || fallbackTitle;
  root.querySelectorAll("script, style, link, base, meta, title, template, noscript, iframe, frame, embed, object, svg, math, input, button, textarea, select, [hidden], [aria-hidden=true]").forEach(node => node.remove());

  const tags = new Set(("main article header footer nav aside section div span p blockquote hr br wbr pre code kbd samp var " +
    "h1 h2 h3 h4 h5 h6 a img figure figcaption b i em strong del ins sub sup u s small abbr q cite time mark " +
    "ul ol li dl dt dd table caption thead tbody tfoot tr td th details summary ruby rt rp bdi bdo").split(" "));
  const blocks = new Set("div p blockquote br pre h1 h2 h3 h4 h5 h6 li dt dd tr td th figcaption".split(" "));
  function copy(node, parent) {
    if (node.nodeType === Node.TEXT_NODE) {
      parent.append(node.data);
      return;
    }
    if (node.nodeType !== Node.ELEMENT_NODE) return;
    const name = tags.has(node.localName) ? node.localName : "span";
    const el = document.createElement(name);
    const id = node.getAttribute("id") || (name === "a" && node.getAttribute("name"));
    if (id) el.id = "html-fragment-" + id;
    if (name === "a") {
      const href = node.getAttribute("href") || "";
      if (href.startsWith("#")) el.setAttribute("href", "#html-fragment-" + href.slice(1));
    }
    if (name === "img") {
      const src = node.getAttribute("src") || "";
      el.alt = node.getAttribute("alt") || "";
      if (/^data:image\/(?:png|gif|jpe?g|webp|avif);base64,/i.test(src)) el.src = src;
      else {
        const fallback = document.createElement("span");
        fallback.textContent = el.alt;
        if (el.id) fallback.id = el.id;
        parent.append(fallback);
        return;
      }
    }
    if (name === "td" || name === "th") {
      el.colSpan = node.colSpan;
      el.rowSpan = node.rowSpan;
    }
    for (const child of node.childNodes) copy(child, el);
    parent.append(el);
    if (blocks.has(name)) parent.append("\n");
  }
  const body = document.createDocumentFragment();
  for (const node of root.childNodes) copy(node, body);
  const headings = [...body.querySelectorAll("h1,h2,h3,h4,h5,h6")].filter(h =>
    h.textContent.trim() && !h.closest("nav, table, details"));
  const result = document.createDocumentFragment();
  const items = [];
  function add(content, heading) {
    const section = document.createElement("section");
    const index = result.childElementCount;
    const id = "reader-html-" + index;
    section.id = id;
    section.dataset.sectionIndex = index;
    section.dataset.anchor = id;
    section.dataset.sectionTitle = heading ? heading.textContent.trim() : title;
    if (heading) items.push({ id, anchorId: id, level: Number(heading.localName[1]), label: section.dataset.sectionTitle });
    section.append(content);
    result.append(section);
  }
  function before(heading) {
    const range = document.createRange();
    range.setStart(body, 0);
    range.setEndBefore(heading);
    return range.extractContents();
  }
  if (headings.length) {
    const intro = before(headings[0]);
    if (intro.textContent.trim() || intro.querySelector("img, hr")) add(intro, null);
    headings.forEach((heading, i) => add(headings[i + 1] ? before(headings[i + 1]) : body, heading));
  } else {
    add(body, null);
  }
  emit({ type: "toc", items });
  return { article: result, title };
}
`;
