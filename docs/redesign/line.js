"use strict";
const $ = (s, r = document) => r.querySelector(s);
const EASE = "cubic-bezier(.2,.8,.2,1)", MS = 340;
const still = matchMedia("(prefers-reduced-motion:reduce)").matches;
const narrow = matchMedia("(max-width:760px)");
const FORMAT = { darwin: "pdf", malthus: "epub", growth: "md" };
const COLORS = ["#F2C94C", "#6FCF97", "#56CCF2", "#F28FB1", "#BB6BD9", "#F2994A"];
const ACTION = { word: "What it means here", sentence: "Say it plainly", argument: "Show the steps" };
const LOOKING = { word: "Looking at how it’s used", sentence: "Taking the sentence apart", argument: "Following the argument" };
const ICON = {
  x: '<svg width="12" height="12" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"><path d="M2 2l8 8M10 2l-8 8"/></svg>',
  dots: '<svg width="16" height="16" viewBox="0 0 16 16" fill="currentColor"><circle cx="3" cy="8" r="1.4"/><circle cx="8" cy="8" r="1.4"/><circle cx="13" cy="8" r="1.4"/></svg>',
  down: '<svg width="9" height="9" viewBox="0 0 10 10" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"><path d="M2 3.5L5 6.5 8 3.5"/></svg>',
  battery: '<svg width="25" height="12" viewBox="0 0 25 12" fill="none"><rect x=".5" y=".5" width="21" height="11" rx="3" stroke="currentColor" opacity=".4"/><rect x="2" y="2" width="15" height="8" rx="1.6" fill="currentColor"/><path d="M23 4v4" stroke="currentColor" stroke-width="1.4" opacity=".5"/></svg>',
};
const RIBBON = '<svg class="ribbon" viewBox="0 0 26 36" aria-hidden="true"><path class="cloth" d="M3 0h20v34l-10-7-10 7z"/><g class="eyes"><circle cx="9" cy="12" r="3.6"/><circle cx="17" cy="12" r="3.6"/></g><g class="pupils"><circle cx="9" cy="12.4" r="1.6"/><circle cx="17" cy="12.4" r="1.6"/></g></svg>';
function h(tag, props, ...kids) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(props || {})) {
    if (k.startsWith("aria-") && typeof v === "boolean") { e.setAttribute(k, String(v)); continue; }
    if (v == null || v === false) continue;
    if (k === "class") e.className = v; else if (k === "html") e.innerHTML = v;
    else if (k.startsWith("on")) e.addEventListener(k.slice(2), v); else e.setAttribute(k, v === true ? "" : v);
  }
  e.append(...kids.flat().filter((x) => x != null && x !== false)); return e;
}

/* ---------- Text as tokens ---------- */
const split = (t) => t.match(/[^\s—]+—?/g) || [];
for (const b of Object.values(BOOKS)) {
  b.tok = []; b.para = []; b.sent = [];
  b.paras.forEach((para, p) => {
    b.sent[p] = []; const first = b.tok.length;
    para.s.forEach((s, si) => { const a = b.tok.length; split(s.t).forEach((piece, k) => b.tok.push({ p, s: si, text: piece, join: piece.endsWith("—"), b: k < (s.bold || 0) })); b.sent[p][si] = { a, b: b.tok.length - 1 }; });
    b.para[p] = { a: first, b: b.tok.length - 1 };
  });
}
const clean = (t) => t.toLowerCase().replace(/^[^\p{L}]+|[^\p{L}]+$/gu, "");
const bare = (t) => t.replace(/^[^\p{L}\d]+|[^\p{L}\d]+$/gu, "");
const cutText = (t, n) => (t.length > n ? t.slice(0, n).replace(/\s+\S*$/, "") + "…" : t);
const textOf = (book, a, b) => BOOKS[book].tok.slice(a, b + 1).map((t) => t.text + (t.join ? "" : " ")).join("").trim();

/* ---------- State ---------- */
const KEY = "reader-redesign-2";
const seed = () => SEED_NOTES.map((n) => { const r = BOOKS[n.book].sent[n.p][n.s]; return { ...n, a: r.a, b: r.b, links: [] }; });
let S = { device: "mac", theme: matchMedia("(prefers-color-scheme:dark)").matches ? "dark" : "light", book: "darwin", notes: seed(), hl: [] };
try { S = { ...S, ...JSON.parse(localStorage.getItem(KEY) || "{}") }; } catch {}
const hash = location.hash.slice(1).split("-"), byFormat = Object.fromEntries(Object.entries(FORMAT).map(([k, v]) => [v, k]));
if (byFormat[hash[0]]) S.book = byFormat[hash[0]];
if (["mac", "phone"].includes(hash[1])) S.device = hash[1];
if (["light", "dark"].includes(hash[2])) S.theme = hash[2];
const save = () => { try { localStorage.setItem(KEY, JSON.stringify(S)); } catch {} };
let H = null, V = {}, timer = 0, run = 0, ready = Promise.resolve();
const B = () => BOOKS[S.book], T = () => B().tok, noteById = (id) => S.notes.find((n) => n.id === id), phone = () => S.device === "phone", pdf = () => FORMAT[S.book] === "pdf";

/* ---------- Your notes come first ---------- */
const termsIn = (text) => new Set(text.split(/[\s—]+/).map((w) => TERMS[clean(w)]).filter(Boolean));
function related(x) {
  const want = termsIn(textOf(S.book, x.a, x.b)), here = S.notes.filter((n) => n.book === S.book && n !== x.note && n.a <= x.b && n.b >= x.a);
  const linked = new Set([...here, x.note].filter(Boolean).flatMap((n) => n.links));
  return S.notes.filter((n) => n !== x.note).map((n) => {
    const shared = [...termsIn([textOf(n.book, n.a, n.b), n.q, n.body].join(" "))].filter((t) => want.has(t)), isHere = here.includes(n);
    return { n, why: isHere ? "You wrote this here" : linked.has(n.id) ? "You connected these" : shared.length ? `Also about “${shared[0]}”` : "", score: (isHere ? 20 : 0) + (linked.has(n.id) ? 10 : 0) + shared.length };
  }).filter((r) => r.score).sort((a, b) => b.score - a.score).slice(0, 3);
}
const saying = (n) => (n.size === "word" ? `${bare(textOf(n.book, n.a, n.b))}: ${n.gloss || n.body}` : n.body);
const whereIs = (n) => (n.book === S.book ? "This book" : BOOKS[n.book].short);

