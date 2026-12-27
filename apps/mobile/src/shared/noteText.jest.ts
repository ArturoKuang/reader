import { describe, expect, it } from "@jest/globals";
import type { NoteRecord } from "../contract/types";
import { connectedTo, connectionTo, readNote, reconnected, saidIn, saying, toggling, writeNote } from "./noteText";
import { earlierNote, findRelated, type EarlierNote } from "./relatedNotes";

const record = (id: string, quote: string, body: string): NoteRecord =>
  ({ id, quote, prefix: "", suffix: "", ai: false, scope: "passage", body, updated: "2026-01-01", extras: {} });
const growth = { fingerprint: "sha256:b", title: "Growth", filename: "Growth (2).pdf" };
const mine = { fingerprint: "sha256:a", title: "Mine", filename: "Mine.pdf" };
const other = earlierNote(record("n_2", "a quantity that doubles", "Doubling hides itself [at first],\nso nobody worries until the very last moment, when it is late."), growth)!;

describe("a connection", () => {
  // The same text as `testAConnectionIsALinkAtTheEndOfTheNote` in PassageHelpTests.swift.
  it("is a link at the end of the note", () => {
    const link = connectionTo(other);
    expect(link.label).toBe("Doubling hides itself at first, so nobody worries until…");
    const body = toggling("**Why so slow?**\n\nIt is not slow.\n\nIt only looks slow.", link);
    expect(body).toBe("**Why so slow?**\n\nIt is not slow.\n\nIt only looks slow.\n\n" +
      "↔ [Doubling hides itself at first, so nobody worries until…](reader://open?path=Growth%20%282%29.pdf&id=n_2&fp=sha256%3Ab)");
    expect(readNote(body)).toEqual({ question: "Why so slow?", words: "It is not slow.\n\nIt only looks slow.", connections: [link] });
    expect(saidIn(body)).toBe("**Why so slow?**\n\nIt is not slow.\n\nIt only looks slow.");
    expect(toggling(body, link)).toBe(saidIn(body));
    expect(saying(body, "", "It is quick.")).toBe(`It is quick.\n\n${body.split("\n").pop()}`);
  });

  it("leaves other text alone", () => {
    expect(writeNote(readNote("Plain.\n\n"))).toBe("Plain.");
    expect(readNote("↔ [not a note](https://example.com)").connections).toEqual([]);
    expect(saidIn("Two\n\nlines \n")).toBe("Two\n\nlines \n");
  });

  it("counts for both notes, and puts a connected note right after the reader's own", () => {
    const from = earlierNote(record("n_1", "Every step works on what came before.", toggling("Growth feeds growth.", connectionTo(other))), mine)!;
    const stranger = earlierNote(record("n_3", "A cat sat.", "Cats."), growth)!;
    const notes = [stranger, other, from];
    expect(connectedTo(from, notes)).toEqual([other]);
    expect(connectedTo(other, notes)).toEqual([from]);
    expect(findRelated("Every step works on what came before.", notes, mine.fingerprint).map((item) => item.reason)).toEqual(["You wrote this here", "You connected these"]);
  });

  it("is undone in the note it was written in", () => {
    const here = { id: "n_1", book: mine.fingerprint };
    const list = (notes: NoteRecord[] | null): EarlierNote[] => notes!.map((note) => earlierNote(note, mine)!);
    const plain = [record("n_1", "a", "First."), record("n_9", "b", "Second.")];
    const second = list(plain)[1]!;
    const connected = reconnected(plain, here, second, "2026-02-02")!;
    expect(connected[0]).toMatchObject({ updated: "2026-02-02", body: expect.stringContaining("↔ [Second.]") });
    expect(connected[1]).toBe(plain[1]);
    // From the other end, the link is still in the first note.
    const back = reconnected(connected, { id: "n_9", book: mine.fingerprint }, list(connected)[0]!, "2026-03-03")!;
    expect(back.map((note) => note.body)).toEqual(["First.", "Second."]);
    // A link written in a book that is not open cannot be changed from here.
    const elsewhere = { ...other, connections: [connectionTo({ ...here, body: "First.", path: "Mine.pdf" })] };
    expect(reconnected(plain, here, elsewhere, "2026-02-02")).toBeNull();
    expect(reconnected(plain, { id: "gone", book: mine.fingerprint }, other, "2026-02-02")).toBeNull();
  });
});
