// Moments 1-3 (Re-entry, Anti-Sycophantic Honest Check, Chapter Wrap + 2-Note Synthesis),
// plus evidence jumping with a persistent return pill, Notes extras, and Offline degradation.
// Loads after engine.js and before app.js, so app.js helpers are called only inside functions.
"use strict";

let saveT = 0;
const saveSoon = () => { clearTimeout(saveT); saveT = setTimeout(save, 220); };
addEventListener("pagehide", () => { if (saveT) save(); });

const mock = (label, fn) => h("button", { class: "mockfill", title: "Only in the mock, so you can try this without typing", onclick: fn }, label, h("i", {}, "mock"));
const listOf = (xs) => (xs.length < 3 ? xs.join(" and ") : xs.slice(0, -1).join(", ") + ", and " + xs.at(-1));
const oneDp = (n) => (Math.round(n * 10) / 10).toFixed(1);
const dayWord = (n) => `${n} day${Number(n) === 1 ? "" : "s"}`;
const bookLabel = (id) => (id === "darwin" ? "Darwin" : id === "malthus" ? "Malthus" : id === "growth" ? "growth.md" : BOOKS[id]?.short || id);

/* ---------- Engraved botanical sprig (from Astra) ---------- */
function sprig() {
  const leaf = (x, y, angle, k) => {
    let veins = "";
    for (let i = 1; i <= 8; i++) {
      const t = -2.65 * i, w = 5.7 * Math.sin(i * 0.32);
      veins += `M0 ${t}l${w} ${-w * 0.95}M0 ${t + 1}l${-w} ${-w * 0.95}`;
    }
    return `<g transform="translate(${x},${y}) rotate(${angle}) scale(${k})"><path d="M0 0Q-12-11 0-29Q12-12 0 0ZM0 0V-28"/><path stroke-width=".45" d="${veins}"/></g>`;
  };
  return h("span", {
    class: "sprig",
    "aria-hidden": "true",
    html: `<svg viewBox="0 0 108 100" stroke="currentColor" stroke-width="1" fill="none" stroke-linecap="round"><path d="M12 95Q30 66 48 57T85 18M31 70Q32 50 23 40M49 57Q63 53 80 61M64 46Q60 26 48 18M74 34L88 33M32 70L52 79"/>${[[24,42,-25,1.02],[31,60,24,.9],[37,65,-13,.68],[51,79,106,1.2],[80,61,109,.89],[63,56,69,1.03],[49,19,-48,.72],[61,34,-6,1],[78,29,40,1.12],[87,33,78,.67],[24,79,-83,.68]].map((v) => leaf(...v)).join("")}</svg>`,
  });
}

/* ---------- Exact book spans + persistent return pill ---------- */
function spanIn(bookId, [p, s], q) {
  const b = BOOKS[bookId], t = b.tok, r = b.sent[p][s];
  if (!q) return r;
  const parts = q.split("…").map((x) => split(x.trim()).map(clean).filter(Boolean));
  const seek = (ws, from) => {
    for (let i = from; i <= r.b - ws.length + 1; i++) {
      if (ws.every((w, k) => clean(t[i + k].text) === w)) return i;
    }
    return -1;
  };
  const a = seek(parts[0], r.a);
  if (a < 0) return r;
  const last = parts.at(-1), z = parts.length > 1 ? seek(last, a) : a;
  return z < 0 ? r : { a, b: z + last.length - 1 };
}

function clearReturn(kind) {
  if (kind && V.returnTo?.dataset.kind !== kind) return;
  V.returnTo?.remove();
  V.returnTo = null;
  if (V.page) V.page.querySelectorAll(".evidence").forEach((el) => el.classList.remove("evidence"));
}

function positionAt(i, offset) {
  if (!V.scroll || !T()[i]?.el) return;
  V.scroll.scrollTop += T()[i].el.getBoundingClientRect().top - V.scroll.getBoundingClientRect().top - offset;
}

function showSource(r, kind, back) {
  clearReturn();
  if (V.leafed) turn(leafOf(r.a), true);
  else positionAt(r.a, small() ? 158 : 195);
  for (const t of T().slice(r.a, r.b + 1)) {
    for (const el of [t.el, t.front, t.sp]) el?.classList.add("evidence");
  }
  const labels = { review: "review", wrap: "chapter wrap", check: "my draft" };
  const pillBtn = btn([h("span", { html: ICON.back }), "Back to " + (labels[kind] || "where you were")], () => {
    clearReturn();
    if (back) back();
  }, "return-source", { "data-kind": kind });
  V.returnTo = pillBtn;
  (V.reader || R).append(pillBtn);
  if (small()) R.classList.remove("chrome");
}

function alignLesson() {
  if (V.beside && V.card) { layoutMargin(); drawWire(false); return; }
  if (!V.main || !V.scroll) return;
  const gap = Math.max(small() ? 76 : 38, Math.min(200, V.scroll.clientHeight - V.main.host.offsetHeight - (small() ? 60 : 34)));
  V.scroll.scrollTop += V.main.host.getBoundingClientRect().top - V.scroll.getBoundingClientRect().top - gap;
}

function lightUp(r, kind, back) {
  const on = () => paint(r.a, r.b, "lit");
  const off = () => paint(-1, -2, "lit");
  return {
    onmouseenter: on,
    onmouseleave: off,
    onfocus: on,
    onblur: off,
    onclick: () => (kind ? showSource(r, kind, back || (() => alignLesson())) : reveal(r)),
  };
}

function refit() {
  if (V.main?.P) settle(V.main.P);
  if (V.beside && V.margin) layoutMargin();
}

