import { beforeEach, describe, expect, it, jest } from "@jest/globals";
import type { HelpBlock, HelpView } from "../shared/helpView";
import type { EarlierNote, RelatedNote } from "../shared/relatedNotes";
import { PassageHelp, type HelpHost, type HelpPassage, type SavedPassage } from "./help";
import type { TutorTurn } from "./studioTutor";

const sentence = "But a plant on the edge of a desert is said to struggle for life against the drought.";
const reply = "> the edge of a desert\nA dry place where little grows.\n\n> struggle for life\nIt needs water, not a fight.";
const related: RelatedNote = {
  reason: "“a struggle”", score: 1,
  note: { id: "n_old", mark: "n_old", book: "sha256:other", bookTitle: "Malthus", path: "Malthus.pdf", quote: "a struggle", body: "Hunger, again.", updated: "" },
};

interface Asked { quote: string; context: string; word?: string; question: string; last?: TutorTurn; signal: AbortSignal; answer: (text: string) => void; fail: (cause: Error) => void }

let shown: { view: HelpView | null; saved?: string }[];
let asked: Asked[];
let tutor: boolean;
let saved: SavedPassage;
let definition: string;
let host: HelpHost;
let help: PassageHelp;
let opened: boolean[];
let connected: EarlierNote[];

const passage = (quote: string, more: Partial<HelpPassage> = {}): HelpPassage =>
  ({ id: "s1", quote, before: "Before it. ", after: " After it.", sentence: `Before it. ${quote}`, rects: [], page: 3, offset: 11, ...more });
const view = () => shown[shown.length - 1]!.view!;
const block = <K extends HelpBlock["kind"]>(kind: K) => view().blocks.find((item) => item.kind === kind) as Extract<HelpBlock, { kind: K }> | undefined;
const buttons = () => {
  const { primary, quiet } = block("actions")!;
  return [primary, ...quiet].flatMap((button) => (button ? [button.disabled ? `(${button.label})` : button.label] : []));
};
const settle = async () => { for (let turn = 0; turn < 12; turn += 1) await Promise.resolve(); };
async function press(act: string, value?: string) {
  help.act(view().id, act, value);
  await settle();
}
async function answer(text: string) {
  asked[asked.length - 1]!.answer(text);
  await settle();
}

beforeEach(() => {
  shown = [];
  asked = [];
  opened = [];
  tutor = true;
  saved = {};
  connected = [];
  definition = "A lack of something.";
  host = {
    book: "sha256:here",
    colors: [{ id: 1, hex: "#ff0", name: "Yellow" }],
    show: (next, id) => shown.push({ view: next, ...(id ? { saved: id } : {}) }),
    related: async () => [related],
    dictionary: async () => ({ meaning: definition, part: "noun" }),
    keptWord: () => null,
    hasTutor: async () => tutor,
    ask: (about, question, last, signal) => new Promise((done, failed) => asked.push({ ...about, question, last, signal, answer: done, fail: failed })),
    saved: () => saved,
    keepWord: jest.fn<HelpHost["keepWord"]>(),
    keepNote: jest.fn<HelpHost["keepNote"]>(() => "n_new"),
    keptUnfinished: jest.fn<HelpHost["keptUnfinished"]>(),
    deleteNote: jest.fn<HelpHost["deleteNote"]>(),
    removeWord: jest.fn<HelpHost["removeWord"]>(),
    connected: async () => connected,
    connect: jest.fn<HelpHost["connect"]>(),
    highlight: jest.fn<HelpHost["highlight"]>(),
    peek: jest.fn<HelpHost["peek"]>(),
    copied: jest.fn<HelpHost["copied"]>(),
    share: jest.fn<HelpHost["share"]>(),
    listen: jest.fn<HelpHost["listen"]>(),
    speak: jest.fn<HelpHost["speak"]>((_word, changed) => changed(true)),
    hush: jest.fn<HelpHost["hush"]>(),
    openSettings: jest.fn<HelpHost["openSettings"]>(),
    opened: jest.fn<HelpHost["opened"]>(),
    closed: jest.fn<HelpHost["closed"]>(),
    glow: jest.fn<HelpHost["glow"]>(),
  };
  help = new PassageHelp((now) => opened.push(now));
  help.connect(host);
});