/* ---------- Mounting ---------- */
function mount(dir) { ready = build(dir); return ready; }
async function build(dir) {
  const id = ++run; clearTimeout(timer); H = null; V.watch?.disconnect();
  document.documentElement.dataset.theme = S.theme; if (narrow.matches) S.device = "phone";
  document.querySelectorAll("[data-book]").forEach((b) => b.setAttribute("aria-pressed", b.dataset.book === S.book));
  document.querySelectorAll("[data-device]").forEach((b) => b.setAttribute("aria-pressed", b.dataset.device === S.device));
  $("#theme").textContent = S.theme === "dark" ? "Light" : "Dark";
  const f = FORMAT[S.book], leafed = f === "epub" && phone(), book = B();
  $("#blurb").textContent = { pdf: "A real PDF, cut after the sentence so the lower part can slide down.", epub: leafed ? "Swipe to turn pages. While help is open, the page can scroll." : "The text parts right after the sentence.", md: "Lists and lines of code open the same way." }[f] + (phone() ? " Hold a word to select." : " Double-click a word or drag across text.") + " Replies are scripted.";
  const page = h("article", { class: "page" }), scroll = h("div", { class: "scroll" });
  const title = h("button", { class: "title", "aria-haspopup": "menu", onclick: (e) => bookMenu(e.currentTarget) }, book.title, h("span", { html: ICON.down }));
  const win = h("section", { class: `win ${S.device} d-line ${f}${leafed ? " leafed" : ""}`, "aria-label": `${book.title}, ${S.device}` },
    h("div", { class: "bar" }, !phone() && h("span", { class: "lights", html: "<i></i><i></i><i></i>" }), title, h("button", { class: "ctl", onclick: openNotes }, "Notes")), h("div", { class: "body" }, scroll));
  if (phone()) win.append(h("div", { class: "status" }, h("span", {}, "9:41"), h("span", { html: ICON.battery })));
  V = { win, scroll, page, leafed, strips: new Map() };
  if (leafed) { V.leaf = h("div", { class: "leaf" }, page); V.leafNo = h("div", { class: "leafno", role: "status" }); win.append(V.leafNo); scroll.append(V.leaf); } else scroll.append(page);
  $("#stage").replaceChildren(win); save();
  if (f === "pdf") { page.append(h("p", { class: "hold" }, "Opening the PDF")); try { await pdfPages(id); } catch (e) { if (id === run) page.replaceChildren(h("p", { class: "hold" }, "The PDF didn’t open. This page needs its preview server running.")); throw e; } if (id !== run) return; }
  else textPage(page, book);
  if (leafed) leaves();
  if (dir && !still) win.animate([{ opacity: .3 }, { opacity: 1 }], { duration: 220 });
  phone() ? phoneInput() : pdf() ? pdfMouse() : macInput();
  marks();
}
function textPage(page, book) {
  page.append(h("p", { class: "eyebrow" }, book.chapter), h("h1", {}, book.heading));
  book.paras.forEach((para, p) => {
    if (para.before) page.append(h("h2", {}, para.before));
    const el = h("div", { class: "para " + (para.type || "") });
    para.s.forEach((sen, s) => {
      const span = h("span", { class: "s", style: sen.in ? `padding-left:${sen.in}ch` : null });
      for (let i = book.sent[p][s].a; i <= book.sent[p][s].b; i++) {
        const t = book.tok[i]; t.el = h("span", { class: "w" + (t.b ? " b" : ""), "data-i": i }, t.text); t.sp = t.join ? null : h("span", { class: "sp", "data-i": i }, " ");
        span.append(t.el); if (t.sp) span.append(t.sp);
      }
      el.append(span);
    });
    page.append(el); book.para[p].el = el;
  });
}

