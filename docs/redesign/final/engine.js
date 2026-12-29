// The reading engine: text as tokens, a real PDF cut into strips, page turning, selecting. Taken from round two, where it was tested.
// Everything platform-specific lives in app.js. Nothing here calls an AI.
"use strict";
const $ = (s, r = document) => r.querySelector(s);
const EASE = "cubic-bezier(.2,.8,.2,1)", MS = 340;
const still = matchMedia("(prefers-reduced-motion:reduce)").matches;
const FORMAT = { darwin: "pdf", malthus: "epub", growth: "md" };
const COLORS = ["#F2C94C", "#6FCF97", "#56CCF2", "#F28FB1", "#BB6BD9", "#F2994A"];
const RIBBON = '<svg class="ribbon" viewBox="0 0 26 36" aria-hidden="true"><path class="cloth" d="M3 0h20v34l-10-7-10 7z"/><g class="eyes"><circle cx="9" cy="12" r="3.6"/><circle cx="17" cy="12" r="3.6"/></g><g class="pupils"><circle cx="9" cy="12.4" r="1.6"/><circle cx="17" cy="12.4" r="1.6"/></g></svg>';
function h(tag, props, ...kids) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(props || {})) {
    if (k.startsWith("aria-") && typeof v === "boolean") { e.setAttribute(k, String(v)); continue; }
    if (v == null || v === false) continue;
    if (k === "class") e.className = v; else if (k === "html") e.innerHTML = v;
    else if (k.startsWith("on")) e.addEventListener(k.slice(2), v); else e.setAttribute(k, v === true ? "" : v);
  }
  e.append(...kids.flat(Infinity).filter((x) => x != null && x !== false)); return e;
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

/* ---------- State: shared by every device, plus what is open on this one ---------- */
const KEY = "reader-final-2";
const DEV = new URLSearchParams(location.search).get("device") || "mac";
const small = () => DEV === "iphone" || DEV === "android", touch = () => DEV !== "mac", phone = small;
let S = { book: "darwin", ...freshState() };
try { Object.assign(S, JSON.parse(localStorage.getItem(KEY) || "{}")); } catch {}
// Per-key merge so live Mac + iPhone frames never overwrite each other's drafts, grades, or notes.
const SHARED = ["notes", "hl", "places", "theme", "type", "offline", "review", "drafts", "away", "wrap"];
const snapshot = () => Object.fromEntries(SHARED.map((k) => [k, JSON.stringify(S[k])]));
let synced = snapshot();
function save() {
  try {
    const stored = JSON.parse(localStorage.getItem(KEY) || "{}"), next = snapshot();
    for (const k of SHARED) {
      if (k in stored && next[k] === synced[k]) continue;
      if (k === "drafts") stored[k] = { ...(stored[k] || {}), [DEV]: S.drafts?.[DEV] || {} };
      else stored[k] = S[k];
    }
    localStorage.setItem(KEY, JSON.stringify(stored));
    synced = next;
  } catch {}
}
function freshState() { return { notes: SEED.map((n) => { const s = BOOKS[n.book].sent[n.p], r = s[n.s ?? 0]; let a = r.a, b = r.b; if (n.size === "word") { while (clean(BOOKS[n.book].tok[a].text) !== n.word) a++; b = a; } if (n.size === "argument") { a = s[0].a; b = s.at(-1).b; } return { links: [], q: "", body: "", ...n, a, b }; }), hl: [BOOKS.darwin.sent[1][0], BOOKS.darwin.sent[2][3]].map((r) => ({ ...r, book: "darwin", color: 0 })), places: { darwin: { i: BOOKS.darwin.para[2].a, dev: "mac" }, malthus: { i: 0, dev: "iphone" }, growth: { i: 0, dev: "ipad" } }, theme: "light", type: 1, ...learnState() }; }
let H = null, V = {}, timer = 0, run = 0, ready = Promise.resolve();
const B = () => BOOKS[S.book], T = () => B().tok, noteById = (id) => S.notes.find((n) => n.id === id), pdf = () => FORMAT[S.book] === "pdf";

