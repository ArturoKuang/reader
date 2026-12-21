import { lookupSentence } from "./dictionary";

describe("source sentence in the word bank", () => {
  it("stops at a PDF line boundary even when the next line has no leading space", () => {
    expect(lookupSentence("Call me ", "Ishmael", ".Some years ago, never mind how long")).toBe("Call me Ishmael.");
  });

  it("recovers a complete source sentence when the anchor starts mid-word", () => {
    const sentence = "Over a short distance the Earth looks flat, but a traveller who goes far enough can see it curve away.";
    const [before, after] = sentence.split("curve");
    expect(lookupSentence(before.slice(-80), "curve", after, [
      { text: "The secret is in the shape of the ground. " + sentence + " More text." },
    ])).toBe(sentence);
  });

  it("keeps the selected expression and closing punctuation", () => {
    expect(lookupSentence("Far away. “Can he ", "see", " the sky?” I asked.")).toBe("“Can he see the sky?”");
    expect(lookupSentence("Read\none ", "line.", " Next line.")).toBe("one line.");
    expect(lookupSentence("We have ", "3.2", " volumes")).toBe("We have 3.2 volumes");
    expect(lookupSentence("", "Tides", "")).toBe("Tides");
  });
});
