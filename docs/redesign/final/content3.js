// The final mock: a fuller library, sample notes, a second way to explain each sentence, and a few follow-up replies.
// All of it is written for the mock. The notes are samples, not the reader's own.
const SEED = [
  { id: "d1", book: "darwin", p: 0, s: 0, size: "sentence", dev: "mac", q: "Why is this hard to keep in mind?", body: "Easy to agree with, easy to forget. Nature looks calm, so the struggle is out of sight." },
  { id: "d2", book: "darwin", p: 1, s: 2, size: "sentence", dev: "iphone", q: "How can a plant struggle with no rival?", body: "Struggle can just mean needing something. No enemy required." },
  { id: "d3", book: "darwin", p: 3, s: 3, size: "sentence", dev: "ipad", q: "Why pick elephants?", body: "Even the slowest breeder fills the world. Speed only changes when." },
  { id: "d4", book: "darwin", p: 1, s: 1, size: "word", word: "dearth", dev: "android", gloss: "A shortage. Here, a time when food is short." },
  { id: "m1", book: "malthus", p: 1, s: 0, size: "sentence", dev: "mac", q: "What is a geometrical ratio?", body: "Doubling beats adding. People double, food only adds.", links: ["g1"] },
  { id: "m2", book: "malthus", p: 3, s: 0, size: "sentence", dev: "iphone", q: "What does he mean by a check?", body: "A check is whatever stops the doubling. For him, it’s hunger.", links: ["g2"] },
  { id: "m3", book: "malthus", p: 1, s: 1, size: "word", word: "arithmetical", dev: "mac", gloss: "Growing by adding the same amount: 1, 2, 3, 4, 5." },
  { id: "g1", book: "growth", p: 1, s: 0, size: "sentence", dev: "ipad", q: "Why do people miss it?", body: "The first few doublings look harmless. 8 and 7 are nearly the same.", links: ["m1"] },
  { id: "g2", book: "growth", p: 4, s: 0, size: "sentence", dev: "mac", q: "What makes the curve bend?", body: "Every real doubling runs into a limit. That’s the check in Malthus.", links: ["m2"] },
];

// Ideas gather notes from every book. A real version would work these out from the text.
const IDEAS = [
  { name: "Limits", words: /\bcheck\b|\blimit|hunger|world would not hold|law of nature, restrains/i },
  { name: "Doubling", words: /geometric|doubl|breeder|arithmetic/i },
  { name: "Struggle", words: /struggl|dearth|rival/i },
];

const CONTENTS = {
  darwin: { at: 2, list: ["Variation under domestication", "Variation under nature", "Struggle for existence", "Natural selection", "Laws of variation"] },
  malthus: { at: 0, list: ["Chapter 1", "Chapter 2", "Chapter 3", "Chapter 4", "Chapter 5"] },
  growth: { at: 0, list: ["Why doubling wins", "Before you trust a growth claim", "Try it"], para: [0, 2, 5] },
};

/* ---------- Covers, drawn from what each book is about ---------- */
const tree = () => { // Darwin's branching tree of life
  let d = "", seed = 7; const rnd = () => ((seed = (seed * 16807) % 2147483647) / 2147483647);
  const grow = (x, y, a, len, n) => { const x2 = x + Math.cos(a) * len, y2 = y + Math.sin(a) * len; d += `M${x.toFixed(1)} ${y.toFixed(1)}L${x2.toFixed(1)} ${y2.toFixed(1)}`; if (n > 0) { const turn = .26 + rnd() * .26; grow(x2, y2, a - turn, len * (.72 + rnd() * .14), n - 1); if (rnd() > .1) grow(x2, y2, a + turn, len * (.72 + rnd() * .14), n - 1); } };
  grow(100, 300, -Math.PI / 2, 40, 7); return `<path d="${d}" fill="none" stroke="#e9e4cf" stroke-width="1.5" stroke-linecap="round"/>`;
};
const dots = () => { let s = ""; [1, 2, 4, 8, 16].forEach((n, c) => { for (let i = 0; i < n; i++) s += `<circle cx="${26 + c * 37 + (n > 8 && i % 2 ? 9 : 0) - (n > 8 ? 4.5 : 0)}" cy="${280 - (n > 8 ? Math.floor(i / 2) : i) * 13}" r="4.3" fill="#f6d9c8"/>`; }); return s; };
const ripples = () => [12, 26, 43, 63, 86, 112, 141].map((r, i) => `<ellipse cx="112" cy="206" rx="${r}" ry="${r * .42}" fill="none" stroke="#f4f7f5" stroke-width="${2.2 - i * .22}" opacity="${1 - i * .11}"/>`).join("");
const shapes = () => { const poly = (n, cx, cy, r, f) => `<polygon points="${Array.from({ length: n }, (_, i) => { const a = -Math.PI / 2 + (i * 2 * Math.PI) / n; return `${(cx + r * Math.cos(a)).toFixed(1)},${(cy + r * Math.sin(a)).toFixed(1)}`; }).join(" ")}" fill="${f}"/>`; return `<path d="M28 268H86" stroke="#262521" stroke-width="3"/>` + poly(3, 52, 222, 24, "#d9502e") + poly(4, 124, 246, 32, "#262521") + poly(5, 150, 176, 24, "#2f6f8f") + poly(6, 70, 160, 22, "#e0a526"); };
const pins = () => { let s = ""; for (let y = 0; y < 6; y++) for (let x = 0; x < 9; x++) { const X = 24 + x * 19, Y = 136 + y * 25; s += `<path d="M${X} ${Y}v17" stroke="#cfd8e6" stroke-width="1.3"/><circle cx="${X}" cy="${Y}" r="2.6" fill="#cfd8e6"/>`; } return s; };
const curve = () => `<path d="M24 268H176M24 268V150" stroke="#b9b7b0" stroke-width="1.5"/><path d="M24 266C96 262 134 244 160 156" fill="none" stroke="#c93d28" stroke-width="3" stroke-linecap="round"/><path d="M24 266L172 236" stroke="#23221f" stroke-width="2"/>`;
const SHELF = [
  { id: "darwin", title: "On the Origin of Species", author: "Charles Darwin", kind: "PDF", bg: "#23423a", ink: "#f3eeda", art: tree },
  { id: "malthus", title: "An Essay on the Principle of Population", author: "Thomas Malthus", kind: "EPUB", bg: "#7a2f2b", ink: "#fbe9de", art: dots },
  { id: "growth", title: "Why doubling wins", author: "growth.md", kind: "Markdown", bg: "#ffffff", ink: "#23221f", art: curve, paper: true },
  { id: "walden", title: "Walden", author: "Henry David Thoreau", kind: "EPUB", bg: "#4d7480", ink: "#f4f7f5", art: ripples },
  { id: "flatland", title: "Flatland", author: "Edwin A. Abbott", kind: "EPUB", bg: "#efe9dc", ink: "#262521", art: shapes },
  { id: "wealth", title: "The Wealth of Nations", author: "Adam Smith", kind: "PDF", bg: "#26344d", ink: "#e8eef7", art: pins },
];