/* ---------- Your notes come first ---------- */
const termsIn = (text) => new Set(text.split(/[\s—]+/).map((w) => TERMS[clean(w)]).filter(Boolean));
// a note that says what the word means beats one that only mentions it
const explains = (n, t) => n.size !== "word" && n.body.split(/\s+/).slice(0, 3).some((w) => TERMS[clean(w)] === t) && /\b(mean|means|is|whatever|also|covers|includes|counts)\b/i.test(n.body);
const STOP = new Set("the a an and or of to in is are was it its that this for not no with as at by be on so but he she they you we his their have has can will more than from what which who when all any one some just mean means may said should those these other".split(" "));
const stems = (t) => new Set(t.split(/[^\p{L}]+/u).map((w) => w.toLowerCase()).filter((w) => w.length > 2 && !STOP.has(w)).map((w) => w.slice(0, 5)));
const inCommon = (sel, text) => [...stems(text)].filter((w) => sel.has(w)).length;
function cueFor(n, sel) { // the part of the note's own passage that touches this one
  const t = BOOKS[n.book].tok[n.a], best = BOOKS[n.book].paras[t.p].s[t.s].p.map(([q]) => { const at = [...sel].findIndex((w) => stems(q).has(w)); return { q, k: inCommon(sel, q), at }; }).sort((a, b) => b.k - a.k || a.at - b.at)[0]; return best?.k ? `“${cutText(best.q, 46)}”` : "";
}
function related(x) {
  const sel = stems(textOf(S.book, x.a, x.b));
  const want = termsIn(textOf(S.book, x.a, x.b)), here = S.notes.filter((n) => n.book === S.book && n !== x.note && n.a <= x.b && n.b >= x.a);
  const linked = new Set([...here, x.note].filter(Boolean).flatMap((n) => n.links));
  return S.notes.filter((n) => n !== x.note).map((n) => {
    const shared = [...termsIn([textOf(n.book, n.a, n.b), n.q, n.body].join(" "))].filter((t) => want.has(t)), isHere = here.includes(n), own = shared.find((t) => explains(n, t)), close = Math.min(5, inCommon(sel, textOf(n.book, n.a, n.b)));
    return { n, why: isHere ? "You wrote this here" : linked.has(n.id) ? "You connected these" : shared.length || close > 2 ? cueFor(n, sel) || `Also about “${shared[0]}”` : "", score: (isHere ? 20 : 0) + (linked.has(n.id) ? 10 : 0) + (own ? 3 : 0) + (shared.length || close > 2 ? shared.length + close : 0) };
  }).filter((r) => r.score).sort((a, b) => b.score - a.score).slice(0, 3);
}
const saying = (n) => (n.size === "word" ? `${bare(textOf(n.book, n.a, n.b))}: ${n.gloss || n.body}` : n.body);
const whereIs = (n) => (n.book === S.book ? "This book" : BOOKS[n.book].short);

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
  pdfDoc ||= await lib.getDocument("/origin.pdf").promise; if (id !== run) return;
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
    const inner = h(pdf() ? "div" : "span", { class: "inner" + (cls === "main" ? " has-shut" : "") }, kids);
    if (pdf()) {
      const P = p.P, side = small() ? 14 : P.left, host = h("div", { class: `pcut ui ${cls}`, style: `left:${side}px;width:${P.W - side * 2}px`, "aria-live": "polite" }, inner);
      const c = { ...p, order, host, fresh: true, inner }; P.box.append(host); P.cuts.push(c); return c;
    }
    const t = T()[p.i], host = h("span", { class: `unfold ui ${cls}`, "aria-live": "polite" }, inner), c = { ...p, host, inner };
    let spot = t.sp || t.el; if (order) while (spot.nextElementSibling?.matches(".unfold, .pad")) spot = spot.nextElementSibling; // the footer sits below a step that ends on the same word
    spot.after(host); // what follows starts again at the left margin, like any new line
    if (!still) host.animate([{ height: "0px" }, { height: host.offsetHeight + "px" }], { duration: MS, delay, easing: EASE, fill: "backwards" });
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
  const done = () => { c.host.remove(); c.padEl?.remove(); placeNums(); }; if (still) return done();
  const tall = c.host.offsetHeight; c.host.style.display = "none"; const was = plan(c.i); c.host.style.display = ""; c.lh = was.lh; // where the next words sat before, so closing ends exactly there
  if (was.step) { c.padEl = h("span", { class: "pad", style: `width:${was.pad}px` }); c.host.after(c.padEl); }
  c.host.style.pointerEvents = "none";
  c.host.animate([{ height: tall + "px", marginBottom: "0px", opacity: 1 }, { height: "0px", marginBottom: -c.lh + "px", opacity: 0 }], { duration: 260, easing: EASE, fill: "forwards" }).onfinish = done;
}
function inView(c) {
  const v = V.scroll.getBoundingClientRect(), top = c.P ? c.P.box.getBoundingClientRect().top + parseFloat(c.host.style.top) : c.host.getBoundingClientRect().top;
  const tall = c.P ? c.host.offsetHeight + 16 : c.inner.offsetHeight + 20, over = top + tall + 14 - v.bottom + (V.leafed ? 30 : 0), room = Math.min(T()[c.i].el.getBoundingClientRect().top, top) - v.top - (phone() ? 96 : 60);
  if (over > 0) setTimeout(() => V.scroll.scrollBy({ top: Math.min(over, Math.max(0, room)), behavior: still ? "auto" : "smooth" }), c.P || V.leafed ? 60 : 0);
}

