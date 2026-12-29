// Moment 4: Day-4 FSRS-6 review spread (from Astra) combined with explicit note opt-in,
// inline sentence cloze input, and "I meant the same thing" recovery override (from Opus).
// https://github.com/open-spaced-repetition/awesome-fsrs/wiki/The-Algorithm#fsrs-6
"use strict";

const DECAY = 0.1542;
const FACTOR = Math.pow(0.9, -1 / DECAY) - 1;
const recallProbability = (days, stability) => (1 + FACTOR * (days / stability)) ** -DECAY;
const elapsedDays = (card, now) => Math.max(0, (now - card.last) / DAY);
const bounded = (n, min, max) => Math.min(max, Math.max(min, n));
const RATINGS = ["Forgot", "Hard", "Good", "Easy"];

function schedule(card, grade, now) {
  const { stability: s, difficulty: d } = card;
  const days = elapsedDays(card, now);
  const r = recallProbability(days, s);
  const delta = -3.0194 * (grade - 3) * (10 - d) / 9;
  const difficulty = bounded(0.999 * (d + delta) + 0.001 * (6.4133 - Math.exp(0.8334 * 3) + 1), 1, 10);
  let stability;
  if (days < 1) {
    const gain = Math.exp(0.5425 * (grade - 3 + 0.0912)) * s ** -0.0658;
    stability = s * (grade === 1 ? gain : Math.max(1, gain));
  } else if (grade === 1) {
    stability = Math.min(s, 1.4835 * d ** -0.0614 * ((s + 1) ** 0.2629 - 1) * Math.exp((1 - r) * 1.6483));
  } else {
    const multiplier = grade === 2 ? 0.6014 : grade === 4 ? 1.8729 : 1;
    stability = s * (1 + Math.exp(1.8722) * (11 - d) * s ** -0.1666 * Math.expm1((1 - r) * 0.796) * multiplier);
  }
  stability = bounded(stability, 0.01, 36500);
  const interval = Math.max(1, Math.round(stability));
  return {
    ...card,
    stability,
    difficulty,
    retrievability: 1,
    last: now,
    grade: RATINGS[grade - 1],
    due: grade === 1 ? now : now + interval * DAY,
    retry: grade === 1,
    turn: card.turn + 1,
  };
}

function dueNow(now = Date.now()) {
  return (S.review || [])
    .filter((c) => noteById(c.id) && c.due <= now)
    .sort((a, b) => Number(a.retry) - Number(b.retry) || (a.retry ? a.last - b.last : 0));
}

const dateText = (t) => new Date(t).toLocaleDateString("en-US", { month: "short", day: "numeric" });
const intervalText = (c) => {
  if (c.retry) return "This session";
  const n = Math.max(1, Math.round((c.due - c.last) / DAY));
  if (n === 1) return "Tomorrow";
  return n > 59 ? `${Math.round(n / 30)} months` : `${n} days`;
};

function dueWord(due) {
  const n = Math.round((due - Date.now()) / DAY);
  if (n <= 0) return "today";
  if (n === 1) return "tomorrow";
  return dateText(due);
}

/* ---------- Entry banner (Library & Notes) ---------- */
function reviewBanner() {
  const due = dueNow();
  if (!due.length) return null;
  const words = due.map((c) => noteById(c.id)).filter((n) => n?.size === "word").map((n) => `“${bare(passage(n))}”`);
  const notes = due.length - words.length;
  const summary = listOf([...words, notes ? `${["", "one", "two", "three"][notes] || notes} of your notes` : null].filter(Boolean));
  return h("button", { class: "review-link", onclick: () => { L.q = ""; home("review"); } },
    h("span", { html: ICON.review }),
    h("span", {}, h("strong", {}, `Review · ${due.length} due`), h("small", {}, summary)),
    h("span", { class: "go", "aria-hidden": "true" }, "→"));
}

/* ---------- Explicit opt-in from any note (from Opus) ---------- */
function comesBack(n) {
  if (!n) return null;
  const card = (S.review || []).find((c) => c.id === n.id);
  const rerender = () => {
    save();
    if (L.view === "reader" && H?.phase === "note") show();
    if (V.peek) peek(n);
    if (L.view === "review") refreshReview(false);
  };
  return h("p", { class: "back1" },
    card
      ? [`In review · Next: ${dueWord(card.due)}. `, btn("Take it out", () => {
        S.review = S.review.filter((c) => c.id !== n.id);
        rerender();
      }, "src")]
      : btn("Bring this back in 3 days", () => {
        const now = Date.now();
        S.review ||= [];
        S.review.push({ id: n.id, stability: 3.17, difficulty: 5.28, retrievability: 1, last: now, due: now + 3 * DAY, turn: 0, retry: false });
        toast("Added to review in 3 days");
        rerender();
      }, "src"));
}

