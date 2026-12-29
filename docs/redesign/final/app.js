"use strict";
/* The final mock. One app, four platforms: Mac, iPad, iPhone, Android. Same notes everywhere.
   Help goes beside the page when there's room, and in the line when there isn't. */
const R = $("#app"), FRAMED = new URLSearchParams(location.search).has("framed");
const NAME = { mac: "Mac", ipad: "iPad", iphone: "iPhone", android: "Android phone" };
const L = { view: "library", q: "", by: "idea" }; // where this device is
// one rule everywhere: help goes beside the page when there is room, and in the line when there isn’t
const mode = () => (!small() && R.clientWidth >= (DEV === "ipad" ? 1000 : 940) ? "beside" : "line");
const ACTION = { word: "What it means here", sentence: "Say it plainly", argument: "Show the steps" };
const LOOKING = { word: "Looking at how it’s used", sentence: "Taking the sentence apart", argument: "Following the argument" };
const svg = (d, s = 22) => `<svg width="${s}" height="${s}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="var(--stroke)" stroke-linecap="round" stroke-linejoin="round">${d}</svg>`;
const ICON = {
  x: svg('<path d="M6 6l12 12M18 6L6 18"/>', 16), dots: svg('<g fill="currentColor" stroke="none"><circle cx="5" cy="12" r="1.8"/><circle cx="12" cy="12" r="1.8"/><circle cx="19" cy="12" r="1.8"/></g>', 18),
  down: svg('<path d="M6 9l6 6 6-6"/>', 12), back: DEV === "android" ? svg('<path d="M20 12H4M11 5l-7 7 7 7"/>') : svg('<path d="M15 5l-7 7 7 7"/>'),
  library: svg('<path d="M5 4v16M9.5 4v16M14 5.2l4.2 14.6"/>'), notes: svg('<path d="M5 4h14v11l-5 5H5zM14 20v-5h5M8.5 9h7M8.5 12.5h4"/>'), search: svg('<circle cx="11" cy="11" r="6.2"/><path d="M15.7 15.7L20 20"/>'),
  listen: svg('<path d="M4 14v-1.5a8 8 0 0116 0V14M4 14.5a2 2 0 012-2h1.2v7H6a2 2 0 01-2-2zM20 14.5a2 2 0 00-2-2h-1.2v7H18a2 2 0 002-2z"/>'), type: svg('<path d="M3.5 18L8 6.5 12.5 18M5 14.3h6M14.8 18l3-7.6 3 7.6M15.8 15.6h4"/>'),
  review: svg('<path d="M4.8 9.5A7.8 7.8 0 1 1 4.2 13M4.5 5v4.6h4.6"/><path d="M12 8.3v4l2.7 1.6"/>'),
  sidebar: svg('<rect x="3.5" y="5" width="17" height="14" rx="3"/><path d="M9.500 5v14"/>'), contents: svg('<path d="M9 6h11M9 12h11M9 18h11M4.5 6h.01M4.5 12h.01M4.5 18h.01"/>'), plus: svg('<path d="M12 5v14M5 12h14"/>'), play: svg('<path d="M8 5.5v13l10.5-6.5z" fill="currentColor"/>'), pause: svg('<path d="M8.5 6v12M15.5 6v12" stroke-width="3"/>'), prev: svg('<path d="M18 6l-8 6 8 6zM6.5 6v12"/>'), next: svg('<path d="M6 6l8 6-8 6zM17.5 6v12"/>'),
};
const btn = (label, fn, cls = "quiet", more = {}) => h("button", { class: cls, onclick: fn, ...more }, label);
const icon = (name, label, fn, cls = "ib") => h("button", { class: cls, "aria-label": label, title: DEV === "mac" ? label : null, html: ICON[name], onclick: fn });

/* ---------- Covers ---------- */
function cover(b, cls = "") {
  return h("div", { class: `cover ${b.paper ? "paper" : ""} ${cls}`, style: `background:${b.bg};color:${b.ink}`, "aria-hidden": "true" }, h("span", { html: `<svg viewBox="0 0 200 300" preserveAspectRatio="xMidYMax slice">${b.art()}</svg>` }), h("div", {}, h("b", {}, (b.paper ? "# " : "") + b.title), h("i", {}, b.author)));
}
const book = (id) => SHELF.find((b) => b.id === id);

const keepOnly = (list) => list.flat().filter(Boolean);