/* ---------- PDF: real pages, sliced at clean rows ---------- */
let pdfDoc;
async function pdfPages(id) {
  const lib = await import("/pdf.mjs"); lib.GlobalWorkerOptions.workerSrc = "/pdf.worker.mjs";
  pdfDoc ||= await lib.getDocument("/origin.pdf").promise;
  const tok = T(), dpr = Math.min(3, Math.max(2, devicePixelRatio || 1)), W = Math.floor(V.page.clientWidth), pages = []; let j = 0;
  let left = 0, right = 0; // on the phone the printed side margins are cropped, so the type is larger
  if (phone()) { left = 1e9; for (let n = 1; n <= pdfDoc.numPages; n++) for (const it of (await (await pdfDoc.getPage(n)).getTextContent()).items) if (it.str?.trim()) { left = Math.min(left, it.transform[4]); right = Math.max(right, it.transform[4] + it.width); } }
  for (let n = 1; n <= pdfDoc.numPages; n++) {
    const pg = await pdfDoc.getPage(n), scale = right ? (W - 28) / (right - left) : W / pg.getViewport({ scale: 1 }).width, shift = right ? 14 - left * scale : 0, vp = pg.getViewport({ scale, offsetX: shift }), Hh = Math.round(vp.height);
    const base = h("canvas"); base.width = W * dpr; base.height = Hh * dpr; const ctx = base.getContext("2d", { willReadFrequently: true });
    await pg.render({ canvasContext: ctx, viewport: vp, transform: [dpr, 0, 0, dpr, 0, 0] }).promise;
    const layer = h("div", { style: `position:absolute;left:0;top:0;width:${vp.width}px;height:${Hh}px;visibility:hidden;line-height:1;--scale-factor:${scale}`, class: "tl" });
    const st = h("style", {}, ".tl span{position:absolute;white-space:pre;transform-origin:0 0}"); if (id !== run) return; V.win.append(st, layer);
    const content = await pg.getTextContent(); await new lib.TextLayer({ textContentSource: content, container: layer, viewport: vp }).render(); if (id !== run) return;
    const at = layer.getBoundingClientRect(), o = { left: at.left - shift, top: at.top }, found = [], walk = document.createTreeWalker(layer, NodeFilter.SHOW_TEXT);
    let open = false; // PDFs often store one word as several fragments, so touching fragments are joined
    while (walk.nextNode()) for (const m of walk.currentNode.data.matchAll(/\s+|[^\s—]+—?|—/g)) {
      if (!m[0].trim()) { open = false; continue; }
      const r = document.createRange(); r.setStart(walk.currentNode, m.index); r.setEnd(walk.currentNode, m.index + m[0].length);
      const q = r.getBoundingClientRect(), w = { text: m[0].normalize("NFKC"), l: q.left - o.left, r: q.right - o.left, t: q.top - o.top, b: q.bottom - o.top }, last = found.at(-1), tall = w.b - w.t;
      if (open && last && Math.abs(last.b - w.b) < tall * .5 && w.l - last.r < tall * .2 && w.l > last.l) { last.text += w.text; last.r = Math.max(last.r, w.r); last.t = Math.min(last.t, w.t); last.b = Math.max(last.b, w.b); }
      else found.push(w);
      open = !m[0].endsWith("—");
    }
    layer.remove(); st.remove();
    const P = { n, W, H: Hh, dpr, base, ctx, cuts: [], slices: [], lines: [], box: h("div", { class: "sheetbox", style: `width:${W}px;height:${Hh}px` }) };
    for (let k = 0; k < found.length && j < tok.length; k++) { // headers and page numbers don't match the book's text, so they're skipped
      let w = found[k]; const t = tok[j], two = w.text.endsWith("-") && found[k + 1];
      if (w.text !== t.text) {
        if (!two || w.text + two.text !== t.text) continue;
        if (P.lines.length) P.lines.at(-1).front = { ...w, i: j }; w = two; k++; // a word broken over two lines belongs to the second, with its first half drawn on the first
      }
      t.page = P; t.sp = null; t.r = w; let L = P.lines.at(-1);
      if (!L || Math.abs(L.t - w.t) > (w.b - w.t) * .6) { L = { t: w.t, b: w.b, a: j }; P.lines.push(L); }
      L.t = Math.min(L.t, w.t); L.b = Math.max(L.b, w.b); L.z = j; t.line = L; j++;
    }
    pages.push(P);
  }
  if (j !== tok.length) console.warn(`matched ${j} of ${tok.length} words, stopped at "${tok[j].text}" after "${tok[j - 1]?.text}"`);
  for (const P of pages) {
    const px = P.ctx.getImageData(0, 0, P.base.width, P.base.height).data; P.bg = `rgb(${px[0]},${px[1]},${px[2]})`;
    const ink = new Float32Array(P.base.height); for (let y = 0; y < P.base.height; y++) { let s = 0; for (let x = 0, k = y * P.base.width * 4; x < P.base.width; x++, k += 4) if (px[k] < 200) s++; ink[y] = s; }
    const clear = (from, to) => { from = Math.round(from * P.dpr); to = Math.round(to * P.dpr); let best = from, low = 1e9; const mid = (from + to) / 2; for (let y = from; y <= to; y++) { const c = ink[y] * 1000 + Math.abs(y - mid); if (c < low) { low = c; best = y; } } return best / P.dpr; };
    P.lines.forEach((L, i) => { const next = P.lines[i + 1], tall = L.b - L.t; L.top = i ? P.lines[i - 1].low : clear(L.t - tall * .45, L.t + tall * .2); L.low = next ? clear((L.t + L.b) / 2 + tall * .2, (next.t + next.b) / 2 - tall * .2) : clear(L.b - tall * .1, L.b + tall * .4); });
    for (const L of P.lines) for (let i = L.a; i <= L.z; i++) { const t = tok[i], right = i < L.z ? tok[i + 1].r.l : t.r.r; t.el = h("span", { class: "w pw", "data-i": i, style: `left:${t.r.l}px;width:${right - t.r.l}px;--own:${t.r.r - t.r.l}px;height:${t.r.b - t.r.t}px` }, t.text); }
    for (const L of P.lines) if (L.front) { const f = L.front; L.front.el = tok[f.i].front = h("span", { class: "w pw", "data-i": f.i, "aria-hidden": "true", style: `left:${f.l}px;width:${f.r - f.l}px;height:${f.b - f.t}px` }); }
    P.left = Math.min(...P.lines.map((L) => tok[L.a].r.l)); P.right = Math.max(...P.lines.map((L) => Math.max(tok[L.z].r.r, L.front?.r || 0))); slice(P);
  }
  V.pages = pages; V.page.replaceChildren(...pages.map((P) => P.box)); V.page.style.position = "relative";
}
function slice(P) { // rebuild the strips of paper for the current cuts, keeping each where it is now
  const old = P.slices, was = (y) => { let o = 0; for (const s of old) if (s.y0 <= y + .01) o = s.off; return o; };
  P.cuts.sort((a, b) => a.y - b.y || a.x - b.x || a.order - b.order); P.slices = [];
  for (let k = 0; k <= P.cuts.length; k++) {
    const up = P.cuts[k - 1], dn = P.cuts[k], y0 = up ? (up.step ? up.top : up.y) : 0, y1 = dn ? dn.y : P.H, tall = y1 - y0;
    const el = h("div", { class: "slice", style: `top:${y0}px;height:${tall}px` }), from = up ? up.i + 1 : 0, to = dn ? dn.i : 1e9;
    if (tall < .5) el.style.display = "none"; else {
      const c = h("canvas"), d = P.dpr; c.width = P.base.width; c.height = Math.round(tall * d); const x = c.getContext("2d");
      x.drawImage(P.base, 0, Math.round(y0 * d), c.width, c.height, 0, 0, c.width, c.height); x.fillStyle = P.bg;
      if (up?.step) x.fillRect(0, 0, up.x * d, Math.round((up.y - up.top) * d)); // these words stayed above
      if (dn?.step) x.fillRect(dn.x * d, Math.round((dn.top - y0) * d), c.width, c.height); // these words moved below
      el.append(c);
    }
    for (const L of P.lines) {
      for (let i = Math.max(L.a, from); i <= Math.min(L.z, to); i++) { T()[i].el.style.top = T()[i].r.t - y0 + "px"; el.append(T()[i].el); }
      if (L.front && L.z >= from && L.z <= to) { L.front.el.style.top = L.front.t - y0 + "px"; el.append(L.front.el); }
    }
    const lip = (c, side) => { const e = h("i", { class: "lip " + side, style: `background:${P.bg};transform:scaleY(${c.fresh ? 0 : 1})` }); el.append(e); return [e, c]; };
    const lips = tall < .5 ? [] : [up && lip(up, "up"), dn && lip(dn, "down")].filter(Boolean);
    const s = { el, y0, lips, off: was(up ? up.y + .02 : 0) }; if (up && was(y0) !== s.off && up.fresh) s.off = was(y0); el.style.transform = `translateY(${s.off}px)`; P.slices.push(s);
  }
  P.box.querySelectorAll(".slice").forEach((e) => e.remove()); P.box.append(...P.slices.map((s) => s.el));
}
const GAP = 9, LIP = 7;
function settle(P, fast) { // slide the strips to where the open help needs them
  P.box.offsetWidth; let off = 0;
  P.slices.forEach((s, k) => {
    const c = P.cuts[k - 1];
    if (c) { c.host.style.top = c.y + off + GAP + LIP + "px"; if (!c.closing) off += c.host.offsetHeight + (GAP + LIP) * 2 + (c.step ? c.y - c.top : 0); }
    s.off = off; s.el.style.transition = fast || still ? "none" : `transform ${MS}ms ${EASE}`; s.el.style.transform = `translateY(${off}px)`;
    for (const [e, cut] of s.lips) { e.style.transition = s.el.style.transition; e.style.transform = `scaleY(${cut.closing ? 0 : 1})`; }
  });
  P.box.style.height = P.H + off + "px";
}