const ribbonRow = (label) => h("div", { class: "think small", role: "status" }, h("span", { html: RIBBON }), label);

/* ---------- Per-device drafts (never lost, never overwrite sibling frame) ---------- */
function getDraft(key) {
  return S.drafts?.[DEV]?.[key];
}
function setDraft(key, value) {
  S.drafts ||= {};
  const local = (S.drafts[DEV] ||= {});
  if (value == null) delete local[key];
  else local[key] = value;
  saveSoon();
}
function allDrafts() {
  const out = [];
  for (const [dev, map] of Object.entries(S.drafts || {})) {
    if (!map || typeof map !== "object") continue;
    for (const [key, val] of Object.entries(map)) {
      if (val && typeof val === "object" && val.kind === "passage" && (val.body || "").trim()) {
        out.push({ key, dev, ...val });
      }
    }
  }
  return out;
}

const draftKey = () => (H.note ? "n:" + H.note.id : `${S.book}:${H.a}:${H.b}`);
function stashDraft() {
  const k = draftKey();
  const body = (H.body || "").trim();
  if (!body || (H.note && body === H.note.body)) setDraft(k, null);
  else setDraft(k, { kind: "passage", book: S.book, a: H.a, b: H.b, size: H.size, note: H.note?.id || null, q: H.q || "", body: H.body });
}
const dropDraft = () => setDraft(draftKey(), null);

async function resumeDraft(d) {
  const n = d.note && noteById(d.note);
  if (L.view !== "reader" || S.book !== d.book) await openBook(d.book, { a: d.a, b: d.a - 1 });
  else drop();
  if (n) {
    openNote(n);
    H.q = d.q || n.q || "";
    H.body = d.body;
    H.restored = true;
    return write();
  }
  if (V.leafed) turn(leafOf(d.a), true);
  else positionAt(d.a, small() ? 160 : 140);
  select(d.a, d.b, d.size || "sentence");
  H.direct = true;
  H.q = d.q || "";
  H.body = d.body;
  H.restored = true;
  write();
}

/* ---------- Moment 2: Anti-Sycophantic Honest Check ---------- */
function rubricKey() {
  return `${S.book}:${H.p}.${T()[H.a].s}`;
}

function rubricFor() {
  const own = H.size === "sentence" && RUBRICS[rubricKey()];
  if (own) return own;
  const t = T()[H.a];
  const fuzzy = (text) => ({ test: (draft) => inCommon(stems(draft), text) > 0 });
  if (H.size === "sentence") {
    return {
      points: B().paras[t.p].s[t.s].p.map(([q, plain]) => ({
        says: plain, q, at: [t.p, t.s], hit: fuzzy(q + " " + plain),
        holds: `Your draft touches on this: ${plain}`, missing: plain,
      })),
      twists: EXAMPLE[rubricKey()]
        ? [{ text: `Swap in this case: “${EXAMPLE[rubricKey()]}” Does your wording still fit?`, at: [t.p, t.s] }]
        : [],
    };
  }
  const steps = B().paras[H.p].a;
  const mid = steps[Math.min(1, steps.length - 1)];
  return {
    points: steps.map(([text, s]) => ({
      says: text, q: null, at: [H.p, s], hit: fuzzy(text),
      holds: `Your draft touches on this step: ${text}`, missing: text,
    })),
    twists: [{ text: `Suppose this step were false: “${mid[0]}” Which part of your version would fall?`, at: [H.p, mid[1]] }],
  };
}

function writing() {
  const saved = getDraft(draftKey());
  if (H.body === undefined) {
    if (saved?.body) { H.body = saved.body; H.q ??= saved.q || ""; H.restored = true; }
    else H.body = H.note ? H.note.body : "";
  }
  if (H.q === undefined) H.q = H.note ? H.note.q : H.more?.findLast((m) => m.q)?.q || "";

  const rub = H.size === "sentence" && RUBRICS[rubricKey()];
  const word = H.size === "word";
  const c = H.chk;
  const waiting = c?.state === "list" || c?.state === "read";

  const area = h("textarea", {
    rows: c?.state === "done" ? 3 : 4,
    "aria-label": "In your own words",
    placeholder: "In your own words",
    readonly: waiting,
    oninput: (e) => { H.body = e.target.value; stashDraft(); sync(); },
    onkeydown: (e) => { if (e.key === "Enter" && (e.metaKey || e.ctrlKey) && H.body.trim()) keepWords(); },
  });
  const q = h("input", {
    "aria-label": "Your question",
    placeholder: "Your question, if you have one",
    oninput: (e) => { H.q = e.target.value; stashDraft(); },
  });
  area.value = H.body;
  q.value = H.q;

  const keepWords = () => {
    const f = { q: (H.q || "").trim(), body: H.body.trim() };
    dropDraft();
    clearReturn("check");
    keep(f);
  };
  const back = () => {
    clearReturn("check");
    if (H.note) {
      dropDraft();
      H.q = H.body = H.chk = H.cmp = H.restored = undefined;
      save();
      return openNote(H.note);
    }
    H.phase = H.direct ? "select" : "answer";
    show();
  };

  const foot = h("div", { class: "foot" });
  const same = () => H.chk?.state === "done" && H.body.trim() === H.chk.draft;
  let was;
  const sync = () => {
    const now = [!H.body.trim(), same(), waiting, !!S.offline].join();
    if (now === was) return;
    const first = was === undefined;
    was = now;
    const none = !H.body.trim();
    const reviseBtn = same() ? btn("Revise", () => {
      area.focus({ preventScroll: true });
      area.setSelectionRange(area.value.length, area.value.length);
    }, "primary") : null;
    const kids = [
      reviseBtn,
      btn(H.chk?.state === "done" ? "Keep my words" : "Keep", keepWords, reviseBtn ? "quiet" : "primary", { disabled: none || waiting }),
      !word && !reviseBtn && btn(H.chk?.state === "done" ? "Check again" : "Check", runCheck, "quiet", { disabled: none || waiting }),
      !word && H.chk?.state !== "done" && btn("Compare", () => { H.cmp = H.cmp ? null : {}; show(); }, "quiet", { "aria-pressed": !!H.cmp, disabled: waiting, title: "Set your words beside the passage and judge for yourself" }),
      btn(H.note ? "Cancel" : "Back", back),
    ];
    foot.replaceChildren(...keepOnly(kids));
    if (!first) {
      area.closest(".writing")?.classList.toggle("stale", H.chk?.state === "done" && !same());
      refit();
    }
  };
  sync();

  return h("div", { class: "writing" + (H.chk?.state === "done" && !same() ? " stale" : "") },
    c?.state === "off" && offNote(),
    c?.state === "done" && checkView(c),
    H.cmp && compareView(),
    c?.state === "done" && c.twist && h("div", { class: "twist" },
      h("h4", {}, "Change one thing"),
      c.twist.at
        ? h("button", { class: "held", ...lightUp(spanIn(S.book, c.twist.at), "check", () => alignLesson()) }, c.twist.text)
        : h("p", {}, c.twist.text)),
    h("div", { class: "write" }, (c?.state !== "done" || H.q) && q, area),
    H.restored && !c && h("small", { class: "kepts" }, "Your unsaved draft from before."),
    waiting && ribbonRow(c.state === "list" ? "Listing what the passage says, before reading your draft" : "Reading your draft against that list"),
    rub && !waiting && !H.body.trim() && mock("Try a flawed draft", () => { H.body = rub.flawed; stashDraft(); show(); }),
    foot);
}

