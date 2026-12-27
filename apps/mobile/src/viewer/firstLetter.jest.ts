/** @jest-environment jsdom */
import { beforeEach, expect, it } from "@jest/globals";
import { mendFirstLetters } from "./firstLetter";

/** Every character is 10 wide on one line, measured the way iOS does: one letter late. */
function lateEngine(late: boolean) {
  const styled = (node: Node) => late && !!(node.parentElement?.closest(".cap, #reader-letter-probe"));
  const box = (range: Range) => {
    const node = range.startContainer as Text;
    const shift = styled(node) ? (/^\W*\w/.exec(node.data)?.[0].length ?? 0) : 0;
    const at = (offset: number) => Math.min(node.data.length, offset + shift) * 10;
    return { left: at(range.startOffset), width: at(range.endOffset) - at(range.startOffset) } as DOMRect;
  };
  Range.prototype.getBoundingClientRect = function () { return box(this); };
  Range.prototype.getClientRects = function () { return [box(this)] as unknown as DOMRectList; };
  Document.prototype.caretRangeFromPoint = function (x) {
    const node = document.querySelector("p")!.firstChild as Text;
    const range = document.createRange();
    range.setStart(node, Math.max(0, Math.floor(x / 10) - (styled(node) ? /^\W*\w/.exec(node.data)![0].length : 0)));
    range.collapse(true);
    return range;
  };
  const computed = window.getComputedStyle.bind(window);
  window.getComputedStyle = ((element: Element, pseudo?: string) => {
    const style = computed(element);
    return pseudo && element.classList.contains("cap") ? { ...style, float: "left" } : style;
  }) as typeof window.getComputedStyle;
}

const boxOf = (start: number, end: number) => {
  const range = document.createRange();
  range.setStart(document.querySelector("p")!.firstChild!, start);
  range.setEnd(document.querySelector("p")!.firstChild!, end);
  return [range.getBoundingClientRect(), range.getClientRects()[0]!].map(({ left, width }) => [left, width]);
};
const untouched = { ...Object.fromEntries((["getBoundingClientRect", "getClientRects"] as const).map((name) => [name, Range.prototype[name]])) };

beforeEach(() => { Object.assign(Range.prototype, untouched); });

it.each([["“Imagine a stone", 5, 8], ["Imagine a stone", 3, 6]])("puts boxes and touches right after a styled opening: %s", (text, start, end) => {
  document.body.innerHTML = `<p class="cap">${text}</p>`;
  lateEngine(true);
  const right = [start * 10, (end - start) * 10];
  expect(boxOf(start, end)[0]).not.toEqual(right);
  mendFirstLetters(document);
  expect(boxOf(start, end)).toEqual([right, right]);
  expect(document.caretRangeFromPoint(start * 10 + 4, 5)!.startOffset).toBe(start);
  expect(document.getElementById("reader-letter-probe")).toBeNull();
});

it("leaves ordinary paragraphs, and engines that measure well, alone", () => {
  document.body.innerHTML = "<p>Imagine a stone</p>";
  lateEngine(true);
  mendFirstLetters(document);
  expect(boxOf(3, 6)[0]).toEqual([30, 30]);
  document.body.innerHTML = '<p class="cap">Imagine a stone</p>';
  lateEngine(false);
  const { getClientRects } = Range.prototype;
  mendFirstLetters(document);
  expect(Range.prototype.getClientRects).toBe(getClientRects);
});