describe("the offer", () => {
  it("asks nobody anything until the reader takes it, and shows their own note first", async () => {
    help.select(passage(sentence));
    await settle();
    expect(asked).toEqual([]);
    expect(view()).toMatchObject({ id: "s1", offer: true, size: "sentence" });
    expect(view().blocks.map((item) => item.kind)).toEqual(["mine", "actions"]);
    expect(block("mine")).toMatchObject({ text: "Hunger, again.", reason: "“a struggle” · Malthus" });
    expect(buttons()).toEqual(["Say it plainly", "Note"]);
    expect(block("actions")!.menu!.rows.map((row) => row.label)).toEqual(["Select the whole paragraph", "Write a note", "Listen from here", "Copy", "Share"]);
    await press("peek", "n_old");
    expect(host.peek).toHaveBeenCalledWith(related.note);
  });

  it("names what it will do by how much was selected", () => {
    help.select(passage("dearth"));
    expect(buttons()).toEqual(["What it means here", "Note"]);
    help.select(passage(`${sentence} It waits. It lives.`, { whole: true, offset: undefined }));
    expect(buttons()).toEqual(["Show the steps", "Note"]);
    expect(block("actions")!.menu!.rows.map((row) => row.label)).toEqual(["Write a note", "Copy", "Share"]);
  });

  it("can keep a note directly from an offline offer without asking for help", async () => {
    tutor = false;
    const selection = passage(sentence);
    help.select(selection);
    const note = block("actions")!.quiet.find((button) => button.label === "Note")!;
    await press(note.act);
    help.draft(selection.id, "", "The ground is falling away.");
    await press("keep");
    expect(host.keepNote).toHaveBeenCalledWith(selection, {}, "", "The ground is falling away.");
    expect(asked).toEqual([]);
  });

  it("ignores a press on a card that has been replaced", async () => {
    help.select(passage(sentence));
    help.select(passage("dearth", { id: "s2" }));
    help.act("s1", "start");
    await settle();
    expect(view()).toMatchObject({ id: "s2", offer: true });
    expect(asked).toEqual([]);
  });
});

describe("explaining", () => {
  it("pairs the sentence with plain wording, sends only what is near it, and remembers the reply", async () => {
    help.select(passage("the edge of a\ndesert is a dry place to live"));
    await press("start");
    expect(block("think")!.text).toBe("Taking the sentence apart");
    expect(asked[0]).toMatchObject({ quote: "the edge of a desert is a dry place to live", context: "Before it. the edge of a\ndesert is a dry place to live After it." });
    expect(asked[0]!.word).toBeUndefined();
    await answer(reply);
    expect(view().blocks.filter((item) => item.kind === "piece")).toHaveLength(2);
    expect(buttons()).toEqual(["In my words", "Another way", "Ask"]);
    help.close();
    expect(shown[shown.length - 1]!.view).toBeNull();
    help.select(passage("the edge of a desert is a dry place to live", { id: "s2" }));
    await press("start");
    expect(asked).toHaveLength(1);
    expect(block("piece")).toBeDefined();
  });

  it("offers another way once, and tells the tutor what it said before", async () => {
    help.select(passage(sentence));
    await press("start");
    await answer(reply);
    await press("another");
    expect(buttons()).toEqual(["(In my words)", "(Ask)"]);
    expect(asked[1]!.last!.answer).toContain("It needs water, not a fight.");
    await answer("Think of a pot plant nobody waters.");
    expect(block("turn")).toMatchObject({ text: "Think of a pot plant nobody waters." });
    expect(block("turn")!.question).toBeUndefined();
    expect(buttons()).toEqual(["In my words", "Ask"]);
  });

  it("answers a typed question with its line, and says when it goes beyond the book", async () => {
    help.select(passage(sentence));
    await press("start");
    await answer(reply);
    await press("ask");
    expect(block("ask")).toBeDefined();
    await press("send", "  Is a plant an enemy? ");
    expect(block("ask")).toBeUndefined();
    expect(asked[1]!.question.startsWith("Is a plant an enemy?")).toBe(true);
    await answer("Beyond this book: no.\n\n> struggle for life");
    expect(block("turn")).toEqual({ kind: "turn", question: "Is a plant an enemy?", text: "no.", beyond: true, source: "struggle for life" });
    await press("ask");
    await press("send", "Why?");
    expect(asked[2]!.last).toEqual({ question: "Is a plant an enemy?", answer: "no." });
  });

  it("says what went wrong and tries again", async () => {
    help.select(passage(sentence));
    await press("start");
    asked[0]!.fail(new Error("The tutor is busy. Try again in a moment."));
    await settle();
    expect(block("notice")!.text).toBe("The tutor is busy. Try again in a moment.");
    expect(buttons()).toEqual(["In my words", "Try again"]);
    await press("retry");
    await answer(reply);
    expect(block("notice")).toBeUndefined();
    expect(block("piece")).toBeDefined();
  });

  it("stops asking when help closes, and ignores a late answer", async () => {
    help.select(passage(sentence));
    await press("start");
    help.close();
    expect(asked[0]!.signal.aborted).toBe(true);
    const count = shown.length;
    await answer(reply);
    expect(shown).toHaveLength(count);
  });

  it("points to Settings without a tutor, and still lets the reader write", async () => {
    tutor = false;
    help.select(passage(sentence));
    await press("start");
    expect(asked).toEqual([]);
    expect(block("notice")!.text).toContain("Connect it in Settings");
    expect(buttons()).toEqual(["In my words", "Settings"]);
    await press("settings");
    expect(host.openSettings).toHaveBeenCalled();
    expect(help.open).toBe(false);
  });
});

