// Combined Best-of-Both learning content: deterministic rubrics, negation-aware checks, re-entry cues,
// chapter wrap data, pair-specific synthesis questions, and FSRS-6 seed state. No network or AI calls.
"use strict";

const DAY = 86400000;
const TODAY = 4; // The mock always starts on day 4; prior notes were written 4 days ago.
const FLAWED = "Darwin means animals directly fight each other for food and territory, so only the strongest survive.";

const FIGHT = /(directly |literally |physically )?\b(fight|battl|attack|combat|kill)\w*( (with )?(each other|one another))?/i;
const STRONGEST = /(only )?(the )?\b(strong|fit|tough|power)\w*( ones?| animals?)? (will |can |to )?(surviv|win|liv)\w*/i;
const LOOSE = /metaphor|figur|\bbroad|\bwide|\bloose|umbrella|more than (just )?(a )?(fight|combat)|not (just|only|always|literal|necessarily)|doesn.t (have|need) to|no (enemy|rival|fight|opponent)/i;
const NEEDS = /depend|\bneed|\brel(y|ies)\b|moisture|\bwater|drought|environment|surround|climate/i;
const YOUNG = /offspring|progeny|descend|\byoung\b|\bseeds?\b|breed|reproduc|children|next generation/i;

// Negation-aware semantic detector (from Astra): distinguishes "fighting over water"
// or "no dependence" from actually capturing Darwin's broad metaphorical meaning.
function readingOf(body) {
  const t = (body || "").toLowerCase().replace(/[’]/g, "'").replace(/\s+/g, " ");
  const literal = /\b(fight\w*|rivals?|compet\w*|conflict|battle|combat)/.test(t);
  const narrow = /only (the |a )?(strong|fittest|fight|direct|compet)|strongest (always )?(survive|win)|means (just )?(animals |organisms )?(directly )?(fight|compet)|must fight/.test(t)
    && !/(isn't|doesn't|not|more than|beyond) (just |only )?(the )?(strong|fight|compet|direct)/.test(t);
  const deniesNeed = /no dependence|never depend|does(n't| not) depend|dependence (doesn't|does not|isn't|is not)|needs? no (water|moisture)|independent of (water|rain)/.test(t);
  const need = !deniesNeed && /\b(depend\w*|reli(es|ance|ant|ed)|rely|drought|abiotic|environment|physical conditions|needs? |needing |lack of (water|moisture)|without (water|rain|a rival)|no (rival|enemy|opponent))/.test(t);
  const deniesYoung = /(offspring|reproduction|progeny|breeding) (isn't|doesn't|does not|is not|never|is irrelevant)|nothing to do with (reproduc|offspring)|only survival|survival alone|not (about )?(leaving young|reproduction|offspring)/.test(t);
  const young = !deniesYoung && /offspring|progeny|descend\w*|reproduc\w*|breed\w*|leav\w* (behind )?(young|seeds|children)|next generation|pass\w* on .*genes/.test(t);
  const loose = LOOSE.test(t) && !/literally|not metaphor|never metaphor/.test(t);
  const pressure = /outstrip|outgrow|more .{0,28}(than|surviv)|geometr|doubl|exponential|multiply|multiplies|faster than|population.*(pressure|limit)|high rate|tend to increase/.test(t);
  const surplus = /more .{0,25}(born|produced|than)|surplus|too many|fill the (earth|world)/.test(t);
  const all = /\bevery|elephant|\bslow|no exception|\ball (species|living|life)/.test(t);
  const hidden = /forget|hard to (remember|keep|see)|calm|hidden|out of sight|in mind/.test(t);
  const reversesLimits = /(plants|elephants|animals) can (also |just )?(farm|grow more food|delay|postpone)/.test(t);
  const limits = !reversesLimits && /farm|artificial|grow (more |their )?food|increase .*food/.test(t)
    && /restrain|marriage|delay|postpone|choos|plan .*famil|limit .*birth/.test(t);
  return { literal, narrow, need, young, loose, deniesNeed, deniesYoung, pressure, surplus, all, hidden, limits, reversesLimits };
}

function judge(points, draft) {
  const r = readingOf(draft);
  return points.map((p) => {
    const res = p.eval ? p.eval(r, draft) : null;
    if (res) return { p, status: res.status, frag: res.frag || "" };
    const hit = p.hit.test(draft);
    const bad = !hit && p.against ? draft.match(p.against) : null;
    return { p, status: hit ? "holds" : bad ? "inverted" : "missing", frag: bad ? bad[0].trim() : "" };
  });
}

function matchFrag(draft, re) {
  const m = (draft || "").match(re);
  return m ? m[0].trim() : "";
}

const RUBRICS = {
  "darwin:1.0": {
    flawed: FLAWED,
    points: [
      {
        says: "“Struggle” is a broad figure of speech.",
        at: [1, 0],
        q: "in a large and metaphorical sense",
        eval: (r, d) => {
          if (r.loose && !r.narrow) return { status: "holds" };
          if (r.narrow || FIGHT.test(d)) return { status: "inverted", frag: matchFrag(d, FIGHT) || matchFrag(d, STRONGEST) };
          return { status: "missing" };
        },
        holds: "“Struggle” is a loose term in your wording. It is in his, too.",
        missing: "He says outright that he’s using the word loosely.",
        inverted: "He widens the word here. A direct fight is one case among several.",
      },
      {
        says: "Leaving young counts for more than staying alive.",
        at: [1, 0],
        q: "(which is more important) not only the life of the individual, but success in leaving progeny",
        eval: (r, d) => {
          if (r.young && !r.deniesYoung) return { status: "holds" };
          if (r.deniesYoung || STRONGEST.test(d)) return { status: "inverted", frag: matchFrag(d, STRONGEST) || matchFrag(d, /(only survival|survival alone|nothing to do with [^.,;]*)/i) };
          return { status: "missing" };
        },
        holds: "Leaving young is in your wording. He calls it the more important part.",
        missing: "He calls leaving young the more important part.",
        inverted: "Strength isn’t in his definition. Leaving young is, and he ranks it above one creature’s survival.",
      },
      {
        says: "Depending on another being or condition counts.",
        at: [1, 0],
        q: "dependence of one being on another",
        eval: (r, d) => {
          if (r.need && !r.narrow) return { status: "holds" };
          if (r.deniesNeed) return { status: "inverted", frag: matchFrag(d, /(no dependence|never depend|does(?:n't| not) depend[^.,;]*|independent of [^.,;]*)/i) };
          return { status: "missing" };
        },
        holds: "Dependence is in your wording and in his definition.",
        missing: "Needing something counts as struggle, even with no opponent.",
        inverted: "The lone plant depends on moisture; dependence counts as struggle.",
      },
      {
        says: "Rivals over food are one real case.",
        at: [1, 1],
        q: "truly said to struggle with each other which shall get food and live",
        hit: /\bfood|compet|rival|fight|each other|one another/i,
        holds: "Rivalry over food is a real case for him. He gives two dogs when food is short.",
        bonus: true,
      },
    ],
    twists: [
      { text: "A plant grows alone at the edge of a desert. It has no rival, and too little water. What does your wording say about it?", at: [1, 2] },
      { text: "A tree lives for a century but leaves no young. What does your definition predict?", at: [1, 0] },
      { text: "Mistletoe never touches the fruit bushes it competes with for birds. Is that a struggle in your wording?", at: [1, 6] },
    ],
  },
  "darwin:1.2": {
    flawed: FLAWED,
    points: [
      {
        says: "The plant depends on water. Nothing opposes it.",
        at: [1, 2],
        q: "dependent on the moisture",
        eval: (r, d) => {
          if (r.need) return { status: "holds" };
          if (FIGHT.test(d) || r.deniesNeed) return { status: "inverted", frag: matchFrag(d, FIGHT) };
          return { status: "missing" };
        },
        holds: "Your wording has the plant depending on something. So does his.",
        missing: "The plant depends on water.",
        inverted: "There’s nobody here to fight. The plant depends on water.",
      },
      {
        says: "The case is a plant.",
        at: [1, 2],
        q: "a plant on the edge of a desert",
        hit: /plant|cactus|desert/i,
        against: /\banimals?\b/i,
        holds: "You kept his case: a plant in a dry place.",
        missing: "His case is a plant in a dry place.",
        inverted: "His case here is a plant.",
      },
      {
        says: "He corrects his own wording.",
        at: [1, 2],
        q: "more properly it should be said",
        hit: /proper|exact|precise|loose|figur|metaphor|\bsay|\bsaid|\bcall/i,
        holds: "You caught that he’s correcting a phrase, as well as describing a plant.",
        missing: "He’s also correcting a common phrase, “struggle against the drought.”",
      },
    ],
    twists: [{ text: "Put a second plant beside the first, with water enough for one. What changes in your sentence?", at: [1, 3] }],
  },
};

/* ---------- Re-entry ---------- */
const CUE_ASK = {
  d2: "Can a plant struggle on its own? What did you decide “struggle” can mean?",
  d1: "You wrote a note on this chapter’s first line. Why did you think the struggle is easy to forget?",
};
const CUE_CROSS = [
  { id: "m2", why: "On limits & checks · Malthus" },
  { id: "g2", why: "On bending the growth curve · growth.md" },
];
const PRETEST = {
  ask: "Malthus said people outgrow their food. Darwin says the same rule hits plants and animals even harder. Why might it?",
  at: [2, 3],
};

/* ---------- Chapter wrap ---------- */
const WRAP = {
  book: "darwin",
  name: "Chapter 3",
  partial: "More animals are born than can survive, so they fight over food. Even elephants would fill the world if none died. I think the strongest always win.",
  points: [
    {
      id: "cause",
      at: [2, 0],
      q: "inevitably follows from the high rate at which all organic beings tend to increase",
      eval: (r, d) => {
        if (r.pressure) return { status: "holds" };
        const bad = matchFrag(d, /because (of )?(there )?(isn.t|is not|aren.t|(a )?(lack|shortage))[^.,;]*|not enough (food|room|space)[^.,;]*/i);
        return bad ? { status: "inverted", frag: bad } : { status: "missing" };
      },
      missing: "The struggle has a cause: everything multiplies quickly.",
      inverted: "He starts from the other end. Everything multiplies fast, and that’s why food runs short.",
    },
    {
      id: "broad",
      note: "d2",
      at: [1, 2],
      q: "dependent on the moisture",
      eval: (r, d) => {
        if (r.need && !r.narrow) return { status: "holds" };
        if (r.deniesNeed || r.narrow) return { status: "inverted", frag: matchFrag(d, STRONGEST) || matchFrag(d, FIGHT) };
        return { status: "missing" };
      },
      missing: "“Struggle” covers more than rivals. A lone plant depends on moisture.",
      inverted: "A fight is one case. A lone plant has no opponent and still depends on water.",
    },
    {
      id: "young",
      at: [1, 0],
      q: "success in leaving progeny",
      eval: (r, d) => {
        if (r.young && !r.deniesYoung) return { status: "holds" };
        if (r.deniesYoung || STRONGEST.test(d)) return { status: "inverted", frag: matchFrag(d, STRONGEST) };
        return { status: "missing" };
      },
      missing: "Living longer can still leave no young. Reproduction counts more to Darwin.",
      inverted: "His definition ranks leaving young above one creature’s strength or survival.",
    },
    {
      id: "limits",
      at: [2, 3],
      q: "no artificial increase of food, and no prudential restraint from marriage",
      eval: (r, d) => {
        if (r.limits) return { status: "holds" };
        if (r.reversesLimits) return { status: "inverted", frag: matchFrag(d, /(plants|elephants|animals) can [^.,;]*/i) };
        return { status: "missing" };
      },
      missing: "People can grow more food or delay marriage. Plants and animals cannot.",
      inverted: "Darwin distinguishes people from plants and animals here—the latter cannot farm or restrain breeding.",
    },
    {
      id: "all",
      note: "d3",
      at: [3, 0],
      q: "There is no exception to the rule",
      hit: /\bevery|elephant|\bslow|no exception|\ball (species|living|life)/i,
      missing: "No species is exempt, however slowly it breeds.",
    },
    {
      id: "hidden",
      note: "d1",
      at: [0, 0],
      q: "constantly to bear this conclusion in mind",
      hit: /forget|hard to (remember|keep|see)|calm|hidden|out of sight|in mind/i,
      missing: "He opens by saying the struggle is easy to admit and hard to keep in mind.",
    },
  ],
};

function comparisonQuestion([a, b]) {
  if (b === "m2") {
    return a === "d2"
      ? "Malthus names hunger as a check. What plays that role for Darwin’s lone plant?"
      : "If elephants never run short of food, what else could check their increase?";
  }
  if (b === "m1") {
    return a === "d2"
      ? "Can a plant face a limit before its population doubles? Where does that leave Malthus’s argument?"
      : "Malthus lets people add to their food supply. What changes when Darwin applies the argument to elephants?";
  }
  if (b === "g2") return "What would bend the growth curve in Darwin’s example, and why?";
  if (b === "g1") return "Why might the first few generations hide the pressure Darwin predicts?";
  return "Where do these two notes agree, and where do they part?";
}

const PAIR_FILL = {
  "d3+m1": "People can farm more food or delay marriage; elephants cannot, so Malthus’s check hits them without relief even though they breed slowly.",
  "d2+m2": "For the lone plant, moisture plays the role hunger plays in Malthus: the limit hits before any crowd appears.",
  "d2+m1": "Yes—a plant can run short of water even alone, so limits bite before doubling ever crowds the space.",
  "d3+m2": "Space, predators, or disease would still cap elephants once numbers compound—slow breeding only delays the check.",
  default: "Both point to the same pressure, but Darwin strips out human choice and turns dependence itself into part of the struggle.",
};

/* ---------- FSRS-6 Day-4 Review ---------- */
const TRANSFER_SCENARIOS = {
  d2: [
    {
      ask: "A lone orchid flowers every spring. Its only pollinator disappears. In Darwin’s sense, what is it struggling with?",
      read: "By your note, yes: it depends on the pollinator to leave seeds, with no rival required.",
    },
    {
      ask: "A tide pool warms until its only crab can no longer breed. Does Darwin need a second crab for a struggle?",
      read: "By your note, no: failing to leave young in changing conditions already counts as struggle.",
    },
    {
      ask: "An island has a single fig tree. The birds that carry its seeds stop visiting. What has changed for the tree?",
      read: "By your note, its link to spreading offspring broke—dependence counts even with no enemy.",
    },
  ],
  m1: [
    {
      ask: "A town adds one bakery a year. Its population doubles every 25 years. By your note, which runs ahead in the end, and why?",
      read: "By your note, the people: doubling compounds while adding grows in fixed steps.",
    },
    {
      ask: "Two farms each produce 100 loaves. One adds 50 loaves a year; the other grows 50% a year. After four years, why aren’t they close?",
      read: "By your note, percentages multiply on top of earlier gains; fixed additions stay flat.",
    },
  ],
};

const CLOZE_ANSWERS = {
  d4: {
    near: /^(famine|scarcity|shortage|want|hunger|need|drought)$/i,
    wrong: "plenty",
  },
  m3: {
    near: /^(linear|additive|constant|steady)$/i,
    wrong: "geometrical",
  },
};

function seedReview(now = Date.now()) {
  // One looked-up word in book context + two reader-written notes. Raw highlights never enter FSRS.
  return [
    { id: "d4", stability: 3.95, difficulty: 4.6, last: now - 4 * DAY, retrievability: 0.9, due: now, turn: 0, retry: false },
    { id: "d2", stability: 3.63, difficulty: 5.7, last: now - 4 * DAY, retrievability: 0.89, due: now - 3600000, turn: 0, retry: false },
    { id: "m1", stability: 3.1, difficulty: 6.2, last: now - 4 * DAY, retrievability: 0.87, due: now - 7200000, turn: 0, retry: false },
  ];
}

function learnState() {
  return {
    offline: false,
    drafts: {},
    away: {
      book: "darwin",
      days: TODAY,
      i: BOOKS.darwin.para[2].a,
      state: "offer",
      recall: "",
      cross: false,
      gtext: "",
      guess: "",
    },
    wrap: {
      open: false,
      step: "recall",
      recall: "",
      kept: "",
      gap: null,
      pair: ["d3", "m1"],
      syn: null,
    },
    review: seedReview(Date.now()),
  };
}