/* ---------- Home: library, notes, search ---------- */
const places = () => [["library", "Library"], ["notes", "Notes"]];
function home(view = L.view) {
  if (view !== "reader") L.view = view; stopListening(); if (V.scroll) { drop(); closePeek(); }
  R.dataset.view = L.view; const body = h("div", { class: "content", "data-kind": L.view });
  const field = (ph, auto) => { const i = h("input", { type: "search", class: "field", placeholder: ph, "aria-label": ph, oninput: (e) => { L.q = e.target.value; DEV === "mac" ? fill() : results(); } }); i.value = L.q; if (auto) setTimeout(() => i.focus({ preventScroll: true }), 60); return h("label", { class: "searchbox", html: ICON.search }, i); };
  const name = h("h1", {}), fill = () => { name.textContent = L.q.trim() ? "Search" : L.view === "notes" ? "Notes" : L.view === "review" ? "Review" : "Library"; body.replaceChildren(...keepOnly(DEV === "mac" && L.q.trim() ? found(L.q) : L.view === "review" ? [touch() && offChip(), reviewPage()] : L.view === "notes" ? notesPage() : L.view === "search" ? found(L.q) : libraryPage())); };
  const results = () => body.replaceChildren(...found(L.q));
  const nav = (id, label, extra) => h("button", { class: "nav", "aria-current": L.view === id ? "page" : null, onclick: () => { L.q = ""; home(id); } }, h("span", { class: "ic", html: ICON[id] }), h("span", {}, label), extra);
  const side = () => icon("sidebar", "Show or hide the sidebar", () => { L.noside = !L.noside; el.classList.toggle("noside", L.noside); }), el = h("div", { class: "home" + (L.noside && DEV === "mac" ? " noside" : "") });
  const dueCount = dueNow().length;
  if (DEV === "mac") el.append(
    h("nav", { class: "side", "aria-label": "Places" }, h("div", { class: "sidetop" }, lights(), side()), places().map(([id, l]) => nav(id, l)), nav("review", "Review", dueCount > 0 && h("span", { class: "due-badge" }, String(dueCount))), h("p", {}, "Reading now"), ["darwin", "malthus", "growth"].map((id) => h("button", { class: "nav", onclick: () => openBook(id) }, cover(book(id), "tiny"), h("span", {}, BOOKS[id].short)))),
    h("div", { class: "main" }, h("header", { class: "tool" }, lights(), side(), name, offChip(), field("Search books and notes"), icon("plus", "Add a book", () => toast("Adding books isn’t part of the mock"))), body));
  else {
    const tabs = [...places(), ["search", "Search"]].map(([id, l]) => nav(id, l));
    if (DEV === "ipad") el.append(...keepOnly([h("header", { class: "tabs top glass" }, tabs), L.view === "search" && h("div", { class: "padfind glass" }, field("Search books and notes", true)), body]));
    else if (DEV === "iphone") el.append(L.view === "search" ? h("div", { class: "searchrow" }, h("div", { class: "glass grow" }, field("Books and notes", true)), h("button", { class: "glass round", "aria-label": "Close search", html: ICON.x, onclick: () => { L.q = ""; home("library"); } })) : h("div", { class: "tabrow" }, h("nav", { class: "tabs glass" }, tabs.slice(0, 2)), h("button", { class: "glass round", "aria-label": "Search", html: ICON.search, onclick: () => home("search") })), body);
    else el.append(...keepOnly([L.view === "search" ? h("header", { class: "msearch open" }, icon("back", "Back", () => { L.q = ""; home("library"); }), field("Search books and notes", true)) : null, body, h("nav", { class: "tabs mbar" }, tabs), L.view === "library" && h("button", { class: "fab", "aria-label": "Add a book", html: ICON.plus, onclick: () => toast("Adding books isn’t part of the mock") })]));
  }
  fill(); R.querySelector(".home")?.remove(); R.append(el); V.home = el; return el;
}
const lights = () => h("span", { class: "lights", "aria-hidden": "true", html: "<i></i><i></i><i></i>" });
const pageOf = (id) => { const i = S.places[id]?.i || 0, b = BOOKS[id]; return { i, s: b.sent[b.tok[i].p][b.tok[i].s] }; };
function libraryPage() {
  const last = S.places.last || "darwin", b = book(last), at = pageOf(last), line = cutText(textOf(last, at.s.a, at.s.b), small() ? 110 : 190), from = S.places[last]?.dev;
  return [DEV !== "mac" && h("h1", {}, "Library"), touch() && offChip(), reviewBanner(),
    h("button", { class: "resume", "data-open": last, onclick: () => openBook(last) }, cover(b), h("span", { class: "where" }, h("b", {}, BOOKS[last].title), h("q", {}, line), h("small", {}, `${BOOKS[last].chapter}${from && from !== DEV ? ` · last read on your ${NAME[from]}` : ""}`))),
    h("div", { class: "shelf" }, SHELF.filter((x) => x.id !== last).map((x) => h("button", { class: "bk", "data-open": x.id, onclick: () => (BOOKS[x.id] ? openBook(x.id) : toast("This one is only a cover in the mock")) }, cover(x), h("b", {}, x.title), h("small", {}, x.paper ? "Markdown" : x.author))))];
}
const passage = (n) => textOf(n.book, n.a, n.b);
const where = (n, k) => cutText(n.size === "word" ? sentence(n) : passage(n), k), sentence = (n) => { const t = BOOKS[n.book].tok[n.a], q = BOOKS[n.book].sent[t.p][t.s]; return textOf(n.book, q.a, q.b); };
const said = (n) => (n.size === "word" ? [h("b", {}, bare(passage(n))), " " + (n.gloss || n.body)] : n.body);
const noteCard = (n, more) => h("button", { class: "ncard" + (n.size === "word" ? " wd" : ""), "data-id": n.id, onclick: () => peek(n) }, h("span", {}, n.q && h("small", { class: "nq" }, n.q), said(n)), h("small", {}, more || BOOKS[n.book].short));
function notesPage() {
  const seg = h("div", { class: "segs", role: "group", "aria-label": "Group notes" }, [["idea", "By idea"], ["book", "By book"]].map(([k, l]) => h("button", { "aria-pressed": L.by === k, onclick: () => { L.by = k; V.home.querySelector(".content").replaceChildren(...notesPage()); } }, l)));
  const groups = L.by === "book" ? Object.keys(BOOKS).map((k) => ({ name: BOOKS[k].title, notes: S.notes.filter((n) => n.book === k).sort((a, b) => a.a - b.a), byBook: true })) : ideas();
  return [h("div", { class: "nhead" }, DEV !== "mac" && h("h1", {}, "Notes"), seg), touch() && offChip(), ...learnNotes(), ...groups.filter((g) => g.notes.length).map((g) => { const books = new Set(g.notes.map((n) => n.book)).size; return h("section", { class: "idea" }, h("h2", {}, g.name, !g.byBook && books > 1 && h("small", {}, `${books} books`)), h("div", { class: "cards" }, g.notes.map((n) => noteCard(n, g.byBook ? where(n, 48) : null)))); })];
}
function ideas() {
  const pool = S.notes.filter((n) => n.kind !== "syn");
  const left = new Set(pool), out = [...IDEAS].map((x) => ({ name: x.name, notes: pool.filter((n) => x.words.test([passage(n), n.q, n.body, n.gloss].join(" ")) && left.has(n) && left.delete(n)) }));
  out.sort((a, b) => new Set(b.notes.map((n) => n.book)).size - new Set(a.notes.map((n) => n.book)).size || b.notes.length - a.notes.length); return [...out, { name: "Everything else", notes: [...left] }];
}
function found(q) {
  const s = q.trim().toLowerCase(); if (!s) return [h("p", { class: "none" }, "Search titles, your notes, and the text of your books.")];
  const mark = (t) => { const i = t.toLowerCase().indexOf(s); if (i < 0) return cutText(t, 110); const a = Math.max(0, i - 44); return [a ? "…" : "", t.slice(a, i), h("mark", {}, t.slice(i, i + s.length)), cutText(t.slice(i + s.length), 60)]; };
  const books = SHELF.filter((b) => (b.title + b.author).toLowerCase().includes(s)), notes = S.notes.filter((n) => [passage(n), n.q, n.body, n.gloss].join(" ").toLowerCase().includes(s)), lines = [];
  for (const [k, b] of Object.entries(BOOKS)) b.sent.forEach((ss, p) => ss.forEach((r) => { const t = textOf(k, r.a, r.b); if (t.toLowerCase().includes(s)) lines.push({ k, r, t }); }));
  if (!books.length && !notes.length && !lines.length) return [h("p", { class: "none" }, `Nothing matches “${q.trim()}.”`)];
  return [notes.length && h("section", { class: "idea" }, h("h2", {}, "Your notes"), h("div", { class: "cards" }, notes.map((n) => noteCard(n)))),
    lines.length && h("section", { class: "lines" }, h("h2", {}, "In your books"), lines.slice(0, 12).map((x) => h("button", { onclick: () => openBook(x.k, x.r) }, h("span", {}, mark(x.t)), h("small", {}, BOOKS[x.k].short)))),
    books.length && h("section", { class: "idea" }, h("h2", {}, "Books"), h("div", { class: "shelf" }, books.map((x) => h("button", { class: "bk", onclick: () => (BOOKS[x.id] ? openBook(x.id) : toast("This one is only a cover in the mock")) }, cover(x), h("b", {}, x.title)))))].filter(Boolean);
}

/* ---------- Opening and closing a book: the cover becomes the page ---------- */
async function openBook(id, at) {
  const from = V.home?.querySelector(`[data-open="${id}"] .cover`)?.getBoundingClientRect(); S.book = id; S.places.last = id; save();
  L.view = "reader"; await mount(at?.a ?? S.places[id]?.i ?? 0); if (from?.width && !still) await zoom(from, 1).finished.catch(() => {});
  if (at?.note) openNote(at.note); else if (at) { paint(at.a, at.b); setTimeout(() => !H && V.scroll && paint(-1, -2), 2200); }
}
function zoom(r, dir) {
  const a = R.getBoundingClientRect(), k = Math.max(r.width / a.width, r.height / a.height), small0 = { transformOrigin: "0 0", transform: `translate(${r.left - a.left}px,${r.top - a.top}px) scale(${k})`, clipPath: `inset(0 ${(1 - r.width / k / a.width) * 100}% ${(1 - r.height / k / a.height) * 100}% 0 round 14px)`, opacity: .2 }, big = { transformOrigin: "0 0", transform: "none", clipPath: "inset(0 0 0 0 round 0px)", opacity: 1 };
  return V.reader.animate(dir > 0 ? [small0, big] : [big, { ...small0, opacity: 0 }], { duration: dir > 0 ? 420 : 300, easing: EASE });
}
function leaveBook(to = "library") {
  if (L.view !== "reader") return; const r = V.reader; clearReturn(); drop(); closePeek(); stopListening(); L.view = to; home(to);
  const target = V.home.querySelector(`[data-open="${S.book}"] .cover`)?.getBoundingClientRect(); V.watch?.disconnect(); V = { home: V.home, win: R, reader: r, gone: true }; run++;
  if (target?.width && !still) zoom(target, -1).onfinish = () => r.remove(); else r.remove();
}

