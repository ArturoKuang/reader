import { describe, expect, it } from "@jest/globals";
import { MARK_SCRIPT } from "./markScript";

interface Box { left: number; right: number; top: number; bottom: number; width: number; height: number }
const box = (left: number, top: number, right: number, bottom: number): Box => ({ left, right, top, bottom, width: right - left, height: bottom - top });
const lineBoxes = new Function(`${MARK_SCRIPT}; return lineBoxes;`)() as (rects: Box[]) => Box[];

describe("the boxes of a mark", () => {
  it("counts an element and the words in it once", () => {
    expect(lineBoxes([box(10, 10, 90, 20), box(10, 22, 80, 32), box(10, 24, 80, 34), box(10, 36, 70, 46)]))
      .toEqual([box(10, 10, 90, 20), box(10, 22, 80, 34), box(10, 36, 70, 46)]);
  });

  it("joins the pieces of one line but not two columns", () => {
    expect(lineBoxes([box(10, 10, 40, 20), box(43, 10, 90, 20), box(200, 10, 260, 20), box(5, 5, 5, 20)]))
      .toEqual([box(10, 10, 90, 20), box(200, 10, 260, 20)]);
  });
});
