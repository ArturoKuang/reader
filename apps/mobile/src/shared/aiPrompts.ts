import type { AIProviderId } from "./settings";

export interface BookContextSlice {
  label: string;
  text: string;
  page?: number;
}

export interface AskTurn {
  id: string;
  question: string;
  answer: string;
  provider: AIProviderId;
  model: string;
  contextNote?: string;
  focusQuote?: string;
  locationLabel?: string;
  createdAt: string;
  savedNoteId?: string;
}

export interface AskQuickAction {
  id: string;
  label: string;
  prompt: (hasFocus: boolean) => string;
}

export const ASK_QUICK_ACTIONS: readonly AskQuickAction[] = [
  {
    id: "explain",
    label: "Explain",
    prompt: (hasFocus) =>
      hasFocus
        ? "Explain this passage clearly and connect it to the surrounding argument."
        : "Explain the main ideas in the current section clearly.",
  },
  {
    id: "summarize",
    label: "Summarize",
    prompt: (hasFocus) =>
      hasFocus
        ? "Summarize this passage in 3 concise bullet points."
        : "Summarize the current section in 3 concise bullet points.",
  },
  {
    id: "arguments",
    label: "Key claims",
    prompt: (hasFocus) =>
      hasFocus
        ? "What are the core claims and underlying assumptions in this passage?"
        : "What are the core claims and evidence presented in this section?",
  },
  {
    id: "quiz",
    label: "Quiz me",
    prompt: (hasFocus) =>
      hasFocus
        ? "Ask me two short conceptual questions to test my understanding of this passage."
        : "Ask me two short conceptual questions to test my understanding of this section.",
  },
];

const MAX_CONTEXT_CHARS = 24_000;

function tokenize(text: string): Set<string> {
  const words = text.toLowerCase().match(/[\p{L}\p{N}]{3,}/gu) ?? [];
  return new Set(words);
}

/**
 * Assemble book context for API providers (matching desktop Prompt.swift):
 * includes full book when short, or current section + highest keyword-overlap passages
 * when longer than the budget, returning a transparent label.
 */
export function buildGroundedContext(input: {
  bookTitle: string;
  slices: readonly BookContextSlice[];
  currentPage?: number;
  currentSection?: string;
  question: string;
  focusQuote?: string;
}): { contextText: string; contextNote: string } {
  const totalChars = input.slices.reduce((acc, s) => acc + s.text.length, 0);
  if (totalChars <= MAX_CONTEXT_CHARS) {
    const contextText = input.slices
      .map((slice) => `[${slice.label}]\n${slice.text}`)
      .join("\n\n");
    return {
      contextText,
      contextNote: `Full book (${input.slices.length} section${input.slices.length === 1 ? "" : "s"})`,
    };
  }

  const queryTokens = tokenize(`${input.question} ${input.focusQuote ?? ""}`);
  const scored = input.slices.map((slice, index) => {
    const isCurrent =
      (typeof input.currentPage === "number" && slice.page === input.currentPage) ||
      (!!input.currentSection && slice.label.toLowerCase() === input.currentSection.toLowerCase());
    let overlap = 0;
    if (queryTokens.size > 0) {
      const sliceLower = slice.text.toLowerCase();
      for (const token of queryTokens) {
        if (sliceLower.includes(token)) overlap += 1;
      }
    }
    return { slice, index, score: (isCurrent ? 10_000 : 0) + overlap };
  });

  scored.sort((a, b) => b.score - a.score || a.index - b.index);
  const chosen: typeof scored = [];
  let used = 0;
  for (const item of scored) {
    const blockLen = item.slice.text.length + item.slice.label.length + 6;
    if (used + blockLen > MAX_CONTEXT_CHARS && chosen.length > 0) continue;
    chosen.push(item);
    used += blockLen;
  }
  chosen.sort((a, b) => a.index - b.index);
  const contextText = chosen
    .map((item) => `[${item.slice.label}]\n${item.slice.text}`)
    .join("\n\n");
  return {
    contextText,
    contextNote: `Current section + ${Math.max(0, chosen.length - 1)} matching passage${chosen.length - 1 === 1 ? "" : "s"}`,
  };
}

export function buildAskMessages(input: {
  bookTitle: string;
  contextText: string;
  question: string;
  focusQuote?: string;
  locationLabel?: string;
  history: readonly AskTurn[];
}): { system: string; messages: { role: "user" | "assistant"; content: string }[] } {
  const system =
    `You are a scholarly reading companion helping the reader study “${input.bookTitle}”. ` +
    `Answer clearly, concisely, and directly grounded in the provided book excerpts. ` +
    `Cite page numbers or section headings when available. Do not invent quotes.\n\n` +
    `BOOK EXCERPTS:\n${input.contextText}`;

  const messages: { role: "user" | "assistant"; content: string }[] = [];
  for (const turn of input.history.slice(-6)) {
    messages.push({ role: "user", content: turn.question });
    messages.push({ role: "assistant", content: turn.answer });
  }

  const focusBlock = input.focusQuote
    ? `Selected passage${input.locationLabel ? ` (${input.locationLabel})` : ""}:\n“${input.focusQuote}”\n\n`
    : input.locationLabel
      ? `Current location: ${input.locationLabel}\n\n`
      : "";

  messages.push({
    role: "user",
    content: `${focusBlock}${input.question.trim()}`,
  });

  return { system, messages };
}

export function buildLookupContextPrompt(input: {
  word: string;
  sentence: string;
  bookTitle: string;
  locationLabel?: string;
}): { system: string; prompt: string } {
  return {
    system:
      "You are a concise literary dictionary assistant. Explain how a word is used in the given sentence in 1–2 plain, crisp sentences. No markdown headings or preamble.",
    prompt: `Book: “${input.bookTitle}”${input.locationLabel ? ` (${input.locationLabel})` : ""}\nWord: ${input.word}\nSentence: “${input.sentence}”\n\nExplain what “${input.word}” means in this exact context.`,
  };
}

export function parseOpenAIResponse(body: unknown): string {
  if (!body || typeof body !== "object") throw new Error("Empty response from OpenAI.");
  const record = body as {
    choices?: { message?: { content?: string | null } }[];
    error?: { message?: string };
  };
  if (record.error?.message) throw new Error(record.error.message);
  const content = record.choices?.[0]?.message?.content;
  if (typeof content !== "string" || !content.trim()) {
    throw new Error("OpenAI returned an empty answer.");
  }
  return content.trim();
}

export function parseAnthropicResponse(body: unknown): string {
  if (!body || typeof body !== "object") throw new Error("Empty response from Anthropic.");
  const record = body as {
    content?: { type?: string; text?: string }[];
    error?: { message?: string };
  };
  if (record.error?.message) throw new Error(record.error.message);
  const text = (record.content ?? [])
    .filter((block) => block.type === "text" && typeof block.text === "string")
    .map((block) => block.text!)
    .join("\n")
    .trim();
  if (!text) throw new Error("Anthropic returned an empty answer.");
  return text;
}
