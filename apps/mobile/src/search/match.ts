/**
 * How search compares text. Pure, so the Mac can run the same fixtures
 * (docs/sync-design/spec/fixtures/search/match-cases.json).
 *
 * Rules:
 * 1. Fold text and query the same way, one character (code point) at a time:
 *    lowercase, Unicode NFKD, drop combining marks (\p{M}), and "ß" becomes "ss".
 *    Every run of whitespace becomes one space; leading and trailing space is dropped.
 * 2. The folded query splits on spaces into terms. No terms means no results.
 * 3. Something matches when every term is in at least one of its texts.
 */

export interface Folded {
  text: string;
  /** For each folded UTF-16 unit, where its source character starts and ends in the original. */
  starts: number[];
  ends: number[];
}

const SPACE = /\s/u;
const MARKS = /\p{M}/gu;

function foldChar(char: string): string {
  return char.toLowerCase().normalize("NFKD").replace(MARKS, "").replace(/ß/g, "ss");
}

export function fold(text: string): Folded {
  let out = "";
  const starts: number[] = [];
  const ends: number[] = [];
  let index = 0;
  let lastUnits = 0;
  for (const char of text) {
    const end = index + char.length;
    if (SPACE.test(char)) {
      if (out.length > 0 && !out.endsWith(" ")) {
        out += " ";
        starts.push(index);
        ends.push(end);
      }
      lastUnits = 0;
    } else {
      const folded = foldChar(char);
      if (folded.length === 0) {
        // A lone combining mark belongs to the character before it, so a match keeps its accent.
        for (let unit = ends.length - lastUnits; unit < ends.length; unit += 1) ends[unit] = end;
      } else {
        for (let unit = 0; unit < folded.length; unit += 1) {
          starts.push(index);
          ends.push(end);
        }
        out += folded;
        lastUnits = folded.length;
      }
    }
    index = end;
  }
  if (out.endsWith(" ")) {
    out = out.slice(0, -1);
    starts.pop();
    ends.pop();
  }
  return { text: out, starts, ends };
}

export function queryTerms(query: string): string[] {
  const folded = fold(query).text;
  return folded ? folded.split(" ") : [];
}

/** The same folding for a long text, without the way back to the original. */
export function foldedText(text: string): string {
  let folded = text.toLowerCase();
  if (/[^\x00-\x7f]/.test(folded)) folded = folded.normalize("NFKD").replace(MARKS, "").replace(/ß/g, "ss");
  return folded.replace(/\s+/g, " ").trim();
}

/** `terms` come from `queryTerms`, `texts` are folded. */
export function hasTerms(terms: readonly string[], ...texts: readonly string[]): boolean {
  return terms.length > 0 && terms.every((term) => texts.some((text) => text.includes(term)));
}
