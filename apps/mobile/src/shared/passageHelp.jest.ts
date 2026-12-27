import { describe, expect, it } from "@jest/globals";
import type { NoteRecord, WordRecord } from "../contract/types";
import {
  FOLLOW_UP_LIMIT, followUp, helpAnswer, helpPieces, helpQuestion, helpSize, joinQuestion, splitQuestion, surroundings, wordQuestion,
} from "./passageHelp";
import { looseQuoteRange, looseRange, readable, sentenceRanges } from "./passageText";
import { earlierNotes, findRelated, placeOf, stem, type EarlierNote } from "./relatedNotes";

// These follow `PassageHelpTests.swift`, so the phone and the Mac answer alike.
const darwin = "I should premise that I use the term Struggle for Existence in a large and metaphorical sense, including dependence of one being on another, " +
  "and including (which is more important) not only the life of the individual, but success in leaving progeny. Two canine animals in a time of dearth, " +
  "may be truly said to struggle with each other which shall get food and live. But a plant on the edge of a desert is said to struggle for life against the drought.";

describe("what help says", () => {
  it("lets the size of the selection decide", () => {
    for (const word of ["dearth", " dearth, ", "dearth.", "Struggle for Existence", "概念"]) expect(helpSize(word)).toBe("word");
    for (const sentence of ["He never came back.", "in a large and metaphorical sense", darwin.slice(0, 240), "One claim. Another claim.", "这是一个比较长的句子。"]) {
      expect(helpSize(sentence)).toBe("sentence");
    }
    expect(helpSize(darwin)).toBe("argument");
  });

  it("splits sentences without tripping on abbreviations, numbers or quotation marks", () => {
    const count = (text: string) => sentenceRanges(text).length;
    expect(count("")).toBe(0);
    expect(count("…")).toBe(0);
    expect(count("no full stop")).toBe(1);
    expect(count("Dr. Smith met J. S. Mill, e.g. in London. He left.")).toBe(2);
    expect(count('It grew by 3.5 percent. "Why?" she asked. Nobody knew!')).toBe(3);
    expect(count("So am I. You are not.")).toBe(2);
    expect(count("A pause... then more. The end")).toBe(2);
    expect(count("一。二！三？")).toBe(3);
  });

  it("reads pairs and drops what the format did not ask for", () => {
    expect(helpPieces([
      "Here is the passage in plain words:", "", "> “in a large and metaphorical sense”",
      "He means it broadly. It is not only about fighting. (p. 62)", "", "> success in leaving progeny", "**Having young** that survive counts too.",
    ].join("\n"))).toEqual([
      { quote: "in a large and metaphorical sense", plain: "He means it broadly. It is not only about fighting." },
      { quote: "success in leaving progeny", plain: "Having young that survive counts too." },
    ]);
    expect(helpPieces("It means living things depend on each other.")).toEqual([{ quote: "", plain: "It means living things depend on each other." }]);
    expect(helpPieces("")).toEqual([]);
  });

  it("names the line an answer rests on, and says when it goes beyond the book", () => {
    expect(helpAnswer("Because food runs short first.\n\n> which shall get food and live"))
      .toEqual({ text: "Because food runs short first.", source: "which shall get food and live", beyond: false });
    expect(helpAnswer("**Beyond this book:** Wallace reached the same idea.")).toEqual({ text: "Wallace reached the same idea.", beyond: true });
    expect(helpAnswer("Beyond this book:\nWallace did.\n\nHe wrote in 1858.")).toEqual({ text: "Wallace did.\n\nHe wrote in 1858.", beyond: true });
  });

  it("fits every question in one request to the tutor", () => {
    for (const question of [helpQuestion("sentence"), helpQuestion("argument"), wordQuestion("x".repeat(60)), followUp("y".repeat(FOLLOW_UP_LIMIT))]) {
      expect(question.length).toBeLessThanOrEqual(1200);
    }
  });

  it("sends the text around a passage in whole words, within the limit", () => {
    const filler = "word ".repeat(2000);
    const near = surroundings(filler, "the passage", ` ${filler}`, 200);
    expect(near.length).toBeLessThanOrEqual(200);
    expect(near).toContain("the passage");
    expect(near.replace("the passage", "").split(/\s+/).filter(Boolean).every((word) => word === "word")).toBe(true);
    expect(surroundings("Before. ", "Here.", " After.")).toBe("Before. Here. After.");
  });
});

describe("finding a quoted phrase", () => {
  const cut = (page: string, range: { start: number; end: number } | null) => range && page.slice(range.start, range.end);

  it("looks past line breaks, hyphens, quotation marks and ligatures", () => {
    const page = "including depen-\ndence of one being on another, and “success\nin leaving progeny.”";
    expect(cut(page, looseRange("dependence of one being", page))).toBe("depen-\ndence of one being");
    expect(cut(page, looseRange('"Success in leaving progeny"', page))).toBe("success\nin leaving progeny");
    expect(looseRange("success in raising progeny", page)).toBeNull();
    expect(looseRange("…", page)).toBeNull();
    const ligature = "🙂 the ﬁrst, the first";
    const first = looseRange("the first", ligature)!;
    expect(cut(ligature, first)).toBe("the ﬁrst");
    expect(cut(ligature, looseRange("the first", ligature, first.end))).toBe("the first");
  });

  it("spans the words an ellipsis leaves out, in order", () => {
    const page = "one being on another, and including not only the life";
    expect(cut(page, looseQuoteRange("being on … the life", page))).toBe("being on another, and including not only the life");
    expect(looseQuoteRange("the life ... being on", page)).toBeNull();
  });

  it("reads a printed page without its line breaks", () => {
    expect(readable("a strong\nand far-\nreaching  check")).toBe("a strong and farreaching check");
  });
});

