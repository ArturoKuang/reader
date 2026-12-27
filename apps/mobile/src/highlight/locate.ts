/**
 * Reanchor.locate (`Reanchor.swift`). The anchor of record is quote +
 * prefix + suffix. A hit refreshes prefix and suffix to at most 80
 * characters of surrounding text. An EPUB slice also builds a CFI hint.
 */

import type { TextSlice } from "../shared/passageText";
import { graphemeClusters, takeFirstGraphemes, takeLastGraphemes } from "./graphemes";

export const ANCHOR_CONTEXT = 80;

export type { TextSlice };

export interface AnchorHit {
  page?: number;
  spineIndex?: number;
  markdownSection?: number;
  anchorID?: string;
  section?: string;
  prefix: string;
  suffix: string;
  cfi?: string;
  confidence: "exactContext" | "quoteOnly";
  /** UTF-16 index of the quote in the matched slice. For painting. */
  start: number;
  end: number;
}

/** `epubcfi(/6/{(spineIndex+1)*2}!/4,/1:{start},/1:{end})` */
export function epubCfi(spineIndex: number, start: number, end: number): string {
  const step = (spineIndex + 1) * 2;
  return `epubcfi(/6/${step}!/4,/1:${start},/1:${end})`;
}

/** The place of a CFI's chapter in the spine, from 0. */
export function epubChapterIndex(cfi: string): number | null {
  const step = /^epubcfi\(\/6\/(\d+)/.exec(cfi);
  return step ? Number(step[1]) / 2 - 1 : null;
}

/** `mdloc(s={sectionIndex},a={anchorID},o={start},e={end})` matching `MarkdownAnchor` in ReaderCore. */
export function markdownAnchor(sectionIndex: number, anchorID: string, start?: number, end?: number): string {
  let raw = `mdloc(s=${sectionIndex},a=${anchorID}`;
  if (start !== undefined) raw += `,o=${start}`;
  if (end !== undefined) raw += `,e=${end}`;
  return `${raw})`;
}

export function locate(
  quote: string,
  prefix: string,
  suffix: string,
  corpus: readonly TextSlice[],
): AnchorHit | null {
  const needle = quote.trim();
  if (needle.length === 0) return null;
  if (prefix.length > 0 || suffix.length > 0) {
    const exact = search(needle, prefix, suffix, corpus, true);
    if (exact) return exact;
  }
  return search(needle, prefix, suffix, corpus, false);
}

/**
 * When a lookup quote is empty, reanchor uses the headword
 * (`Reanchor.swift` word loop).
 */
export function locateLookup(
  word: string,
  quote: string,
  prefix: string,
  suffix: string,
  corpus: readonly TextSlice[],
): AnchorHit | null {
  return locate(quote.length === 0 ? word : quote, prefix, suffix, corpus);
}

function search(
  quote: string,
  prefix: string,
  suffix: string,
  corpus: readonly TextSlice[],
  requireContext: boolean,
): AnchorHit | null {
  const hasContext = prefix.length > 0 || suffix.length > 0;
  for (const slice of corpus) {
    const text = slice.text;
    let from = 0;
    while (from <= text.length) {
      const index = text.indexOf(quote, from);
      if (index < 0) break;
      const afterStart = index + quote.length;
      const prefixOk =
        prefix.length === 0 ||
        (index >= prefix.length && text.slice(index - prefix.length, index) === prefix);
      const suffixOk =
        suffix.length === 0 ||
        text.slice(afterStart, afterStart + suffix.length) === suffix;
      if (requireContext) {
        if (hasContext && prefixOk && suffixOk) {
          return hit(slice, quote, text.slice(0, index), text.slice(afterStart), index, "exactContext");
        }
      } else if (!hasContext || !prefixOk || !suffixOk) {
        return hit(slice, quote, text.slice(0, index), text.slice(afterStart), index, "quoteOnly");
      }
      from = afterStart;
    }
  }
  return null;
}

function hit(
  slice: TextSlice,
  quote: string,
  before: string,
  after: string,
  index: number,
  confidence: AnchorHit["confidence"],
): AnchorHit {
  const start = graphemeClusters(before).length;
  const end = start + graphemeClusters(quote).length;
  const cfi =
    slice.markdownSection !== undefined && slice.anchorID !== undefined
      ? markdownAnchor(slice.markdownSection, slice.anchorID, start, end)
      : slice.spineIndex === undefined
        ? undefined
        : epubCfi(slice.spineIndex, start, end);
  return {
    page: slice.page,
    spineIndex: slice.spineIndex,
    markdownSection: slice.markdownSection,
    anchorID: slice.anchorID,
    section: slice.section,
    prefix: takeLastGraphemes(before, ANCHOR_CONTEXT),
    suffix: takeFirstGraphemes(after, ANCHOR_CONTEXT),
    cfi,
    confidence,
    start: index,
    end: index + quote.length,
  };
}