/* ---------- The reader ---------- */
function mount(i = 0) { ready = build(i); return ready; }
async function build(start) {
  const id = ++run; clearTimeout(timer); H = null; V.watch?.disconnect(); V.obs?.disconnect(); R.querySelectorAll(".reader").forEach((e) => e.remove());
  const f = FORMAT[S.book], leafed = f === "epub" && small(), b = B(), m = mode(); R.dataset.view = "reader"; R.dataset.mode = m;
  const page = h("article", { class: "page" }), scroll = h("div", { class: "scroll" });
  const title = h("button", { class: "title", "aria-haspopup": "menu", onclick: (e) => contents(e.currentTarget) }, h("span", {}, DEV === "android" ? b.short : b.title), h("span", { html: ICON.down }));
  const tools = [icon("contents", "Contents", (e) => contents(e.currentTarget), "ib only"), icon("listen", "Listen", () => listen()), icon("type", "Text size and theme", (e) => looks(e.currentTarget)), icon("notes", "Notes in this book", openNotes)];
  const back = DEV === "mac" ? h("button", { class: "backto", onclick: () => leaveBook() }, h("span", { html: ICON.back }), "Library") : icon("back", "Back to the library", () => leaveBook(), "ib back" + (DEV === "android" ? "" : " glass round"));
  const reader = h("section", { class: `reader ${f}${leafed ? " leafed" : ""}`, "aria-label": b.title },
    h("header", { class: "bar" }, DEV === "mac" && lights(), back, title, offChip(), !small() && h("div", { class: "tools" + (DEV === "ipad" ? " glass" : "") }, tools)), h("div", { class: "body" }, scroll), small() && h("div", { class: "tools dock" + (DEV === "iphone" ? " glass" : "") }, tools));
  const homeEl = V.home; V = { win: R, reader, scroll, page, leafed, home: homeEl, strips: new Map(), rest: new Map(), slips: new Map(), beside: m === "beside" };
  if (leafed) { V.leaf = h("div", { class: "leaf" }, page); V.leafNo = h("div", { class: "leafno", role: "status" }); reader.append(V.leafNo); scroll.append(V.leaf); } else scroll.append(page);
  R.append(reader); R.classList.add("chrome");
  if (f === "pdf") { page.append(h("p", { class: "hold" }, "Opening the PDF")); try { await pdfPages(id); } catch (e) { if (id === run) page.replaceChildren(h("p", { class: "hold" }, "The PDF didn’t open.")); throw e; } if (id !== run) return; }
  else textPage(page, b);
  if (V.beside) { V.wire = document.createElementNS("http://www.w3.org/2000/svg", "svg"); V.wire.setAttribute("class", "wire"); V.margin = h("div", { class: "margin ui" }); page.append(V.wire, V.margin); }
  await document.fonts.ready; if (id !== run) return;
  if (leafed) leaves();
  if (start) leafed ? turn(leafOf(start), true) : (scroll.scrollTop += T()[start].el.getBoundingClientRect().top - scroll.getBoundingClientRect().top - (small() ? 150 : 130));
  DEV === "mac" ? (pdf() ? pdfMouse() : macInput()) : phoneInput();
  marks(); placeSlips(); addWrap(); let last = scroll.scrollTop, wait = 0; for (const t of ["wheel", "touchmove"]) scroll.addEventListener(t, () => { V.moved = true; }, { passive: true });
  scroll.addEventListener("scroll", () => { if (touch() && !H && Math.abs(scroll.scrollTop - last) > 24) { R.classList.remove("chrome"); } last = scroll.scrollTop; clearTimeout(wait); wait = setTimeout(remember, 350); }, { passive: true });
  if (small()) setTimeout(() => { if (id === run && !H && !V.menu) R.classList.remove("chrome"); }, 2200);
}
function remember() { if (L.view !== "reader" || !V.scroll) return; const v = V.scroll.getBoundingClientRect(), i = V.leafed ? V.starts[V.at] : T().findIndex((t) => t.el.getBoundingClientRect().top > v.top + 40); if (i >= 0 && S.places[S.book]?.i !== i) { S.places[S.book] = { i, dev: DEV }; S.places.last = S.book; save(); } }

/* ---------- What help says ---------- */
const mineRow = (r) => h("button", { class: "mine", onclick: () => peek(r.n) }, cutText(saying(r.n), 110), h("small", {}, [r.why, whereIs(r.n)].join(" · ")));
const shut = () => h("button", { class: "shut", "aria-label": "Close", html: ICON.x, onclick: drop });
function rangeOf(q) { // the book's own words behind one piece of an explanation
  const t = T(), parts = q.split("…").map((x) => split(x.trim()).map(clean).filter(Boolean)), seek = (ws, from) => { for (let i = from; i <= H.b - ws.length + 1; i++) if (ws.every((w, k) => clean(t[i + k].text) === w)) return i; return -1; };
  const a = seek(parts[0], H.a); if (a < 0) return null; const last = parts.at(-1), z = parts.length > 1 ? seek(last, a) : a; return z < 0 ? null : { a, b: z + last.length - 1 };
}
const lights2 = (r) => (r ? { onmouseenter: () => paint(r.a, r.b, "lit"), onmouseleave: () => paint(-1, -2, "lit"), onclick: () => { paint(r.a, r.b, "lit"); if (touch()) setTimeout(() => paint(-1, -2, "lit"), 1600); } } : {});
const exampleKey = () => H.size === "sentence" && EXAMPLE[`${S.book}:${H.p}.${T()[H.a].s}`];
function content() {
  const quote = textOf(S.book, H.a, H.b);
  if (H.phase === "select") return [...related(H).slice(0, small() ? 1 : 2).map(mineRow), h("div", { class: "acts" }, btn([ACTION[H.size], DEV === "mac" && h("kbd", {}, "↩")], ask, "primary"), h("button", { class: "quiet more", "aria-label": "More", "aria-haspopup": "menu", html: ICON.dots, onclick: (e) => moreMenu(e.currentTarget) }))];
  if (H.phase === "think") return [h("div", { class: "think", role: "status" }, h("span", { html: RIBBON }), LOOKING[H.size]), shut()];
  if (H.phase === "off") return offAnswer();
  if (H.phase === "write") return [writing()];
  if (H.phase === "note") return [...noteView(H.note), shut()];
  const foot = h("div", { class: "foot" }), out = [];
  if (H.size === "word") {
    const g = GLOSS[clean(quote)]; out.push(h("div", { class: "answer gloss" }, g ? [h("p", {}, h("b", {}, bare(quote)), ": ", g[0]), h("p", {}, g[1])] : h("p", {}, `The mock has no reply for “${bare(quote)}.” Try another word, or explain the sentence.`)));
    if (g) foot.append(btn("Keep meaning", () => keep({ gloss: g.join(" "), body: "", q: "" }), "primary"));
  } else {
    if (H.size === "sentence") { const t = T()[H.a]; out.push(h("div", { class: "answer" }, B().paras[t.p].s[t.s].p.map(([q, plain]) => h("div", { class: "piece", ...lights2(rangeOf(q)) }, h("q", {}, q), plain)))); }
    else if (mode() !== "line") out.push(h("div", { class: "answer" }, B().paras[H.p].a.map((x, i) => h("button", { class: "step", ...lights2(stepRange(x)) }, h("i", {}, i + 1), h("span", {}, x[0])))));
    foot.append(btn("In my words", write, "primary"));
  }
  if (H.more?.length) out.push(...H.more.map((m) => (m.wait ? h("div", { class: "think small" }, h("span", { html: RIBBON }), "Thinking") : h("div", { class: "extra" }, m.q && h("p", { class: "asked" }, m.q), h("p", { ...(m.src ? lights2(B().sent[m.src[0]][m.src[1]]) : {}) }, m.a), m.beyond && h("small", { class: "beyond" }, "Beyond this book"), m.src && h("button", { class: "src", onclick: () => reveal(B().sent[m.src[0]][m.src[1]]) }, "Show the line")))));
  if (H.asking) out.push(askBox());
  if (H.size === "argument" && mode() === "line") { const open = V.strips.size > 0; foot.append(btn(open ? "Fold steps" : "Open steps", () => { open ? foldSteps() : openSteps(); show(); toStart(!open); }, "quiet fold")); }
  if (exampleKey() && !H.more?.some((m) => m.example)) foot.append(btn("Another way", () => { H.more = [...(H.more || []), { example: true, a: exampleKey() }]; show(); }, "quiet another"));
  if (!H.asking) foot.append(btn("Ask", () => { H.asking = true; show(); R.querySelector(".askbox input")?.focus({ preventScroll: true }); }, "quiet askb"));
  return [...out, foot, shut()];
}
function askBox() {
  const i = h("input", { "aria-label": "Ask about this passage", placeholder: "Ask about this", enterkeyhint: "send", onkeydown: (e) => { if (e.key === "Enter" && i.value.trim()) { e.preventDefault(); question(i.value.trim()); } if (e.key === "Escape") { e.stopPropagation(); H.asking = false; show(); } } });
  return h("div", { class: "askbox" }, i, h("button", { "aria-label": "Send", html: svg('<path d="M12 19V6M6 11.5L12 5.5l6 6"/>', 18), onclick: () => i.value.trim() && question(i.value.trim()) }));
}
function question(q) {
  const hit = ASKS.find((a) => a.book === S.book && a.when.test(q)), mine = H; H.asking = false; H.more = [...(H.more || []), { q, wait: true }]; show();
  setTimeout(() => { if (H !== mine) return; H.more = [...H.more.slice(0, -1), hit ? { q, a: hit.a, src: hit.src, beyond: hit.beyond } : { q, a: `The mock only has a few replies written. Try “${ASK_HINT[S.book]}”` }]; show(); }, still ? 0 : 1100);
}
function resize(size) { if (H.size === size) return; H.size = size; H.note = null; H.more = null; H.asking = false; H.q = H.body = H.check = undefined; snap(); H.phase === "select" ? show() : ask(); }
function ask() { clearTimeout(timer); if (S.offline) { H.phase = "off"; H.more = null; H.asking = false; clearHandles(); return show(); } H.phase = "think"; H.more = null; H.asking = false; clearHandles(); show(); timer = setTimeout(() => { R.querySelectorAll(".think").forEach((e) => e.classList.add("done")); timer = setTimeout(() => { H.phase = "answer"; show(); }, still ? 0 : 340); }, 950); }
/* Closing help puts your line back exactly where it was, unless you scrolled in the meantime. */
function hold() { V.held = V.scroll.scrollTop; V.moved = false; }
function putBack() { const y = V.held; V.held = null; if (y == null || V.moved || V.leafed && !V.scroll || Math.abs(V.scroll.scrollTop - y) < 2) return; setTimeout(() => V.scroll && !H && V.scroll.scrollTo({ top: y, behavior: still ? "auto" : "smooth" }), V.beside ? 0 : 40); }
function drop(more) { const had = H; clearTimeout(timer); clearHandles(); clearReturn("check"); V.bub?.remove(); V.bub = null; closeMenu(); if (!V.scroll || V.gone) return; clearSteps(); paint(-1, -2, "lit"); closeCut(V.main); V.main = null; lift(null); const c = V.card; if (c) { V.card = null; V.wire?.replaceChildren(); c.classList.add("bye"); setTimeout(() => c.remove(), still ? 0 : 180); } H = null; V.fin?.remove(); V.fin = null; V.finWatch?.disconnect(); R.classList.remove("helping"); paint(-1, -2); if (V.beside && had) layoutMargin(); if (had && more !== true) putBack(); }