/* ---------- Review spread state & helpers ---------- */
function exerciseFor(card) {
  if (L.exercise?.id !== card.id || L.exercise.turn !== card.turn) {
    const key = `review/${card.id}/${card.turn}`;
    const saved = getDraft(key) || {};
    const list = TRANSFER_SCENARIOS[card.id] || [];
    L.exercise = {
      id: card.id,
      turn: card.turn,
      key,
      phase: "ask",
      answer: "",
      variation: list.length ? card.turn % list.length : 0,
      confidence: "",
      local: !!S.offline,
      ...saved,
    };
  }
  return L.exercise;
}

function storeAttempt(x) {
  setDraft(x.key, {
    kind: "review",
    answer: x.answer,
    confidence: x.confidence,
    variation: x.variation,
    local: x.local,
  });
}

function refreshReview(scroll = true) {
  const c = V.home?.querySelector(".content");
  const navBtn = V.home?.querySelector('.side button.nav[aria-current="page"]');
  if (navBtn && L.view === "review") {
    const n = dueNow().length;
    let badge = navBtn.querySelector(".due-badge");
    if (n > 0) {
      if (!badge) { badge = h("span", { class: "due-badge" }); navBtn.append(badge); }
      badge.textContent = String(n);
    } else if (badge) {
      badge.remove();
    }
  }
  if (!c || L.view !== "review" || L.q) return;
  const y = c.scrollTop;
  c.replaceChildren(...keepOnly([touch() && offChip(), reviewPage()]));
  c.scrollTop = scroll ? 0 : y;
}

function memoryDetails(c) {
  const r = recallProbability(elapsedDays(c, Date.now()), c.stability);
  const metric = (name, value) => h("div", { class: "metric" }, h("dt", {}, name), h("dd", {}, value));
  return h("details", { class: "memory" },
    h("summary", {}, "Review timing · FSRS-6"),
    h("dl", {},
      metric("Stability", `${c.stability.toFixed(2)} days`),
      metric("Difficulty", `${c.difficulty.toFixed(2)} / 10`),
      metric("Retrievability", `${Math.round(r * 100)}%`),
      metric("Due", c.retry ? "End of session" : dateText(c.due))),
    h("p", {}, "Stability estimates how long until recall drops to 90%. Your rating sets the next interval."));
}

function sourceLink(n) {
  return h("button", {
    class: "source-link",
    onclick: async () => {
      const r = { ...BOOKS[n.book].sent[BOOKS[n.book].tok[n.a].p][BOOKS[n.book].tok[n.a].s] };
      await openBook(n.book, { a: r.a, b: -1 });
      if (L.view === "reader" && S.book === n.book) showSource(r, "review", () => leaveBook("review"));
    },
  }, h("span", { html: ICON.contents }), "View source line ↗");
}

function blankLine(n, fill) {
  const b = BOOKS[n.book], t = b.tok[n.a], r = b.sent[t.p][t.s];
  const el = h("p", { class: "cloze" });
  for (let i = r.a; i <= r.b; i++) {
    const x = b.tok[i];
    if (i === n.a) {
      const word = bare(x.text);
      const parts = x.text.split(word);
      el.append(parts[0] || "", fill, parts.slice(1).join(word) || "", x.join ? "" : " ");
    } else {
      el.append(x.text + (x.join ? "" : " "));
    }
  }
  return el;
}

