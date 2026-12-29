"use strict";
const $ = (s, r = document) => r.querySelector(s);
const EASE = "cubic-bezier(.2,.8,.2,1)";
const still = matchMedia("(prefers-reduced-motion:reduce)").matches;
const narrow = matchMedia("(max-width:760px)");
const COLORS = ["#F2C94C", "#6FCF97", "#56CCF2", "#F28FB1", "#BB6BD9", "#F2994A"];
const BLURB = {
  line: "The page opens at the line and closes again when you’re done.",
  margin: "The page never moves. Help sits next to the line.",
  desk: "Lift a passage out and work on it next to the book. Drop one note on another to connect them.",
};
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
    if (k === "class") e.className = v;
    else if (k === "html") e.innerHTML = v;
    else if (k.startsWith("on")) e.addEventListener(k.slice(2), v);
    else e.setAttribute(k, v === true ? "" : v);
  }
  e.append(...kids.flat().filter((x) => x != null && x !== false));
  return e;
}

/* ---------- Text as tokens, so a selection is always a range of words ---------- */
for (const b of Object.values(BOOKS)) {
  b.tok = []; b.para = []; b.sent = [];
  b.paras.forEach((para, p) => {
    b.sent[p] = []; const first = b.tok.length;
    para.s.forEach((s, si) => {
      const a = b.tok.length;
      for (const piece of s.t.match(/[^\s—]+—?/g)) b.tok.push({ p, s: si, text: piece, join: piece.endsWith("—") });
      b.sent[p][si] = { a, b: b.tok.length - 1 };
    });
    b.para[p] = { a: first, b: b.tok.length - 1 };
  });
}
const clean = (t) => t.toLowerCase().replace(/^[^\p{L}]+|[^\p{L}]+$/gu, "");
const textOf = (book, a, b) => BOOKS[book].tok.slice(a, b + 1).map((t) => t.text + (t.join ? "" : " ")).join("").trim();
const bare = (t) => t.replace(/^[^\p{L}]+|[^\p{L}]+$/gu, "");
const cut = (t, n) => (t.length > n ? t.slice(0, n).replace(/\s+\S*$/, "") + "…" : t);

/* ---------- State ---------- */
const KEY = "reader-redesign-1";
const seed = () => SEED_NOTES.map((n) => { const r = BOOKS[n.book].sent[n.p][n.s]; return { ...n, a: r.a, b: r.b, links: [] }; });
let S = { design: "line", device: "mac", theme: matchMedia("(prefers-color-scheme:dark)").matches ? "dark" : "light", book: "darwin", notes: seed(), hl: [] };
try { S = { ...S, ...JSON.parse(localStorage.getItem(KEY) || "{}") }; } catch {}
const hash = location.hash.slice(1).split("-");
if (BLURB[hash[0]]) S.design = hash[0];
if (["mac", "phone"].includes(hash[1])) S.device = hash[1];
if (["light", "dark"].includes(hash[2])) S.theme = hash[2];
const save = () => { try { localStorage.setItem(KEY, JSON.stringify(S)); } catch {} };
let H = null;            // the help that is open: { a, b, size, phase, anchor, word, note, q, body }
let V = {};              // the mounted view
let D = { pos: {} };     // desk card positions the user chose
let timer = 0;
const B = () => BOOKS[S.book];
const T = () => B().tok;
const noteById = (id) => S.notes.find((n) => n.id === id);
const phone = () => S.device === "phone";

/* ---------- Your notes come first ---------- */
const termsIn = (text) => new Set(text.split(/[\s—]+/).map((w) => TERMS[clean(w)]).filter(Boolean));
function related(x) {
  if (!x) return [];
  const want = termsIn(textOf(S.book, x.a, x.b));
  const here = S.notes.filter((n) => n.book === S.book && n !== x.note && n.a <= x.b && n.b >= x.a);
  const linked = new Set([...here, x.note].filter(Boolean).flatMap((n) => n.links));
  return S.notes.filter((n) => n !== x.note).map((n) => {
    const shared = [...termsIn([textOf(n.book, n.a, n.b), n.q, n.body].join(" "))].filter((t) => want.has(t));
    const isHere = here.includes(n);
    return { n, why: isHere ? "You wrote this here" : linked.has(n.id) ? "You connected these" : shared.length ? `Also about “${shared[0]}”` : "", score: (isHere ? 20 : 0) + (linked.has(n.id) ? 10 : 0) + shared.length };
  }).filter((r) => r.score).sort((a, b) => b.score - a.score).slice(0, 3);
}
const saying = (n) => (n.size === "word" ? `${bare(textOf(n.book, n.a, n.b))}: ${n.gloss || n.body}` : n.body);
const whereIs = (n) => (n.book === S.book ? B().chapter : BOOKS[n.book].short);

/* ---------- Mounting ---------- */
function mount(dir) {
  clearTimeout(timer); H = null; D = { pos: {} };
  document.documentElement.dataset.theme = S.theme;
  if (narrow.matches) S.device = "phone";
  document.querySelectorAll("[data-design]").forEach((b) => b.setAttribute("aria-pressed", b.dataset.design === S.design));
  document.querySelectorAll("[data-device]").forEach((b) => b.setAttribute("aria-pressed", b.dataset.device === S.device));
  $("#theme").textContent = S.theme === "dark" ? "Light" : "Dark";
  $("#blurb").textContent = BLURB[S.design] + (phone() ? " Hold a word to select. Tap the page for controls." : " Double-click a word or drag across text.") + " Replies are scripted.";
  const book = B();
  const page = h("article", { class: "page" }, h("p", { class: "eyebrow" }, book.chapter), h("h1", {}, book.heading));
  book.paras.forEach((para, p) => {
    const el = h("p", { class: "para" });
    para.s.forEach((_, s) => {
      const span = h("span", { class: "s" });
      for (let i = book.sent[p][s].a; i <= book.sent[p][s].b; i++) {
        const t = book.tok[i];
        t.el = h("span", { class: "w", "data-i": i }, t.text); t.sp = t.join ? null : h("span", { class: "sp", "data-i": i }, " ");
        span.append(t.el); if (t.sp) span.append(t.sp);
      }
      el.append(span);
    });
    page.append(el); book.para[p].el = el;
  });
  const wire = svgWire(), margin = h("div", { class: "margin ui" });
  if (S.design === "margin" && !phone()) page.append(wire, margin);
  const scroll = h("div", { class: "scroll" }, page), body = h("div", { class: "body" }, scroll);
  const title = h("button", { class: "title", "aria-haspopup": "menu", onclick: (e) => bookMenu(e.currentTarget) }, book.title, h("span", { html: ICON.down }));
  const win = h("section", { class: `win ${S.device} d-${S.design}`, "aria-label": `${book.title}, ${S.device}` },
    h("div", { class: "bar" }, !phone() && h("span", { class: "lights", html: "<i></i><i></i><i></i>" }), title, h("button", { class: "ctl", onclick: openNotes }, "Notes")), body);
  if (phone()) win.append(h("div", { class: "status" }, h("span", {}, "9:41"), h("span", { html: ICON.battery })));
  V = { win, body, scroll, page, wire, margin };
  if (S.design === "desk") {
    if (phone()) {
      V.deck = h("div", { class: "deck" }); V.grab = h("button", { class: "grab" });
      V.tray = h("div", { class: "tray ui" }, V.grab, V.deck); win.append(V.tray); trayDrag();
    } else {
      V.dwire = svgWire(); V.desk = h("aside", { class: "desk ui", "aria-label": "Desk" }, V.dwire); body.append(V.desk); V.cards = new Map();
    }
  }
  if (S.design === "margin" && phone()) {
    V.grab = h("div", { class: "grab" }); V.sheetIn = h("div", { class: "inner" });
    V.sheet = h("div", { class: "sheet ui", "aria-live": "polite" }, V.grab, V.sheetIn); win.append(V.sheet); sheetDrag();
  }
  $("#stage").replaceChildren(win);
  if (dir && !still) win.animate([{ opacity: .3 }, { opacity: 1 }], { duration: 220 });
  phone() ? phoneInput() : macInput();
  marks(); refresh(true); save();
}
const svgWire = () => { const s = document.createElementNS("http://www.w3.org/2000/svg", "svg"); s.setAttribute("class", "wire"); s.setAttribute("aria-hidden", "true"); return s; };

