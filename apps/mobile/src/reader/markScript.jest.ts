import { describe, expect, it } from "@jest/globals";
import { MARK_SCRIPT } from "./markScript";

interface Box { left: number; right: number; top: number; bottom: number; width: number; height: number }
const box = (left: number, top: number, right: number, bottom: number): Box => ({ left, right, top, bottom, width: right - left, height: bottom - top });
const lineBoxes = new Function(`${MARK_SCRIPT}; return lineBoxes;`)() as (rects: Box[]) => Box[];

const markRects = new Function(`${MARK_SCRIPT}; return markRects;`)() as (highlight: { look?: string }, rects: Box[]) => Box[];

const markAt = new Function(`${MARK_SCRIPT}; return markAt;`)() as (marks: { id: string; box: Box; margin?: boolean }[], x: number, y: number) => string | null;

describe("the boxes of a mark", () => {
  it("puts a dot or an echo in the margin beside the first line, never off the page", () => {
    const lines = [box(60, 10, 90, 30), box(40, 32, 90, 52)];
    expect(markRects({ look: "note" }, lines)).toHaveLength(2);
    expect(markRects({ look: "dot" }, lines)).toEqual([box(27, 16.5, 34, 23.5)]);
    expect(markRects({ look: "echo" }, lines)).toEqual([box(24, 15, 34, 25)]);
    expect(markRects({ look: "echo" }, [box(8, 10, 90, 30)])[0]!.left).toBe(2);
    expect(markRects({ look: "echo" }, [])).toEqual([]);
  });

  it("takes a tap just beside small print, and the nearest of two", () => {
    const marks = [{ id: "a", box: box(10, 10, 60, 20) }, { id: "b", box: box(10, 28, 60, 38) }, { id: "echo", box: box(80, 10, 90, 20), margin: true }];
    expect([markAt(marks, 30, 4), markAt(marks, 30, 25), markAt(marks, 30, 48), markAt(marks, 102, 15)]).toEqual(["a", "b", null, "echo"]);
  });

  it("counts an element and the words in it once", () => {
    expect(lineBoxes([box(10, 10, 90, 20), box(10, 22, 80, 32), box(10, 24, 80, 34), box(10, 36, 70, 46)]))
      .toEqual([box(10, 10, 90, 20), box(10, 22, 80, 34), box(10, 36, 70, 46)]);
  });

  it("joins the pieces of one line but not two columns", () => {
    expect(lineBoxes([box(10, 10, 40, 20), box(43, 10, 90, 20), box(200, 10, 260, 20), box(5, 5, 5, 20)]))
      .toEqual([box(10, 10, 90, 20), box(200, 10, 260, 20)]);
  });
});