/* ---------- Your words (writing() and honest check live in learn.js) ---------- */
function write() { H.phase = "write"; H.chk = null; H.cmp = null; H.restored = false; show(); R.querySelector(".write textarea")?.focus({ preventScroll: true }); }
const yours = (n) => h("div", { class: "yours" }, n.size === "word" ? [h("b", {}, bare(passage(n))), ": " + (n.gloss || ""), n.body && h("div", {}, n.body)] : [n.q && h("div", { class: "q" }, n.q), n.body]);
function noteView(n) {
  const links = n.links.map(noteById).filter(Boolean);
  return [yours(n), comesBack(n), links.length > 0 && h("div", { class: "linked" }, h("span", {}, "Connected"), links.map((m) => mineRow({ n: m, why: cutText(passage(m), 44) }))),
    h("div", { class: "acts note-acts" }, n.size !== "word" && btn("Edit", () => { H.q = n.q || ""; H.body = n.body; write(); }), btn("Connect", (e) => connectMenu(e.currentTarget, n)), btn("Delete", () => { S.notes = S.notes.filter((m) => m.id !== n.id); S.notes.forEach((m) => (m.links = m.links.filter((id) => id !== n.id))); save(); drop(); marks(); pill("Note deleted. Undo", () => { S.notes.push(n); n.links.forEach((id) => noteById(id)?.links.push(n.id)); save(); marks(); }, 6000); }))].filter(Boolean);
}
function keep(f) { let n = H.note; if (n) Object.assign(n, f); else { n = { id: "k" + Date.now().toString(36), book: S.book, a: H.a, b: H.b, size: H.size, links: [], dev: DEV, ...f }; S.notes.push(n); } save(); drop(); marks(n.id); }
function openNote(n) { n = noteById(n.id) || n; /* another device may have changed it */ const again = H; drop(true); if (!again) hold(); H = { a: n.a, b: n.b, anchor: n.a, size: n.size, p: T()[n.a].p, word: n.size === "word" ? { a: n.a, b: n.b } : null, note: n, phase: "note" }; paint(n.a, n.b); show(); }