function reviewPage() {
  const queue = dueNow();
  if (L.recovery) {
    const rec = S.review.find((c) => c.id === L.recovery && c.retry && noteById(c.id));
    if (rec) return recoveryPage(rec);
    L.recovery = null;
  }
  if (!queue.length) return finishedPage();

  const c = queue[0];
  const n = noteById(c.id);
  const x = exerciseFor(c);
  const word = n.size === "word";
  const scenarios = TRANSFER_SCENARIOS[n.id] || [];
  const transfer = scenarios.length > 0;
  const reveal = x.phase === "reveal";

  // Mid-answer lock (from Astra): only switch between online scenario and local saved question
  // before the reader starts typing or selects confidence.
  if (transfer && !x.answer.trim() && !x.confidence && !reveal) x.local = !!S.offline;

  const heading = c.retry
    ? "Back to this one"
    : word
      ? "A word in context"
      : transfer && !x.local
        ? "A different setting"
        : "From your notes";

  const top = h("div", { class: "lesson-top" },
    h("span", { class: "kicker" }, `Day ${TODAY} · ${queue.length} due`),
    btn("Finish later", () => home("library"), "inklink"));

  const activeScenario = transfer && !x.local ? scenarios[x.variation % scenarios.length] : null;

  let body;
  if (word) {
    const right = bare(passage(n));
    const rules = CLOZE_ANSWERS[n.id] || {};
    if (reveal) {
      const said = clean(x.answer);
      body = h("div", { class: "uncovered" },
        blankLine(n, h("b", {}, right)),
        said && said !== clean(right) && h("p", { class: "subline" }, `“${bare(x.answer)}” fits the sense. The book’s word is “${right}.”`),
        h("div", { class: "entry-note" }, h("span", { class: "kicker" }, "Your lookup"), n.gloss || n.body),
        gradeButtons(n, c, x));
    } else {
      const inputEl = h("input", {
        class: "gapin",
        "aria-label": "The missing word",
        autocapitalize: "off",
        autocomplete: "off",
        spellcheck: "false",
        size: Math.max(7, right.length),
        oninput: (e) => { x.answer = e.target.value; storeAttempt(x); },
        onkeydown: (e) => { if (e.key === "Enter") { e.preventDefault(); checkCloze(); } },
      });
      inputEl.value = x.answer || "";
      const checkCloze = () => {
        const w = clean(x.answer);
        if (!w) { x.phase = "reveal"; return refreshReview(false); }
        if (w === clean(right) || rules.near?.test(w) || c.retry) {
          x.phase = "reveal";
          refreshReview(false);
        } else {
          gradeItem(c, 1, x, { wrong: true, typed: x.answer.trim() });
        }
      };
      body = h("div", { class: "attempt" },
        blankLine(n, inputEl),
        h("p", { class: "nil" }, `Your meaning for it: ${n.gloss || n.body}`),
        rules.wrong && !x.answer.trim() && !c.retry && mock("Try a wrong word", () => {
          x.answer = rules.wrong;
          storeAttempt(x);
          refreshReview(false);
        }),
        h("div", { class: "lesson-tools" },
          btn("Check the word", checkCloze, "inkbtn"),
          btn("I don’t remember", () => gradeItem(c, 1, x), "inklink")));
    }
  } else {
    const varyBtn = transfer && scenarios.length > 1 && !S.offline && !reveal
      ? btn(x.local ? "Try a new setting" : "Another setting", () => {
        if (!x.local) x.variation = (x.variation + 1) % scenarios.length;
        x.local = false;
        storeAttempt(x);
        refreshReview(false);
      }, "inklink")
      : null;
    if (varyBtn) varyBtn.hidden = !!x.answer.trim();

    const promptBlock = h("div", { class: "transfer" },
      h("p", { class: "prompt" }, activeScenario ? activeScenario.ask : (n.q || "What did you write about this line?")),
      transfer && S.offline && h("p", { class: "paused" },
        `Mac Studio offline. New scenarios paused. ${x.local ? "Using your saved question." : "Keeping your current question."}`),
      varyBtn);

    if (reveal) {
      body = h("div", { class: "uncovered" },
        promptBlock,
        x.answer.trim() && h("div", { class: "your-answer" }, h("span", { class: "kicker" }, "You recalled"), h("p", {}, x.answer)),
        h("div", { class: "entry-note" }, h("span", { class: "kicker" }, "Your original note"), n.body),
        activeScenario?.read && !S.offline && h("p", { class: "tutorsays" }, activeScenario.read),
        x.confidence && h("p", { class: "subline" }, `You chose “${x.confidence}” before looking. How did that compare?`),
        gradeButtons(n, c, x));
    } else {
      const field = h("textarea", {
        class: "pen",
        rows: 3,
        "aria-label": "Your answer",
        placeholder: "Think it through or write a few words…",
        oninput: (e) => {
          x.answer = e.target.value;
          storeAttempt(x);
          if (varyBtn) varyBtn.hidden = !!x.answer.trim();
        },
      });
      field.value = x.answer || "";
      const confRow = h("div", { class: "confidence" },
        h("span", {}, "How sure?"),
        ["Sure", "Shaky", "Blank"].map((label) => btn(label, () => {
          x.confidence = x.confidence === label ? "" : label;
          storeAttempt(x);
          refreshReview(false);
        }, "confidence-btn", { "aria-pressed": String(x.confidence === label) })));
      body = h("div", { class: "attempt" },
        promptBlock,
        field,
        confRow,
        h("div", { class: "lesson-tools" },
          btn("Reveal note", () => { x.phase = "reveal"; refreshReview(false); }, "inkbtn"),
          btn("Forgot", () => gradeItem(c, 1, x), "inklink")));
    }
  }

  return h("div", { class: "review-page" },
    top,
    h("div", { class: "review-spread" },
      h("div", { class: "review-task" },
        h("div", { class: "review-book" }, cover(book(n.book), "tiny"), `${BOOKS[n.book].short} · ${BOOKS[n.book].chapter}`),
        h("h2", {}, heading),
        body),
      h("div", { class: "review-edge" }, sourceLink(n), memoryDetails(c))),
    L.receipt && h("p", { class: "receipt" }, L.receipt));
}

