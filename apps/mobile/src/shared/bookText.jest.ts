import { expect, it } from "@jest/globals";
import { findLine, leadOf, readingLine } from "./bookText";

// The same cases as `HomeTests.swift`.
it("remembers the first whole sentence in view", () => {
  const text = "The struggle\nI use this term in a large sense. Two canine animals may struggle. But a plant is said to struggle too.";
  const line = (offset: number, of = text) => readingLine({ markdownSection: 0, text: of }, offset)?.text;
  expect(line(0)).toBe("I use this term in a large sense.");
  expect(line(text.indexOf("canine"))).toBe("Two canine animals may struggle.");
  expect(line(text.indexOf("struggle. But"))).toBe("But a plant is said to struggle too.");
  expect(line(0, "Contents of the book")).toBe("Contents of the book");
  expect(line(0, "")).toBeUndefined();
});

it("reads the line of a printed page across its breaks", () => {
  const lines = "ORIGIN OF SPECIES\nnot only the life of the individual, but success in leav-\ning progeny. Two canine animals, in a time of dearth, may\nbe truly said to struggle with each other.";
  const slice = { page: 1, text: lines.replaceAll("\n", " "), lines };
  expect(readingLine(slice, lines.indexOf("ing progeny"))?.text).toBe("Two canine animals, in a time of dearth, may be truly said to struggle with each other.");
  expect(readingLine(slice, 0)?.text).toBe("not only the life of the individual, but success in leaving progeny.");
});

it("does not run a chapter's heading into its text", () => {
  const text = "LoomingsCall me Ishmael. Some years ago I went to sea.";
  expect(readingLine({ spineIndex: 1, text, blocks: [0, 8] }, 0)?.text).toBe("Some years ago I went to sea.");
  expect(readingLine({ spineIndex: 1, text: "ListA line with four words.", blocks: [0, 4] }, 0)?.text).toBe("A line with four words.");
});

test("finds a line another device remembers, whatever breaks its text", () => {
  const page = "Two canine ani-\nmals, in a time of\ndearth, may \ufb01nd food.  The rest go on.";
  const found = findLine(page, "Two canine animals, in a time of dearth, may find food.");
  expect(page.slice(found!.start, found!.end)).toBe("Two canine ani-\nmals, in a time of\ndearth, may \ufb01nd food.");
  expect(findLine(page, "The rest go on.")).toEqual({ start: page.indexOf("The rest"), end: page.length });
  expect(findLine(page, "Another book.")).toBeNull();
  expect(findLine("othing is easier than to say so. N", "Nothing is easier than to say so.")).toEqual({ start: 7, end: 32 });
  expect(findLine(page, " - ")).toBeNull();
});

test("tells a line from the same line elsewhere in the chapter", () => {
  const text = 'He waited. "I do not know," he said. The rain went on. "I do not know," he said. Then he left.';
  const slice = { spineIndex: 1, text };
  const second = readingLine(slice, text.indexOf("The rain") + 20)!;
  const before = leadOf(slice, second)!;
  expect(before).toBe(text.slice(second.start - 40, second.start));
  expect(findLine(text, second.text, before)).toEqual({ start: second.start, end: second.end });
  expect(findLine(text, second.text, "Not in this copy.")!.start).toBeLessThan(second.start);
  expect(leadOf(slice, readingLine(slice, text.indexOf("Then"))!)).toBeUndefined();
});