function runCheck() {
  stashDraft();
  clearReturn("check");
  if (S.offline) {
    H.chk = { state: "off" };
    H.cmp ||= {};
    return show();
  }
  const draft = H.body.trim();
  const rub = rubricFor();
  const c = (H.chk = { state: "list", draft });
  H.cmp = null;
  show();
  const next = (fn, ms) => setTimeout(() => {
    if (H?.chk === c && H.phase === "write" && !S.offline) fn();
  }, still ? 0 : ms);
  next(() => {
    c.state = "read";
    show();
    next(() => {
      const list = judge(rub.points, draft);
      const r = readingOf(draft);
      const twist = rub.twists.length
        ? (r.need && rub.twists[1] ? rub.twists[1] : rub.twists[0])
        : null;
      Object.assign(c, { state: "done", list, twist });
      show();
      if (!touch()) R.querySelector(".write textarea")?.focus({ preventScroll: true });
    }, 900);
  }, 900);
}

const part = (name, ...kids) => h("section", {}, h("h4", {}, name), ...kids);

function checkView(c) {
  const range = (p) => spanIn(S.book, p.at, p.q);
  const holds = c.list.filter((x) => x.status === "holds").slice(0, 2);
  const issues = c.list
    .filter((x) => x.status !== "holds" && !x.p.bonus)
    .sort((a, b) => (a.status === "inverted" ? 0 : 1) - (b.status === "inverted" ? 0 : 1))
    .slice(0, 3);
  const labels = { holds: "In your draft", missing: "Missing", inverted: "Turned around" };
  return h("div", { class: "hcheck", "aria-live": "polite" },
    h("p", { class: "stalemark" }, "This check was on your earlier wording."),
    part("What holds up", holds.length
      ? holds.map((x) => h("button", { class: "held", ...lightUp(range(x.p), "check", () => alignLesson()) }, x.p.holds))
      : h("p", { class: "nil" }, "Nothing in this draft matches the passage yet.")),
    part("What’s missing or turned around", issues.length
      ? issues.map((x) => h("button", { class: "pair", ...lightUp(range(x.p), "check", () => alignLesson()) },
        h("span", { class: "frag" + (x.frag ? "" : " gap") }, x.frag ? `“${x.frag}”` : "Not in your draft"),
        h("q", {}, x.p.q || cutText(textOf(S.book, range(x.p).a, range(x.p).b), 110)),
        h("span", {}, x.p[x.status])))
      : h("p", { class: "nil" }, "Nothing on the list is missing or turned around.")),
    h("details", { class: "blind", ontoggle: refit },
      h("summary", {}, "How this was checked"),
      h("p", {}, "This list came from the passage before your draft was read. The check never changes your draft."),
      h("ul", {}, c.list.filter((x) => !x.p.bonus || x.status === "holds").map((x) => h("li", {}, x.p.says, h("small", {}, labels[x.status]))))));
}

const offNote = () => h("div", { class: "offnote" },
  S.offline
    ? [h("b", {}, "Mac Studio offline. AI Check paused."), h("p", {}, "Your draft stays here. Compare it with the passage yourself.")]
    : [h("b", {}, "The Studio is back."), btn("Check it now", runCheck, "quiet edge")]);

