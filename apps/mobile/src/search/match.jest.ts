import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "@jest/globals";
import { fold, foldedText, hasTerms, queryTerms } from "./match";

interface Fixture {
  records: { id: string; kind: string; bookId: string; fields: string[] }[];
  cases: { query: string; why: string; ids: string[] }[];
}

const fixture = JSON.parse(
  readFileSync(resolve(__dirname, "../../../../docs/sync-design/spec/fixtures/search/match-cases.json"), "utf8"),
) as Fixture;

describe("shared search fixtures (match-cases.json)", () => {
  it.each(fixture.cases.map((entry) => [entry.why, entry] as const))("%s", (_why, entry) => {
    const terms = queryTerms(entry.query);
    const found = fixture.records.filter(({ fields }) => hasTerms(terms, ...fields.map(foldedText)));
    expect(found.map(({ id }) => id).sort()).toEqual([...entry.ids].sort());
  });
});

describe("folding", () => {
  it("points back at the original characters", () => {
    for (const [text, term] of [["Café society", "cafe"], ["Cafe\u0301 society", "cafe"], ["Straße 9", "strasse"]] as const) {
      const folded = fold(text);
      const at = folded.text.indexOf(term);
      expect(text.slice(folded.starts[at], folded.ends[at + term.length - 1])).toBe(text.split(" ")[0]);
    }
  });

  it("is the same for a whole text as character by character", () => {
    for (const text of ["  Two\n lines\tof  CAFÉ ", "Straße ﬁne", "naïve — “quotes”"]) expect(foldedText(text)).toBe(fold(text).text);
  });
});