/* ---------- Selecting ---------- */
function macInput() {
  V.scroll.addEventListener("mouseup", (e) => {
    if (e.target.closest(".ui")) return;
    const g = getSelection();
    if (!g.isCollapsed && g.rangeCount) {
      const r = g.getRangeAt(0), hit = T().map((t, i) => (r.intersectsNode(t.el) && covers(r, t.el) ? i : -1)).filter((i) => i >= 0);
      g.removeAllRanges();
      if (hit.length) return select(hit[0], hit[hit.length - 1]);
    }
    const n = noteAt(e.target);
    if (n) return openNote(n);
    if (H) close();
  });
}
function covers(r, el) { // ignore words the drag only touched at an edge
  const w = document.createRange(); w.selectNodeContents(el);
  return r.compareBoundaryPoints(Range.END_TO_START, w) < 0 && r.compareBoundaryPoints(Range.START_TO_END, w) > 0;
}
function phoneInput() {
  let hold = 0, from = -1, to = -1, x = 0, y = 0, on = false, moved = false, target;
  const at = (cx, cy) => { const el = document.elementFromPoint(cx, cy)?.closest?.("[data-i]"); return el ? +el.dataset.i : -1; };
  const el = V.scroll;
  el.addEventListener("pointerdown", (e) => {
    if (e.target.closest(".ui") || e.button) return;
    target = e.target; x = e.clientX; y = e.clientY; on = moved = false; from = -1;
    hold = setTimeout(() => { const i = at(x, y); if (i < 0) return; if (H) close(); on = true; from = to = i; paint(i, i); navigator.vibrate?.(8); }, 320);
  });
  el.addEventListener("pointermove", (e) => {
    if (!target) return;
    if (!on) { if (Math.hypot(e.clientX - x, e.clientY - y) > 8) { moved = true; clearTimeout(hold); } return; }
    const i = at(e.clientX, e.clientY); if (i >= 0 && i !== to) { to = i; paint(Math.min(from, to), Math.max(from, to)); }
  });
  const end = (e) => {
    clearTimeout(hold); if (!target) return; const t = target; target = null;
    if (on) { on = false; return select(from, to); }
    if (moved || e.type === "pointercancel") return;
    const n = noteAt(t); if (n) return openNote(n);
    if (H) return close();
    V.win.classList.toggle("chrome");
  };
  el.addEventListener("pointerup", end); el.addEventListener("pointercancel", end);
  el.addEventListener("touchmove", (e) => { if (on) e.preventDefault(); }, { passive: false });
  el.addEventListener("contextmenu", (e) => e.preventDefault());
}
const noteAt = (el) => {
  const tick = el.closest?.(".tick"); if (tick) return noteById(tick.dataset.note);
  const w = el.closest?.(".kept"); if (!w) return null;
  return S.notes.filter((n) => n.book === S.book && n.size !== "argument" && n.a <= +w.dataset.i && n.b >= +w.dataset.i).sort((a, b) => a.b - a.a - (b.b - b.a))[0];
};
function select(a, b, size) {
  if (a > b) [a, b] = [b, a];
  const t = T(), one = t[a].p === t[b].p && t[a].s === t[b].s, s = B().sent[t[a].p][t[a].s];
  size ||= one ? (b - a < 4 && b - a < s.b - s.a ? "word" : "sentence") : "argument";
  drop(); H = { anchor: a, phase: "select", size, word: size === "word" ? { a, b } : null, p: t[a].p };
  if (size === "argument") { // the paragraph that holds most of the selection
    const count = {}; for (let i = a; i <= b; i++) count[t[i].p] = (count[t[i].p] || 0) + 1;
    H.p = +Object.entries(count).sort((m, n) => n[1] - m[1])[0][0]; H.anchor = Math.max(a, B().para[H.p].a);
  }
  snap(); show();
}
function snap() {
  const t = T()[H.anchor];
  if (H.size === "sentence") Object.assign(H, B().sent[t.p][t.s]);
  else if (H.size === "argument") { const r = B().para[H.p]; H.a = r.a; H.b = r.b; }
  else {
    if (!H.word) { // narrowing from a sentence: land on the hardest word we know
      const r = B().sent[t.p][t.s]; let i = r.a; while (i < r.b && !GLOSS[clean(T()[i].text)]) i++;
      H.word = { a: i, b: i };
    }
    Object.assign(H, H.word);
  }
  paint(H.a, H.b);
}
function paint(a, b, cls = "sel") {
  T().forEach((t, i) => { t.el.classList.toggle(cls, i >= a && i <= b); t.sp?.classList.toggle(cls, i >= a && i < b); });
}
function resize(size) {
  if (H.size === size) return;
  H.size = size; H.note = null; H.q = H.body = undefined; snap(); H.phase === "select" ? show() : ask();
}
function ask() {
  clearTimeout(timer); H.phase = "think"; show();
  timer = setTimeout(() => {
    V.win.querySelectorAll(".think").forEach((e) => e.classList.add("done"));
    timer = setTimeout(() => { H.phase = "answer"; show(); }, still ? 0 : 380);
  }, 1250);
}
function drop() { clearTimeout(timer); clearHelp(); H = null; }
function close() { drop(); paint(-1, -2); refresh(); }