function compareView() {
  const t = T()[H.a];
  const rows = H.size === "argument"
    ? B().sent[H.p].map((r) => ({ q: cutText(textOf(S.book, r.a, r.b), 100), r }))
    : B().paras[t.p].s[t.s].p.map(([q]) => ({ q, r: spanIn(S.book, [t.p, t.s], q) }));
  return h("div", { class: "cmp" },
    h("h4", {}, "The passage says"),
    h("p", { class: "nil" }, "Tick each phrase your words account for."),
    rows.map((x, i) => h("button", {
      class: "tickrow",
      role: "checkbox",
      "aria-checked": !!H.cmp[i],
      ...lightUp(x.r, "check", () => alignLesson()),
      onclick: (e) => {
        H.cmp[i] = !H.cmp[i];
        e.currentTarget.setAttribute("aria-checked", String(H.cmp[i]));
      },
    }, h("i", {}), h("q", {}, x.q))));
}

/* ---------- Moment 1: Re-entry slip + traveling guess + Just now vs 4 days ago ---------- */
function placeSlips() {
  if (L.view !== "reader" || !V.page || V.gone) return;
  V.slips ||= new Map();
  const want = new Map();
  const A = S.away;
  if (S.book === A.book) {
    if (A.state !== "closed") want.set("cue", { i: V.beside ? A.i : Math.max(0, A.i - 1), kids: cueKids() });
    if (A.guess) {
      const r = spanIn(A.book, PRETEST.at);
      want.set("guess", { i: V.beside ? r.a : r.b, kids: guessKids(r) });
    }
  }
  for (const [id, x] of V.slips) {
    if (!want.has(id)) {
      V.slips.delete(id);
      x.cut ? closeCut(x.cut) : x.el.remove();
    }
  }
  for (const [id, w] of want) {
    const kids = keepOnly(w.kids);
    const old = V.slips.get(id);
    if (V.beside) {
      if (old) old.el.replaceChildren(...kids);
      else {
        const el = h("div", { class: "slip" }, kids);
        V.margin.append(el);
        V.slips.set(id, { el, i: w.i });
      }
    } else if (old) {
      changeCut(old.cut, kids);
    } else {
      const [cut] = openCuts([{ plan: plan(w.i, true), kids, cls: "slipcut", order: 2 }]);
      V.slips.set(id, { cut, i: w.i });
    }
  }
  if (V.beside) layoutMargin();
}

const slipItems = () => [...(V.slips?.values() || [])].filter((x) => x.el).map((x) => ({ el: x.el, want: topOf(x.i) - 2, h: x.el.offsetHeight }));
const setAway = (patch) => { Object.assign(S.away, patch); save(); placeSlips(); };
const cueNote = () => noteById("d2") || noteById("d1") || S.notes.find((n) => n.book === S.away.book && n.size !== "word" && n.kind !== "syn");

function cueKids() {
  const A = S.away;
  const n = cueNote();
  const cross = CUE_CROSS.filter((x) => noteById(x.id));
  const shutBtn = h("button", { class: "shut", "aria-label": "Put this away", html: ICON.x, onclick: () => setAway({ state: "closed" }) });

  if (A.state === "recall" && n) {
    const area = h("textarea", {
      rows: 2,
      "aria-label": "Recall from memory",
      placeholder: "Think it through or jot it here…",
      oninput: (e) => { S.away.recall = e.target.value; saveSoon(); },
    });
    area.value = A.recall || "";
    return [
      h("p", { class: "kicker" }, `After ${dayWord(A.days)}`),
      h("p", { class: "ask" }, CUE_ASK[n.id] || n.q || "What did you write about this chapter?"),
      h("div", { class: "write" }, area),
      h("div", { class: "foot" },
        btn("Show my note", () => setAway({ state: "shown" }), "primary"),
        btn("Read on", () => setAway({ state: "closed" }))),
      shutBtn,
    ];
  }

  if (A.state === "shown" && n) {
    const typed = (A.recall || "").trim();
    return [
      h("p", { class: "kicker" }, `After ${dayWord(A.days)}`),
      typed && h("div", { class: "just-now" }, h("span", { class: "kicker" }, "Just now"), h("p", {}, typed)),
      h("div", { class: "entry-note" }, h("span", { class: "kicker" }, `${dayWord(A.days)} ago`), yours(n)),
      h("div", { class: "foot" },
        btn("In my words", () => {
          setAway({ state: "closed", recall: "" });
          const r = spanIn("darwin", [1, 0]);
          if (V.leafed) turn(leafOf(r.a), true);
          else positionAt(r.a, small() ? 154 : 135);
          select(r.a, r.b, "sentence");
          H.direct = true;
          if (typed) { H.body = typed; stashDraft(); }
          write();
        }, "primary"),
        btn("Go to that line", () => reveal(n)),
        btn("Read on", () => setAway({ state: "closed", recall: "" }))),
      shutBtn,
    ];
  }

  if (A.state === "guess") {
    if (S.offline && !(A.gtext || "").trim()) {
      return [
        h("p", { class: "small0" }, "New questions wait for Mac Studio, which is offline."),
        h("div", { class: "foot" },
          n && btn("Recall my note", () => setAway({ state: "recall" }), "primary"),
          btn("Read on", () => setAway({ state: "closed" }))),
        shutBtn,
      ];
    }
    const ok = btn("Hold my guess", () => {
      const g = S.away.gtext.trim();
      setAway({ state: "closed", guess: g, gtext: "" });
      toast(`Your guess is waiting ${V.beside ? "beside" : "under"} the line that answers it`);
    }, "primary", { disabled: !(A.gtext || "").trim() });
    const area = h("textarea", {
      rows: 2,
      "aria-label": "Your guess",
      placeholder: "A guess is fine",
      oninput: (e) => { S.away.gtext = e.target.value; ok.disabled = !e.target.value.trim(); saveSoon(); },
    });
    area.value = A.gtext || "";
    return [
      h("p", { class: "kicker" }, "Before reading"),
      h("p", { class: "ask" }, PRETEST.ask),
      h("div", { class: "write" }, area),
      h("div", { class: "foot" }, ok, btn("Just read", () => setAway({ state: "closed" }))),
      shutBtn,
    ];
  }

  return [
    h("p", { class: "lead" }, `You stopped here ${dayWord(A.days)} ago.`),
    h("div", { class: "foot" },
      n && btn("Recall my note", () => setAway({ state: "recall" }), "quiet edge"),
      btn("Guess, then read", () => setAway({ state: "guess" }), "quiet edge", { disabled: !!S.offline, title: S.offline ? "New questions wait for Mac Studio" : null })),
    cross.length > 0 && h("button", { class: "fold", "aria-expanded": !!A.cross, onclick: () => setAway({ cross: !S.away.cross }) },
      `${cross.length === 1 ? "A note" : "Two notes"} from other books on this part`,
      h("span", { html: ICON.down })),
    A.cross && h("div", { class: "slip-cross" }, cross.map((c) => {
      const m = noteById(c.id);
      return h("button", { class: "overlap", onclick: () => peek(m) },
        cover(book(m.book), "tiny"),
        h("span", {}, h("b", {}, bookLabel(m.book)), saying(m)),
        h("span", { "aria-hidden": "true" }, "↗"));
    })),
    shutBtn,
  ];
}

