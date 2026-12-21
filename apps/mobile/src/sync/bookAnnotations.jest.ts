import { expect, test } from "@jest/globals";
import { emptyShelf } from "../shared/shelf";
import { passageLocator } from "../shared/navigation";
import { resolveBookAnnotations } from "./bookAnnotations";
import type { LocalRecord } from "./storage";

test.each<["markdown" | "epub", string]>([
  ["markdown", "mdloc(s=1,a=gravity,o=10,e=15)"],
  ["epub", "epubcfi(/6/4!/4,/1:10,/1:15)"],
])("retains %s word source links after combining phone and sync data", (format, cfi) => {
  const wordId = "w_curve";
  const occurrence = {
    date: "2026-12-20", quote: "curve", prefix: "see it ", suffix: " away.",
    sentence: "See it curve away.", extras: {}, cfi,
  };
  const remote: LocalRecord = {
    bookId: "sample", kind: "lookup", id: "l_curve", serverVersion: 2, deleted: false,
    dirty: false, generation: 1, heldGeneration: null, payload: { wordId, ...occurrence },
  };
  const shelf = { ...emptyShelf(), words: [{
    id: wordId, word: "curve", definition: "A bend", learned: false, extras: {},
    lookups: [{ id: remote.id, ...occurrence }],
  }] };
  const { words } = resolveBookAnnotations(shelf, [remote]);
  expect(words[0].lookups).toHaveLength(1);
  const source = words[0].lookups[0];
  expect(passageLocator(format, source.page, source.cfi)).toEqual(
    format === "epub" ? { format, cfi } : { format, anchor: cfi },
  );
});