/* ---------- What help says ---------- */
const btn = (label, fn, cls = "quiet") => h("button", { class: cls, onclick: fn }, label);
const more = () => h("button", { class: "quiet more", "aria-label": "More", "aria-haspopup": "menu", html: ICON.dots, onclick: (e) => moreMenu(e.currentTarget) });
const shut = () => h("button", { class: "shut", "aria-label": "Close", html: ICON.x, onclick: close });
const mineRow = (r) => h("button", { class: "mine", onclick: () => peek(r.n) }, cut(saying(r.n), 110), h("small", {}, [r.why, whereIs(r.n)].join(" · ")));
const sizes = () => h("div", { class: "sizes" }, h("span", {}, "Explain the"), ["word", "sentence", "argument"].map((s) => h("button", { "aria-pressed": H.size === s, onclick: () => resize(s) }, s)));
const glossOf = (x) => { const k = clean(textOf(S.book, x.a, x.b)); return GLOSS[k] ? [k, GLOSS[k]] : null; };

function content({ notes = true, src = false } = {}) {
  const out = [], quote = textOf(S.book, H.a, H.b);
  if (src) out.push(h("div", { class: "src" }, h("span", {}, H.size === "word" ? inSentence() : quote)));
  if (H.phase === "select") {
    if (notes) out.push(...related(H).map(mineRow));
    out.push(h("div", { class: "acts" }, btn(ACTION[H.size], ask, "primary"), more()));
  } else if (H.phase === "think") {
    out.push(h("div", { class: "think", role: "status" }, h("span", { html: RIBBON }), LOOKING[H.size]));
  } else if (H.phase === "answer") out.push(...answer(quote, src));
  else if (H.phase === "write") out.push(writing());
  else if (H.phase === "note") out.push(...noteView(H.note));
  return out;
}
function inSentence() { // a word card shows the sentence the word came from
  const t = T()[H.a], r = B().sent[t.p][t.s], from = Math.max(r.a, H.a - 9), cutAt = Math.min(r.b, H.b + 12);
  return [from > r.a && "… ", textOf(S.book, from, H.a - 1) + " ", h("b", {}, textOf(S.book, H.a, H.b)), " " + textOf(S.book, H.b + 1, cutAt), cutAt < r.b && " …"].filter(Boolean);
}
function answer(quote, onDesk) {
  const foot = h("div", { class: "foot" });
  let main;
  if (H.size === "word") {
    const g = glossOf(H);
    if (!g) {
      main = h("div", { class: "answer gloss" }, h("p", {}, `This prototype has no reply for “${bare(quote)}.” Try “dearth” or “progeny,” or go wider.`));
      foot.append(sizes()); return [main, foot];
    }
    main = h("div", { class: "answer gloss" }, h("p", {}, h("b", {}, bare(quote)), ": ", g[1][0]), h("p", {}, g[1][1]));
    foot.append(btn("Keep", () => keep({ gloss: g[1][0], body: "", q: "" }), "primary"));
  } else if (H.size === "sentence") {
    const t = T()[H.a];
    main = h("div", { class: "answer" }, B().paras[t.p].s[t.s].p.map(([q, plain]) => h("div", { class: "piece" }, h("q", {}, q), plain)));
    foot.append(btn("Write it in my words", write, "primary"));
  } else {
    const steps = B().paras[H.p].a;
    main = onDesk ? h("p", {}, `${steps.length} steps`) : S.design === "line" ? null : h("div", { class: "answer" }, steps.map((s, i) => stepRow(s, i)));
    foot.append(btn("Write it in my words", write, "primary"));
  }
  foot.append(sizes());
  return [main, foot].filter(Boolean);
}
function stepRow([text, s], i) {
  const r = B().sent[H.p][s], on = () => { paint(r.a, r.b, "lit"); if (V.mcard) drawWire(r.a); }, off = () => { paint(-1, -2, "lit"); if (V.mcard && H) drawWire(H.a); };
  return h("button", { class: "step", onmouseenter: on, onmouseleave: off, onfocus: on, onblur: off, onclick: () => { on(); reveal(r.a); } }, h("i", {}, i + 1), h("span", {}, text));
}
const defaultQ = () => ({ word: `What does “${bare(textOf(S.book, H.a, H.b))}” mean here?`, sentence: "What is this sentence saying?", argument: "How does this argument work?" })[H.size];
function write() { H.phase = "write"; H.q ??= H.note ? H.note.q : defaultQ(); H.body ??= H.note ? H.note.body : ""; show(); V.win.querySelector(".write textarea")?.focus({ preventScroll: true }); }
function writing() {
  const ok = h("button", { class: "primary", disabled: !H.body.trim(), onclick: () => keep({ q: H.q.trim(), body: H.body.trim() }) }, "Keep");
  const area = h("textarea", { rows: 3, "aria-label": "In your own words", placeholder: "In your own words", oninput: (e) => { H.body = e.target.value; ok.disabled = !H.body.trim(); }, onkeydown: (e) => { if (e.key === "Enter" && (e.metaKey || e.ctrlKey) && H.body.trim()) ok.click(); } });
  const q = h("input", { "aria-label": "Your question", oninput: (e) => { H.q = e.target.value; } });
  area.value = H.body; q.value = H.q;
  return h("div", { class: "writing" }, h("div", { class: "write" }, q, area), h("div", { class: "foot" }, ok, btn(H.note ? "Cancel" : "Back", () => { if (H.note) return openNote(H.note); H.phase = H.asked === false ? "select" : "answer"; show(); })));
}
function yours(n) {
  return h("div", { class: "yours" }, n.size === "word" ? [h("b", {}, bare(textOf(n.book, n.a, n.b))), ": " + (n.gloss || ""), n.body && h("div", {}, n.body)] : [n.q && h("div", { class: "q" }, n.q), n.body]);
}
function noteView(n) {
  const links = n.links.map(noteById).filter(Boolean);
  return [yours(n), links.length > 0 && h("div", { class: "linked" }, h("span", {}, "Connected"), links.map((m) => mineRow({ n: m, why: cut(textOf(m.book, m.a, m.b), 44) }))), noteActs(n)];
}
const noteActs = (n) => h("div", { class: "acts note-acts" },
  btn("Edit", () => { if (!H || H.note !== n) { drop(); H = from(n); } H.q = n.q || defaultQ(); H.body = n.body; write(); }),
  btn("Connect", (e) => connectMenu(e.currentTarget, n)),
  btn("Delete", () => { S.notes = S.notes.filter((m) => m !== n); S.notes.forEach((m) => (m.links = m.links.filter((id) => id !== n.id))); save(); close(); marks(); refresh(); toast("Note deleted", () => { S.notes.push(n); n.links.forEach((id) => noteById(id)?.links.push(n.id)); save(); marks(); refresh(); }); }));
