import { ANCHOR_CONTEXT, type TextSlice } from "../highlight/locate";

export interface DictionaryResult {
  word: string;
  pronunciation?: string;
  partOfSpeech?: string;
  definition: string;
  source: "dictionary" | "fallback";
}

interface FreeDictionaryEntry {
  word?: string;
  phonetic?: string;
  phonetics?: { text?: string }[];
  meanings?: {
    partOfSpeech?: string;
    definitions?: { definition?: string; example?: string }[];
  }[];
}

/** Extract the first clean headword from a selected phrase (matching desktop ReaderSession+Lookup). */
export function extractLookupTerm(selection: string): string {
  const trimmed = selection.trim();
  const match = trimmed.match(/[\p{L}]+(?:['’-][\p{L}]+)*/u);
  return (match?.[0] ?? trimmed).trim();
}

/** Use the nearest sentence edges for display. Keep the raw locators intact for jumps. */
export function lookupSentence(prefix: string, quote: string, suffix: string, slices: readonly TextSlice[] = []): string {
  // The 80-grapheme anchor can start mid-word. Expand only an exact,
  // unambiguous match in the already loaded text, never the stored anchor.
  if (slices.length && (prefix.length >= ANCHOR_CONTEXT || suffix.length >= ANCHOR_CONTEXT)) {
    const fragment = prefix + quote + suffix;
    let source: string | undefined;
    for (const { text } of slices) {
      const index = text.indexOf(fragment);
      if (index === -1) continue;
      if (source !== undefined || text.indexOf(fragment, index + 1) !== -1) {
        source = undefined;
        break;
      }
      source = text;
    }
    if (source) {
      const start = source.indexOf(fragment) + prefix.length;
      const end = start + quote.length;
      prefix = source.slice(Math.max(0, start - 360), start);
      suffix = source.slice(end, end + 360);
    }
  }
  const before = prefix.split(/[.!?。！？](?:["”’)]*)\s+|\n+/u).pop() ?? "";
  // In PDF text layers the period and the beginning of the next line can touch.
  const end = /[.!?。！？]+["”’)]*(?=\s|[A-Z]|$)|\n/u.exec(suffix);
  const after = /[.!?。！？]["”’)]*$/u.test(quote.trimEnd()) ? ""
    : end ? suffix.slice(0, end.index + end[0].length) : suffix;
  return (before + quote + after).replace(/\s+/g, " ").trim();
}

export async function lookupDictionaryWord(
  term: string,
  options?: { signal?: AbortSignal; fetchImpl?: typeof fetch },
): Promise<DictionaryResult> {
  const cleaned = extractLookupTerm(term);
  const fetcher = options?.fetchImpl ?? fetch;
  try {
    const response = await fetcher(
      `https://api.dictionaryapi.dev/api/v2/entries/en/${encodeURIComponent(cleaned.toLowerCase())}`,
      { signal: options?.signal },
    );
    if (!response.ok) {
      return { word: cleaned, definition: "", source: "fallback" };
    }
    const payload = (await response.json()) as unknown;
    if (!Array.isArray(payload) || payload.length === 0) {
      return { word: cleaned, definition: "", source: "fallback" };
    }
    const entry = payload[0] as FreeDictionaryEntry;
    const phonetic =
      entry.phonetic?.trim() ||
      entry.phonetics?.find((item) => typeof item.text === "string" && item.text.trim())?.text?.trim();
    const meaning = entry.meanings?.find((m) => (m.definitions?.length ?? 0) > 0);
    const definition = meaning?.definitions?.[0]?.definition?.trim() ?? "";
    return {
      word: entry.word?.trim() || cleaned,
      ...(phonetic ? { pronunciation: phonetic } : {}),
      ...(meaning?.partOfSpeech ? { partOfSpeech: meaning.partOfSpeech } : {}),
      definition,
      source: definition ? "dictionary" : "fallback",
    };
  } catch {
    return { word: cleaned, definition: "", source: "fallback" };
  }
}
