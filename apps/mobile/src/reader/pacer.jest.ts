import {
  clampWpm,
  defaultPacerPreferences,
  effectivePacerWpm,
  parsePacerPreferences,
  serializePacerPreferences,
  splitPacerSentences,
  wordDwellMs,
} from "./pacer";
import { parsePacerCommand, parseViewerMessage } from "./bridge";

describe("mobile silent visual pacer", () => {
  test("clamps WPM within safe comprehension bounds", () => {
    expect(clampWpm(50)).toBe(150);
    expect(clampWpm(320)).toBe(320);
    expect(clampWpm(1200)).toBe(700);
    expect(clampWpm(Number.NaN)).toBe(320);
  });

  test("ramps effective WPM in intervals up to target ceiling", () => {
    expect(effectivePacerWpm(300, 0, true, 15, 120, 340)).toBe(300);
    expect(effectivePacerWpm(300, 119, true, 15, 120, 340)).toBe(300);
    expect(effectivePacerWpm(300, 120, true, 15, 120, 340)).toBe(315);
    expect(effectivePacerWpm(300, 245, true, 15, 120, 340)).toBe(330);
    expect(effectivePacerWpm(300, 600, true, 15, 120, 340)).toBe(340);
    expect(effectivePacerWpm(300, 600, false, 15, 120, 450)).toBe(300);
    // Base above target never slows down.
    expect(effectivePacerWpm(500, 600, true, 15, 120, 400)).toBe(500);
  });

  test("adaptive dwell gives longer pauses to long words and punctuation", () => {
    const shortWord = wordDwellMs("is", " ", false, 300);
    const longWord = wordDwellMs("epistemology", " ", false, 300);
    const commaWord = wordDwellMs("claim", ", ", false, 300);
    const sentenceEnd = wordDwellMs("claim", ".", true, 300);

    expect(longWord).toBeGreaterThan(shortWord);
    expect(commaWord).toBeGreaterThan(shortWord);
    expect(sentenceEnd).toBeGreaterThan(commaWord);
  });

  test("splits text into accurate sentence and word index spans", () => {
    const sample = "Good explanations are hard to vary. Bad ones are easy!";
    const sentences = splitPacerSentences(sample);
    expect(sentences).toHaveLength(2);
    expect(sentences[0].text).toBe("Good explanations are hard to vary.");
    expect(sample.slice(sentences[0].start, sentences[0].end)).toBe(sentences[0].text);
    expect(sentences[0].words.map((w) => w.word)).toEqual(["Good", "explanations", "are", "hard", "to", "vary"]);
    expect(sentences[0].words[5].trailing).toContain(".");
    expect(sentences[1].text).toBe("Bad ones are easy!");
    expect(sample.slice(sentences[1].start, sentences[1].end)).toBe(sentences[1].text);
  });

  test("round-trips persisted preferences with safe defaults", () => {
    expect(parsePacerPreferences(null)).toEqual(defaultPacerPreferences);
    expect(parsePacerPreferences("not json")).toEqual(defaultPacerPreferences);
    const serialized = serializePacerPreferences({
      wpm: 380,
      spotlight: false,
      rampEnabled: true,
      rampTargetWpm: 480,
    });
    expect(parsePacerPreferences(serialized)).toEqual({
      wpm: 380,
      spotlight: false,
      rampEnabled: true,
      rampTargetWpm: 480,
    });
  });

  test("validates pacer host and viewer bridge messages", () => {
    expect(
      parsePacerCommand(
        JSON.stringify({
          type: "pacer-start",
          wpm: 340,
          spotlight: true,
          rampEnabled: true,
          rampTargetWpm: 460,
        }),
      ),
    ).toEqual({
      type: "pacer-start",
      wpm: 340,
      spotlight: true,
      rampEnabled: true,
      rampTargetWpm: 460,
    });
    expect(parsePacerCommand(JSON.stringify({ type: "pacer-step", delta: -1 }))).toEqual({
      type: "pacer-step",
      delta: -1,
    });
    expect(parsePacerCommand(JSON.stringify({ type: "pacer-step", delta: 2 }))).toBeNull();
    expect(
      parseViewerMessage(
        JSON.stringify({
          type: "pacer-state",
          active: true,
          playing: true,
          wpm: 320,
          effectiveWpm: 335,
          spotlight: true,
          rampEnabled: true,
          sentenceIndex: 4,
          sentenceCount: 18,
        }),
      ),
    ).toEqual({
      type: "pacer-state",
      active: true,
      playing: true,
      wpm: 320,
      effectiveWpm: 335,
      spotlight: true,
      rampEnabled: true,
      sentenceIndex: 4,
      sentenceCount: 18,
    });
  });
});