const from = (n) => ({ a: n.a, b: n.b, anchor: n.a, size: n.size, p: T()[n.a].p, word: n.size === "word" ? { a: n.a, b: n.b } : null, note: n, phase: "note" });
function keep(f) {
  let n = H.note;
  if (n) Object.assign(n, f); else { n = { id: "k" + Date.now().toString(36), book: S.book, a: H.a, b: H.b, size: H.size, links: [], ...f }; S.notes.push(n); }
  save(); D.from = V.cards?.get("work")?.at; D.fresh = n.id; close(); marks(n.id); refresh();
}
function openNote(n) {
  drop(); 
  if (S.design === "desk") { paint(n.a, n.b); return focusCard(n.id); }
  H = from(n); paint(n.a, n.b); show();
}

/* ---------- Showing help: this is where the three designs differ ---------- */
function show() {
  const picking = H.phase === "select"; V.win.dataset.size = H.size;
  if (S.design === "line") picking ? bubble() : unfold();
  else if (S.design === "margin") phone() ? sheet() : marginCard();
  else if (picking) { bubble(); refresh(); } else { V.bub?.remove(); V.bub = null; phone() ? tray() : deskWork(); }
}
function clearHelp() {
  V.bub?.remove(); V.bub = null; closeMenu(); clearNums(); paint(-1, -2, "lit");
  dropStrips(); if (V.fold) { const f = V.fold; V.fold = null; collapse(f); }
  if (V.mcard) { V.mcard.remove(); V.mcard = null; V.wire.replaceChildren(); }
  V.sheet?.classList.remove("open");
}
function refresh(first) { // resting state of each design
  if (S.design === "margin" && !phone()) layoutMargin();
  if (S.design === "desk") phone() ? tray(first) : desk(first);
}

function bubble() {
  V.bub?.remove(); dropStrips(); if (V.fold) { collapse(V.fold); V.fold = null; }
  const inner = content({ notes: !(S.design === "desk" && !phone()) });
  V.bub = h("div", { class: "bub ui" }, inner); V.page.append(V.bub);
  const a = box(H.a, H.b), H0 = V.bub.offsetHeight, W = V.bub.offsetWidth, view = V.scroll.scrollTop - V.page.offsetTop;
  const above = a.top - H0 - 9, top = above > view + 8 ? above : Math.min(a.bottom + 9, view + V.scroll.clientHeight - H0 - 14);
  V.bub.style.top = top + "px"; V.bub.style.left = Math.max(0, Math.min(a.left - 8, V.page.clientWidth - W)) + "px";
}
function box(a, b) { // selection rectangle in page coordinates
  const pr = V.page.getBoundingClientRect(), s = T()[a].el.getBoundingClientRect(), e = T()[b].el.getBoundingClientRect(), one = Math.abs(s.top - e.top) < 6;
  return { left: (one ? s.left : V.page.querySelector(".para").getBoundingClientRect().left) - pr.left, top: s.top - pr.top, bottom: e.bottom - pr.top, right: e.right - pr.left };
}

/* 1. In the line: the paragraph parts under the line you picked */
function unfold() {
  V.bub?.remove(); V.bub = null; clearNums();
  const arg = H.size === "argument", spot = arg ? (H.phase === "think" ? "above" : "below") + H.p : `t${lineEnd(H.b)}`;
  if (V.fold && V.fold.spot !== spot) { collapse(V.fold); V.fold = null; }
  const fill = () => V.fold.firstChild.replaceChildren(...content(), shut());
  if (!V.fold) {
    V.fold = h("span", { class: "unfold ui", "aria-live": "polite" }, h("span", { class: "inner has-shut" })); V.fold.spot = spot;
    grow(V.fold, () => { fill(); if (arg) B().para[H.p].el[H.phase === "think" ? "before" : "after"](V.fold); else { const t = T()[+spot.slice(1)]; (t.sp || t.el).after(V.fold); } }, 0);
  } else grow(V.fold, fill);
  if (arg && (H.phase === "answer" || H.phase === "write") && !H.note) { numbers(); strips(); } else dropStrips();
  if (!arg || H.phase !== "answer") inView(V.fold);
}
function strips() { // each step opens under the sentence that makes it
  if (V.strips?.length) return;
  const at = B().paras[H.p].a.map(([, s]) => lineEnd(B().sent[H.p][s].b));
  V.strips = B().paras[H.p].a.map((step, i) => {
    const el = h("span", { class: "unfold strip ui" }, h("span", { class: "inner" }, stepRow(step, i)));
    const t = T()[at[i]], prev = V.strips_last?.[at[i]]; (prev || t.sp || t.el).after(el); (V.strips_last ||= {})[at[i]] = el;
    if (!still) { const tall = el.offsetHeight; el.animate([{ height: "0px", opacity: 0 }, { height: tall + "px", opacity: 1 }], { duration: 360, delay: i * 110, easing: EASE, fill: "backwards" }); }
    return el;
  });
  V.strips_last = null;
}
function dropStrips() { V.strips?.forEach(collapse); V.strips = null; }
function lineEnd(i) {
  const t = T(), y = t[i].el.getBoundingClientRect().top; let j = i;
  while (t[j + 1] && t[j + 1].p === t[i].p && Math.abs(t[j + 1].el.getBoundingClientRect().top - y) < 6) j++;
  return j;
}
function grow(el, change, start) {
  const from = start ?? el.offsetHeight; el.getAnimations().forEach((a) => a.cancel()); change();
  const to = el.offsetHeight; if (!still && from !== to) el.animate([{ height: from + "px" }, { height: to + "px" }], { duration: 340, easing: EASE });
}
function collapse(el) {
  if (still) return el.remove();
  el.style.pointerEvents = "none";
  el.animate([{ height: el.offsetHeight + "px", opacity: 1 }, { height: "0px", opacity: 0 }], { duration: 260, easing: EASE, fill: "forwards" }).onfinish = () => el.remove();
}
function numbers() { const seen = {}; B().paras[H.p].a.forEach(([, s], i) => { if (seen[s]) return; seen[s] = 1; T()[B().sent[H.p][s].a].el.append(h("span", { class: "num", style: `animation-delay:${i * 90}ms` }, String(i + 1))); }); }
const clearNums = () => V.page?.querySelectorAll(".num").forEach((n) => n.remove());
function inView(el) { // scroll only as far as needed, and never push the selection off screen
  const r = el.getBoundingClientRect(), v = V.scroll.getBoundingClientRect(), h1 = el.firstChild.offsetHeight + 20;
  const over = r.top + h1 + 16 - v.bottom, room = T()[H.a].el.getBoundingClientRect().top - v.top - (phone() ? 60 : 24);
  if (over > 0) V.scroll.scrollBy({ top: Math.min(over, Math.max(0, room)), behavior: still ? "auto" : "smooth" });
}

