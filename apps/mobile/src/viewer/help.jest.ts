/** @jest-environment jsdom */
import { expect, it, jest } from "@jest/globals";
import { stubLayout } from "../reader/domStubs";
import { Flow } from "./flow";
import { Help } from "./help";

it("keeps an EPUB definition the width of the original column until the window changes", () => {
  stubLayout();
  Object.assign(window, { innerWidth: 950, innerHeight: 428 });
  document.body.innerHTML = "<p>It is a damp, drizzly November in my soul.</p>";
  const flow = new Flow(document.body);
  const passage = { flow, start: 8, end: 30 };
  const line = { left: 30, right: 326, top: 120, bottom: 148 };
  // Opening space under the word moves the paragraph's tail to the
  // next column, where it may be measured on the same line.
  let open = false;
  jest.spyOn(flow, "lines").mockImplementation((_start, end) => [
    open && end > passage.end ? { ...line, right: 810 } : line,
  ]);
  const help = new Help({
    parent: document.body,
    scroller: document.documentElement,
    paged: true,
    flowAt: () => flow,
    find: () => passage,
    search: () => null,
    place: () => ({}),
    open: () => ({ top: () => line.bottom, set: (height) => { open = height > 0; }, remove() {} }),
    covered: () => ({ top: 0, bottom: 0 }),
    moved() {},
    tap() {},
    emit() {},
  });
  help.show({
    id: "word", size: "word", voice: "tutor", offer: false,
    blocks: [{ kind: "gloss", word: "drizzly", meaning: "Raining lightly." }],
  }, "saved-word");
  const card = document.querySelector("reader-help")!.shadowRoot!.querySelector<HTMLElement>(".card")!;
  expect(open).toBe(true);
  expect(card.style.width).toBe("332px");
  help.refresh();
  expect(card.style.width).toBe("332px");
  Object.assign(window, { innerWidth: 320 });
  help.refresh();
  expect(card.style.width).toBe("304px");
  help.close();
});

it.each([
  { quote: "clear water", first: 30, last: 139, from: 30, to: 150, mirror: [false, false] },
  { quote: "שקט ליד", first: 139, last: 30, from: 150, to: 30, mirror: [true, true] },
  { quote: "أوراق الشجرِ", first: 139, last: 30, from: 150, to: 30, mirror: [true, true] },
  { quote: "near the נחל", first: 30, last: 97, from: 30, to: 97, mirror: [false, true] },
  { quote: "מספר 12", first: 139, last: 41, from: 150, to: 52, mirror: [true, false] },
])("draws each selection handle at its own end of “$quote”", ({ quote, first, last, from, to, mirror }) => {
  stubLayout();
  document.body.innerHTML = "<p></p>";
  document.querySelector("p")!.textContent = quote;
  const flow = new Flow(document.body);
  const line = { left: 30, right: 150, top: 120, bottom: 148 };
  // Each letter occupies 11 points. In a mixed line the last letter can
  // be inside the highlighted area, on either side of the second handle.
  jest.spyOn(flow, "lines").mockImplementation((start, end) => {
    if (start === 0 && end === quote.length) return [line];
    if (/^\p{M}+$/u.test(quote.slice(start, end))) return [];
    const left = start === 0 ? first : last;
    return [{ ...line, left, right: left + 11 }];
  });
  const help = new Help({
    parent: document.body, scroller: document.documentElement, flowAt: () => flow,
    find: () => null, search: () => null, place: () => ({}), open: () => null,
    covered: () => ({ top: 0, bottom: 0 }), moved() {}, tap() {}, emit() {},
  });
  const host = document.querySelector("reader-help")!;
  host.setAttribute("data-android", "");
  help.select({ flow, start: 0, end: quote.length });
  const handles = Array.from(host.shadowRoot!.querySelectorAll<HTMLElement>(".hnd"));
  expect(handles.map((h) => parseFloat(h.style.left) + 1)).toEqual([from, to]);
  expect(handles.map((h) => h.classList.contains("rtl"))).toEqual(mirror);
  help.close();
});
