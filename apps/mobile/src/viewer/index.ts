/** Bundled into each book viewer by `scripts/build-viewer.mjs` as the global `ReaderHelp`. */
import { lettersOf, looseQuoteRange, type Letters } from "../shared/passageText";

export { Flow } from "./flow";
export { openProse, Paper } from "./gaps";
export { Help, LANE, WIDE } from "./help";
export { MovingMarks } from "./marks";

const folded = new Map<string, Letters>();

/**
 * Where a saved quote is when the page breaks its lines or shapes its quotation marks another
 * way, such as a passage marked on the Mac. The words around it settle which copy is meant.
 */
export function looseSpan(text: string, quote: string, prefix = "", suffix = ""): { start: number; end: number; needle: string } | null {
  let letters = folded.get(text);
  if (!letters) {
    if (folded.size > 60) folded.clear();
    letters = lettersOf(text);
    folded.set(text, letters);
  }
  const before = lettersOf(prefix).units;
  const after = lettersOf(suffix).units;
  let best = null;
  let most = -1;
  for (let from = 0; ; ) {
    const range = looseQuoteRange(quote, letters, from);
    if (!range) break;
    const first = letters.starts.findIndex((start) => start >= range.start);
    const last = letters.ends.findIndex((end) => end >= range.end);
    const agree = shared([...letters.units.slice(Math.max(0, first - before.length), first)].reverse(), [...before].reverse()) +
      shared([...letters.units.slice(last + 1, last + 1 + after.length)], [...after]);
    if (agree > most) {
      most = agree;
      best = range;
    }
    from = range.start + 1;
  }
  if (!best) return null;
  // Matching goes by letters. The quote's last full stop belongs to it too.
  let { end } = best;
  for (const mark of /[^\p{L}\p{N}\s]*$/u.exec(quote.trim())![0]) {
    if (!text.startsWith(mark, end)) break;
    end += mark.length;
  }
  return { start: best.start, end, needle: text.slice(best.start, end) };
}

function shared(a: string[], b: string[]): number {
  let count = 0;
  while (count < a.length && count < b.length && a[count] === b[count]) count += 1;
  return count;
}