/* ---------- Opening the page after a word: the same call for text and PDF ---------- */
function lineEnd(i) {
  const t = T(); if (pdf()) return t[i].line.z;
  const y = t[i].el.getBoundingClientRect().top; let j = i;
  while (t[j + 1] && t[j + 1].p === t[i].p && Math.abs(t[j + 1].el.getBoundingClientRect().top - y) < 6) j++;
  return j;
}
function plan(i, whole) { // whole: cut straight across after this line. Otherwise the rest of the line moves down too.
  if (whole) i = lineEnd(i);
  const t = T(), n = t[i + 1];
  if (pdf()) { const L = t[i].line, next = i < L.z ? n.r : !whole && L.front, step = !!next; return { i, step, x: step ? (t[i].r.r + next.l) / 2 : 1e6, y: L.low, top: L.top, P: t[i].page }; }
  const el = B().para[t[i].p].el, same = n && n.p === t[i].p && Math.abs(n.el.getBoundingClientRect().top - t[i].el.getBoundingClientRect().top) < 6, cs = getComputedStyle(el);
  return { i, step: !!same, pad: same ? n.el.getBoundingClientRect().left - el.getBoundingClientRect().left - parseFloat(cs.paddingLeft) : 0, lh: same ? parseFloat(cs.lineHeight) : 0 };
}
function openCuts(list) { // [{ plan, kids, cls, order }]
  const out = list.map(({ plan: p, kids, cls = "", order = 0, delay = 0 }) => {
    const inner = h(pdf() ? "div" : "span", { class: "inner" }, kids);
    if (pdf()) {
      const P = p.P, side = phone() ? 14 : P.left, host = h("div", { class: `pcut ui ${cls}`, style: `left:${side}px;width:${P.W - side * 2}px`, "aria-live": "polite" }, inner);
      const c = { ...p, order, host, fresh: true, inner }; P.box.append(host); P.cuts.push(c); return c;
    }
    const t = T()[p.i], host = h("span", { class: `unfold ui ${cls}`, "aria-live": "polite" }, inner), c = { ...p, host, inner };
    let spot = t.sp || t.el; if (order) while (spot.nextElementSibling?.matches(".unfold, .pad")) spot = spot.nextElementSibling; // the footer sits below a step that ends on the same word
    spot.after(host); if (p.step) { c.padEl = h("span", { class: "pad", style: `width:${p.pad}px` }); host.after(c.padEl); }
    if (!still) host.animate([{ height: "0px", marginBottom: -p.lh + "px" }, { height: host.offsetHeight + "px", marginBottom: "0px" }], { duration: MS, delay, easing: EASE, fill: "backwards" });
    return c;
  });
  for (const P of new Set(out.map((c) => c.P).filter(Boolean))) { slice(P); P.cuts.forEach((c) => (c.fresh = false)); settle(P); }
  return out;
}
function changeCut(c, kids) {
  if (c.P) { c.inner.replaceChildren(...kids); return settle(c.P); }
  const from = c.host.offsetHeight; c.host.getAnimations().forEach((a) => a.cancel()); c.inner.replaceChildren(...kids); const to = c.host.offsetHeight;
  if (!still && from !== to) c.host.animate([{ height: from + "px" }, { height: to + "px" }], { duration: MS, easing: EASE });
}
function closeCut(c) {
  if (!c || c.closing) return; c.closing = true;
  if (c.P) {
    const P = c.P; c.host.classList.add("gone"); settle(P);
    setTimeout(() => { c.host.remove(); P.cuts = P.cuts.filter((x) => x !== c); if (P.box.isConnected) { slice(P); settle(P, true); } }, still ? 0 : MS + 20); return;
  }
  const done = () => { c.host.remove(); c.padEl?.remove(); }; if (still) return done();
  c.host.style.pointerEvents = "none";
  c.host.animate([{ height: c.host.offsetHeight + "px", marginBottom: "0px", opacity: 1 }, { height: "0px", marginBottom: -c.lh + "px", opacity: 0 }], { duration: 260, easing: EASE, fill: "forwards" }).onfinish = done;
}
function inView(c) {
  const v = V.scroll.getBoundingClientRect(), top = c.P ? c.P.box.getBoundingClientRect().top + parseFloat(c.host.style.top) : c.host.getBoundingClientRect().top;
  const tall = c.P ? c.host.offsetHeight + 16 : c.inner.offsetHeight + 20, over = top + tall + 14 - v.bottom + (V.leafed ? 30 : 0), room = Math.min(T()[c.i].el.getBoundingClientRect().top, top) - v.top - (phone() ? 96 : 60);
  if (over > 0) setTimeout(() => V.scroll.scrollBy({ top: Math.min(over, Math.max(0, room)), behavior: still ? "auto" : "smooth" }), c.P || V.leafed ? 60 : 0);
}

/* ---------- EPUB on the phone: screens you turn ---------- */
const topOf = (i) => T()[i].el.getBoundingClientRect().top - V.page.getBoundingClientRect().top;
function leaves() {
  const room = V.scroll.clientHeight - V.leaf.offsetTop - 60, t = T(), o = V.page.getBoundingClientRect().top; V.starts = [0]; let from = 0, y = null;
  t.forEach((x, i) => { const r = x.el.getBoundingClientRect(); if (y != null && Math.abs(r.top - y) < 6) return; y = r.top; if (r.bottom - o - from > room) { V.starts.push(i); from = r.top - o; } });
  V.at = 0; layLeaf(); V.watch = new ResizeObserver(layLeaf); V.watch.observe(V.page);
}
function layLeaf() {
  const k = V.at, top = k ? topOf(V.starts[k]) - 3 : 0, last = k === V.starts.length - 1, end = last ? V.page.lastElementChild.getBoundingClientRect().bottom - V.page.getBoundingClientRect().top : topOf(V.starts[k + 1]) - 3;
  V.page.style.marginTop = -top + "px"; V.leaf.style.height = Math.max(0, end - top) + "px"; V.leafNo.textContent = `${k + 1} of ${V.starts.length}`;
}
const leafOf = (i) => V.starts.findLastIndex((s) => s <= i);
function turn(to, fast) {
  if (to < 0 || to >= V.starts.length || to === V.at) return; const d = to > V.at ? 1 : -1, go = () => { V.at = to; layLeaf(); V.scroll.scrollTop = 0; };
  V.bub?.remove(); if (fast || still) return go();
  V.leaf.animate([{ transform: "none" }, { transform: `translateX(${-d * 100}%)` }], { duration: 150, easing: "ease-in" }).onfinish = () => { go(); V.leaf.animate([{ transform: `translateX(${d * 100}%)` }, { transform: "none" }], { duration: 240, easing: EASE }); };
}