/* ---------- "Another way": one concrete picture for each sentence ---------- */
const EXAMPLE = {
  "darwin:0.0": "You can agree that you’ll die someday, then spend the whole afternoon as if you won’t.",
  "darwin:0.1": "It’s like watching a chess game without knowing the pieces can be captured. Every move looks odd.",
  "darwin:0.2": "A robin singing on your fence ate a few dozen insects this morning. A cat may get its eggs by June.",
  "darwin:1.0": "Two hungry dogs struggle over food. A desert plant struggles to get enough water. Darwin uses one word for both.",
  "darwin:1.1": "Two dogs, one bone, and nothing else to eat all week.",
  "darwin:1.2": "A cactus isn’t fighting the sun. It’s waiting for rain.",
  "darwin:1.3": "A dandelion clock blows away in your yard. Hundreds of seeds, and maybe one finds bare soil.",
  "darwin:1.4": "A guest who eats everything in the house ends up hungry too.",
  "darwin:1.5": "Three seedlings on one twig, with sap enough for one.",
  "darwin:1.6": "Two food stalls never touch each other, but they’re still rivals for the same customers.",
  "darwin:1.7": "We say “work” for digging a ditch and for writing a poem. One handy word covers both.",
  "darwin:2.0": "Pour water into a glass without stopping. The spill isn’t bad luck. It was always coming.",
  "darwin:2.1": "A cod lays millions of eggs. If they all grew up, the sea would be solid fish.",
  "darwin:2.2": "Ten chairs and thirty people. You don’t need anyone to be mean for twenty to end up standing.",
  "darwin:2.3": "A town can plant more wheat or marry later. Rabbits can do neither.",
  "darwin:2.4": "One shop on a street can double its sales. Every shop on the street can’t.",
  "darwin:3.0": "Start with two rabbits and no deaths. Within a few decades you’d have more rabbits than ground to put them on.",
  "darwin:3.1": "Fold a sheet of paper again and again. The first folds look harmless, and then you can’t bend it.",
  "darwin:3.2": "1 plant, then 2, 4, 8. By year ten it’s about a thousand. By year twenty it’s about a million.",
  "darwin:3.3": "If even the slowest runner reaches the finish line, all the others will too.",
  "malthus:0.0": "Picture a bucket filling faster than you can ever make the bucket bigger.",
  "malthus:1.0": "Two children, four grandchildren, eight great-grandchildren.",
  "malthus:1.1": "One new field each year. After five years you have five more fields, not thirty-two.",
  "malthus:1.2": "Take a dollar a day for thirty days, or a cent that doubles daily. The cent wins by millions.",
  "malthus:2.0": "Your spending can’t stay above your pay for long. Something makes them match.",
  "malthus:3.0": "A thermostat never sleeps. Each time the room gets too warm, it cuts in.",
  "malthus:3.1": "When there’s one loaf short, somebody goes without. He’s saying it won’t be the rich.",
  "malthus:4.0": "One oak drops thousands of acorns in a good year.",
  "malthus:4.1": "Thousands of acorns, and room under the tree for about one oak.",
  "malthus:4.2": "Give one weed all the soil and time it wants, and Earth isn’t big enough.",
  "malthus:4.3": "However big your plans, you still have to eat today.",
  "malthus:4.4": "Fewer berries this year means fewer birds next year.",
  "malthus:4.5": "You can plan a perfect dinner. You can’t think your way out of needing one.",
  "malthus:4.6": "Most tadpoles in a pond never become frogs.",
  "malthus:4.7": "When there isn’t enough to go around, people suffer, and some steal.",
  "malthus:5.0": "It’s like promising everyone a seat on a bus while passengers board faster than you add seats.",
  "malthus:5.1": "If the foundation is cracked, there’s no point debating the paint.",
  "malthus:5.2": "Gravity doesn’t make exceptions for clever people.",
  "malthus:5.3": "Cut the pie into equal slices. If the guests keep doubling, the slices still vanish.",
  "growth:0.0": "A rumor told by everyone who hears it to two new people.",
  "growth:0.1": "Putting one coin in a jar every day.",
  "growth:1.0": "A lily pad patch that doubles daily covers half the pond only one day before it covers all of it.",
  "growth:1.1": "On day three you couldn’t tell the two jars apart.",
  "growth:1.2": "One jar holds a handful of coins. The other needs a truck.",
  "growth:2.0": "Going from 1 customer to 2 is “100% growth.”",
  "growth:3.0": "Bacteria can double in twenty minutes. A city might take thirty years.",
  "growth:4.0": "Yeast in dough grows fast, until the sugar runs out.",
  "growth:6.0": "It’s a car with an accelerator and no brake.",
  "growth:6.1": "The recipe says “keep adding water.” The size of the bowl is what stops you.",
};