/* ---------- Where help appears ---------- */
function show() {
  R.dataset.size = H.size; R.classList.add("helping"); V.bub?.remove(); V.bub = null; clearHandles(); if (small()) R.classList.remove("chrome");
  if (mode() === "beside") return besideCard();
  if (H.phase === "select") { closeCut(V.main); V.main = null; clearSteps(); lift(null); bubble(); return handles(); }
  const arg = H.size === "argument"; lift(arg ? H : null); if (arg && (H.phase === "answer" || H.phase === "write") && !H.note) { if (!V.nums) { numbers(); openSteps(); toStart(true); } } else clearSteps();
  let at = arg ? (H.phase === "think" ? H.anchor : H.b) : H.b, whole = arg || H.size === "word";
  if (V.leafed && !arg) { const lastHere = (V.starts[V.at + 1] ?? 1e9) - 1; if (at > lastHere) { at = lastHere; whole = true; } }
  const spot = whole ? lineEnd(at) : at, key = spot + (whole ? "w" : "s");
  if (V.main && (V.main.key !== key || V.main.closing)) { closeCut(V.main); V.main = null; }
  if (V.main) changeCut(V.main, keepOnly(content())); else { [V.main] = openCuts([{ plan: plan(at, whole), kids: keepOnly(content()), order: 1, cls: "main" }]); V.main.key = key; }
  if (arg && V.nums && !V.fin) { V.fin = h("div", { class: "finbar ui", hidden: true }, h("button", { class: "fin glass", onclick: drop }, h("span", { html: ICON.x }), "Close")); V.reader.append(V.fin); }
  V.finWatch?.disconnect(); if (V.fin) { V.finWatch = new IntersectionObserver(([e]) => { if (V.fin) V.fin.hidden = e.isIntersecting; }, { root: V.scroll, threshold: .5 }); V.finWatch.observe(V.main.host); }
   if (!arg || H.phase !== "answer" || H.more || H.asking) inView(V.main);
}
function besideCard() {
  const fresh = !V.card; if (fresh) { V.card = h("div", { class: "mcard", "aria-live": "polite" }, h("div", { class: "inner has-shut" })); V.margin.append(V.card); }
  V.card.classList.toggle("slim", H.phase === "select");
  V.card.classList.toggle("wide", H.phase === "write" && H.chk?.state === "done");
  V.card.firstChild.replaceChildren(...keepOnly(content()), ...(H.phase === "select" ? [shut()] : []));
  const nums = H.phase === "answer" && H.size === "argument" || (H.phase === "write" && H.size === "argument" && !H.note); if (nums && !V.nums) numbers(); else if (!nums) clearSteps();
  layoutMargin(); drawWire(fresh); if (touch() && H.phase === "select") handles();
}
function layoutMargin() {
  const shown = H?.phase === "select" ? related(H).slice(0, 2).map((x) => x.n) : [], mine = S.notes.filter((n) => n.book === S.book && n !== H?.note && !shown.includes(n));
  for (const [id, el] of V.rest) if (!mine.some((n) => n.id === id)) { el.remove(); V.rest.delete(id); }
  const items = [...slipItems(), ...mine.map((n) => {
    let el = V.rest.get(n.id); if (!el) { el = h("button", { class: "rest" + (n.size === "word" ? " wd" : "") + (n.id === V.fresh && !still ? " in" : ""), onclick: () => openNote(n), "data-note": n.id, onmouseenter: () => paint(n.a, n.b, "wash"), onmouseleave: () => paint(-1, -2, "wash") }); V.rest.set(n.id, el); V.margin.append(el); }
    el.replaceChildren(h("span", {}, said(n))); return { el, want: topOf(n.a) - 2, h: el.offsetHeight };
  })].sort((a, b) => a.want - b.want);
  let low = -1e9, high = 1e9, pivot = 1e9;
  if (V.card) { const view = V.scroll.scrollTop - V.page.offsetTop, ch = V.card.offsetHeight; pivot = topOf(H.a) - 8; const top = Math.max(view + 58, Math.min(pivot, view + V.scroll.clientHeight - ch - 14)); V.card.style.top = top + "px"; V.cardTop = top; high = top; low = top + ch; }
  for (const it of items.filter((i) => i.want < pivot).reverse()) { const y = Math.min(it.want, high - it.h - 10); it.y = y; high = y; }
  let floor = V.card ? low : -1e9; for (const it of V.card ? items.filter((i) => i.want >= pivot) : items) { it.y = Math.max(it.want, floor + 10); floor = it.y + it.h; }
  items.forEach((it) => (it.el.style.top = it.y + "px"));
}
function drawWire(fresh) {
  const t = T()[H.a], o = V.page.getBoundingClientRect(), right = pdf() ? t.page.right : T()[lineEnd(H.a)].el.getBoundingClientRect().right - o.left, line = t.el.getBoundingClientRect(), x1 = right + 5, x2 = V.page.clientWidth + 26, y1 = line.top - o.top + line.height / 2, y2 = V.cardTop + 24;
  const p = document.createElementNS("http://www.w3.org/2000/svg", "path"); p.setAttribute("d", `M${x1} ${y1}C${x1 + (x2 - x1) / 2} ${y1} ${x2 - (x2 - x1) / 2} ${y2} ${x2} ${y2}`); if (H.phase === "note" || H.phase === "write") p.setAttribute("class", "y");
  V.wire.replaceChildren(p); if (!still && fresh) { const len = p.getTotalLength(); p.animate([{ strokeDasharray: len, strokeDashoffset: len }, { strokeDasharray: len, strokeDashoffset: 0 }], { duration: 260, easing: EASE }); }
}
function toStart(opening) {
  const a = V.leafed && !V.lift ? Math.max(H.a, V.starts[V.at]) : H.a, gap = T()[a].el.getBoundingClientRect().top - V.scroll.getBoundingClientRect().top - (V.leafed ? 26 : 84);
  if (gap < 0 || (opening && gap > V.scroll.clientHeight * .3)) setTimeout(() => V.scroll?.scrollBy({ top: gap, behavior: still ? "auto" : "smooth" }), gap < 0 ? 0 : 90);
}
function bubble() {
  V.bub = h("div", { class: "bub ui" }, content()); V.page.append(V.bub);
  const o = V.page.getBoundingClientRect(), rs = T().slice(H.a, H.b + 1).map((t) => t.el.getBoundingClientRect()), top = rs[0].top - o.top, bottom = rs.at(-1).bottom - o.top, left = Math.min(...rs.map((r) => r.left)) - o.left, gap = touch() ? 22 : 9;
  const v = V.scroll.getBoundingClientRect(), edge = v.top - o.top + (small() ? 52 : 58), high = V.bub.offsetHeight, above = top - high - gap;
  V.bub.style.top = (above > edge ? above : Math.min(bottom + gap, v.bottom - o.top - high - (V.leafed ? 62 : 14))) + "px"; V.bub.style.left = Math.max(0, Math.min(left - 8, V.page.clientWidth - V.bub.offsetWidth)) + "px";
}
function clearHandles() { V.hnd?.forEach((e) => e.remove()); V.hnd = null; }
function handles() { // the platform's own way to stretch a selection
  if (!touch() || H?.phase !== "select") return; clearHandles(); const o = V.page.getBoundingClientRect(), A = T()[H.a].el.getBoundingClientRect(), Zs = T()[H.b].el.getClientRects(), Z = Zs[Zs.length - 1], own = parseFloat(T()[H.b].el.style.getPropertyValue("--own")) || Z.width;
  V.hnd = [["a", A.left, A.top, A.height], ["z", Z.left + own, Z.top, Z.height]].map(([end, x, y, tall]) => {
    const e = h("span", { class: `hnd ui ${end}`, "aria-hidden": "true", style: `left:${x - o.left}px;top:${y - o.top}px;height:${tall}px` }); let a = H.a, b = H.b, on = false;
    e.addEventListener("pointerdown", (ev) => { ev.stopPropagation(); ev.preventDefault(); on = true; e.setPointerCapture(ev.pointerId); V.bub?.remove(); });
    e.addEventListener("pointermove", (ev) => { if (!on) return; e.style.visibility = "hidden"; const i = under(ev.clientX, ev.clientY - (end === "z" ? 14 : -14)); if (i < 0) return; if (end === "a") a = Math.min(i, b); else b = Math.max(i, a); paint(a, b); });
    const up = () => { if (on) { on = false; select(a, b); } }; e.addEventListener("pointerup", up); e.addEventListener("pointercancel", up); e.addEventListener("touchmove", (ev) => ev.preventDefault(), { passive: false }); V.page.append(e); return e;
  });
}
const groups = () => { const m = new Map(); B().paras[H.p].a.forEach((x, i) => m.set(x[1], [...(m.get(x[1]) || []), [x[0], i, stepRange(x)]])); return m; };
const stepRange = ([, s, from = s]) => ({ a: B().sent[H.p][from].a, b: B().sent[H.p][s].b });
function placeNums() { // step numbers sit in the margin, beside the line where the step starts, and never on a word
  if (!V.nums || !H) return; const t = T(), para = B().para[H.p], edge = V.scroll.getBoundingClientRect().left + 1, list = t.slice(para.a, para.b + 1).map((x) => x.el.getBoundingClientRect()), li = B().paras[H.p].type === "li" ? 14 : 0; let last = null;
  V.nums.forEach((el) => {
    const w = el.parentElement, r = w.getBoundingClientRect(), page = pdf() ? t[+w.dataset.i].page : null, col = Math.min(...list.filter((q, k) => !page || t[para.a + k].page === page).map((q) => q.left)), mid = r.left > col + 24;
    w.classList.toggle("starts", mid); const twin = last && Math.abs(last.top - r.top) < 6; el.style.left = (twin ? -8 : Math.max(col - 21 - li, edge + 1) - r.left) + "px"; el.classList.toggle("up", !!twin); last = r;
  });
}
function numbers() { V.nums = new Map(); let d = 0; for (const [s, list] of groups()) { const el = h("button", { class: "num", "data-s": s, "aria-expanded": true, "aria-label": `Step ${list[0][1] + 1}`, style: `animation-delay:${d++ * 90}ms`, onkeydown: (e) => { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); toggleStep(s); } } }, String(list[0][1] + 1)); T()[list[0][2].a].el.append(el); V.nums.set(s, el); } placeNums(); }
const stepRows = (s, list) => list.map(([text, i]) => h("button", { class: "step", title: "Fold this step", ...lights2(groups().get(s)[0][2]), onclick: () => { paint(-1, -2, "lit"); toggleStep(s); } }, h("i", {}, i + 1), h("span", {}, text)));
function openSteps() { const todo = [...groups()].filter(([s]) => !V.strips.has(s)); openCuts(todo.map(([s, list], k) => ({ plan: plan(B().sent[H.p][s].b), kids: stepRows(s, list), cls: "strip", delay: k * 90 }))).forEach((c, k) => { V.strips.set(todo[k][0], c); V.nums.get(todo[k][0]).setAttribute("aria-expanded", "true"); }); placeNums(); }
function toggleStep(s) {
  if (mode() !== "line") { const r = B().sent[H.p][s]; paint(r.a, r.b, "lit"); return setTimeout(() => paint(-1, -2, "lit"), 1400); }
  if (V.strips.has(s)) { closeCut(V.strips.get(s)); V.strips.delete(s); V.nums.get(s).setAttribute("aria-expanded", "false"); }
  else { const [c] = openCuts([{ plan: plan(B().sent[H.p][s].b), kids: stepRows(s, groups().get(s)), cls: "strip" }]); V.strips.set(s, c); V.nums.get(s).setAttribute("aria-expanded", "true"); inView(c); }
  placeNums();
  if (V.main && H.phase === "answer") changeCut(V.main, keepOnly(content()));
}
function foldSteps() { V.strips.forEach((c, s) => { closeCut(c); V.nums.get(s).setAttribute("aria-expanded", "false"); }); V.strips.clear(); }
function clearSteps() { V.strips?.forEach(closeCut); V.strips?.clear(); V.nums?.forEach((n) => { n.parentElement?.classList.remove("starts"); n.remove(); }); V.nums = null; }

