import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "@jest/globals";
import { fold, groupByBook, search, snippet, type SearchRecord } from "./match";

interface Fixture {
  records: { id: string; kind: SearchRecord["kind"]; bookId: string; fields: string[] }[];
  cases: { query: string; why: string; ids: string[] }[];
}

const fixture = JSON.parse(
  readFileSync(resolve(__dirname, "../../../../docs/sync-design/spec/fixtures/search/match-cases.json"), "utf8"),
) as Fixture;
const records: SearchRecord[] = fixture.records.map((record, order) => ({ ...record, order }));

describe("shared search fixtures (match-cases.json)", () => {
  it.each(fixture.cases.map((entry) => [entry.why, entry] as const))("%s", (_why, entry) => {
    const ids = search(records, entry.query).map((match) => match.record.id).sort();
    expect(ids).toEqual([...entry.ids].sort());
  });
});

describe("match ranges point at the original text", () => {
  it("covers a whole accented or decomposed character", () => {
    const [precomposed, decomposed] = search(records, "cafe");
    expect(precomposed?.record.id).toBe("h3");
    expect(precomposed?.ranges[0]).toEqual([[0, 4]]);
    expect(decomposed?.record.id).toBe("h4");
    expect(decomposed?.ranges[0]).toEqual([[0, 5]]);
  });

  it("maps ß to the one source character", () => {
    const [match] = search(records, "strasse");
    const text = match!.record.fields[0]!;
    const [start, end] = match!.ranges[0]![0]!;
    expect(text.slice(start, end)).toBe("Straße");
  });

  it("merges overlapping terms and marks each field of a word", () => {
    const [match] = search(records, "habit tendency");
    expect(match?.ranges).toEqual([[[0, 5]], [[10, 18]]]);
    const [overlap] = search(records, "attention atten");
    expect(overlap?.record.id).toBe("h1");
    expect(overlap?.ranges[0]).toEqual([[11, 20]]);
  });

  it("folds whitespace runs to one space and trims", () => {
    expect(fold("  a \t\n b  ").text).toBe("a b");
  });
});

describe("grouping and snippets", () => {
  const book = (id: string, lastReadAt: number) => ({ id, title: id.toUpperCase(), lastReadAt });
  const record = (id: string, bookId: string, order: number, at?: string): SearchRecord => ({
    id,
    kind: "highlight",
    bookId,
    fields: ["attention"],
    order,
    ...(at ? { at } : {}),
  });

  it("puts the most recently read book first, newest record first inside it", () => {
    const matches = search(
      [record("a1", "a", 0), record("a2", "a", 1), record("b1", "b", 0, "2026-12-01T00:00:00Z"), record("b2", "b", 1, "2026-11-01T00:00:00Z")],
      "attention",
    );
    const groups = groupByBook(matches, [book("a", 10), book("b", 20)]);
    expect(groups.map((group) => group.book.id)).toEqual(["b", "a"]);
    expect(groups[0]!.matches.map((match) => match.record.id)).toEqual(["b1", "b2"]);
    expect(groups[1]!.matches.map((match) => match.record.id)).toEqual(["a2", "a1"]);
  });

  it("drops matches for books that are not in the library", () => {
    expect(groupByBook(search([record("x", "gone", 0)], "attention"), [book("a", 0)])).toEqual([]);
  });

  it("cuts long text around the first match and keeps the range on the match", () => {
    const text = `${"lorem ipsum ".repeat(30)}the attention part${" dolor".repeat(30)}`;
    const [match] = search([{ id: "l", kind: "highlight", bookId: "a", fields: [text], order: 0 }], "attention");
    const cut = snippet(text, match!.ranges[0]!);
    expect(cut.text.startsWith("…")).toBe(true);
    expect(cut.text.endsWith("…")).toBe(true);
    const [start, end] = cut.ranges[0]!;
    expect(cut.text.slice(start, end)).toBe("attention");
    expect(snippet("short", [[0, 5]])).toEqual({ text: "short", ranges: [[0, 5]] });
  });
});