/* ---------- Clearer arguments than round two had. [text, sentence, first sentence if it covers several] ---------- */
BOOKS.malthus.paras[5].a = [
  ["People can multiply faster than food, but nobody can live without food. So food limits how many people there can be. He thinks that rules out a perfect society.", 0],
  ["Next to this problem, he says, every other objection is minor.", 1],
  ["Nobody can escape it, because it governs every living thing.", 2],
  ["So sharing wealth or land equally wouldn’t lift the pressure for even a hundred years.", 3],
];
BOOKS.darwin.paras[1].a[2][0] = "A desert plant struggles too, because its life depends on water.";
BOOKS.darwin.paras[1].s[2].p[1][1] = "More exactly, he says, it depends on water.";
Object.assign(BOOKS.darwin.paras[2], { a: [
  ["Living things multiply so fast that a struggle to exist can’t be avoided.", 0],
  ["If every one of them survived, there would soon be more than any country could support.", 1],
  ["More are born than can survive. So each one struggles with its own kind, with other species, or with harsh conditions.", 2],
  ["This is Malthus’s argument, and it hits plants and animals even harder. They can’t grow more food or choose to have fewer young.", 3],
] });
GLOSS.dearth = ["A shortage.", "Here, a time when food is short."];
GLOSS.struggle = ["An effort against something difficult.", "Darwin stretches it to cover depending on others and leaving young."];
BOOKS.growth.paras.find((p) => p.type === "code").a = [
  ["People and food start level, at 1 each.", 0],
  ["Each round doubles the people but adds only 2 food. After three rounds it’s 8 and 7, still close.", 3, 2],
  ["After ten rounds it’s 1,024 and 21.", 4],
];

/* ---------- Follow-up questions the mock can answer. beyond: the answer isn't in this book. ---------- */
const ASKS = [
  { book: "darwin", when: /fight|war|compet|rival|metaphor/i, a: "Because a fight needs an opponent. Darwin also counts a desert plant that depends on water, and “fight” would leave that out.", src: [1, 2] },
  { book: "darwin", when: /malthus/i, a: "An economist who argued in 1798 that people multiply faster than food. Darwin takes that idea and applies it to all living things.", src: [2, 3] },
  { book: "darwin", when: /true|right|today|still|wrong/i, a: "Mostly, yes. Biologists still agree that more are born than can survive. What he couldn’t explain was how traits get passed on. That came later, with genes.", beyond: true },
  { book: "darwin", when: /why|matter|import/i, a: "Because everything after this rests on it. If some must lose out, then small differences can decide who doesn’t.", src: [2, 2] },
  { book: "malthus", when: /true|right|wrong|today|still|happen/i, a: "Not so far. The world has about eight times as many people as in 1798, and food has kept up, mostly through better farming. People also tend to have fewer children as they get richer.", beyond: true },
  { book: "malthus", when: /why|food|add|farm/i, a: "His reason is land. You can add another field, but you can’t make every field double what it grew before.", src: [1, 1] },
  { book: "growth", when: /1,?024|ten|why|number/i, a: "Start at 1 and double ten times: 2, 4, 8, 16, 32, 64, 128, 256, 512, 1,024.", src: [1, 2] },
];
const ASK_HINT = { darwin: "Why not just say “fight”?", malthus: "Was he right?", growth: "Why 1,024?" };