/* ---------- Marks that stay ---------- */
function marks(fresh) {
  T().forEach((t) => { for (const e of [t.el, t.front, t.sp]) if (e) { e.classList.remove("kept", "kept-end", "fresh"); e.style.background = ""; } t.el.querySelector(".tick")?.remove(); });
  for (const x of S.hl.filter((x) => x.book === S.book)) for (let i = x.a; i <= x.b; i++) for (const e of [T()[i].el, T()[i].front, i < x.b && T()[i].sp]) if (e) e.style.background = COLORS[x.color] + "61";
  for (const n of S.notes.filter((n) => n.book === S.book)) {
    if (n.size !== "argument") for (let i = n.a; i <= n.b; i++) { const t = T()[i]; t.el.classList.add("kept"); t.el.classList.toggle("kept-end", i === n.b); t.front?.classList.add("kept"); if (i < n.b) t.sp?.classList.add("kept"); if (n.id === fresh) for (const e of [t.el, t.front, i < n.b && t.sp]) if (e) e.classList.add("fresh"); }
    if (!V.beside) T()[n.b].el.append(h("button", { class: "tick" + (n.size === "argument" ? " arg" : "") + (n.id === fresh ? " new" : ""), "data-note": n.id, "aria-label": "Your note: " + cutText(saying(n), 60), onkeydown: (e) => { if (e.key === "Enter") openNote(n); } }, h("i")));
  }
  echoes(); V.fresh = fresh; if (V.beside) layoutMargin();
}
function echoes() { // a line that touches an idea you've already written about elsewhere. Your notes, never the tutor.
  V.echo?.forEach((e) => e.remove()); V.echo = []; const used = new Set();
  B().sent.forEach((ss, p) => { let done = B().paras[p].type === "code"; ss.forEach((r) => {
    if (done || S.notes.some((n) => n.book === S.book && n.a <= r.b && n.b >= r.a)) return; const text = textOf(S.book, r.a, r.b), idea = IDEAS.find((x) => x.words.test(text)); if (!idea) return;
    const n = S.notes.find((m) => m.size !== "word" && !used.has(m.id) && (m.book !== S.book || m.b < r.a - 60) && idea.words.test([passage(m), m.q, m.body].join(" "))); if (!n) return; done = true; used.add(n.id);
    const e = h("button", { class: "echo", "aria-label": `You wrote about ${idea.name.toLowerCase()} in ${n.book === S.book ? "this book" : BOOKS[n.book].short}`, onclick: (ev) => { ev.stopPropagation(); peek(n); }, onmouseenter: () => paint(r.a, r.b, "wash"), onmouseleave: () => paint(-1, -2, "wash") }, h("i")); T()[r.a].el.append(e); V.echo.push(e);
  }); });
}

/* ---------- Side peek, notes in this book, connecting ---------- */
function panel(name, head, kids, foot) {
  closeMenu(); V.peek?.remove(); R.querySelector(".scrim")?.remove(); V.back0 = document.activeElement; const scrim = small() && h("div", { class: "scrim", onclick: () => closePeek() });
  V.peek = h("aside", { class: "peek ui", role: "dialog", "aria-label": name }, small() && h("div", { class: "grab" }), h("header", {}, h("b", {}, head), h("button", { class: "shut", "aria-label": "Close", html: ICON.x, onclick: () => closePeek() })), h("div", { class: "in" }, kids), foot && h("footer", {}, foot));
  if (scrim) { R.append(scrim); dragSheet(V.peek); } R.append(V.peek); V.peek.offsetWidth; V.peek.classList.add("open"); scrim && scrim.classList.add("open");
}
function dragSheet(p) { let y = null; const g = p.querySelector(".grab"); g.addEventListener("pointerdown", (e) => { y = e.clientY; g.setPointerCapture(e.pointerId); p.style.transition = "none"; }); g.addEventListener("pointermove", (e) => { if (y != null) p.style.transform = `translateY(${Math.max(0, e.clientY - y)}px)`; }); const end = (e) => { if (y == null) return; const d = e.clientY - y; y = null; p.style.transition = p.style.transform = ""; if (d > 90) closePeek(); }; g.addEventListener("pointerup", end); g.addEventListener("pointercancel", end); }
function closePeek() { const p = V.peek; if (!p) return; V.peek = null; p.classList.remove("open"); const s = R.querySelector(".scrim"); s?.classList.remove("open"); setTimeout(() => { p.remove(); s?.remove(); }, still ? 0 : 380); V.back0?.focus?.({ preventScroll: true }); }
function peek(n) {
  const b = BOOKS[n.book], p = b.tok[n.a].p, code = b.paras[p].type === "code", para = h("div", { class: "para" + (code ? " code" : "") });
  for (let i = b.para[p].a; i <= b.para[p].b; i++) { const t = b.tok[i]; if (code && i > b.para[p].a && t.s !== b.tok[i - 1].s) para.append(h("br")); para.append(h("span", { class: i >= n.a && i <= n.b ? "wash" : "" }, t.text + (t.join ? "" : " "))); }
  const links = n.links.map(noteById).filter(Boolean), here = L.view === "reader" && n.book === S.book;
  panel("Your note", b.title, [yours(n), comesBack(n), h("p", { class: "meta" }, `${b.chapter}${n.dev ? ` · kept on your ${NAME[n.dev]}` : ""}`), para, links.length > 0 && h("div", { class: "linked" }, h("span", {}, "Connected"), links.map((m) => mineRowTo(m)))], btn(here ? "Go to this line" : "Open the book here", () => { closePeek(); go(n); }, "primary"));
  setTimeout(() => { const w = V.peek?.querySelector(".wash"); if (w && w.offsetTop > V.peek.querySelector(".in").clientHeight - 80) V.peek.querySelector(".in").scrollTo({ top: w.offsetTop - 160 }); }, 30);
}
const mineRowTo = (m) => h("button", { class: "mine", onclick: () => peek(m) }, cutText(saying(m), 110), h("small", {}, BOOKS[m.book].short));
function openNotes() {
  const list = S.notes.filter((n) => n.book === S.book).sort((a, b) => a.a - b.a);
  panel("Notes in this book", "Notes in this book", list.length ? list.map((n) => h("button", { class: "mine" + (n.size === "word" ? " wd" : ""), onclick: () => { closePeek(); go(n, true); } }, said(n), h("small", {}, where(n, 60)))) : [h("p", { class: "meta" }, "No notes yet. Select something in the book to start.")], btn("All notes", () => { closePeek(); leaveBook("notes"); }));
}
async function go(n, open) {
  const inBook = L.view === "reader", change = !inBook || n.book !== S.book, was = { book: S.book, i: S.places[S.book]?.i || 0 };
  if (change) { await openBook(n.book, open ? { a: n.a, b: n.b, note: n } : { a: n.a, b: n.b }); if (inBook) pill(`Back to ${BOOKS[was.book].short}`, () => openBook(was.book, { a: was.i, b: was.i - 1 })); return; }
  reveal(n, true); if (open) openNote(n); else { drop(); paint(n.a, n.b); setTimeout(() => !H && paint(-1, -2), 2200); }
}
function reveal(r, offer) { // jump inside this book, with a way back
  paint(r.a, r.b, "lit"); setTimeout(() => paint(-1, -2, "lit"), 1800); if (V.leafed) { const at = V.at, to = leafOf(r.a); if (to !== at) { drop(); turn(to, true); pill("Back to where you were", () => turn(at, true)); } return; }
  const v = V.scroll.getBoundingClientRect(), q = T()[r.a].el.getBoundingClientRect(); if (q.top > v.top + 60 && q.bottom < v.bottom - 30) return;
  const top = V.scroll.scrollTop; V.scroll.scrollBy({ top: q.top - v.top - 170, behavior: still ? "auto" : "smooth" }); pill("Back to where you were", () => V.scroll.scrollTo({ top, behavior: still ? "auto" : "smooth" }));
}
function pill(label, fn, ms) { R.querySelector(".pill")?.remove(); const p = h("button", { class: "pill", onclick: () => { p.remove(); fn(); } }, label); R.append(p); setTimeout(() => p.remove(), ms || 12000); }
function toast(label) { R.querySelector(".toast")?.remove(); const t = h("div", { class: "toast", role: "status" }, label); R.append(t); setTimeout(() => t.remove(), 2200); }