/* 2. Beside the page */
function marginCard() {
  const inner = () => { V.mcard.classList.toggle("slim", H.phase === "select"); const c = content(); V.mcard.firstChild.replaceChildren(...c.filter(Boolean), ...(H.phase === "select" ? [] : [shut()])); };
  if (!V.mcard) { V.mcard = h("div", { class: "mcard", "aria-live": "polite" }, h("div", { class: "inner has-shut" })); inner(); V.margin.append(V.mcard); }
  else inner();
  layoutMargin(); drawWire(H.a, true);
}
const topOf = (i) => T()[i].el.getBoundingClientRect().top - V.page.getBoundingClientRect().top;
function layoutMargin() {
  V.rest ||= new Map();
  const shown = H?.phase === "select" ? related(H).map((x) => x.n) : [];
  const mine = S.notes.filter((n) => n.book === S.book && n !== H?.note && !shown.includes(n));
  for (const [id, el] of V.rest) if (!mine.some((n) => n.id === id)) { el.remove(); V.rest.delete(id); }
  const items = mine.map((n) => {
    let el = V.rest.get(n.id);
    if (!el) { el = h("button", { class: "rest", onclick: () => openNote(n), onmouseenter: () => paint(n.a, n.b, "wash"), onmouseleave: () => paint(-1, -2, "wash") }); V.rest.set(n.id, el); V.margin.append(el); if (D.fresh === n.id && !still) el.animate([{ transform: "scale(1.04)", opacity: .4 }, { transform: "none" }], { duration: 380, easing: EASE }); }
    el.replaceChildren(h("span", {}, saying(n)));
    return { el, want: topOf(n.a) - 2, h: el.offsetHeight };
  }).sort((a, b) => a.want - b.want);
  let low = -1e9, high = 1e9, pivot = 1e9;
  if (V.mcard) {
    const view = V.scroll.scrollTop - V.page.offsetTop, ch = V.mcard.offsetHeight; pivot = topOf(H.a) - 8;
    const top = Math.max(view + 10, Math.min(pivot, view + V.scroll.clientHeight - ch - 14));
    V.mcard.style.top = top + "px"; V.cardTop = top; high = top; low = top + ch;
  }
  for (const it of items.filter((i) => i.want < pivot).reverse()) { const y = Math.min(it.want, high - it.h - 10); it.y = y; high = y; }
  let floor = V.mcard ? low : -1e9;
  if (!V.mcard) items.forEach((it) => { it.y = Math.max(it.want, floor + 10); floor = it.y + it.h; });
  else items.filter((i) => i.want >= pivot).forEach((it) => { it.y = Math.max(it.want, floor + 10); floor = it.y + it.h; });
  items.forEach((it) => (it.el.style.top = it.y + "px"));
}
function drawWire(i, fresh) {
  const x1 = V.page.clientWidth - 340, x2 = V.page.clientWidth - 302, y1 = topOf(i) + T()[i].el.offsetHeight / 2, y2 = V.cardTop + 24;
  const p = document.createElementNS("http://www.w3.org/2000/svg", "path");
  p.setAttribute("d", `M${x1} ${y1}C${x1 + 22} ${y1} ${x2 - 22} ${y2} ${x2} ${y2}`); if (H.phase === "note" || H.phase === "write") p.setAttribute("class", "y");
  V.wire.replaceChildren(p); const len = p.getTotalLength();
  if (!still && (fresh || H.phase === "answer")) p.animate([{ strokeDasharray: len, strokeDashoffset: len }, { strokeDasharray: len, strokeDashoffset: 0 }], { duration: 260, easing: EASE });
}
function sheet() {
  const open = V.sheet.classList.contains("open"), fill = () => V.sheetIn.replaceChildren(...content().filter(Boolean));
  if (open) grow(V.sheetIn, fill); else { fill(); V.sheet.classList.add("open"); }
  clearNums(); if (H.phase === "answer" && H.size === "argument") numbers();
  keepAbove(V.sheet.offsetHeight);
}
function keepAbove(covered) { // leave the selection visible over a sheet
  const v = V.scroll.getBoundingClientRect(), a = T()[H.a].el.getBoundingClientRect(), b = T()[H.b].el.getBoundingClientRect();
  const over = b.bottom + 18 - (v.bottom - covered), room = a.top - v.top - 56;
  const by = room < 0 ? room : over > 0 ? Math.min(over, room) : 0;
  if (by) V.scroll.scrollBy({ top: by, behavior: still ? "auto" : "smooth" });
}
function sheetDrag() {
  let y = null;
  V.grab.addEventListener("pointerdown", (e) => { y = e.clientY; V.grab.setPointerCapture(e.pointerId); V.sheet.classList.add("drag"); });
  V.grab.addEventListener("pointermove", (e) => { if (y != null) V.sheet.style.transform = `translateY(${Math.max(-6, e.clientY - y)}px)`; });
  const end = (e) => { if (y == null) return; const d = e.clientY - y; y = null; V.sheet.classList.remove("drag"); V.sheet.style.transform = ""; if (d > 80) close(); };
  V.grab.addEventListener("pointerup", end); V.grab.addEventListener("pointercancel", end);
}