function gradeButtons(n, c, x) {
  const now = Date.now();
  return h("div", {},
    h("h3", {}, "How did recall feel?"),
    h("div", { class: "grades" }, RATINGS.map((label, i) =>
      btn([label, h("small", {}, intervalText(schedule(c, i + 1, now)))], () => gradeItem(c, i + 1, x), "grade", { "aria-label": label }))));
}

function gradeItem(c, grade, x, meta = {}) {
  if (S.review.find((v) => v.id === c.id)?.turn !== c.turn) return refreshReview(false);
  const prev = { ...c };
  const next = schedule(c, grade, Date.now());
  next.confidence = x.confidence || "";
  if (meta.wrong) { next.wrong = true; next.typed = meta.typed || ""; }
  else { delete next.wrong; delete next.typed; }
  S.review = S.review.map((v) => (v.id === c.id ? next : v));
  if (next.retry) {
    L.recovery = next.id;
    L.recoveryPrev = prev;
    L.recoveryTyped = meta.typed || "";
    L.receipt = "";
  } else {
    L.recovery = null;
    L.recoveryPrev = null;
    L.receipt = `${bookLabel(noteById(next.id).book)} · ${next.grade} · Returns ${dateText(next.due)}`;
  }
  setDraft(x.key, null);
  L.exercise = null;
  save();
  refreshReview(true);
}

function recoveryPage(c) {
  const n = noteById(c.id);
  const prevS = L.recoveryPrev?.stability ?? null;
  const typed = c.typed || L.recoveryTyped || "";
  const next = () => { L.recovery = null; L.recoveryPrev = null; refreshReview(true); };
  const later = () => {
    S.review = S.review.map((v) => (v.id === c.id ? { ...v, retry: false, due: Date.now() + DAY } : v));
    save();
    next();
  };
  const override = c.wrong && L.recoveryPrev
    ? btn("I meant the same thing", () => {
      const restored = { ...L.recoveryPrev };
      S.review = S.review.map((v) => (v.id === c.id ? restored : v));
      L.recovery = null;
      L.recoveryPrev = null;
      L.exercise = {
        id: restored.id,
        turn: restored.turn,
        key: `review/${restored.id}/${restored.turn}`,
        phase: "reveal",
        answer: typed,
        variation: 0,
        confidence: "",
        local: !!S.offline,
      };
      save();
      refreshReview(true);
    }, "inklink")
    : null;

  return h("div", { class: "review-page recovery" },
    h("span", { class: "kicker" }, `Review · ${bookLabel(n.book)}`),
    h("h2", {}, c.wrong ? "Your answer and your note say different things" : "A shorter interval"),
    h("p", { class: "subline" },
      prevS
        ? `Stability adjusts from ${prevS.toFixed(2)} to ${c.stability.toFixed(2)} days. This will come back once at the end of this session.`
        : `Stability is now ${c.stability.toFixed(2)} days. This will come back once at the end of this session.`),
    c.wrong && typed && h("div", { class: "typed" }, h("small", {}, "You answered"), typed),
    h("div", { class: "entry-note" }, h("span", { class: "kicker" }, n.size === "word" ? "Your lookup" : "Your original note"), saying(n)),
    h("blockquote", {}, sentence(n)),
    sourceLink(n),
    h("div", { class: "lesson-tools" },
      btn(dueNow().length > 1 ? "Continue" : "Try again", next, "inkbtn"),
      btn("Leave for tomorrow", later, "inklink"),
      override),
    memoryDetails(c));
}

function finishedPage() {
  const cards = (S.review || []).filter((c) => noteById(c.id)).sort((a, b) => a.due - b.due);
  return h("div", { class: "review-page finish" },
    sprig(),
    h("span", { class: "kicker" }, "Review"),
    h("h2", {}, "Nothing else due today"),
    cards.map((c) => h("div", { class: "scheduled" },
      h("b", {}, noteById(c.id).word || noteById(c.id).q || cutText(noteById(c.id).body, 52)),
      h("p", { class: "subline" }, `${c.grade || "Scheduled"} · Returns ${dateText(c.due)}`),
      memoryDetails(c))),
    h("div", { class: "lesson-tools" },
      btn("Back to Library", () => home("library"), "inkbtn"),
      btn("See notes", () => home("notes"), "inklink"),
      mock("Run day 4 again", () => {
        S.review = seedReview(Date.now());
        L.exercise = null;
        L.recovery = null;
        L.receipt = "";
        save();
        refreshReview(true);
      })));
}