/* ---------- Menus ---------- */
function menu(at, kids, cls = "") {
  const again = V.menuAt === at; closeMenu(); if (again) return; V.menuAt = at; at.setAttribute("aria-expanded", "true"); V.menu = h("div", { class: `menu ui ${cls}`, role: "menu" }, kids); R.append(V.menu);
  const w = R.getBoundingClientRect(), r = at.getBoundingClientRect(), m = V.menu; m.style.left = Math.max(12, Math.min(r.left - w.left, w.width - m.offsetWidth - 12)) + "px"; const low = r.bottom - w.top + 8; m.style.top = (low + m.offsetHeight < w.height - 10 ? low : Math.max(8, r.top - w.top - m.offsetHeight - 10)) + "px";
}
function closeMenu() { V.menu?.remove(); V.menuAt?.setAttribute("aria-expanded", "false"); V.menu = V.menuAt = null; }
const row = (label, sub, fn, on) => h("button", { class: "row", role: "menuitem", "aria-current": on ? "true" : null, onclick: () => { closeMenu(); fn(); } }, label, sub && h("small", {}, sub));
const contents = (at) => { const c = CONTENTS[S.book], rows = c.list.map((t, i) => row(t, null, () => { closePeek(); if (c.para) return go2(B().para[c.para[i]].a); i === c.at ? go2(0) : toast("Only one chapter is in the mock"); }, i === c.at)); small() ? panel("Contents", "Contents", h("div", { class: "toc" }, rows)) : menu(at, rows, "toc"); };
const go2 = (i) => { drop(); V.leafed ? turn(leafOf(i), true) : V.scroll.scrollTo({ top: i ? V.scroll.scrollTop + T()[i].el.getBoundingClientRect().top - V.scroll.getBoundingClientRect().top - 110 : 0, behavior: still ? "auto" : "smooth" }); };
const looks = (at) => menu(at, [h("div", { class: "looks" }, h("div", { class: "segs" }, [["light", "Light"], ["dark", "Dark"]].map(([k, l]) => h("button", { "aria-pressed": S.theme === k, onclick: () => { setTheme(k); closeMenu(); } }, l))), !pdf() && h("div", { class: "segs" }, [[.9, "Small"], [1, "Medium"], [1.15, "Large"]].map(([k, l]) => h("button", { "aria-pressed": S.type === k, onclick: async () => { const i = V.leafed ? V.starts[V.at] : S.places[S.book].i; S.type = k; save(); applyLook(); closeMenu(); await mount(i); } }, l))))], "lk");
const moreMenu = (at) => menu(at, [h("div", { class: "dots" }, COLORS.map((c, i) => h("button", { style: `--c:${c}`, "aria-label": `Highlight ${["yellow", "green", "blue", "pink", "purple", "orange"][i]}`, onclick: () => { const same = S.hl.find((x) => x.book === S.book && x.a === H.a && x.b === H.b); S.hl = S.hl.filter((x) => x !== same); if (same?.color !== i) S.hl.push({ book: S.book, a: H.a, b: H.b, color: i }); save(); drop(); marks(); } }))),
  H.size !== "argument" && row("Select the whole paragraph", null, () => resize("argument")), row("Write a note", null, () => { H.direct = true; write(); }), row("Listen from here", null, () => { const t = T()[H.a]; listen({ p: t.p, s: t.s }); }), row("Copy", null, () => { const t = textOf(S.book, H.a, H.b); (navigator.clipboard?.writeText(t) ?? Promise.reject()).then(() => toast("Copied"), () => toast("Couldn’t copy here")); })]);
function connectMenu(at, n) { // other books first, since that is what connecting is for
  const link = (m) => { const on = n.links.includes(m.id); for (const [x, y] of [[n, m], [m, n]]) x.links = on ? x.links.filter((id) => id !== y.id) : [...new Set([...x.links, y.id])]; save(); if (small()) closePeek(); show(); };
  const list = S.notes.filter((m) => m.id !== n.id && m.size !== "word"), books = [...new Set(list.map((m) => m.book))].sort((a, b) => (a === n.book) - (b === n.book)), state = (m) => (n.links.includes(m.id) ? "Connected. Choose to disconnect." : small() ? null : cutText(passage(m), 44));
  const kids = books.flatMap((b) => [h("p", { class: "from" }, b === n.book ? "This book" : BOOKS[b].title), ...list.filter((m) => m.book === b).map((m) => (small() ? h("button", { class: "mine", onclick: () => link(m) }, saying(m), state(m) && h("small", {}, state(m))) : row(cutText(saying(m), 70), state(m), () => link(m))))]);
  small() ? panel("Connect", "Connect this note", [yours(n), ...kids]) : menu(at, kids, "tall");
}

/* ---------- Listening: no sound in the mock, but the page follows along ---------- */
function listen(at) {
  document.activeElement?.blur?.();
  stopListening(); drop(); closePeek(); const list = B().sent.flatMap((ss, p) => ss.map((r, s) => ({ ...r, p, s }))), i0 = S.places[S.book]?.i || 0;
  let k = at ? list.findIndex((x) => x.p === at.p && x.s === at.s) : Math.max(0, list.findIndex((x) => x.b >= i0 && T()[x.a].el.getBoundingClientRect().top > V.scroll.getBoundingClientRect().top + 30)), i = list[k].a, on = true;
  const play = icon("pause", "Pause", () => { on = !on; play.innerHTML = ICON[on ? "pause" : "play"]; play.setAttribute("aria-label", on ? "Pause" : "Play"); on ? tick() : clearTimeout(V.tts.t); }, "ib play"), jump = (d) => { k = Math.max(0, Math.min(list.length - 1, k + d)); i = list[k].a; clearTimeout(V.tts.t); follow(); tick(); };
  const bar = h("div", { class: `player ui${DEV === "android" ? "" : " glass"}` }, icon("prev", "Back a sentence", () => jump(-1)), play, icon("next", "Forward a sentence", () => jump(1)), btn("Explain this", () => { const r = list[k]; stopListening(); select(r.a, r.b, "sentence"); ask(); }), h("button", { class: "ib", "aria-label": "Stop listening", html: ICON.x, onclick: () => stopListening() }));
  R.append(bar); V.tts = { bar, t: 0 }; R.classList.add("listening"); R.classList.remove("chrome");
  const follow = () => { const e = T()[i].el; if (V.leafed) { const p = leafOf(i); if (p !== V.at) turn(p, true); return; } const v = V.scroll.getBoundingClientRect(), r = e.getBoundingClientRect(); if (r.top < v.top + 60 || r.bottom > v.bottom - 150) V.scroll.scrollBy({ top: r.top - v.top - v.height * .3, behavior: still ? "auto" : "smooth" }); };
  const tick = () => { const r = list[k]; paint(r.a, r.b, "spoken"); paint(i, i, "say"); follow(); V.tts.t = setTimeout(() => { if (!on || !V.tts) return; if (++i > r.b) { if (++k >= list.length) return stopListening(); i = list[k].a; } tick(); }, 150 + T()[i].text.length * 34 + (/[.,;:]/.test(T()[i].text) ? 160 : 0)); }; tick();
}
function stopListening() { if (!V.tts) return; clearTimeout(V.tts.t); V.tts.bar.remove(); V.tts = null; R.classList.remove("listening"); if (V.scroll) { paint(-1, -2, "spoken"); paint(-1, -2, "say"); } }