describe("a word", () => {
  it("shows the dictionary first, then what it means here, and saves only when asked", async () => {
    help.select(passage("dearth,"));
    await press("start");
    expect(view().blocks.map((item) => item.kind)).toEqual(["gloss", "think"]);
    expect(block("gloss")).toMatchObject({ word: "dearth", meaning: "A lack of something.", part: "noun" });
    expect(asked[0]).toMatchObject({ word: "dearth" });
    await answer("Too little food.");
    expect(block("gloss")).toMatchObject({ here: "Too little food." });
    expect(buttons()).toEqual(["Keep meaning", "Ask"]);
    expect(host.keepWord).not.toHaveBeenCalled();
    await press("keep-word");
    expect(host.keepWord).toHaveBeenCalledWith(expect.objectContaining({ id: "s1" }), "dearth", expect.objectContaining({ here: "Too little food." }));
    expect(help.open).toBe(false);
  });

  it("works from the dictionary alone, and admits when it found nothing", async () => {
    tutor = false;
    help.select(passage("dearth"));
    await press("start");
    expect(buttons()).toEqual(["Keep meaning", "Settings"]);
    definition = "";
    help.select(passage("zzyzx", { id: "s2" }));
    await press("start");
    expect(block("notice")!.text).toBe("No meaning found for “zzyzx”.");
    expect(buttons()).toEqual(["Settings"]);
  });

  it("does not ask again about a word already kept in this sentence", async () => {
    host.keptWord = () => ({ meaning: "A lack.", here: "No food." });
    help.select(passage("dearth"));
    await press("start");
    expect(asked).toEqual([]);
    expect(block("gloss")).toMatchObject({ here: "No food." });
  });

  it("says the word aloud, and stops", async () => {
    help.select(passage("dearth"));
    await press("start");
    await press("say");
    expect(block("gloss")!.speaking).toBe(true);
    await press("say");
    expect(host.hush).toHaveBeenCalled();
  });
});