/* ---------- EPUB on the phone: screens you turn ---------- */
// how far down the page something is, even while the page is still growing out of its cover
const down = (y) => { const o = V.page.getBoundingClientRect(); return (y - o.top) / (o.width / V.page.offsetWidth || 1); };
const topOf = (i) => down(T()[i].el.getBoundingClientRect().top);
function leaves() {
  const room = V.scroll.clientHeight - V.leaf.offsetTop - 60, t = T(), o = V.page.getBoundingClientRect().top; V.starts = [0]; let from = 0, y = null;
  t.forEach((x, i) => { const r = x.el.getBoundingClientRect(); if (y != null && Math.abs(r.top - y) < 6) return; y = r.top; if (r.bottom - o - from > room) { V.starts.push(i); from = r.top - o; } });
  V.at = 0; layLeaf(); V.watch = new ResizeObserver(layLeaf); V.watch.observe(V.page);
}
function layLeaf() {
  const up = V.lift, k = up ? up.to : V.at, lead = (i) => topOf(i) - (i === B().para[T()[i].p].a ? 14 : 3), top = up ? lead(up.a) : k ? lead(V.starts[k]) : 0, last = k === V.starts.length - 1, end = last ? down(V.page.lastElementChild.getBoundingClientRect().bottom) : lead(V.starts[k + 1]);
  V.page.style.marginTop = -top + "px"; V.leaf.style.height = Math.max(0, end - top) + "px"; V.leafNo.textContent = `${V.at + 1} of ${V.starts.length}`;
}
/* An argument that runs over the page edge: start the page at that paragraph, so its steps are never on a page you can’t see. */
function lift(r) { if (!V.leafed) return; const next = r && leafOf(r.a) !== leafOf(r.b) ? { a: r.a, to: leafOf(r.b) } : null; if (next?.a === V.lift?.a) return; V.lift = next; layLeaf(); V.scroll.scrollTop = 0; }
const leafOf = (i) => V.starts.findLastIndex((s) => s <= i);
function turn(to, fast) {
  if (V.lift) drop();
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
  if (el.closest?.(".echo")) return true; const num = el.closest?.(".num"); if (num) { toggleStep(+num.dataset.s); return true; }
  const n = noteAt(el); if (n) { openNote(n); return true; } if (H) { drop(); return true; } return false;
}
const under = (x, y) => { const e = document.elementFromPoint(x, y)?.closest?.("[data-i]"); return e ? +e.dataset.i : -1; };
function near(x, y) {
  const i = under(x, y); if (i >= 0) return i; let best = -1, low = 1e9;
  T().forEach((t, k) => { for (const e of [t.el, t.front]) { if (!e) continue; const r = e.getBoundingClientRect(), dy = y < r.top ? r.top - y : y > r.bottom ? y - r.bottom : 0, dx = x < r.left ? r.left - x : x > r.right ? x - r.right : 0, d = dy * 5 + dx; if (d < low) { low = d; best = k; } } }); return best;
}
function pdfMouse() { // a PDF page is a picture, so selecting is ours to do
  let s = null;
  V.scroll.addEventListener("mousedown", (e) => { if (e.button || e.target.closest(".ui,.num,.tick")) return; s = { x: e.clientX, y: e.clientY, i: near(e.clientX, e.clientY), on: false }; });
  V.scroll.addEventListener("mousemove", (e) => { if (!s) return; if (!s.on && Math.hypot(e.clientX - s.x, e.clientY - s.y) < 4) return; if (!s.on) { if (H) drop(true); s.on = true; } s.z = near(e.clientX, e.clientY); paint(Math.min(s.i, s.z), Math.max(s.i, s.z)); });
  V.scroll.addEventListener("mouseup", (e) => { const was = s; s = null; if (e.target.closest(".ui")) return; if (was?.on) return select(was.i, was.z); if (e.detail === 2) { const i = under(e.clientX, e.clientY); if (i >= 0) return select(i, i); } if (e.detail < 2) pressed(e.target); });
}
function phoneInput() {
  let hold = 0, from = -1, to = -1, x = 0, y = 0, on = false, moved = false, finger, target; const el = V.scroll;
  el.addEventListener("pointerdown", (e) => {
    if (e.target.closest(".ui") || e.button || target) return; target = e.target; finger = e.pointerId; x = e.clientX; y = e.clientY; on = moved = false;
    hold = setTimeout(() => { const i = under(x, y); if (i < 0) return; if (H) drop(true); on = true; from = to = i; paint(i, i); navigator.vibrate?.(8); }, 320);
  });
  el.addEventListener("pointermove", (e) => { if (!target || e.pointerId !== finger) return; if (!on) { if (Math.hypot(e.clientX - x, e.clientY - y) > 8) { moved = true; clearTimeout(hold); } return; } const i = under(e.clientX, e.clientY); if (i >= 0 && i !== to) { to = i; paint(Math.min(from, to), Math.max(from, to)); } });
  const end = (e) => {
    if (!target || e.pointerId !== finger) return; clearTimeout(hold); const t = target; target = null; if (on) { on = false; return select(from, to); } if (e.type === "pointercancel") return;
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
  size ||= one ? (b - a < 4 && b - a < s.b - s.a ? "word" : "sentence") : "argument"; const again = H; drop(true); if (!again) hold();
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
function paint(a, b, cls = "sel") { T().forEach((t, i) => { if (!t.el) return; t.el.classList.toggle(cls + "-end", i === b); t.el.classList.toggle(cls, i >= a && i <= b); t.front?.classList.toggle(cls, i >= a && i <= b); t.sp?.classList.toggle(cls, i >= a && i < b); }); }
