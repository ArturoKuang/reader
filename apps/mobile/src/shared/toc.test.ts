import assert from "node:assert/strict";
import test from "node:test";
import { headingAt } from "./toc";

const item = (id: string, more: object = {}) => ({ id, label: id, level: 1, ...more });

test("a numbered page is under the last heading before it", () => {
  const toc = [item("one", { page: 1 }), item("two", { page: 5 }), item("lost"), item("three", { page: 9 })];
  assert.equal(headingAt(toc, { page: 8 })?.id, "two");
  assert.equal(headingAt(toc, { page: 9 })?.id, "three");
  assert.equal(headingAt(toc.slice(1), { page: 2 }), undefined);
});

test("an article is found by its anchor, and a chapter by its name", () => {
  const toc = [item("Intro", { anchorId: "intro" }), item("Same", { anchorId: "same" }), item("Same again", { label: "Same", anchorId: "same-2" })];
  assert.equal(headingAt(toc, { anchor: "mdloc(s=2,a=same-2)", section: "Same" })?.id, "Same again");
  assert.equal(headingAt(toc, { anchor: "mdloc(s=9,a=gone)", section: "Intro" })?.id, "Intro");
  assert.equal(headingAt(toc, { section: "Elsewhere" }), undefined);
  assert.equal(headingAt(toc, {}), undefined);
});