/* ---------- Selecting ---------- */
function macInput() {
  V.scroll.addEventListener("mouseup", (e) => {
    if (e.target.closest(".ui")) return; const g = getSelection();
    if (!g.isCollapsed && g.rangeCount) { const r = g.getRangeAt(0), hit = T().map((t, i) => (r.intersectsNode(t.el) && covers(r, t.el) ? i : -1)).filter((i) => i >= 0); g.removeAllRanges(); if (hit.length) return select(hit[0], hit.at(-1)); }
    pressed(e.target);
  });
}
function covers(r, el) { const w = document.createRange(); w.selectNodeContents(el); return r.compareBoundaryPoints(Range.END_TO_START, w) < 0 && r.compareBoundaryPoints(Range.START_TO_END, w) > 0; }
function pressed(el) {
  const num = el.closest?.(".num"); if (num) { toggleStep(+num.dataset.s); return true; }
  const n = noteAt(el); if (n) { openNote(n); return true; } if (H) { close(); return true; } return false;
}
const under = (x, y) => { const e = document.elementFromPoint(x, y)?.closest?.("[data-i]"); return e ? +e.dataset.i : -1; };
function near(x, y) {
  const i = under(x, y); if (i >= 0) return i; let best = -1, low = 1e9;
  T().forEach((t, k) => { for (const e of [t.el, t.front]) { if (!e) continue; const r = e.getBoundingClientRect(), dy = y < r.top ? r.top - y : y > r.bottom ? y - r.bottom : 0, dx = x < r.left ? r.left - x : x > r.right ? x - r.right : 0, d = dy * 5 + dx; if (d < low) { low = d; best = k; } } }); return best;
}
function pdfMouse() { // a PDF page is a picture, so selecting is ours to do
  let s = null;
  V.scroll.addEventListener("mousedown", (e) => { if (e.button || e.target.closest(".ui,.num,.tick")) return; s = { x: e.clientX, y: e.clientY, i: near(e.clientX, e.clientY), on: false }; });
  V.scroll.addEventListener("mousemove", (e) => { if (!s) return; if (!s.on && Math.hypot(e.clientX - s.x, e.clientY - s.y) < 4) return; if (!s.on) { if (H) drop(); s.on = true; } s.z = near(e.clientX, e.clientY); paint(Math.min(s.i, s.z), Math.max(s.i, s.z)); });
  V.scroll.addEventListener("mouseup", (e) => { const was = s; s = null; if (e.target.closest(".ui")) return; if (was?.on) return select(was.i, was.z); if (e.detail === 2) { const i = under(e.clientX, e.clientY); if (i >= 0) return select(i, i); } if (e.detail < 2) pressed(e.target); });
}
function phoneInput() {
  let hold = 0, from = -1, to = -1, x = 0, y = 0, on = false, moved = false, target; const el = V.scroll;
  el.addEventListener("pointerdown", (e) => {
    if (e.target.closest(".ui") || e.button) return; target = e.target; x = e.clientX; y = e.clientY; on = moved = false;
    hold = setTimeout(() => { const i = under(x, y); if (i < 0) return; if (H) drop(); on = true; from = to = i; paint(i, i); navigator.vibrate?.(8); }, 320);
  });
  el.addEventListener("pointermove", (e) => { if (!target) return; if (!on) { if (Math.hypot(e.clientX - x, e.clientY - y) > 8) { moved = true; clearTimeout(hold); } return; } const i = under(e.clientX, e.clientY); if (i >= 0 && i !== to) { to = i; paint(Math.min(from, to), Math.max(from, to)); } });
  const end = (e) => {
    clearTimeout(hold); if (!target) return; const t = target; target = null; if (on) { on = false; return select(from, to); } if (e.type === "pointercancel") return;
    const dx = e.clientX - x; if (moved) { if (V.leafed && Math.abs(dx) > 40 && Math.abs(dx) > Math.abs(e.clientY - y) * 1.3) turn(V.at + (dx < 0 ? 1 : -1)); return; }
    if (pressed(t)) return; const r = V.scroll.getBoundingClientRect(), side = (x - r.left) / r.width;
    if (V.leafed && side > .8) return turn(V.at + 1); if (V.leafed && side < .2) return turn(V.at - 1); V.win.classList.toggle("chrome");
  };
  el.addEventListener("pointerup", end); el.addEventListener("pointercancel", end);
  el.addEventListener("touchmove", (e) => { if (on) e.preventDefault(); }, { passive: false }); el.addEventListener("contextmenu", (e) => e.preventDefault());
}
const noteAt = (el) => { const tick = el.closest?.(".tick"); if (tick) return noteById(tick.dataset.note); const w = el.closest?.(".kept"); return w ? S.notes.filter((n) => n.book === S.book && n.size !== "argument" && n.a <= +w.dataset.i && n.b >= +w.dataset.i).sort((a, b) => a.b - a.a - (b.b - b.a))[0] : null; };
function select(a, b, size) {
  if (a > b) [a, b] = [b, a]; const t = T(), one = t[a].p === t[b].p && t[a].s === t[b].s, s = B().sent[t[a].p][t[a].s];
  size ||= one ? (b - a < 4 && b - a < s.b - s.a ? "word" : "sentence") : "argument"; drop();
  H = { anchor: a, phase: "select", size, word: size === "word" ? { a, b } : null, p: t[a].p };
  if (size === "argument") { const count = {}; for (let i = a; i <= b; i++) count[t[i].p] = (count[t[i].p] || 0) + 1; H.p = +Object.entries(count).sort((m, n) => n[1] - m[1])[0][0]; H.anchor = Math.max(a, B().para[H.p].a); }
  snap(); show();
}
function snap() {
  const t = T()[H.anchor];
  if (H.size === "sentence") Object.assign(H, B().sent[t.p][t.s]); else if (H.size === "argument") Object.assign(H, { a: B().para[H.p].a, b: B().para[H.p].b });
  else { if (!H.word) { const r = B().sent[t.p][t.s]; let i = r.a; while (i < r.b && !GLOSS[clean(T()[i].text)]) i++; H.word = { a: i, b: i }; } Object.assign(H, H.word); }
  paint(H.a, H.b);
}
function paint(a, b, cls = "sel") { T().forEach((t, i) => { t.el.classList.toggle(cls + "-end", i === b); t.el.classList.toggle(cls, i >= a && i <= b); t.front?.classList.toggle(cls, i >= a && i <= b); t.sp?.classList.toggle(cls, i >= a && i < b); }); }
function resize(size) { if (H.size === size) return; H.size = size; H.note = null; H.q = H.body = undefined; snap(); H.phase === "select" ? show() : ask(); }
function ask() { clearTimeout(timer); H.phase = "think"; show(); timer = setTimeout(() => { V.win.querySelectorAll(".think").forEach((e) => e.classList.add("done")); timer = setTimeout(() => { H.phase = "answer"; show(); }, still ? 0 : 380); }, 1250); }
function drop() { clearTimeout(timer); V.bub?.remove(); V.bub = null; closeMenu(); clearSteps(); paint(-1, -2, "lit"); closeCut(V.main); V.main = null; H = null; paint(-1, -2); }
const close = drop;