/* ---------- Every device stays in step ---------- */
function applyLook() { document.documentElement.dataset.theme = S.theme; R.style.setProperty("--type", S.type); }
function setTheme(t) { S.theme = t; save(); applyLook(); }
addEventListener("storage", (e) => {
  if (e.key !== KEY || !e.newValue) return;
  const had = new Set(S.notes.map((n) => n.id));
  const before = JSON.stringify([S.notes, S.hl]);
  const prevOff = !!S.offline;
  const prevAway = JSON.stringify(S.away);
  const prevWrap = JSON.stringify(S.wrap);
  const prevType = S.type;
  const parsed = JSON.parse(e.newValue);
  Object.assign(S, parsed);
  synced = snapshot();
  applyLook();
  if (H?.note) { const n = noteById(H.note.id); n ? (H.note = n) : drop(); }
  const fresh = S.notes.find((n) => !had.has(n.id));
  const changed = JSON.stringify([S.notes, S.hl]) !== before;
  if (prevOff !== !!S.offline) { offlineChanged(); return; }
  if (L.view === "reader") {
    if (prevType !== S.type) mount(S.places[S.book].i);
    else if (V.page && !V.gone) {
      if (changed) { marks(fresh?.id); if (H?.phase === "note") show(); }
      if (prevAway !== JSON.stringify(S.away)) placeSlips();
      if (prevWrap !== JSON.stringify(S.wrap)) refreshSheet(false);
    }
  } else if (L.view === "review") {
    refreshReview(false);
  } else if (!L.q) {
    const y = V.home.querySelector(".content"), top = y.scrollTop;
    home(L.view);
    const c = V.home.querySelector(".content");
    c.scrollTop = top;
    if (fresh) c.querySelector(`[data-id="${fresh.id}"]`)?.classList.add("in");
  }
});
document.addEventListener("pointerdown", (e) => { if (V.menu && !e.target.closest(".menu") && !V.menuAt.contains(e.target)) closeMenu(); }, true);
document.addEventListener("keydown", (e) => {
  const typing = e.target.closest?.("input,textarea");
  if (e.key === "Escape") { if (V.menu) closeMenu(); else if (V.peek) closePeek(); else if (H) drop(); else if (V.tts) stopListening(); }
  else if (e.key === "Enter" && !typing && H?.phase === "select" && !e.target.closest?.("button")) { e.preventDefault(); ask(); }
  else if (e.key === "f" && (e.metaKey || e.ctrlKey) && DEV === "mac" && L.view !== "reader") { e.preventDefault(); R.querySelector(".field")?.focus(); }
  else if (V.leafed && !typing && /^Arrow(Left|Right)$/.test(e.key)) turn(V.at + (e.key === "ArrowRight" ? 1 : -1));
});
let wasMode = mode(), wide = R.clientWidth, settleT = 0;
new ResizeObserver(() => { if (Math.abs(R.clientWidth - wide) < 2) return; wide = R.clientWidth; clearTimeout(settleT); settleT = setTimeout(async () => { const m = mode(), changed = m !== wasMode; wasMode = m; if (L.view !== "reader") return; const k = H && { ...H }; await mount(V.leafed ? V.starts[V.at] : S.places[S.book]?.i || 0); if (k) { H = k; paint(H.a, H.b); show(); } }, 160); }).observe(R);

/* ---------- Jumping to a moment (used by the page around the devices) ---------- */
const TRY = { darwin: { word: ["struggle", 1, 3], sentence: [1, 0], argument: 2 }, malthus: { word: ["geometrical", 1, 1], sentence: [1, 1], argument: 5 }, growth: { word: ["geometrically", 0, 1], sentence: [0, 0], argument: 5 } };
async function moment(name, id, go) {
  await ready; closePeek(); if (LEARN.includes(name)) return learnMoment(name); if (name === "library" || name === "notes") { L.q = ""; if (L.view === "reader") return leaveBook(name); return home(name); }
  if (id && !BOOKS[id]) id = null; if (L.view !== "reader" || (id && id !== S.book)) await openBook(id || S.places.last || "darwin"); drop(); stopListening(); if (name === "read") return; if (name === "listen") return listen({ p: 1, s: 0 });
  const size = name === "write" ? "sentence" : name, t = TRY[S.book][size], b = B(); let a, z;
  if (size === "word") { a = b.para[t[1]].a; while (clean(b.tok[a].text) !== t[0]) a++; z = a + t[2] - 1; } else if (size === "sentence") ({ a, b: z } = b.sent[t[0]][t[1]]); else ({ a, b: z } = b.para[t]);
  if (V.leafed) turn(leafOf(a), true); else V.scroll.scrollTop += T()[a].el.getBoundingClientRect().top - V.scroll.getBoundingClientRect().top - (small() ? 240 : 190);
  select(a, z, size); if (name === "write") { H.direct = true; write(); } else if (go) setTimeout(() => H?.phase === "select" && ask(), still ? 0 : 700);
}
addEventListener("message", (e) => { if (e.origin !== location.origin) return; const d = e.data || {}; if (d.moment) moment(d.moment, d.book, d.ask); if (d.theme) setTheme(d.theme); if (typeof d.offline === "boolean") setOffline(d.offline); if (d.reset) { localStorage.removeItem(KEY); location.reload(); } });

document.documentElement.classList.add(DEV); R.className = `win ${DEV}${small() ? " small" : ""}${touch() ? " touch" : ""}${FRAMED ? " framed" : ""}${S.offline ? " offline" : ""}`; applyLook();
if (FRAMED && touch()) R.append(h("div", { class: "status", "aria-hidden": "true" }, h("span", {}, DEV === "android" ? "9:30" : "9:41"), h("span", { html: DEV === "android" ? `<svg width="17" height="13" viewBox="0 0 17 13" fill="currentColor"><path d="M8.5 13 0 3.2C2.3 1.2 5.3 0 8.5 0S14.700 1.200 17 3.200z"/></svg><svg width="13" height="13" viewBox="0 0 13 13" fill="currentColor"><path d="M13 0v13H0z"/></svg><svg width="9" height="14" viewBox="0 0 9 14" fill="currentColor"><path d="M3 0h3v1.500h2A1 1 0 0 1 9 2.500V13a1 1 0 0 1-1 1H1a1 1 0 0 1-1-1V2.500a1 1 0 0 1 1-1h2z"/></svg>` : `<svg width="18" height="12" viewBox="0 0 18 12" fill="currentColor"><rect y="8" width="3" height="4" rx="1"/><rect x="5" y="5" width="3" height="7" rx="1"/><rect x="10" y="2.5" width="3" height="9.5" rx="1"/><rect x="15" width="3" height="12" rx="1"/></svg><svg width="26" height="12" viewBox="0 0 26 12" fill="none"><rect x=".5" y=".5" width="22" height="11" rx="3.4" stroke="currentColor" opacity=".4"/><rect x="2" y="2" width="17" height="8" rx="2" fill="currentColor"/><path d="M24.5 4v4" stroke="currentColor" stroke-width="1.6" opacity=".5"/></svg>` })), h("div", { class: "homebar", "aria-hidden": "true" }));
const first = location.hash.slice(1).split("-"); home("library"); if (first[0]) moment(first[0], first[1]);
parent !== window && parent.postMessage({ up: DEV }, location.origin);