/* 3. On the desk */
function deskNotes() {
  const own = S.notes.filter((n) => n.book === S.book && n !== H?.note), rel = related(H).map((r) => r.n);
  const linked = own.flatMap((n) => n.links.map(noteById)).filter((n) => n && n !== H?.note);
  return { list: [...new Set([...rel, ...own, ...linked])], rel };
}
function deskCard(n) {
  const hot = H && related(H).find((r) => r.n === n);
  return [yours(n), h("span", { class: "where" }, [hot?.why, whereIs(n)].filter(Boolean).join(" · ")), n.book === S.book && noteActs(n)].filter(Boolean);
}
function deskWork() {
  const fresh = !V.cards.has("work");
  if (H.phase === "answer" && H.size === "argument") numbers(); else clearNums();
  desk(); V.desk.scrollTo({ top: 0, behavior: still ? "auto" : "smooth" });
  if (fresh && H.phase === "think") fly(V.cards.get("work").el, V.desk);
}
function desk(first) {
  const c = V.cards, { list, rel } = deskNotes(), want = new Map();
  if (H && H.phase !== "select") {
    want.set("work", () => [h("button", { class: "shut", style: "opacity:1", "aria-label": "Close", html: ICON.x, onclick: close }), ...content({ src: true })]);
    if (H.phase === "answer" && H.size === "argument") B().paras[H.p].a.forEach((s, i) => want.set("step" + i, () => [stepRow(s, i)]));
  }
  list.forEach((n) => want.set(n.id, () => deskCard(n)));
  for (const [k, card] of c) if (!want.has(k)) { c.delete(k); delete D.pos[k]; card.el.style.opacity = 0; card.el.style.pointerEvents = "none"; setTimeout(() => card.el.remove(), still ? 0 : 240); }
  V.desk.querySelector(".empty")?.remove();
  if (!want.size) V.desk.append(h("p", { class: "empty" }, "Passages you lift out of the book land here."));
  const W = V.desk.clientWidth, L = Math.min(310, Math.round(W * .54) - 20), R = Math.min(230, W - L - 56), xs = [18, 18 + L + 22], y = [18, 18];
  for (const [k, make] of want) {
    let card = c.get(k); const isNote = !!noteById(k), born = !card;
    if (born) { card = { el: h("div", { class: "dcard" + (isNote ? " note" : k === "work" ? " work" : ""), "data-k": k }) }; c.set(k, card); V.desk.append(card.el); dragCard(k, card); }
    card.el.replaceChildren(...make());
    const col = isNote ? (H && H.phase !== "select" ? 1 : y[1] < y[0] ? 1 : 0) : 0; card.el.style.width = (isNote ? (H && H.phase !== "select" ? R : col ? R : Math.min(L, 250)) : L) + "px";
    const tall = card.el.offsetHeight, at = D.pos[k] || { x: xs[col] + (/^step/.test(k) ? 0 : 0), y: y[col] };
    if (!D.pos[k]) y[col] += tall + (/^step|^work/.test(k) ? 22 : 16);
    if (born) { const s = k === D.fresh && D.from ? D.from : { x: at.x + (isNote ? 26 : 0), y: at.y + (/^step/.test(k) ? -16 : 0) }; card.el.style.transition = "none"; place(card, s); card.el.style.opacity = first || k === D.fresh ? 1 : 0; card.el.offsetWidth; card.el.style.transition = ""; if (/^step/.test(k)) card.el.style.transitionDelay = +k.slice(4) * 80 + "ms"; }
    place(card, at); card.el.style.opacity = 1; card.tall = tall;
  }
  D.from = null; V.edges = [];
  const steps = [...c.keys()].filter((k) => /^step/.test(k)); ["work", ...steps].reduce((p, k) => (p && V.edges.push([p, k, ""]), k), null);
  if (c.has("work")) rel.forEach((n) => V.edges.push(["work", n.id, "y"]));
  list.forEach((n) => n.links.forEach((id) => { if (n.id < id && c.has(id)) V.edges.push([n.id, id, "y"]); }));
  track();
}
function place(card, at) { card.at = at; card.el.style.transform = `translate(${at.x}px,${at.y}px)`; }
function track(ms = 700) { cancelAnimationFrame(V.raf); const end = performance.now() + ms, step = (t) => { if (!V.desk?.isConnected) return; wires(); if (t < end) V.raf = requestAnimationFrame(step); }; V.raf = requestAnimationFrame(step); }
function wires() {
  const o = V.desk.getBoundingClientRect(), sx = V.desk.scrollLeft, sy = V.desk.scrollTop, out = []; let max = 0;
  const rect = (k) => { const r = V.cards.get(k).el.getBoundingClientRect(); return { l: r.left - o.left + sx, r: r.right - o.left + sx, t: r.top - o.top + sy, b: r.bottom - o.top + sy }; };
  for (const [p, q, cls] of V.edges || []) {
    if (!V.cards.has(p) || !V.cards.has(q)) continue;
    let a = rect(p), b = rect(q), d;
    if (a.l > b.r || b.l > a.r) { if (a.l > b.r) [a, b] = [b, a]; const y1 = Math.max(a.t + 18, Math.min(a.b - 18, (b.t + b.b) / 2)), y2 = (b.t + b.b) / 2, m = Math.max(12, (b.l - a.r) / 2); d = `M${a.r} ${y1}C${a.r + m} ${y1} ${b.l - m} ${y2} ${b.l} ${y2}`; }
    else { if (a.t > b.t) [a, b] = [b, a]; const x1 = (a.l + a.r) / 2, x2 = (b.l + b.r) / 2, m = Math.max(6, (b.t - a.b) / 2); d = `M${x1} ${a.b}C${x1} ${a.b + m} ${x2} ${b.t - m} ${x2} ${b.t}`; }
    const e = document.createElementNS("http://www.w3.org/2000/svg", "path"); e.setAttribute("d", d); if (cls) e.setAttribute("class", cls); out.push(e);
  }
  for (const card of V.cards.values()) max = Math.max(max, card.at.y + (card.tall || 0) + 30);
  V.dwire.style.height = Math.max(max, V.desk.clientHeight) + "px"; V.dwire.replaceChildren(...out);
}
function dragCard(k, card) {
  let s = null, hit = null; const el = card.el;
  el.addEventListener("pointerdown", (e) => { if (e.button || e.target.closest("button,input,textarea")) return; s = { x: e.clientX, y: e.clientY, at: card.at, moved: false }; el.setPointerCapture(e.pointerId); });
  el.addEventListener("pointermove", (e) => {
    if (!s) return; const dx = e.clientX - s.x, dy = e.clientY - s.y;
    if (!s.moved && Math.hypot(dx, dy) < 4) return;
    s.moved = true; el.classList.add("lifted"); card.at = { x: s.at.x + dx, y: Math.max(4, s.at.y + dy) };
    el.style.transform = `translate(${card.at.x}px,${card.at.y}px) rotate(1.4deg)`; track(60);
    const over = noteById(k) && [...V.cards].find(([id, c]) => id !== k && noteById(id) && inside(c.el, e)); hit?.classList.remove("target"); hit = over ? over[1].el : null; hit?.classList.add("target"); s.over = over?.[0];
  });
  const end = () => {
    if (!s) return; const was = s; s = null; el.classList.remove("lifted"); hit?.classList.remove("target");
    if (!was.moved) { const n = noteById(k); if (n) n.book === S.book ? (paint(n.a, n.b), reveal(n.a)) : peek(n); return; }
    if (was.over) { const t = V.cards.get(was.over); D.pos[was.over] ||= t.at; D.pos[k] = { x: Math.max(6, t.at.x), y: t.at.y + t.el.offsetHeight + 24 }; link(noteById(k), noteById(was.over)); }
    else D.pos[k] = { x: Math.max(6, Math.min(V.desk.clientWidth - 90, card.at.x)), y: card.at.y };
    desk();
  };
  el.addEventListener("pointerup", end); el.addEventListener("pointercancel", end);
}
const inside = (el, e) => { const r = el.getBoundingClientRect(); return e.clientX > r.left && e.clientX < r.right && e.clientY > r.top && e.clientY < r.bottom; };
function focusCard(id) {
  if (phone()) { V.tray.classList.add("open"); const el = V.deck.querySelector(`[data-k="${id}"]`); if (el) V.deck.scrollTo({ left: el.offsetLeft - 24, behavior: "smooth" }); trayLabel(); return; }
  desk(); const c = V.cards.get(id); if (!c) return;
  V.desk.scrollTo({ top: c.at.y - 40, behavior: still ? "auto" : "smooth" });
  if (!still) c.el.animate([{ boxShadow: "0 0 0 0 var(--youline)" }, { boxShadow: "0 0 0 6px var(--youline)" }, { boxShadow: "0 0 0 0 transparent" }], { duration: 700 });
}
function fly(to, home) { // the passage leaves the page and becomes the card
  if (still) return;
  const w = V.win.getBoundingClientRect(), p = V.scroll.getBoundingClientRect(), a = T()[H.a].el.getBoundingClientRect(), b = T()[H.b].el.getBoundingClientRect(), one = Math.abs(a.top - b.top) < 6;
  const pr = V.page.querySelector(".para").getBoundingClientRect(), f = one ? { l: a.left, w: b.right - a.left } : { l: pr.left, w: pr.width };
  const hr = home.getBoundingClientRect(), at = phone() ? { x: 24, y: 40 } : to && V.cards.get("work").at, tw = to.offsetWidth, top = Math.max(a.top, p.top);
  const trayTop = phone() ? w.bottom - V.tray.offsetHeight : hr.top;
  const g = h("div", { class: "ghost" }, cut(textOf(S.book, H.a, H.b), 220)); V.win.append(g); to.style.visibility = "hidden";
  g.animate([
    { left: f.l - w.left - 14 + "px", top: top - w.top - 8 + "px", width: Math.max(f.w + 28, 90) + "px", height: Math.max(40, Math.min(b.bottom - top + 16, 260)) + "px", rotate: "0deg" },
    { rotate: "-2deg", offset: .45 },
    { left: hr.left - w.left + at.x + "px", top: trayTop - w.top + at.y + "px", width: tw + "px", height: Math.min(to.offsetHeight, 180) + "px", rotate: "0deg" },
  ], { duration: 520, easing: "cubic-bezier(.45,.05,.15,1)", fill: "forwards" }).onfinish = () => { to.style.visibility = ""; g.animate([{ opacity: 1 }, { opacity: 0 }], { duration: 120, fill: "forwards" }).onfinish = () => g.remove(); };
}
function tray(first) {
  const work = H && H.phase !== "select", { list } = deskNotes(), had = !!V.deck.querySelector(".work"), kids = [];
  const card = (k, cls, inner) => h("div", { class: "dcard " + cls, "data-k": k }, inner);
  if (work) {
    kids.push(card("work", "work", [h("button", { class: "shut", "aria-label": "Close", html: ICON.x, onclick: close }), ...content({ src: true })]));
    if (H.phase === "answer" && H.size === "argument") B().paras[H.p].a.forEach((s, i) => kids.push(card("step" + i, "", stepRow(s, i))));
  }
  list.forEach((n) => { const el = card(n.id, "note", deskCard(n)); if (n.book !== S.book) el.addEventListener("click", () => peek(n)); kids.push(el); });
  const keepLeft = V.deck.scrollLeft; V.deck.replaceChildren(...kids);
  V.deck.scrollLeft = work ? 0 : keepLeft;
  V.tray.classList.toggle("none", !kids.length);
  clearNums(); if (work && H.phase === "answer" && H.size === "argument") numbers();
  if (work) { V.tray.classList.add("open"); keepAbove(V.tray.offsetHeight); if (!had && H.phase === "think") fly(kids[0], V.tray); }
  else if (!D.fresh) V.tray.classList.remove("open");
  if (D.fresh) { focusCard(D.fresh); const tr = V.tray; setTimeout(() => { if (!H && V.tray === tr) { tr.classList.remove("open"); trayLabel(); } }, 1300); }
  trayLabel();
}
function trayLabel() { const n = V.deck.children.length; V.grab.textContent = V.tray.classList.contains("open") ? "" : `${n} ${n === 1 ? "note" : "notes"} on the desk`; V.grab.setAttribute("aria-label", V.tray.classList.contains("open") ? "Lower the desk" : "Raise the desk"); }
function trayDrag() {
  let y = null, d = 0;
  V.grab.addEventListener("pointerdown", (e) => { y = e.clientY; d = 0; V.grab.setPointerCapture(e.pointerId); });
  V.grab.addEventListener("pointermove", (e) => { if (y != null) d = e.clientY - y; });
  V.grab.addEventListener("pointerup", () => { y = null; });
  V.grab.addEventListener("click", () => { const open = V.tray.classList.contains("open"); if (Math.abs(d) > 12 && (d < 0) === open) return; V.tray.classList.toggle("open"); if (open && H) close(); trayLabel(); });
}