describe("in my words", () => {
  async function write(words: string) {
    help.select(passage(sentence));
    await press("start");
    await answer(reply);
    await press("ask");
    await press("send", "Is a plant an enemy?");
    await answer("No.");
    await press("write");
    help.draft("s1", "Is a plant an enemy?", words);
  }

  it("hides the explanation, starts from the reader's question, and keeps the note", async () => {
    await write("");
    expect(view().voice).toBe("you");
    expect(view().blocks.map((item) => item.kind)).toEqual(["write", "actions"]);
    expect(block("write")).toMatchObject({ question: "Is a plant an enemy?", words: "" });
    expect(buttons()).toEqual(["(Keep)", "(Compare)", "Back"]);
    help.draft("s1", "Is a plant an enemy?", "It only needs water.");
    expect(buttons()).toEqual(["Keep", "Compare", "Back"]);
    await press("compare");
    expect(block("check")!.items).toHaveLength(2);
    await press("keep");
    expect(host.keepNote).toHaveBeenCalledTimes(1);
    expect(host.keepNote).toHaveBeenCalledWith(expect.objectContaining({ quote: sentence }), {}, "Is a plant an enemy?", "It only needs water.");
    expect(host.glow).toHaveBeenCalledWith("n_new");
    expect(host.keptUnfinished).not.toHaveBeenCalled();
  });

  it("redraws for a keystroke only when the buttons change", async () => {
    await write("");
    help.draft("s1", "", "I");
    const count = shown.length;
    help.draft("s1", "", "It");
    expect(shown).toHaveLength(count);
  });

  it("keeps the words when the reader steps back, and when help closes some other way", async () => {
    await write("It only needs water.");
    await press("back");
    expect(block("piece")).toBeDefined();
    await press("write");
    expect(block("write")!.words).toBe("It only needs water.");
    help.select(passage("dearth", { id: "s2" }));
    expect(host.keepNote).toHaveBeenCalledTimes(1);
    expect(host.keptUnfinished).toHaveBeenCalledTimes(1);
    expect(view()).toMatchObject({ id: "s2", offer: true });
  });

  it("writes them down in the background once, and goes on", async () => {
    await write("It only needs");
    help.saveUnfinished();
    help.saveUnfinished();
    expect(host.keepNote).toHaveBeenCalledTimes(1);
    expect(block("write")).toBeDefined();
    help.draft("s1", "", "It only needs water.");
    await press("keep");
    expect(host.keepNote).toHaveBeenLastCalledWith(expect.anything(), { note: { id: "n_new", question: "Is a plant an enemy?", body: "It only needs" } }, "", "It only needs water.");
  });

  it("goes straight to writing from the menu, and back to the offer", async () => {
    help.select(passage(sentence));
    await press("write");
    expect(buttons()).toEqual(["(Keep)", "Back"]);
    await press("back");
    expect(view().offer).toBe(true);
    expect(asked).toEqual([]);
  });
});

describe("help with what is being read aloud", () => {
  it("explains at once, since the reader has asked", async () => {
    help.select(passage(sentence, { ask: true }));
    expect(view()).toMatchObject({ offer: false });
    expect(block("think")).toBeDefined();
    await settle();
    expect(asked).toHaveLength(1);
    await answer(reply);
    expect(buttons()).toEqual(["In my words", "Another way", "Ask"]);
  });
});

