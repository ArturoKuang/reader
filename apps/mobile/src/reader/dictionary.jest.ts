import { lookupSentence } from "./dictionary";

describe("source sentence in the word bank", () => {
  it("stops at a PDF line boundary even when the next line has no leading space", () => {
    expect(lookupSentence("Call me ", "Ishmael", ".Some years ago, never mind how long")).toBe("Call me Ishmael.");
  });

  it("keeps the selected expression and closing punctuation", () => {
    expect(lookupSentence("Far away. “Can he ", "see", " the sky?” I asked.")).toBe("“Can he see the sky?”");
    expect(lookupSentence("Read\none ", "line.", " Next line.")).toBe("one line.");
    expect(lookupSentence("We have ", "3.2", " volumes")).toBe("We have 3.2 volumes");
    expect(lookupSentence("", "Tides", "")).toBe("Tides");
  });
});
