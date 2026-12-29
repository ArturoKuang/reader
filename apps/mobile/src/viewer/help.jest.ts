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