/* ---------- What help says ---------- */
const btn = (label, fn, cls = "quiet") => h("button", { class: cls, onclick: fn }, label);
const mineRow = (r) => h("button", { class: "mine", onclick: () => peek(r.n) }, cutText(saying(r.n), 110), h("small", {}, [r.why, whereIs(r.n)].join(" · ")));
const sizes = () => h("div", { class: "sizes" }, h("span", {}, "Explain the"), ["word", "sentence", "argument"].map((s) => h("button", { "aria-pressed": H.size === s, onclick: () => resize(s) }, s)));
const shut = () => h("button", { class: "shut", "aria-label": "Close", html: ICON.x, onclick: close });
function content() {
  const quote = textOf(S.book, H.a, H.b);
  if (H.phase === "select") return [...related(H).map(mineRow), h("div", { class: "acts" }, btn(ACTION[H.size], ask, "primary"), h("button", { class: "quiet more", "aria-label": "More", "aria-haspopup": "menu", html: ICON.dots, onclick: (e) => moreMenu(e.currentTarget) }))];
  if (H.phase === "think") return [h("div", { class: "think", role: "status" }, h("span", { html: RIBBON }), LOOKING[H.size]), shut()];
  if (H.phase === "write") return [writing()];
  if (H.phase === "note") return [...noteView(H.note), shut()];
  const foot = h("div", { class: "foot" });
  if (H.size === "word") {
    const g = GLOSS[clean(quote)];
    if (!g) { foot.append(sizes()); return [h("div", { class: "answer gloss" }, h("p", {}, `This prototype has no reply for “${bare(quote)}.” Try another word, or go wider.`)), foot, shut()]; }
    foot.append(btn("Keep", () => keep({ gloss: g[0], body: "", q: "" }), "primary"), sizes());
    return [h("div", { class: "answer gloss" }, h("p", {}, h("b", {}, bare(quote)), ": ", g[0]), h("p", {}, g[1])), foot, shut()];
  }
  foot.append(btn("Write it in my words", write, "primary"));
  if (H.size === "argument") { const open = V.strips.size > 0; foot.append(btn(open ? "Fold steps" : "Open steps", () => { open ? foldSteps() : openSteps(); show(); toStart(!open); }, "quiet fold")); }
  foot.append(sizes());
  if (H.size === "argument") return [foot, shut()];
  const t = T()[H.a]; return [h("div", { class: "answer" }, B().paras[t.p].s[t.s].p.map(([q, plain]) => h("div", { class: "piece" }, h("q", {}, q), plain))), foot, shut()];
}
const defaultQ = () => ({ word: `What does “${bare(textOf(S.book, H.a, H.b))}” mean here?`, sentence: "What is this sentence saying?", argument: "How does this argument work?" })[H.size];
function write() { H.phase = "write"; H.q ??= H.note ? H.note.q : defaultQ(); H.body ??= H.note ? H.note.body : ""; show(); V.win.querySelector(".write textarea")?.focus({ preventScroll: true }); }
function writing() {
  const ok = h("button", { class: "primary", disabled: !H.body.trim(), onclick: () => keep({ q: H.q.trim(), body: H.body.trim() }) }, "Keep");
  const area = h("textarea", { rows: 3, "aria-label": "In your own words", placeholder: "In your own words", oninput: (e) => { H.body = e.target.value; ok.disabled = !H.body.trim(); }, onkeydown: (e) => { if (e.key === "Enter" && (e.metaKey || e.ctrlKey) && H.body.trim()) ok.click(); } });
  const q = h("input", { "aria-label": "Your question", oninput: (e) => { H.q = e.target.value; } }); area.value = H.body; q.value = H.q;
  return h("div", { class: "writing" }, h("div", { class: "write" }, q, area), h("div", { class: "foot" }, ok, btn(H.note ? "Cancel" : "Back", () => { if (H.note) return openNote(H.note); H.phase = H.asked === false ? "select" : "answer"; show(); })));
}
const yours = (n) => h("div", { class: "yours" }, n.size === "word" ? [h("b", {}, bare(textOf(n.book, n.a, n.b))), ": " + (n.gloss || ""), n.body && h("div", {}, n.body)] : [n.q && h("div", { class: "q" }, n.q), n.body]);
function noteView(n) {
  const links = n.links.map(noteById).filter(Boolean);
  return [yours(n), links.length > 0 && h("div", { class: "linked" }, h("span", {}, "Connected"), links.map((m) => mineRow({ n: m, why: cutText(textOf(m.book, m.a, m.b), 44) }))),
    h("div", { class: "acts note-acts" }, btn("Edit", () => { H.q = n.q || defaultQ(); H.body = n.body; write(); }), btn("Connect", (e) => connectMenu(e.currentTarget, n)),
      btn("Delete", () => { S.notes = S.notes.filter((m) => m !== n); S.notes.forEach((m) => (m.links = m.links.filter((id) => id !== n.id))); save(); close(); marks(); pill("Note deleted · Undo", () => { S.notes.push(n); n.links.forEach((id) => noteById(id)?.links.push(n.id)); save(); marks(); }, 6000); }))].filter(Boolean);
}
function keep(f) { let n = H.note; if (n) Object.assign(n, f); else { n = { id: "k" + Date.now().toString(36), book: S.book, a: H.a, b: H.b, size: H.size, links: [], ...f }; S.notes.push(n); } save(); close(); marks(n.id); }
function openNote(n) { drop(); H = { a: n.a, b: n.b, anchor: n.a, size: n.size, p: T()[n.a].p, word: n.size === "word" ? { a: n.a, b: n.b } : null, note: n, phase: "note" }; paint(n.a, n.b); show(); }