const guessKids = (r) => [
  h("p", { class: "kicker" }, "Your guess, before reading"),
  h("div", { class: "yours", ...lightUp(r) }, S.away.guess),
  h("div", { class: "foot" },
    btn("Rewrite as a note", () => {
      const g = S.away.guess;
      setAway({ guess: "" });
      select(r.a, r.b, "sentence");
      H.direct = true;
      H.body = g;
      stashDraft();
      write();
    }, "quiet edge"),
    btn("Put away", () => setAway({ guess: "" }))),
];

/* ---------- Moment 3: Chapter Wrap 3-step spread + highlight audit + 2-note synthesis ---------- */
const setWrap = (patch) => { Object.assign(S.wrap, patch); save(); refreshSheet(true); };

function addWrap() {
  if (!V.page || S.book !== WRAP.book) return;
  V.end = h("section", { class: "chapter-end ui", "aria-label": "End of Chapter 3" });
  V.page.after(V.end);
  refreshSheet(true);
}

function closeWrap(move = true) {
  V.gapWait = null;
  setWrap({ open: false });
  if (move) positionAt(T().length - 1, Math.round((V.scroll?.clientHeight || 600) * 0.45));
}

function startWrap() {
  stopListening();
  closePeek();
  clearReturn("wrap");
  drop(true);
  setWrap({ open: true, step: S.wrap.step || "recall" });
  focusWrap();
}

function focusWrap() {
  if (!V.end || !V.scroll) return;
  if (small()) R.classList.remove("chrome");
  V.scroll.scrollTop += V.end.getBoundingClientRect().top - V.scroll.getBoundingClientRect().top - (touch() ? 6 : 12);
}

function refreshSheet(force) {
  if (!V.end || (!force && V.end.contains(document.activeElement))) return;
  V.end.classList.toggle("expanded", !!S.wrap.open);
  V.end.replaceChildren(...keepOnly(S.wrap.open ? [wrapSpread()] : [wrapInvite()]));
}

function wrapInvite() {
  return h("div", { class: "end-invite" },
    sprig(),
    h("span", { class: "kicker" }, `End of ${WRAP.name}`),
    h("h2", {}, "What will you keep?"),
    btn(S.wrap.recall ? "Return to your wrap-up" : "Wrap up chapter", () => startWrap(), "inkbtn"));
}

function wrapSpread() {
  const w = S.wrap;
  const step = w.step || "recall";
  const idx = step === "recall" ? 0 : step === "pair" ? 2 : 1;
  const title = step === "recall" ? "Free recall" : step === "pair" ? "Two notes, one idea" : step === "local" ? "Compare with the chapter" : "Gaps & traps";
  const head = h("div", { class: "wrap-head" },
    h("div", { class: "lesson-top" },
      h("span", { class: "kicker" }, `Darwin · ${WRAP.name}`),
      btn("Back to reading", () => closeWrap(), "inklink")),
    h("h2", {}, title),
    h("div", { class: "steps" }, ["Recall", "Check", "Connect"].map((label, i) =>
      h("span", { "aria-current": i === idx ? "step" : null }, label))));
  const body = step === "recall" ? recallPage(w) : step === "pair" ? pairPage(w) : gapPage(w);
  const backLink = step !== "recall"
    ? btn(step === "pair" ? "← Back to gaps" : "← Edit recall", () => setWrap({ step: step === "pair" ? (w.gap?.state === "done" || S.offline ? "check" : "recall") : "recall" }), "inklink wrap-back")
    : null;
  return h("div", { class: "wrap-paper" }, head, body, backLink);
}