describe("something already saved", () => {
  const note = { id: "h1", question: "Why?", body: "Pride." };

  it("shows the reader's note, and changes it in place", async () => {
    help.openSaved(passage(sentence), "h1", { highlight: { id: "h1", color: 2 }, note });
    expect(shown[0]).toMatchObject({ saved: "h1", view: { voice: "you", offer: false } });
    expect(block("yours")).toEqual({ kind: "yours", question: "Why?", body: "Pride." });
    expect(buttons()).toEqual(["Edit", "Connect", "Delete"]);
    expect(block("actions")!.menu).toMatchObject({ color: 2 });
    await press("edit");
    expect(shown[1]!.saved).toBeUndefined();
    expect(block("write")).toMatchObject({ question: "Why?", words: "Pride." });
    help.draft("s1", "Why?", "Shame.");
    await press("back");
    expect(block("yours")!.body).toBe("Pride.");
    help.close();
    expect(host.keepNote).not.toHaveBeenCalled();
  });

  it("shows the notes it is connected to, as they are now", async () => {
    help.openSaved(passage(sentence), "h1", { note });
    await press("connect");
    expect(host.connect).toHaveBeenCalledWith("h1");
    connected = [related.note];
    help.connectionsChanged();
    await settle();
    expect(view().blocks.map((item) => item.kind)).toEqual(["yours", "mine", "actions"]);
    expect(block("mine")).toMatchObject({ text: "Hunger, again.", reason: "Connected · Malthus" });
    await press("peek", "n_old");
    expect(host.peek).toHaveBeenCalledWith(related.note);
  });

  it("shows a kept word's meaning, and lets it go", async () => {
    help.openSaved(passage("dearth"), "l_1", { word: { id: "w_dearth", text: "dearth", meaning: "A shortage." } });
    expect(shown[0]!.saved).toBe("l_1");
    expect(block("yours")).toEqual({ kind: "yours", word: "dearth", body: "A shortage." });
    expect(buttons()).toEqual(["Remove"]);
    await press("delete");
    expect(host.removeWord).toHaveBeenCalledWith("w_dearth");
    expect(host.deleteNote).not.toHaveBeenCalled();
    expect(help.open).toBe(false);
  });

  it("never replaces a note with nothing, and leaves an unchanged one alone", async () => {
    for (const words of ["   ", "Pride."]) {
      help.openSaved(passage(sentence), "h1", { note });
      await press("edit");
      help.draft("s1", "Why?", words);
      help.close();
    }
    expect(host.keepNote).not.toHaveBeenCalled();
    help.openSaved(passage(sentence), "h1", { note });
    await press("delete");
    expect(host.deleteNote).toHaveBeenCalledWith("h1");
  });

  it("explains the passage a note is about", async () => {
    help.openSaved(passage(sentence), "h1", { note });
    expect(block("actions")!.menu!.rows[0]).toEqual({ act: "explain", label: "Say it plainly" });
    await press("explain");
    await answer(reply);
    expect(block("piece")).toBeDefined();
    await press("write");
    expect(block("write")!.words).toBe("Pride.");
  });

  it("offers help on a highlight, and changes or removes its color", async () => {
    const marked = { highlight: { id: "h1", color: 2 } };
    const removed = () => (host.highlight as jest.Mock).mock.calls.map((call) => call.slice(1));
    help.openSaved(passage(sentence), "h1", marked);
    expect(view().offer).toBe(true);
    expect(block("actions")!.menu!.rows.at(-1)).toEqual({ act: "unhighlight", label: "Remove highlight" });
    await press("color", "4");
    help.openSaved(passage(sentence), "h1", marked);
    await press("color", "2");
    help.openSaved(passage(sentence), "h1", { ...marked, note });
    await press("color", "2");
    expect(removed()).toEqual([[marked, 4], [marked, null]]);
    help.openSaved(passage(sentence), "h1", { ...marked, note });
    await press("unhighlight");
    expect(removed()).toHaveLength(3);
  });

  it("does not take a color off when words were just written there", async () => {
    help.openSaved(passage(sentence), "h1", { highlight: { id: "h1", color: 2 } });
    await press("write");
    help.draft("s1", "", "Half a thought");
    await press("back");
    await press("color", "2");
    expect(host.keepNote).toHaveBeenCalledTimes(1);
    expect(host.highlight).not.toHaveBeenCalled();
  });
});

describe("leaving", () => {
  it("goes back one step at a time with Android's Back", async () => {
    help.select(passage(sentence));
    await press("start");
    await answer(reply);
    await press("ask");
    expect(help.back()).toBe(true);
    expect(block("ask")).toBeUndefined();
    await press("write");
    expect(help.back()).toBe(true);
    expect(block("piece")).toBeDefined();
    expect(help.back()).toBe(true);
    expect(help.open).toBe(false);
    expect(help.back()).toBe(false);
  });

  it("does not redraw a card the viewer has already taken down, and reports it closed", async () => {
    help.select(passage(sentence));
    await settle();
    const count = shown.length;
    help.act("s1", "close");
    expect(shown).toHaveLength(count);
    expect(opened).toEqual([true, false]);
  });

  it("copies, shares and listens from the passage", async () => {
    help.select(passage("the edge of a\ndesert is dry and wide"));
    await press("copy", "copied");
    expect(host.copied).toHaveBeenCalledWith("the edge of a desert is dry and wide", true);
    help.select(passage(sentence));
    await press("listen");
    expect(host.listen).toHaveBeenCalledWith(expect.objectContaining({ page: 3, offset: 11 }));
    help.select(passage(sentence));
    await press("share");
    expect(host.share).toHaveBeenCalledWith(sentence);
  });
});