/* ---------- Showing help in the line ---------- */
function show() {
  V.win.dataset.size = H.size; V.bub?.remove(); V.bub = null;
  if (H.phase === "select") { closeCut(V.main); V.main = null; clearSteps(); return bubble(); }
  const arg = H.size === "argument"; if (arg && (H.phase === "answer" || H.phase === "write") && !H.note) { if (!V.nums) { numbers(); openSteps(); toStart(true); } } else clearSteps();
  let at = arg ? (H.phase === "think" ? H.anchor : H.b) : H.b, whole = arg || H.size === "word";
  if (V.leafed && !arg) { const lastHere = (V.starts[V.at + 1] ?? 1e9) - 1; if (at > lastHere) { at = lastHere; whole = true; } } // the sentence runs onto the next screen
  const spot = whole ? lineEnd(at) : at, key = spot + (whole ? "w" : "s");
  if (V.main && (V.main.key !== key || V.main.closing)) { closeCut(V.main); V.main = null; }
  if (V.main) changeCut(V.main, content()); else { [V.main] = openCuts([{ plan: plan(at, whole), kids: content(), order: 1, cls: "main" }]); V.main.key = key; }
  V.main.inner.classList.toggle("has-shut", true);
  if (!arg || H.phase !== "answer") inView(V.main);
}
function toStart(opening) { // what opens or folds below never moves the first line, so it's a steady place to scroll to
  const a = V.leafed ? Math.max(H.a, V.starts[V.at]) : H.a, gap = T()[a].el.getBoundingClientRect().top - V.scroll.getBoundingClientRect().top - (phone() ? (V.leafed ? 26 : 70) : 64);
  if (gap < 0 || (opening && gap > V.scroll.clientHeight * .3)) setTimeout(() => V.scroll.scrollBy({ top: gap, behavior: still ? "auto" : "smooth" }), gap < 0 ? 0 : 90); // steps need the room below
}
function bubble() {
  V.bub = h("div", { class: "bub ui" }, content()); V.page.append(V.bub);
  const o = V.page.getBoundingClientRect(), rs = T().slice(H.a, H.b + 1).map((t) => t.el.getBoundingClientRect()), top = rs[0].top - o.top, bottom = rs.at(-1).bottom - o.top, left = Math.min(...rs.map((r) => r.left)) - o.left;
  const v = V.scroll.getBoundingClientRect(), edge = v.top - o.top + (phone() ? 44 : 8), high = V.bub.offsetHeight, above = top - high - 9;
  V.bub.style.top = (above > edge ? above : Math.min(bottom + 9, v.bottom - o.top - high - (V.leafed ? 62 : 14))) + "px"; V.bub.style.left = Math.max(0, Math.min(left - 8, V.page.clientWidth - V.bub.offsetWidth)) + "px";
}
const groups = () => { const m = new Map(); B().paras[H.p].a.forEach(([text, s], i) => m.set(s, [...(m.get(s) || []), [text, i]])); return m; };
function numbers() { V.nums = new Map(); let d = 0; for (const [s, list] of groups()) { const el = h("button", { class: "num", "data-s": s, "aria-expanded": true, "aria-label": `Step ${list[0][1] + 1}`, style: `animation-delay:${d++ * 90}ms`, onkeydown: (e) => { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); toggleStep(s); } } }, String(list[0][1] + 1)); T()[B().sent[H.p][s].a].el.append(el); V.nums.set(s, el); } }
const stepRows = (s, list) => list.map(([text, i]) => { const r = B().sent[H.p][s]; return h("button", { class: "step", title: "Fold this step", onmouseenter: () => paint(r.a, r.b, "lit"), onmouseleave: () => paint(-1, -2, "lit"), onclick: () => { paint(-1, -2, "lit"); toggleStep(s); } }, h("i", {}, i + 1), h("span", {}, text)); });
function openSteps() {
  const todo = [...groups()].filter(([s]) => !V.strips.has(s)), cuts = todo.map(([s, list], k) => ({ plan: plan(B().sent[H.p][s].b), kids: stepRows(s, list), cls: "strip", delay: k * 90 }));
  openCuts(cuts).forEach((c, k) => { V.strips.set(todo[k][0], c); V.nums.get(todo[k][0]).setAttribute("aria-expanded", "true"); });
}
function toggleStep(s) {
  if (V.strips.has(s)) { closeCut(V.strips.get(s)); V.strips.delete(s); V.nums.get(s).setAttribute("aria-expanded", "false"); }
  else { const [c] = openCuts([{ plan: plan(B().sent[H.p][s].b), kids: stepRows(s, groups().get(s)), cls: "strip" }]); V.strips.set(s, c); V.nums.get(s).setAttribute("aria-expanded", "true"); inView(c); }
  if (V.main && H.phase === "answer") changeCut(V.main, content());
}
function foldSteps() { V.strips.forEach((c, s) => { closeCut(c); V.nums.get(s).setAttribute("aria-expanded", "false"); }); V.strips.clear(); }
function clearSteps() { V.strips?.forEach(closeCut); V.strips?.clear(); V.nums?.forEach((n) => n.remove()); V.nums = null; }

/* ---------- Marks that stay ---------- */
function marks(fresh) {
  T().forEach((t) => { for (const e of [t.el, t.front, t.sp]) if (e) { e.classList.remove("kept", "kept-end"); e.style.background = ""; } t.el.querySelector(".tick")?.remove(); });
  for (const x of S.hl.filter((x) => x.book === S.book)) for (let i = x.a; i <= x.b; i++) { T()[i].el.style.background = COLORS[x.color] + "61"; if (T()[i].front) T()[i].front.style.background = COLORS[x.color] + "61"; if (T()[i].sp && i < x.b) T()[i].sp.style.background = COLORS[x.color] + "61"; }
  for (const n of S.notes.filter((n) => n.book === S.book)) {
    if (n.size !== "argument") for (let i = n.a; i <= n.b; i++) { T()[i].el.classList.add("kept"); T()[i].el.classList.toggle("kept-end", i === n.b); T()[i].front?.classList.add("kept"); if (i < n.b) T()[i].sp?.classList.add("kept"); }
    T()[n.b].el.append(h("button", { class: "tick" + (n.id === fresh ? " new" : ""), "data-note": n.id, "aria-label": "Your note: " + cutText(saying(n), 60), onkeydown: (e) => { if (e.key === "Enter") openNote(n); } }, h("i")));
  }
}

/* ---------- Side peek and notes ---------- */
function panel(name, head, kids) {
  closeMenu(); V.peek?.remove(); V.back0 = document.activeElement;
  V.peek = h("aside", { class: "peek ui", role: "dialog", "aria-label": name }, h("header", {}, h("b", {}, head), h("button", { class: "shut", "aria-label": "Close", html: ICON.x, onclick: closePeek })), h("div", { class: "in" }, kids));
  V.win.append(V.peek); V.peek.offsetWidth; V.peek.classList.add("open");
}
function closePeek() { const p = V.peek; if (!p) return; V.peek = null; p.classList.remove("open"); setTimeout(() => p.remove(), still ? 0 : 380); V.back0?.focus?.({ preventScroll: true }); }
function peek(n) {
  const b = BOOKS[n.book], p = b.tok[n.a].p, code = b.paras[p].type === "code", para = h("p", { class: "para" + (code ? " code" : "") });
  for (let i = b.para[p].a; i <= b.para[p].b; i++) { const t = b.tok[i]; if (code && i > b.para[p].a && t.s !== b.tok[i - 1].s) para.append(h("br")); para.append(h("span", { class: i >= n.a && i <= n.b ? "wash" : "" }, t.text + (t.join ? "" : " "))); }
  panel("Your note", b.title, [h("p", { class: "meta" }, `${b.chapter} · ${b.author}`), h("h2", {}, b.heading), yours(n), para, h("div", { class: "acts" }, btn(n.book === S.book ? "Go to this line" : "Open this book", () => { closePeek(); go(n); }))]);
}
function openNotes() {
  const list = h("div"), input = h("input", { class: "find", type: "search", placeholder: "Search your notes", "aria-label": "Search your notes", oninput: () => fill() });
  const fill = () => {
    const q = input.value.trim().toLowerCase(), hit = S.notes.filter((n) => !q || [n.q, n.body, n.gloss, textOf(n.book, n.a, n.b), BOOKS[n.book].title].join(" ").toLowerCase().includes(q));
    list.replaceChildren(...Object.keys(BOOKS).flatMap((k) => { const g = hit.filter((n) => n.book === k).sort((a, b) => a.a - b.a); return g.length ? [h("p", { class: "group" }, BOOKS[k].title), ...g.map((n) => h("button", { class: "mine", onclick: () => { closePeek(); go(n, true); } }, saying(n), h("small", {}, cutText(textOf(k, n.a, n.b), 60))))] : []; }));
    if (!hit.length) list.append(h("p", { class: "meta" }, q ? `Nothing matches “${input.value.trim()}.”` : "No notes yet. Select something in the book to start."));
  };
  fill(); panel("Notes", "Notes", [input, list]); V.win.classList.remove("chrome"); if (!phone()) input.focus({ preventScroll: true });
}
const place = () => (V.leafed ? { leaf: V.at } : { top: V.scroll.scrollTop });
const back = (p) => { if (V.leafed) turn(p.leaf || 0, true); else V.scroll.scrollTop = p.top || 0; };
async function go(n, open) {
  const change = n.book !== S.book, was = { book: S.book, at: place() }; if (change) { S.book = n.book; await mount(true); }
  reveal(n.a, !change); if (open) openNote(n); else { drop(); paint(n.a, n.b); }
  if (change) pill(`Back to ${BOOKS[was.book].short}`, async () => { S.book = was.book; await mount(true); back(was.at); });
}
function reveal(i, offer) {
  if (V.leafed) return turn(leafOf(i), true); const v = V.scroll.getBoundingClientRect(), r = T()[i].el.getBoundingClientRect(); if (r.top > v.top + 40 && r.bottom < v.bottom - 30) return;
  const top = V.scroll.scrollTop; V.scroll.scrollBy({ top: r.top - v.top - (phone() ? 110 : 150), behavior: still || !offer ? "auto" : "smooth" }); if (offer) pill("Back to where you were", () => V.scroll.scrollTo({ top, behavior: still ? "auto" : "smooth" }));
}
function pill(label, fn, ms) { V.win.querySelector(".pill")?.remove(); const p = h("button", { class: "pill", onclick: () => { p.remove(); fn(); } }, label); V.win.append(p); if (ms) setTimeout(() => p.remove(), ms); }
function toast(label) { V.win.querySelector(".toast")?.remove(); const t = h("div", { class: "toast", role: "status" }, label); V.win.append(t); setTimeout(() => t.remove(), 1800); }

