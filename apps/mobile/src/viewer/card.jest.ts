/** @jest-environment jsdom */
import { expect, it, jest } from "@jest/globals";
import { stubLayout } from "../reader/domStubs";
import { fill, type Hands } from "./card";

const hands: Hands = { act() {}, draft() {}, show: () => false, menu() {} };

it("keeps the note and its source readable independently", () => {
  const root = document.createElement("div");
  const text = "Élan and café — the second time";
  const reason = "“בוקר שקט ליד” · At the river";
  fill(root, [{ kind: "mine", id: "morning", text, reason }], hands);
  expect(root.querySelector("span")!.hasAttribute("data-script")).toBe(false);
  expect(root.querySelector("small")!.hasAttribute("data-script")).toBe(true);
  expect(root.querySelector("small")!.textContent).toBe(reason);
  fill(root, [{ kind: "mine", id: "morning", text: "جبل قريب", reason: "You wrote this here" }], hands);
  expect(root.querySelector("span")!.hasAttribute("data-script")).toBe(true);
  expect(root.querySelector("small")!.hasAttribute("data-script")).toBe(false);
});

it("checks initial and edited drafts without replacing fields or changing what is saved", () => {
  stubLayout();
  const root = document.createElement("div");
  const draft = jest.fn<Hands["draft"]>();
  fill(root, [{ kind: "write", question: "Почему?", words: "Morning" }], { ...hands, draft });
  expect(root.querySelector("input")!.hasAttribute("data-script")).toBe(true);
  const words = root.querySelector("textarea")!;
  expect(words.hasAttribute("data-script")).toBe(false);
  for (const [value, fallback] of [["Morning 朝", true], ["שקט", true], ["cafe\u0301", false]] as const) {
    words.value = value;
    words.dispatchEvent(new Event("input"));
    expect(root.querySelector("textarea")).toBe(words);
    expect(words.hasAttribute("data-script")).toBe(fallback);
    expect(draft).toHaveBeenLastCalledWith("Почему?", value);
  }
});

it("lets a follow-up question change writing systems", () => {
  const root = document.createElement("div");
  fill(root, [{ kind: "ask" }], hands);
  const input = root.querySelector("input")!;
  input.value = "क्या";
  input.dispatchEvent(new Event("input"));
  expect(input.hasAttribute("data-script")).toBe(true);
  input.value = "";
  input.dispatchEvent(new Event("input"));
  expect(input.hasAttribute("data-script")).toBe(false);
});
