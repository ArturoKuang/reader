import { expect, it } from "@jest/globals";
import { readingLine } from "./bookText";

// The same cases as `HomeTests.swift`.
it("remembers the first whole sentence in view", () => {
  const text = "The struggle\nI use this term in a large sense. Two canine animals may struggle. But a plant is said to struggle too.";
  const line = (offset: number, of = text) => readingLine({ markdownSection: 0, text: of }, offset);
  expect(line(0)).toBe("I use this term in a large sense.");
  expect(line(text.indexOf("canine"))).toBe("Two canine animals may struggle.");
  expect(line(text.indexOf("struggle. But"))).toBe("But a plant is said to struggle too.");
  expect(line(0, "Contents of the book")).toBe("Contents of the book");
  expect(line(0, "")).toBeNull();
});

it("reads the line of a printed page across its breaks", () => {
  const lines = "ORIGIN OF SPECIES\nnot only the life of the individual, but success in leav-\ning progeny. Two canine animals, in a time of dearth, may\nbe truly said to struggle with each other.";
  const slice = { page: 1, text: lines.replaceAll("\n", " "), lines };
  expect(readingLine(slice, lines.indexOf("ing progeny"))).toBe("Two canine animals, in a time of dearth, may be truly said to struggle with each other.");
  expect(readingLine(slice, 0)).toBe("not only the life of the individual, but success in leaving progeny.");
});

it("does not run a chapter's heading into its text", () => {
  const text = "LoomingsCall me Ishmael. Some years ago I went to sea.";
  expect(readingLine({ spineIndex: 1, text, blocks: [0, 8] }, 0)).toBe("Some years ago I went to sea.");
  expect(readingLine({ spineIndex: 1, text: "ListA line with four words.", blocks: [0, 4] }, 0)).toBe("A line with four words.");
});