/* ---------- Marks that stay on the page ---------- */
function marks(fresh) {
  D.fresh = fresh || null; if (fresh) setTimeout(() => { if (D.fresh === fresh) D.fresh = null; }, 900);
  T().forEach((t) => { t.el.classList.remove("kept", "hl"); t.sp?.classList.remove("kept", "hl"); t.el.querySelector(".tick")?.remove(); t.el.style.background = ""; if (t.sp) t.sp.style.background = ""; });
  for (const x of S.hl.filter((x) => x.book === S.book)) for (let i = x.a; i <= x.b; i++) { const c = COLORS[x.color] + "61"; T()[i].el.style.background = c; if (T()[i].sp && i < x.b) T()[i].sp.style.background = c; }
  for (const n of S.notes.filter((n) => n.book === S.book)) {
    if (n.size !== "argument") for (let i = n.a; i <= n.b; i++) { T()[i].el.classList.add("kept"); if (i < n.b) T()[i].sp?.classList.add("kept"); }
    if (!(S.design === "margin" && !phone())) T()[n.b].el.append(h("button", { class: "tick" + (n.id === fresh ? " new" : ""), "data-note": n.id, "aria-label": "Your note: " + cut(saying(n), 60), onkeydown: (e) => { if (e.key === "Enter") openNote(n); } }, h("i")));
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
  const b = BOOKS[n.book], p = b.tok[n.a].p;
  const para = h("p", { class: "para" }); for (let i = b.para[p].a; i <= b.para[p].b; i++) { const t = b.tok[i], on = i >= n.a && i <= n.b; para.append(h("span", { class: on ? "wash" : "" }, t.text + (t.join ? "" : " "))); }
  panel("Your note", b.title, [h("p", { class: "meta" }, `${b.chapter} · ${b.author}`), h("h2", {}, b.heading), yours(n), para,
    h("div", { class: "acts" }, btn(n.book === S.book ? "Go to this line" : "Open this book", () => { closePeek(); go(n); }))]);
}
function openNotes() {
  const list = h("div"), input = h("input", { class: "find", type: "search", placeholder: "Search your notes", "aria-label": "Search your notes", oninput: () => fill() });
  const fill = () => {
    const q = input.value.trim().toLowerCase(), hit = S.notes.filter((n) => !q || [n.q, n.body, n.gloss, textOf(n.book, n.a, n.b), BOOKS[n.book].title].join(" ").toLowerCase().includes(q));
    list.replaceChildren(...Object.keys(BOOKS).flatMap((k) => { const g = hit.filter((n) => n.book === k).sort((a, b) => a.a - b.a); return g.length ? [h("p", { class: "group" }, BOOKS[k].title), ...g.map((n) => h("button", { class: "mine", onclick: () => { closePeek(); go(n, true); } }, saying(n), h("small", {}, n.size === "word" ? cut(textOf(k, BOOKS[k].sent[BOOKS[k].tok[n.a].p][BOOKS[k].tok[n.a].s].a, n.b), 60) : cut(textOf(k, n.a, n.b), 60))))] : []; }));
    if (!hit.length) list.append(h("p", { class: "meta" }, q ? `Nothing matches “${input.value.trim()}.”` : "No notes yet. Select something in the book to start."));
  };
  fill(); panel("Notes", "Notes", [input, list]); V.win.classList.remove("chrome"); if (!phone()) input.focus({ preventScroll: true });
}
function go(n, open) {
  const change = n.book !== S.book, was = { book: S.book, top: V.scroll.scrollTop };
  if (change) { S.book = n.book; mount(true); }
  reveal(n.a, !change); if (open) openNote(n); else { paint(n.a, n.b); }
  if (change) pill(`Back to ${BOOKS[was.book].short}`, () => { S.book = was.book; mount(true); V.scroll.scrollTop = was.top; });
}
function reveal(i, offer = true) {
  const v = V.scroll.getBoundingClientRect(), r = T()[i].el.getBoundingClientRect(), cover = phone() ? (V.sheet?.classList.contains("open") ? V.sheet.offsetHeight : V.tray?.classList.contains("open") ? V.tray.offsetHeight : 0) : 0;
  if (r.top > v.top + 40 && r.bottom < v.bottom - cover - 30) return;
  const top = V.scroll.scrollTop; V.scroll.scrollBy({ top: r.top - v.top - (phone() ? 90 : 150), behavior: still || !offer ? "auto" : "smooth" });
  if (offer && !H) pill("Back to where you were", () => V.scroll.scrollTo({ top, behavior: still ? "auto" : "smooth" }));
}
function pill(label, fn) { V.win.querySelector(".pill")?.remove(); const p = h("button", { class: "pill", onclick: () => { p.remove(); fn(); } }, label); V.win.append(p); }
function toast(label, undo) { V.win.querySelector(".toast,.pill")?.remove(); if (undo) { pill(label + " · Undo", undo); const p = V.win.querySelector(".pill"); setTimeout(() => p.remove(), 6000); return; } const t = h("div", { class: "toast", role: "status" }, label); V.win.append(t); setTimeout(() => t.remove(), 1800); }

/* ---------- Menus ---------- */
function menu(at, kids) {
  const again = V.menuAt === at; closeMenu(); if (again) return;
  V.menuAt = at; at.setAttribute("aria-expanded", "true"); V.menu = h("div", { class: "menu ui", role: "menu" }, kids); V.win.append(V.menu);
  const w = V.win.getBoundingClientRect(), r = at.getBoundingClientRect(), m = V.menu; m.style.maxWidth = Math.min(320, w.width - 24) + "px";
  m.style.left = Math.max(12, Math.min(r.left - w.left, w.width - m.offsetWidth - 12)) + "px";
  const under = r.bottom - w.top + 6; m.style.top = (under + m.offsetHeight < w.height - 10 ? under : Math.max(8, r.top - w.top - m.offsetHeight - 6)) + "px";
}
function closeMenu() { V.menu?.remove(); V.menuAt?.setAttribute("aria-expanded", "false"); V.menu = V.menuAt = null; }
const row = (label, sub, fn) => h("button", { class: "row", role: "menuitem", onclick: () => { closeMenu(); fn(); } }, label, sub && h("small", {}, sub));
const bookMenu = (at) => menu(at, Object.entries(BOOKS).map(([k, b]) => row(b.title, b.author, () => { if (k !== S.book) { S.book = k; mount(true); } })));
const moreMenu = (at) => menu(at, [
  h("div", { class: "dots" }, COLORS.map((c, i) => h("button", { style: `--c:${c}`, "aria-label": `Highlight ${["yellow", "green", "blue", "pink", "purple", "orange"][i]}`, onclick: () => { const same = S.hl.find((x) => x.book === S.book && x.a === H.a && x.b === H.b); S.hl = S.hl.filter((x) => x !== same); if (same?.color !== i) S.hl.push({ book: S.book, a: H.a, b: H.b, color: i }); save(); close(); marks(); } }))),
  row("Write a note", null, () => { H.asked = false; write(); }),
  row("Copy", null, () => { navigator.clipboard?.writeText(textOf(S.book, H.a, H.b)).then(() => toast("Copied"), () => toast("Couldn’t copy")); }),
]);
function connectMenu(at, n) {
  const others = S.notes.filter((m) => m !== n);
  menu(at, others.length ? others.map((m) => row(cut(saying(m), 60), `${n.links.includes(m.id) ? "Connected · choose to disconnect" : BOOKS[m.book].short}`, () => { link(n, m, true); if (H?.phase === "note") show(); refresh(); })) : [row("No other notes yet", null, () => {})]);
}
function link(a, b, toggle) {
  if (a.links.includes(b.id)) { if (!toggle) return; a.links = a.links.filter((x) => x !== b.id); b.links = b.links.filter((x) => x !== a.id); toast("Disconnected"); }
  else { a.links.push(b.id); b.links.push(a.id); toast("Connected"); }
  save();
}

/* ---------- Around the prototypes ---------- */
document.addEventListener("pointerdown", (e) => { if (V.menu && !e.target.closest(".menu") && !V.menuAt.contains(e.target)) closeMenu(); }, true);
document.addEventListener("keydown", (e) => { if (e.key !== "Escape") return; if (V.menu) closeMenu(); else if (V.peek) closePeek(); else if (H) close(); });
document.querySelectorAll("[data-design]").forEach((b) => (b.onclick = () => { S.design = b.dataset.design; mount(true); }));
document.querySelectorAll("[data-device]").forEach((b) => (b.onclick = () => { S.device = b.dataset.device; mount(true); }));
$("#theme").onclick = () => { S.theme = S.theme === "dark" ? "light" : "dark"; document.documentElement.dataset.theme = S.theme; $("#theme").textContent = S.theme === "dark" ? "Light" : "Dark"; save(); };
$("#reset").onclick = () => { S.notes = seed(); S.hl = []; S.book = "darwin"; mount(true); };
document.querySelectorAll("[data-try]").forEach((b) => (b.onclick = () => {
  const bk = B(), dar = S.book === "darwin", size = b.dataset.try, p = dar ? (size === "argument" ? 2 : 1) : 1; let a = bk.sent[p][0].a, z = a;
  if (size === "word") { const want = dar ? "struggle" : "geometrical"; while (clean(bk.tok[a].text) !== want) a++; z = dar ? a + 2 : a; } else if (size === "argument") { a = bk.para[p].a; z = bk.para[p].b; }
  closePeek(); close(); const v = V.scroll.getBoundingClientRect(), r = T()[a].el.getBoundingClientRect(); V.scroll.scrollBy({ top: r.top - v.top - (phone() ? 230 : 190) }); select(a, z, size);
}));
let wide = innerWidth;
addEventListener("resize", () => { if (innerWidth === wide) return; wide = innerWidth; const top = V.scroll.scrollTop; mount(); V.scroll.scrollTop = top; });
mount();
