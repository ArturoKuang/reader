import { describe, expect, it } from "@jest/globals";
import { echoSentences, findEchoes, type EchoSentence } from "./echoes";
import type { EarlierNote } from "./relatedNotes";

const here = "sha256:a";
const now = async () => {};
const note = (id: string, quote: string, body: string, more: Partial<EarlierNote> = {}): EarlierNote =>
  ({ id, mark: id, book: "sha256:b", bookTitle: "Growth", path: "Growth.pdf", quote, body, updated: "", ...more });
const sentence = (text: string, place = 1): EchoSentence => ({ text, place, start: 0, end: text.length, slice: { page: place, text } });
const book = (count: number) => Array.from({ length: count }, (_, index) => sentence(`Sentence number ${index} speaks of harbours, weather and bread.`, Math.floor(index / 10) + 1));
const find = (sentences: EchoSentence[], notes: EarlierNote[]) => findEchoes(sentences, notes, here, undefined, now);

describe("notes that come up again", () => {
  it("shows a note where its subject returns, and nowhere else", async () => {
    const sentences = book(40);
    sentences[12] = sentence("The population doubles every generation, and each doubling is larger than the last.", 2);
    sentences[30] = sentence("Bread doubles in the oven.", 4);
    const doubling = note("n_2", "a quantity that doubles looks calm", "Doubling hides itself.");
    const own = note("n_4", "Sentence number 5 speaks of harbours, weather and bread.", "Harbours and bread.", { book: here, page: 1 });
    const word = note("w_doubles", "each doubling is larger", "Twice as much.", { word: "doubling" });
    const found = await find(sentences, [doubling, own, word, note("n_3", "A cat sat.", "Cats.")]);
    expect(found.map((echo) => [echo.note.id, echo.sentence])).toEqual([["n_2", sentences[12]]]);
    expect(await find(sentences, [])).toEqual([]);
  });

  it("waits until a note from this book is no longer fresh", async () => {
    const sentences = Array.from({ length: 120 }, (_, index) => sentence(`Sentence number ${index} speaks of harbours, weather and bread.`));
    sentences[4] = sentence("The population doubles every generation without any check.");
    sentences[20] = sentence("Nobody watched the population as it doubles once more.");
    const own = note("n_1", sentences[4].text, "Doubling hides itself in a population.", { book: here });
    expect(await find(sentences, [own])).toEqual([]);
    sentences[90] = sentences[20];
    expect((await find(sentences, [own])).map((echo) => echo.sentence)).toEqual([sentences[90]]);
  });

  it("joins printed lines into sentences and keeps their place on the page", async () => {
    const lines = "ON THE ORIGIN OF SPECIES\nA struggle for existence inevitably follows from the high rate at which organic be-\n" +
      "ings tend to increase. Every being must suffer destruction during some period of\nits life.\nThere is no exception to the rule that every organic being increases.";
    const found = await echoSentences([{ page: 3, text: lines.replace(/\n/g, " "), lines }], now);
    expect(found.map((item) => item.text)).toEqual([
      "ON THE ORIGIN OF SPECIES",
      "A struggle for existence inevitably follows from the high rate at which organic beings tend to increase.",
      "Every being must suffer destruction during some period of its life.",
      "There is no exception to the rule that every organic being increases.",
    ]);
    expect(found.every((item) => item.place === 3)).toBe(true);
    expect(found[1]!.slice.text.slice(found[1]!.start, found[1]!.end)).toMatch(/^A struggle.*be- ings tend to increase\.$/);
    expect(await echoSentences([{ markdownSection: 0, text: "One line is a paragraph here\nand so is the next line" }], now)).toHaveLength(2);
    const chapter = "The harbour was very quietThe boats were\nall out at sea.";
    expect((await echoSentences([{ spineIndex: 0, text: chapter, blocks: [0, 26] }], now)).map((item) => item.text))
      .toEqual(["The harbour was very quiet", "The boats were all out at sea."]);
  });

  it("does not hold up a long book, and can be stopped", async () => {
    const parts = [["ab", "cd", "ef", "gh", "ik"], ["la", "mo", "ni", "pu"], ["ra", "sto", "ten", "vil", "wex"], ["ba", "de", "fi", "go"]];
    const subject = (index: number) => `subject${parts[0]![index % 5]}${parts[1]![Math.floor(index / 5) % 4]}${parts[2]![Math.floor(index / 20) % 5]}${parts[3]![Math.floor(index / 100) % 4]}`;
    const slices = Array.from({ length: 300 }, (_, page) => ({
      spineIndex: page,
      text: Array.from({ length: 30 }, (_, line) => `Sentence number ${line} speaks about ${subject(page * 30 + line)} and the ordinary weather of page ${page}.`).join(" "),
    }));
    let longest = 0;
    let last = Date.now();
    const pause = async () => {
      longest = Math.max(longest, Date.now() - last);
      await new Promise((resolve) => setTimeout(resolve, 0));
      last = Date.now();
    };
    const sentences = await echoSentences(slices, pause);
    expect(sentences).toHaveLength(9000);
    const notes = Array.from({ length: 200 }, (_, index) =>
      note(`n${index}`, `What the writer said about ${subject(index * 2)}.`, `This is ${subject(index * 2)} again.`, index < 100 ? { book: here } : {}));
    expect((await findEchoes(sentences, notes, here, undefined, pause)).length).toBeGreaterThan(0);
    expect(longest).toBeLessThan(400);
    await expect(findEchoes(sentences, notes, here, undefined, () => Promise.reject(new Error("stopped")))).rejects.toThrow("stopped");
  });
});