describe("the reader's own words", () => {
  it("keeps the question as the note's bold first line", () => {
    const body = joinQuestion("What does he mean by struggle? ", "Needing something. No enemy required.\n");
    expect(body).toBe("**What does he mean by struggle?**\n\nNeeding something. No enemy required.");
    expect(splitQuestion(body)).toEqual({ question: "What does he mean by struggle?", body: "Needing something. No enemy required." });
    expect(joinQuestion(" ", "Plain.")).toBe("Plain.");
  });

  it("does not take ordinary bold text for a question", () => {
    for (const body of ["**Bold** start of a line", "**Only a heading**", "**a** and **b**\n\nmore", "**Recall Checkpoint**\n\nanswer", "plain"]) {
      expect(splitQuestion(body)).toEqual({ body });
    }
  });
});

describe("the reader's earlier notes", () => {
  const note = (id: string, quote: string, body: string, more: Partial<EarlierNote> = {}): EarlierNote =>
    ({ id, mark: id, book: "malthus", bookTitle: "Malthus", path: "Malthus.pdf", quote, body, updated: "", ...more });

  it("shows a note from another book with the part that connects", () => {
    const found = findRelated("The amount of food gives the extreme limit; but it is the checks to population that keep the number down.", [
      note("a", "This implies a strong and constantly operating check on population from the difficulty of subsistence.", "A check is whatever stops the doubling. For him, it's hunger."),
      note("b", "The ships were made ready before dawn.", "Nice opening."),
    ], "darwin");
    expect(found.map((item) => item.note.id)).toEqual(["a"]);
    expect(found[0]!.reason).toContain("check on population");
  });

  it("puts a note on the same words first, and names a kept word", () => {
    const found = findRelated("owing to the high geometrical ratio of increase of all organic beings", [
      note("far", "population increases in a geometrical ratio", "Doubling beats adding."),
      note("near", "geometrical ratio of increase", "Malthus again.", { book: "darwin" }),
    ], "darwin");
    expect(found[0]).toMatchObject({ note: { id: "near" }, reason: "You wrote this here" });
    const word = findRelated("Two canine animals in a time of dearth", [note("w", "in a time of dearth", "A shortage.", { word: "dearth" })], "darwin");
    expect(word[0]!.reason).toBe("You kept “dearth”");
  });

  it("shows nothing for a chance overlap", () => {
    const notes = Array.from({ length: 8 }, (_, index) => note(`n${index}`, `The animals of the northern country, number ${index}`, "About animals."));
    expect(findRelated("Some animals sleep.", notes, "darwin")).toEqual([]);
    expect(findRelated("the of and it", notes, "darwin")).toEqual([]);
    const some = findRelated("animals of a northern country", notes, "darwin", { excluding: "n0", limit: 3 });
    expect(some).toHaveLength(3);
    expect(some.some((item) => item.note.id === "n0")).toBe(false);
  });

  it("agrees across endings", () => {
    expect(stem("checks")).toBe(stem("checked"));
    expect(stem("checking")).toBe(stem("check"));
    expect(stem("stopping")).toBe(stem("stop"));
    expect(stem("plant")).not.toBe(stem("planet"));
  });

  it("reads notes and kept words from a shelf, and says where they are", () => {
    const place = { prefix: "", suffix: "", extras: {} };
    const written: NoteRecord = { ...place, id: "n1", page: 4, quote: "a strong\ncheck", body: joinQuestion("Why?", "Hunger."), ai: false, scope: "passage", updated: "2026-01-02" };
    const word: WordRecord = {
      id: "w_dearth", word: "dearth", definition: "A shortage.", learned: false, extras: {},
      lookups: [{ ...place, id: "l1", page: 2, quote: "dearth", sentence: "in a time of dearth", date: "2026-01-01" }],
    };
    const notes = earlierNotes({ notes: [written, { ...written, id: "blank", body: " " }], words: [word] }, { fingerprint: "sha256:1", title: "Malthus", filename: "Malthus.pdf" });
    expect(notes).toMatchObject([
      { id: "n1", quote: "a strong check", question: "Why?", body: "Hunger.", page: 4 },
      { id: "w_dearth", quote: "in a time of dearth", word: "dearth", body: "A shortage.", page: 2 },
    ]);
    expect(placeOf(notes[0]!, "sha256:1")).toBe("This book, page 4");
    expect(placeOf(notes[0]!, "sha256:2")).toBe("Malthus");
  });
});