/* ---------- Menus ---------- */
function menu(at, kids) {
  const again = V.menuAt === at; closeMenu(); if (again) return; V.menuAt = at; at.setAttribute("aria-expanded", "true"); V.menu = h("div", { class: "menu ui", role: "menu" }, kids); V.win.append(V.menu);
  const w = V.win.getBoundingClientRect(), r = at.getBoundingClientRect(), m = V.menu; m.style.maxWidth = Math.min(320, w.width - 24) + "px"; m.style.left = Math.max(12, Math.min(r.left - w.left, w.width - m.offsetWidth - 12)) + "px";
  const low = r.bottom - w.top + 6; m.style.top = (low + m.offsetHeight < w.height - 10 ? low : Math.max(8, r.top - w.top - m.offsetHeight - 6)) + "px";
}
function closeMenu() { V.menu?.remove(); V.menuAt?.setAttribute("aria-expanded", "false"); V.menu = V.menuAt = null; }
const row = (label, sub, fn) => h("button", { class: "row", role: "menuitem", onclick: () => { closeMenu(); fn(); } }, label, sub && h("small", {}, sub));
const bookMenu = (at) => menu(at, Object.entries(BOOKS).map(([k, b]) => row(b.title, `${b.author} · ${{ pdf: "PDF", epub: "EPUB", md: "Markdown" }[FORMAT[k]]}`, () => { if (k !== S.book) { S.book = k; mount(true); } })));
const moreMenu = (at) => menu(at, [
  h("div", { class: "dots" }, COLORS.map((c, i) => h("button", { style: `--c:${c}`, "aria-label": `Highlight ${["yellow", "green", "blue", "pink", "purple", "orange"][i]}`, onclick: () => { const same = S.hl.find((x) => x.book === S.book && x.a === H.a && x.b === H.b); S.hl = S.hl.filter((x) => x !== same); if (same?.color !== i) S.hl.push({ book: S.book, a: H.a, b: H.b, color: i }); save(); close(); marks(); } }))),
  row("Write a note", null, () => { H.asked = false; write(); }),
  row("Copy", null, () => { const t = textOf(S.book, H.a, H.b); (navigator.clipboard?.writeText(t) ?? Promise.reject()).then(() => toast("Copied"), () => toast("Couldn’t copy here")); }),
]);
function connectMenu(at, n) { const others = S.notes.filter((m) => m !== n); menu(at, others.length ? others.map((m) => row(cutText(saying(m), 60), `${n.links.includes(m.id) ? "Connected · choose to disconnect" : BOOKS[m.book].short}`, () => { const on = n.links.includes(m.id); if (on) { n.links = n.links.filter((x) => x !== m.id); m.links = m.links.filter((x) => x !== n.id); } else { n.links.push(m.id); m.links.push(n.id); } save(); toast(on ? "Disconnected" : "Connected"); if (H?.phase === "note") show(); })) : [row("No other notes yet", null, () => {})]); }

/* ---------- Around the prototype ---------- */
document.addEventListener("pointerdown", (e) => { if (V.menu && !e.target.closest(".menu") && !V.menuAt.contains(e.target)) closeMenu(); }, true);
document.addEventListener("keydown", (e) => { if (e.key === "Escape") { if (V.menu) closeMenu(); else if (V.peek) closePeek(); else if (H) close(); } else if (V.leafed && !e.target.closest?.("input,textarea") && /^Arrow(Left|Right)$/.test(e.key)) turn(V.at + (e.key === "ArrowRight" ? 1 : -1)); });
document.querySelectorAll("[data-book]").forEach((b) => (b.onclick = () => { S.book = b.dataset.book; mount(true); }));
document.querySelectorAll("[data-device]").forEach((b) => (b.onclick = () => { S.device = b.dataset.device; mount(true); }));
$("#theme").onclick = () => { S.theme = S.theme === "dark" ? "light" : "dark"; document.documentElement.dataset.theme = S.theme; $("#theme").textContent = S.theme === "dark" ? "Light" : "Dark"; save(); };
$("#reset").onclick = () => { S.notes = seed(); S.hl = []; mount(true); };
const TRY = { darwin: { word: ["struggle", 1, 3], sentence: [1, 0], argument: 2 }, malthus: { word: ["geometrical", 1, 1], sentence: [1, 1], argument: 5 }, growth: { word: ["geometrically", 0, 1], sentence: [2, 0], argument: 5 } };
document.querySelectorAll("[data-try]").forEach((b) => (b.onclick = async () => {
  await ready; const bk = B(), size = b.dataset.try, t = TRY[S.book][size]; let a, z;
  if (size === "word") { a = bk.para[t[1]].a; while (clean(bk.tok[a].text) !== t[0]) a++; z = a + t[2] - 1; } else if (size === "sentence") ({ a, b: z } = bk.sent[t[0]][t[1]]); else ({ a, b: z } = bk.para[t]);
  closePeek(); close(); if (V.leafed) turn(leafOf(a), true); else { const v = V.scroll.getBoundingClientRect(), r = T()[a].el.getBoundingClientRect(); V.scroll.scrollBy({ top: r.top - v.top - (phone() ? 230 : 190) }); }
  select(a, z, size);
}));
let wide = innerWidth;
addEventListener("resize", () => { if (innerWidth === wide) return; wide = innerWidth; const p = place(); mount().then(() => back(p)); });
mount();