function recallPage(w) {
  const sample = mock("Try a partial recall", () => setWrap({ recall: WRAP.partial }));
  const check = btn("Check for gaps", () => gapCheck(), "inkbtn");
  const compare = btn("Compare with passage", () => setWrap({ step: "local" }), "inklink");
  const skip = btn("Skip to connect", () => setWrap({ step: "pair" }), "inklink");
  const sync = () => {
    const empty = !S.wrap.recall.trim();
    sample.hidden = !empty;
    check.disabled = empty || !!V.gapWait || !!S.offline;
    compare.disabled = empty || !!V.gapWait;
  };
  const area = h("textarea", {
    class: "pen",
    rows: small() ? 6 : 5,
    "aria-label": "What you remember",
    placeholder: "Write from memory…",
    readonly: !!V.gapWait,
    oninput: (e) => { S.wrap.recall = e.target.value; saveSoon(); sync(); },
  });
  area.value = w.recall || "";
  sync();
  return h("div", { class: "recall-page" },
    sprig(),
    h("p", { class: "prompt" }, "Without looking back, what are the 2–3 core claims worth keeping?"),
    area,
    sample,
    V.gapWait && ribbonRow(V.gapWait === "list" ? "Listing the chapter’s claims, before reading yours" : "Reading your recall against that list"),
    S.offline && h("div", { class: "offnote" }, h("b", {}, "Mac Studio offline. AI Gap Check paused."), h("p", {}, "Your recall stays saved here. You can still compare with the passage or connect two notes.")),
    !V.gapWait && h("div", { class: "lesson-tools" }, !S.offline && check, compare, skip));
}

function gapCheck() {
  const draft = S.wrap.recall.trim();
  if (!draft) return;
  if (S.offline) {
    setWrap({ gap: { state: "off" }, step: "check" });
    return;
  }
  const v = V;
  v.gapWait = "list";
  setWrap({ gap: null, step: "recall" });
  const next = (fn) => setTimeout(() => {
    if (V !== v || !v.gapWait || S.offline) return;
    fn();
  }, still ? 0 : 850);
  next(() => {
    v.gapWait = "read";
    refreshSheet(true);
    next(() => {
      v.gapWait = null;
      const items = judge(WRAP.points, draft)
        .filter((x) => x.status !== "holds")
        .map((x) => ({ id: x.p.id, status: x.status, frag: x.frag }));
      setWrap({ gap: { state: "done", draft, items }, step: "check" });
    });
  });
}

function isHighlighted(r) {
  return S.hl.some((x) => x.book === WRAP.book && x.a <= r.b && x.b >= r.a);
}

function gapPage(w) {
  const local = w.step === "local";
  const g = w.gap;
  const stale = !local && g?.state === "done" && g.draft !== (w.recall || "").trim();

  const change = h("textarea", {
    class: "pen",
    rows: 4,
    "aria-label": "Revise your recall",
    placeholder: "From memory…",
    oninput: (e) => {
      S.wrap.recall = e.target.value;
      saveSoon();
      sync();
    },
  });
  change.value = w.recall || "";

  const keepRecall = btn(w.kept && w.kept === (w.recall || "").trim() ? "Kept in Notes" : "Save recall", () => {
    setWrap({ kept: S.wrap.recall.trim() });
    toast("Recall saved in Notes");
  }, "inkbtn");
  const recheck = btn(local ? "Check for gaps" : "Recheck", () => gapCheck(), "inklink");

  const sync = () => {
    const empty = !S.wrap.recall.trim();
    keepRecall.disabled = empty || w.kept === S.wrap.recall.trim();
    keepRecall.textContent = w.kept && w.kept === S.wrap.recall.trim() ? "Kept in Notes" : "Save recall";
    recheck.disabled = empty || !!S.offline;
  };
  sync();

  const citeBtn = (r, label) => h("button", {
    class: "cite",
    ...lightUp(r, "wrap", () => focusWrap()),
  }, label || textOf(WRAP.book, r.a, r.b).replace(/[.,;]$/, ""), h("span", { "aria-hidden": "true" }, "↗"));

  let right;
  if (local) {
    right = h("div", { class: "comparison" },
      h("span", { class: "kicker" }, "Darwin · Chapter 3"),
      WRAP.points.slice(0, 4).map((p) => citeBtn(spanIn(WRAP.book, p.at, p.q), textOf(WRAP.book, spanIn(WRAP.book, p.at, p.q).a, spanIn(WRAP.book, p.at, p.q).b))));
  } else if (g?.state === "off" || (S.offline && g?.state !== "done")) {
    const mine = S.notes.filter((n) => n.book === WRAP.book && n.size !== "word" && n.kind !== "syn").sort((a, b) => a.a - b.a);
    right = h("div", { class: "gaps" },
      h("div", { class: "offnote" },
        S.offline
          ? [h("b", {}, "Mac Studio offline. AI Gap Check paused."), h("p", {}, "Your recall is saved. Here are the notes you wrote while reading.")]
          : [h("b", {}, "The Studio is back."), btn("Check for gaps now", gapCheck, "quiet edge")]),
      mine.map((n) => h("button", { class: "mine", onclick: () => showSource(n, "wrap", () => focusWrap()) }, saying(n), h("small", {}, "Show the line ↗"))));
  } else {
    const items = (g?.items || [])
      .map((x) => ({ ...x, p: WRAP.points.find((p) => p.id === x.id) }))
      .filter((x) => x.p)
      .sort((a, b) => (a.status === "inverted" ? 0 : 1) - (b.status === "inverted" ? 0 : 1))
      .slice(0, 4);
    const recallStems = stems(g?.draft || "");
    const omittedHighlights = S.hl.filter((x) => x.book === WRAP.book && inCommon(recallStems, textOf(x.book, x.a, x.b)) < 2).slice(0, 1);

    right = h("div", { class: "gaps" + (stale ? " outdated" : ""), "aria-live": "polite" },
      h("span", { class: "kicker" }, "Left out or turned around"),
      h("p", { class: "nil" }, "Points that match the chapter aren’t listed."),
      stale && h("p", { class: "stale" }, "Edited since this check. Recheck to update."),
      items.length || omittedHighlights.length
        ? [...items.map((x) => {
            const r = spanIn(WRAP.book, x.p.at, x.p.q);
            const hlTag = isHighlighted(r) ? " · Your highlight" : "";
            const n = x.p.note && noteById(x.p.note);
            return h("div", { class: "gap" },
              h("span", { class: "kicker" }, (x.status === "inverted" ? "Turned around" : "Missing") + hlTag),
              x.frag && h("span", { class: "frag" }, `“${x.frag}”`),
              h("p", {}, x.p[x.status]),
              citeBtn(r, x.p.q),
              n && h("small", { class: "gap-note" }, `You noted: “${cutText(saying(n), 78)}”`));
          }),
          ...omittedHighlights.map((x) => h("div", { class: "gap" },
            h("span", { class: "kicker" }, "You highlighted this, and it isn’t in your recall"),
            citeBtn(x, cutText(textOf(x.book, x.a, x.b), 120))))]
        : h("p", { class: "subline" }, "Nothing left out or turned around."));
  }

  return h("div", { class: "gap-page" },
    h("div", { class: "spread" },
      h("div", { class: "recall-side" },
        h("span", { class: "kicker" }, "Your recall"),
        change,
        h("div", { class: "lesson-tools" }, keepRecall, !S.offline && recheck)),
      right),
    h("div", { class: "lesson-tools next" }, btn("Pair two notes", () => setWrap({ step: "pair" }), "inkbtn")));
}

