import { ORIGINAL_ARTICLE_DARK_BACKGROUND, readingThemes } from "../shared/readingThemes";

/**
 * Offline stylesheet for rendered Markdown on mobile, ported from
 * `Packages/ReaderCore/Sources/ReaderCore/MarkdownStyles.swift`.
 */
export const MARKDOWN_STYLESHEET = `
:root, body[data-theme="original"] {
  --bg: ${readingThemes.original.background};
  --fg: ${readingThemes.original.ink};
  --fg-muted: #636366;
  --border: rgba(0, 0, 0, 0.10);
  --surface: #f5f5f7;
  --surface-elev: #efeff2;
  --accent: ${readingThemes.original.link};
  --code-bg: #f4f5f7;
  --code-fg: #1f2328;
  --md-font: "Iowan Old Style", Palatino, Georgia, serif;
  --md-scale: 1;
  --md-lh: 1.54;
  --md-margin: 28px;
  --md-align: left;
  --tok-kw: #9a348e;
  --tok-str: #116329;
  --tok-num: #0550ae;
  --tok-com: #6e7781;
  --tok-fn: #6639ba;
  --tok-type: #953800;
  --tok-op: #cf222e;
  --tok-prop: #0550ae;
}

body[data-theme="paper"] {
  --bg: ${readingThemes.paper.background};
  --fg: #2b2118;
  --fg-muted: #6b5b4b;
  --border: rgba(43, 33, 24, 0.14);
  --surface: #efe6d5;
  --surface-elev: #e7dcc6;
  --accent: #8b4513;
  --code-bg: #efe6d5;
  --code-fg: #2b2118;
}

body[data-theme="quiet"], body[data-theme="night"] {
  --bg: ${readingThemes.quiet.background};
  --fg: #d5dae0;
  --fg-muted: #8e97a4;
  --border: rgba(255, 255, 255, 0.12);
  --surface: #282d35;
  --surface-elev: #323842;
  --accent: #60a5fa;
  --code-bg: #282d35;
  --code-fg: #e6edf3;
  --tok-kw: #ff7b72;
  --tok-str: #a5d6ff;
  --tok-num: #79c0ff;
  --tok-com: #8b949e;
  --tok-fn: #d2a8ff;
  --tok-type: #ffa657;
  --tok-op: #ff7b72;
  --tok-prop: #79c0ff;
}

body[data-theme="night"] {
  --bg: ${readingThemes.night.background};
  --fg: #e6e6ea;
  --fg-muted: #9898a2;
  --surface: #1e1e24;
  --surface-elev: #282830;
  --code-bg: #1e1e24;
}

@media (prefers-color-scheme: dark) {
  body[data-theme="original"] {
    --bg: ${ORIGINAL_ARTICLE_DARK_BACKGROUND};
    --fg: #f2f2f7;
    --fg-muted: #98989d;
    --border: rgba(255, 255, 255, 0.12);
    --surface: #28282b;
    --surface-elev: #323236;
    --accent: #93d4c6;
    --code-bg: #252528;
    --code-fg: #e6edf3;
    --tok-kw: #ff7b72;
    --tok-str: #a5d6ff;
    --tok-num: #79c0ff;
    --tok-com: #8b949e;
    --tok-fn: #d2a8ff;
    --tok-type: #ffa657;
    --tok-op: #ff7b72;
    --tok-prop: #79c0ff;
  }
}

/* Leave the native reading surface visible until the saved theme arrives.
   With a transparent root, the body background fills even a short article. */
body[data-theme] { background: var(--bg); }

html, body {
  margin: 0;
  color: var(--fg);
  font-family: var(--md-font);
  font-size: calc(19px * var(--md-scale));
  line-height: var(--md-lh);
  -webkit-font-smoothing: antialiased;
  -webkit-user-select: none;
  user-select: none;
  -webkit-touch-callout: none;
  overflow-x: hidden;
}

#article-wrap {
  position: relative;
  max-width: 720px;
  margin: 0 auto;
  padding: 18px var(--md-margin) 120px;
  text-align: var(--md-align);
}

mark.reader-find { background: rgba(242, 201, 76, 0.55); color: inherit; border-radius: 2px; }
mark.reader-find.active { background: rgba(29, 99, 216, 0.38); outline: 2px solid #1D63D8; }

#marks {
  position: absolute;
  inset: 0;
  z-index: 1;
  pointer-events: none;
}

.mark {
  position: absolute;
  border-radius: 2px;
}

.note-cue {
  position: absolute;
  top: 50%;
  transform: translateY(-50%);
  width: 16px;
  height: 16px;
  mask: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24'%3E%3Cpath d='M4 16L17 3l4 4L8 20l-5 1ZM14 6l4 4M13 21h8' fill='none' stroke='black' stroke-width='1.7' stroke-linejoin='round'/%3E%3C/svg%3E") center / contain no-repeat;
}

#reader-md-article {
  position: relative;
  z-index: 2;
  overflow-wrap: break-word;
}

h1, h2, h3, h4, h5, h6 {
  line-height: 1.25;
  font-weight: 650;
  margin: 1.35em 0 0.55em;
  letter-spacing: -0.015em;
}
h1 {
  font-size: 1.82em;
  font-weight: 400;
  font-family: Baskerville, var(--md-font);
  margin: 0.18em 0 0.58em;
  letter-spacing: -0.036em;
  line-height: 1.12;
  text-align: center;
}
section[data-section-index] > p:has(> img:only-child) { text-align: center; }
section[data-section-index] > p:has(> img:only-child) > img { display: block; margin: auto; }
section[data-section-index]:first-child > p:first-child:has(> img:only-child) { margin-top: 0; }
.chapter-label {
  font: 600 11px/1.4 -apple-system, Roboto, sans-serif;
  color: var(--chapter-ink);
  text-transform: uppercase;
  letter-spacing: 2.2px;
  text-align: center;
  margin: 12px 0 5px;
}
.chapter-label em { font-style: normal; }
.chapter-opening > h1 + p::first-letter {
  float: left;
  font-family: Baskerville, Georgia, serif;
  font-size: 3em;
  line-height: .93;
  padding-right: .08em;
  color: var(--chapter-ink);
}
body { --chapter-ink: #a33f26; }
body:is([data-theme="quiet"],[data-theme="night"]) { --chapter-ink: #f5a68d; }
@media (prefers-color-scheme: dark) {
  body[data-theme="original"] { --chapter-ink: #f5a68d; }
}
h2 { font-size: 1.38em; padding-bottom: 0.25em; border-bottom: 1px solid var(--border); }
h3 { font-size: 1.15em; }
p { margin: 0.68em 0; }
a { color: var(--accent); text-decoration: none; }
blockquote {
  margin: 1em 0;
  padding: 0.15em 0 0.15em 14px;
  border-left: 3px solid var(--border);
  color: var(--fg-muted);
}
hr { border: 0; border-top: 1px solid var(--border); margin: 1.6em 0; }
img { max-width: 100%; height: auto; border-radius: 6px; }

/* Collapsible YAML Frontmatter Card */
details.md-frontmatter {
  margin: 0 0 1.4em;
  background: var(--surface);
  border: 1px solid var(--border);
  border-radius: 10px;
  font-size: 0.86em;
}
details.md-frontmatter > summary {
  list-style: none;
  cursor: pointer;
  padding: 8px 12px;
  color: var(--fg-muted);
  font-weight: 600;
  display: flex;
  align-items: center;
  gap: 6px;
}
details.md-frontmatter > summary::-webkit-details-marker { display: none; }
details.md-frontmatter > summary::before { content: "▸"; font-size: 0.85em; transition: transform 140ms ease; }
details.md-frontmatter[open] > summary::before { transform: rotate(90deg); }
.md-fm-grid {
  display: grid;
  grid-template-columns: minmax(80px, 120px) 1fr;
  gap: 6px 10px;
  padding: 8px 12px 10px;
  border-top: 1px solid var(--border);
}
.md-fm-key { color: var(--fg-muted); font-weight: 500; overflow-wrap: anywhere; }
.md-fm-val { color: var(--fg); display: flex; flex-wrap: wrap; gap: 4px; }
.md-fm-chip { background: var(--surface-elev); border-radius: 999px; padding: 1px 8px; font-size: 0.92em; }

/* Obsidian Callouts */
.callout {
  --co: #0a84ff;
  margin: 1.1em 0;
  border-radius: 8px;
  border-left: 3px solid var(--co);
  background: color-mix(in srgb, var(--co) 9%, var(--bg));
  padding: 10px 14px;
}
.callout[data-callout="tip"], .callout[data-callout="hint"] { --co: #28a745; }
.callout[data-callout="warning"], .callout[data-callout="caution"] { --co: #d97706; }
.callout[data-callout="danger"], .callout[data-callout="error"], .callout[data-callout="bug"] { --co: #dc2626; }
.callout[data-callout="example"] { --co: #7c3aed; }
.callout[data-callout="quote"] { --co: #6e7781; }
.callout[data-callout="abstract"], .callout[data-callout="summary"] { --co: #0891b2; }
.callout[data-callout="success"], .callout[data-callout="check"] { --co: #16a34a; }
.callout[data-callout="question"] { --co: #ca8a04; }
.callout-title {
  display: flex;
  align-items: center;
  gap: 7px;
  font-weight: 600;
  color: var(--co);
  font-size: 0.95em;
  list-style: none;
}
.callout-title::-webkit-details-marker { display: none; }
details.callout > summary.callout-title { cursor: pointer; }
details.callout > summary.callout-title::after {
  content: "▸";
  margin-left: auto;
  opacity: 0.7;
  transition: transform 140ms ease;
}
details.callout[open] > summary.callout-title::after { transform: rotate(90deg); }
.callout-content > :first-child { margin-top: 6px; }
.callout-content > :last-child { margin-bottom: 0; }

/* Wikilinks */
.md-wikilink {
  color: var(--accent);
  text-decoration: none;
  border-bottom: 1px dashed color-mix(in srgb, var(--accent) 55%, transparent);
}
.md-wikilink--unresolved {
  color: var(--fg-muted);
  opacity: 0.72;
  border-bottom: 1px dotted var(--fg-muted);
}

/* GFM Tables & Task Lists */
.md-table-wrap { overflow-x: auto; margin: 1.1em 0; -webkit-overflow-scrolling: touch; }
table { width: 100%; border-collapse: collapse; font-size: 0.92em; }
th, td { padding: 7px 10px; border: 1px solid var(--border); text-align: left; }
th { background: var(--surface); font-weight: 600; }
tbody tr:nth-child(even) { background: color-mix(in srgb, var(--surface) 45%, transparent); }
ul.contains-task-list { list-style: none; padding-left: 0.3em; }
li.task-list-item { display: flex; align-items: baseline; gap: 8px; margin: 0.25em 0; }
li.task-list-item input[type="checkbox"] { accent-color: var(--accent); transform: translateY(1px); }
li.task-list-item.is-checked { color: var(--fg-muted); text-decoration: line-through; }
li.task-list-item > div { flex: 1; min-width: 0; }

/* Footnotes */
a.footnote-ref { font-size: 0.78em; vertical-align: super; color: var(--accent); text-decoration: none; padding: 0 2px; }
section.footnotes { margin-top: 2em; padding-top: 1em; border-top: 1px solid var(--border); font-size: 0.86em; color: var(--fg-muted); }
section.footnotes li { margin: 0.4em 0; scroll-margin-top: 24px; }
a.footnote-backref { text-decoration: none; color: var(--accent); margin-left: 4px; }

/* Code Blocks & Syntax Tokens */
code {
  font-family: "SF Mono", ui-monospace, Menlo, Consolas, monospace;
  font-size: 0.86em;
  background: var(--code-bg);
  color: var(--code-fg);
  padding: 0.14em 0.36em;
  border-radius: 4px;
}
pre {
  position: relative;
  background: var(--code-bg);
  border: 1px solid var(--border);
  border-radius: 8px;
  padding: 13px 14px;
  overflow-x: auto;
  -webkit-overflow-scrolling: touch;
  line-height: 1.5;
  margin: 1.1em 0;
}
pre code { background: transparent; padding: 0; font-size: 0.85em; }
.md-code-lang {
  position: absolute;
  top: 6px;
  right: 10px;
  font-size: 11px;
  font-family: -apple-system, BlinkMacSystemFont, sans-serif;
  color: var(--fg-muted);
  text-transform: uppercase;
  letter-spacing: 0.04em;
}
.tok-kw { color: var(--tok-kw); font-weight: 500; }
.tok-str { color: var(--tok-str); }
.tok-num { color: var(--tok-num); }
.tok-com { color: var(--tok-com); font-style: italic; }
.tok-fn { color: var(--tok-fn); }
.tok-type { color: var(--tok-type); }
.tok-op { color: var(--tok-op); }
.tok-prop { color: var(--tok-prop); }

/* MathML */
math { font-family: "STIX Two Math", "Cambria Math", "Apple Symbols", math; color: var(--fg); }
math[display="block"] {
  display: block;
  overflow-x: auto;
  padding: 0.65em 0;
  margin: 0.9em 0;
  text-align: center;
}

/* Mermaid diagrams */
figure.md-mermaid { position: relative; margin: 1.1em 0; min-width: 0; }
figure.md-mermaid > pre.md-mermaid-source { margin: 0; }
figure.md-mermaid [hidden] { display: none !important; }
figure.md-mermaid.is-source-shown > pre.md-mermaid-source { margin-top: 0.6em; }
.md-mermaid-diagram {
  overflow-x: auto;
  overflow-y: hidden;
  -webkit-overflow-scrolling: touch;
  padding: 14px 0;
  border-radius: 8px;
}
.md-mermaid-tools {
  display: flex;
  justify-content: flex-end;
  margin-bottom: 4px;
}
.md-mermaid-toggle {
  font: 11px -apple-system, BlinkMacSystemFont, sans-serif;
  color: var(--fg-muted);
  background: var(--surface);
  border: 1px solid var(--border);
  border-radius: 5px;
  padding: 4px 9px;
  cursor: pointer;
}
.md-mermaid-toggle::before { content: "Source"; }
figure.md-mermaid.is-source-shown .md-mermaid-toggle::before { content: "Hide source"; }
.md-mermaid-error { font: 12px -apple-system, BlinkMacSystemFont, sans-serif; color: var(--fg-muted); padding: 0 2px 6px; }
.md-mermaid-error::before { content: "Diagram not rendered: " attr(data-message); }
`;
