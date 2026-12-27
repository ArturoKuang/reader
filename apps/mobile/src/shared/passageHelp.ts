/** What help says about a passage. Mirrors `PassageHelp.swift`; keep the wording the same. */
import { sentenceRanges } from "./passageText";

/**
 * How much was selected decides what help says. There is no mode to choose.
 * A word gets its meaning, a sentence its hard parts in plain wording, a longer passage the
 * steps of its argument.
 */
export type HelpSize = "word" | "sentence" | "argument";

export function helpSize(text: string): HelpSize {
  const trimmed = text.trim();
  const sentences = sentenceRanges(trimmed).length;
  if (sentences > 2) return "argument";
  const words = trimmed.split(/\s+/).filter((word) => /[\p{L}\p{N}]/u.test(word));
  const length = Array.from(trimmed).length;
  if (/[\u3040-\u30FF\u4E00-\u9FFF]/.test(trimmed)) return length <= 6 ? "word" : "sentence";
  const finished = /[.!?…]$/.test(trimmed);
  if (sentences < 2 && words.length <= 4 && length <= 60 && (words.length <= 2 || !finished)) return "word";
  return "sentence";
}

/** One part of an explanation, tied to the book's own words. */
export interface HelpPiece {
  /** Copied from the passage. Empty when the reply did not quote it. */
  quote: string;
  plain: string;
}

/** An answer to a follow-up question. */
export interface HelpAnswer {
  text: string;
  /** The line in the book the answer rests on, when it named one. */
  source?: string;
  /** The answer uses knowledge the book does not contain. */
  beyond: boolean;
}

const beyondMark = "Beyond this book";
const manner =
  "Use plain, everyday words and short sentences. Keep names and pronouns clear from the surrounding text. " +
  "Do not praise, quiz or address the reader. Do not add an introduction, a heading, a list marker, a page citation or a closing remark.";

export function helpQuestion(size: HelpSize): string {
  if (size === "word") return "What does this mean in this passage?";
  if (size === "sentence") {
    return `Help the reader read the selected passage for themselves. Pick its 1 to 4 hardest parts, in the order they appear. For each part write two lines and then a blank line:
> the exact words from the selection, copied character for character, at most 12 words
what those words say here, in one sentence of at most 25 words

Quote only the selection. ${manner}`;
  }
  return `Show how the selected passage makes its argument, in 2 to 6 steps and in the order they appear. For each step write two lines and then a blank line:
> the first 4 to 10 words of the sentence where the step starts, copied character for character
what the step claims or does, in one sentence of at most 20 words

Quote only the selection. ${manner}`;
}

/** The phone's dictionary gives the general meaning, so the tutor only says what the word means here. */
export function wordQuestion(term: string): string {
  return `What does “${term}” mean in this sentence? Say what it means here and what it refers to, in one or two short sentences. Do not give its dictionary definition. ${manner}`;
}

export const anotherWay =
  "Explain the selected passage another way, with one concrete everyday example. Use at most 3 sentences and do not repeat your earlier wording. " + manner;

export function followUp(question: string): string {
  return `${question}

Answer about the selected passage in at most 4 short sentences. If one line of the book supports the answer, end with a new line that starts with "> " and copies up to 20 words of it exactly. If the answer relies on something the book does not say, make "${beyondMark}:" the first line. ${manner}`;
}

/** How long a typed question can be and still fit in one request with its instructions. */
export const FOLLOW_UP_LIMIT = 1200 - followUp("").length;

/** The text around a passage: enough to explain it, without sending the whole book. */
export function surroundings(before: string, quote: string, after: string, limit = 4000): string {
  const room = Math.max(0, limit - quote.length);
  const lead = Math.min(before.length, Math.max(room >> 1, room - after.length));
  const start = before.length - lead;
  const end = Math.min(after.length, room - lead);
  // Begin and end on whole words.
  const head = start ? before.slice(start).replace(/^\S*\s+/, "") : before;
  const tail = end < after.length ? after.slice(0, end).replace(/\s+\S*$/, "") : after;
  return (head + quote + tail).trim();
}

/** The reply is prose. Emphasis marks and list numbers would only be noise in a card. */
function plainText(value: string): string {
  return value.replace(/\*\*|__/g, "").replace(/^(?:[-*•]|\d{1,2}[.)])\s+/, "").replace(/\s*\(p{1,2}\. ?[\d–-]+\)/g, "").trim();
}

function unquoted(value: string): string {
  return value.replace(/^["“”*_\s]+|["“”*_\s]+$/g, "");
}

function linesOf(reply: string): string[] {
  return reply.replace(/\r\n/g, "\n").split("\n").map((line) => line.trim());
}

/** Reads the quote-and-explanation pairs of a reply. */
export function helpPieces(reply: string): HelpPiece[] {
  const pieces: { quote: string[]; plain: string[] }[] = [];
  for (const line of linesOf(reply)) {
    if (!line || line.startsWith("```")) continue;
    const last = pieces[pieces.length - 1];
    if (line.startsWith(">")) {
      const quote = line.replace(/^[> ]+/, "");
      if (last && !last.plain.length) last.quote.push(quote);
      else pieces.push({ quote: [quote], plain: [] });
    } else if (last) {
      last.plain.push(line);
    } else {
      // Text before the first quote is either a stray introduction or a reply that ignored the format.
      pieces.push({ quote: [], plain: [line] });
    }
  }
  if (pieces.length > 1 && !pieces[0]!.quote.length) pieces.shift();
  return pieces
    .map(({ quote, plain }) => ({ quote: unquoted(quote.join(" ")), plain: plainText(plain.join(" ")) }))
    .filter((piece) => piece.plain);
}

export function helpAnswer(reply: string): HelpAnswer {
  let beyond = false;
  const body: string[] = [];
  const source: string[] = [];
  for (let line of linesOf(reply)) {
    if (line.startsWith(">")) {
      source.push(line.replace(/^[> ]+/, ""));
      continue;
    }
    if (body.every((entry) => !entry)) {
      const bare = line.replace(/^[*_]+/, "");
      if (bare.toLowerCase().startsWith(beyondMark.toLowerCase())) {
        beyond = true;
        line = bare.slice(beyondMark.length).replace(/^[:*_. ]+/, "");
      }
    }
    body.push(line);
  }
  const text = body.join("\n").split(/\n{2,}/).map((part) => plainText(part.replace(/\n/g, " "))).filter(Boolean).join("\n\n");
  const quote = unquoted(source.join(" "));
  return { text, beyond, ...(quote ? { source: quote } : {}) };
}

/**
 * A note can open with the question it answers. The question is the bold first line, so the
 * file stays readable anywhere Markdown is and needs no new field. Mirrors `NoteQuestion`.
 */
export function joinQuestion(question: string, body: string): string {
  const asked = question.split(/\s+/).filter(Boolean).join(" ").replace(/\*\*/g, "");
  const said = body.trim();
  if (!asked) return said;
  return said ? `**${asked}**\n\n${said}` : `**${asked}**`;
}

export function splitQuestion(body: string): { question?: string; body: string } {
  const lines = body.replace(/\r\n/g, "\n").split("\n");
  const first = (lines[0] ?? "").trim();
  if (!first.startsWith("**") || !first.endsWith("**") || first.length <= 4 || lines.length <= 2 || lines[1]!.trim()) return { body };
  const question = first.slice(2, -2);
  // Reader's own bold headings are not questions, and neither is a line with two bold parts.
  if (question.includes("**") || question === "Recall Checkpoint") return { body };
  return { question, body: lines.slice(2).join("\n").replace(/^\n+|\n+$/g, "") };
}