function pairPage(w) {
  const done = w.syn && noteById(w.syn);
  if (done) {
    return h("div", { class: "pair-page" },
      h("div", { class: "entry-note" }, h("span", { class: "kicker" }, "Your connection"), yours(done)),
      h("div", { class: "linked" },
        h("span", {}, "Connected"),
        done.links.map(noteById).filter(Boolean).map((m) => mineRow({ n: m, why: bookLabel(m.book) }))),
      h("div", { class: "lesson-tools next" },
        btn("See it in Notes", () => { L.by = "idea"; leaveBook("notes"); }, "inkbtn"),
        btn("Connect another pair", () => setWrap({ syn: null, pair: ["d2", "m2"] }), "inklink")));
  }

  const chapterNotes = S.notes.filter((n) => n.book === WRAP.book && n.size !== "word" && n.kind !== "syn");
  const otherNotes = S.notes.filter((n) => n.book !== WRAP.book && n.size !== "word" && n.kind !== "syn");
  if (!chapterNotes.length || !otherNotes.length) {
    return h("p", { class: "subline" }, "A note from this chapter and another book are needed to connect them.");
  }
  const pair = [...(w.pair || [])];
  if (!chapterNotes.some((n) => n.id === pair[0])) pair[0] = chapterNotes[0].id;
  if (!otherNotes.some((n) => n.id === pair[1])) pair[1] = otherNotes[0].id;
  const [a, b] = pair.map(noteById);
  const key = `pair/${a.id}/${b.id}`;
  const question = comparisonQuestion(pair);
  const fillText = PAIR_FILL[`${a.id}+${b.id}`] || PAIR_FILL.default;

  const picker = (n, idx, list) => {
    const selectEl = h("select", {
      "aria-label": idx === 0 ? "Darwin note" : "Other book note",
      onchange: (e) => {
        const nextPair = [...pair];
        nextPair[idx] = e.target.value;
        setWrap({ pair: nextPair });
      },
    }, list.map((m) => h("option", { value: m.id, selected: m.id === n.id }, `${bookLabel(m.book)} · ${m.q || cutText(m.body, 40)}`)));
    return h("div", { class: "paired-note" },
      h("div", { class: "pair-by" },
        cover(book(n.book), "tiny"),
        h("b", {}, bookLabel(n.book)),
        h("label", { class: "choose" }, "Change ⌄", selectEl)),
      h("p", {}, n.body));
  };

  const draftText = getDraft(key) || "";
  const saveBtn = btn("Save linked note", () => {
    const body = area.value.trim();
    if (!body) return;
    const n = {
      id: "s" + Date.now().toString(36),
      kind: "syn",
      book: WRAP.book,
      a: a.a,
      b: a.b,
      size: a.size,
      q: question,
      body,
      links: [a.id, b.id],
      dev: DEV,
    };
    S.notes.unshift(n);
    for (const m of [a, b]) m.links = [...new Set([...m.links, n.id])];
    setDraft(key, null);
    setWrap({ syn: n.id });
    marks(n.id);
    toast("Saved with both links");
  }, "inkbtn", { disabled: !draftText.trim() });

  const area = h("textarea", {
    class: "pen",
    rows: 4,
    "aria-label": "Your comparison",
    placeholder: "Put the connection in your own words…",
    oninput: (e) => {
      setDraft(key, e.target.value.trim() ? e.target.value : null);
      saveBtn.disabled = !e.target.value.trim();
      fillBtn.hidden = !!e.target.value.trim();
    },
  });
  area.value = draftText;
  const fillBtn = mock("Try an answer", () => {
    area.value = fillText;
    setDraft(key, fillText);
    saveBtn.disabled = false;
    fillBtn.hidden = true;
  });
  fillBtn.hidden = !!draftText.trim();

  return h("div", { class: "pair-page" },
    h("div", { class: "spread pairs" }, picker(a, 0, chapterNotes), picker(b, 1, otherNotes)),
    h("p", { class: "prompt" }, question),
    area,
    fillBtn,
    h("div", { class: "lesson-tools next" }, saveBtn));
}

/* ---------- Notes sections: Review banner, Unfinished drafts, Connections, Chapters from memory ---------- */
function wovenCard(n) {
  const origins = n.links.map(noteById).filter(Boolean).slice(0, 2);
  return h("button", { class: "ncard woven", "data-id": n.id, onclick: () => peek(n) },
    h("span", {}, n.q && h("small", { class: "nq" }, n.q), n.body),
    origins.length > 0 && h("div", { class: "note-origins" }, origins.map((m) =>
      h("span", { class: "origin" }, cover(book(m.book), "tiny"), h("small", {}, bookLabel(m.book))))));
}

function learnNotes() {
  const syn = S.notes.filter((n) => n.kind === "syn");
  const drafts = allDrafts();
  const w = S.wrap;
  return [
    reviewBanner(),
    drafts.length > 0 && h("section", { class: "idea" },
      h("h2", {}, "Unfinished"),
      h("div", { class: "cards" }, drafts.map((d) =>
        h("button", { class: "ncard draft", onclick: () => resumeDraft(d) },
          h("span", {}, cutText(d.body, 140)),
          h("small", {}, `${BOOKS[d.book].short} · saved on ${NAME[d.dev] || d.dev}`))))),
    syn.length > 0 && h("section", { class: "idea" },
      h("h2", {}, "Connections"),
      h("div", { class: "cards wide" }, syn.map(wovenCard))),
    w?.kept && h("section", { class: "idea" },
      h("h2", {}, "Chapters, from memory"),
      h("div", { class: "cards wide" },
        h("button", { class: "ncard", onclick: () => learnMoment("wrap") },
          h("span", {}, w.kept),
          h("small", {}, `${BOOKS[WRAP.book].short}, ${WRAP.name}`)))),
  ];
}

/* ---------- Offline UI ---------- */
const offChip = () => h("button", { class: "offchip", onclick: offPanel }, h("i", {}), "Studio offline");

function offPanel() {
  const ul = (xs) => h("ul", { class: "offlist" }, xs.map((x) => h("li", {}, x)));
  panel("Studio offline", "Your Mac Studio can’t be reached", [
    h("h4", {}, "Still works"),
    ul([
      "Reading, highlights, and all your notes",
      "Recalling your own notes when you come back",
      "Review: words in their sentences, and questions you wrote",
      "Comparing your words with the passage",
      "Connecting two notes",
    ]),
    h("h4", {}, "Waits for the Studio"),
    ul([
      "Explanations and answers",
      "AI Honest Check and Gap Check",
      "New pre-read questions and new review scenarios",
    ]),
    h("p", { class: "meta" }, "Anything you’ve written stays on this device."),
  ]);
}

function offlineChanged() {
  R.classList.toggle("offline", !!S.offline);
  if (S.offline && touch()) R.classList.add("chrome");
  if (L.view !== "reader") {
    if (L.view === "review") refreshReview(false);
    else if (!L.q) home(L.view);
    return;
  }
  if (H) {
    if (S.offline && ["list", "read"].includes(H.chk?.state)) { H.chk = { state: "off" }; H.cmp ||= {}; }
    if (S.offline && H.phase === "think") { clearTimeout(timer); H.phase = "off"; }
    if (H.phase !== "select") show();
  }
  if (S.offline && V.gapWait) {
    V.gapWait = null;
    S.wrap.gap = { state: "off" };
    S.wrap.step = "check";
    save();
  }
  placeSlips();
  refreshSheet(true);
}

function setOffline(on) {
  const next = !!on;
  if (!!S.offline === next) return;
  S.offline = next;
  save();
  offlineChanged();
}

const offAnswer = () => [
  h("div", { class: "offnote" },
    h("b", {}, "Mac Studio offline. Explanations paused."),
    H.size !== "word" && h("p", {}, "You can write it in your own words and compare with the passage.")),
  h("div", { class: "foot" },
    !S.offline
      ? btn("Explain it now", ask, "primary")
      : btn(H.size === "word" ? "Write a note" : "In my words", () => { H.direct = true; write(); }, "primary")),
  shut(),
];

/* ---------- Direct moment jumps (used by stage.html) ---------- */
const LEARN = ["reentry", "check", "wrap", "review"];

async function learnMoment(name) {
  clearReturn();
  if (name === "review") {
    L.q = "";
    return L.view === "reader" ? leaveBook("review") : home("review");
  }
  if (name === "reentry") Object.assign(S.away, { state: "offer", cross: false, guess: "", gtext: "" });
  if (name === "wrap") Object.assign(S.wrap, { open: true, step: S.wrap.step || "recall" });
  save();

  if (L.view !== "reader" || S.book !== "darwin") {
    await openBook("darwin", { a: S.away.i, b: S.away.i - 1 });
  }
  if (L.view !== "reader") return;
  drop(true);
  stopListening();
  placeSlips();
  refreshSheet(true);

  if (name === "wrap") {
    if (!V.beside) await new Promise((r) => setTimeout(r, still ? 0 : MS + 40));
    focusWrap();
    return;
  }
  if (name === "check") {
    const r = spanIn("darwin", [1, 0]);
    positionAt(r.a, small() ? 154 : 135);
    select(r.a, r.b, "sentence");
    H.direct = true;
    write();
    return;
  }
  const cue = V.slips?.get("cue")?.cut;
  if (cue?.P) {
    V.scroll.scrollTop += cue.P.box.offsetTop + parseFloat(cue.host.style.top || "0") - (small() ? 90 : 120);
  } else {
    positionAt(S.away.i, small() ? 160 : 140);
  }
}
