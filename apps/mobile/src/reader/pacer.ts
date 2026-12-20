export const PACER_MIN_WPM = 150;
export const PACER_MAX_WPM = 700;
export const PACER_DEFAULT_WPM = 320;
export const PACER_WPM_STEP = 20;
export const PACER_RAMP_STEP_WPM = 15;
export const PACER_RAMP_DEFAULT_TARGET_WPM = 450;
export const PACER_RAMP_INTERVAL_SECONDS = 120;
export const PACER_WPM_PRESETS = [220, 260, 300, 350, 400, 450, 500, 600] as const;
export const PACER_PREFS_KEY = "reader.pacer.preferences.v1";

export interface PacerPreferences {
  wpm: number;
  spotlight: boolean;
  rampEnabled: boolean;
  rampTargetWpm: number;
}

export interface PacerWordToken {
  start: number;
  end: number;
  word: string;
  trailing: string;
}

export interface PacerSentence {
  start: number;
  end: number;
  text: string;
  words: PacerWordToken[];
}

export interface PacerRuntimeState {
  active: boolean;
  playing: boolean;
  wpm: number;
  effectiveWpm: number;
  spotlight: boolean;
  rampEnabled: boolean;
  sentenceIndex: number;
  sentenceCount: number;
}

export const defaultPacerPreferences: PacerPreferences = {
  wpm: PACER_DEFAULT_WPM,
  spotlight: true,
  rampEnabled: false,
  rampTargetWpm: PACER_RAMP_DEFAULT_TARGET_WPM,
};

export function clampWpm(wpm: number): number {
  if (!Number.isFinite(wpm)) return PACER_DEFAULT_WPM;
  return Math.min(PACER_MAX_WPM, Math.max(PACER_MIN_WPM, Math.round(wpm)));
}

/**
 * Mirrors ReaderCore's `ReadingPacerTiming.effectiveWPM`:
 * nudges upward by `stepWpm` every `intervalSeconds` of active reading up to `targetWpm`.
 */
export function effectivePacerWpm(
  baseWpm: number,
  elapsedReadingSeconds: number,
  rampEnabled: boolean,
  stepWpm = PACER_RAMP_STEP_WPM,
  intervalSeconds = PACER_RAMP_INTERVAL_SECONDS,
  targetWpm = PACER_RAMP_DEFAULT_TARGET_WPM,
): number {
  const base = clampWpm(baseWpm);
  if (!rampEnabled || elapsedReadingSeconds <= 0 || intervalSeconds <= 0 || stepWpm <= 0) {
    return base;
  }
  const ceiling = Math.max(base, clampWpm(targetWpm));
  const steps = Math.floor(elapsedReadingSeconds / intervalSeconds);
  if (steps <= 0) return base;
  return Math.min(ceiling, base + steps * stepWpm);
}

/**
 * Mirrors ReaderCore's `ReadingPacerTiming.wordDwellSeconds` in milliseconds:
 * gives proportional extra dwell to longer words and punctuation/sentence boundaries.
 */
export function wordDwellMs(
  word: string,
  trailingContext: string,
  isLastWordInSentence: boolean,
  wpm: number,
): number {
  const speed = clampWpm(wpm);
  const baseMs = 60_000 / speed;
  const letters = word.replace(/[^0-9A-Za-z\u00C0-\u024F]/g, "");
  const charCount = letters.length;

  let lengthFactor = 1.0;
  if (charCount <= 3) {
    lengthFactor = 0.86;
  } else if (charCount >= 8) {
    lengthFactor = 1.0 + Math.min(0.45, (charCount - 7) * 0.06);
  }

  let dwell = baseMs * lengthFactor;
  const boundary = trailingContext.trim();
  if (/[.!?…]/.test(boundary)) {
    dwell += baseMs * 0.95;
  } else if (/[,;:—–-]/.test(boundary)) {
    dwell += baseMs * 0.45;
  }
  if (isLastWordInSentence) {
    dwell += baseMs * 0.35;
  }
  return Math.max(60, Math.round(dwell));
}

/**
 * Splits a block of text into sentence spans with word offsets relative to the input string.
 */
export function splitPacerSentences(text: string): PacerSentence[] {
  if (!text || !text.trim()) return [];
  const sentences: PacerSentence[] = [];
  const sentenceRegex = /[^.!?\n]+(?:[.!?…]+["')\]”’]*|\n+|$)/g;
  let match: RegExpExecArray | null;
  while ((match = sentenceRegex.exec(text)) !== null) {
    const raw = match[0];
    if (!raw.trim()) continue;
    const leadingSpaces = raw.length - raw.trimStart().length;
    const trimmed = raw.trim();
    const start = match.index + leadingSpaces;
    const end = start + trimmed.length;
    const words = extractWordTokens(text, start, end);
    if (words.length === 0) continue;
    sentences.push({ start, end, text: trimmed, words });
  }
  return sentences;
}

function extractWordTokens(source: string, start: number, end: number): PacerWordToken[] {
  const slice = source.slice(start, end);
  const wordRegex = /\S+/g;
  const rawTokens: { start: number; end: number; token: string }[] = [];
  let match: RegExpExecArray | null;
  while ((match = wordRegex.exec(slice)) !== null) {
    rawTokens.push({
      start: start + match.index,
      end: start + match.index + match[0].length,
      token: match[0],
    });
  }
  return rawTokens.map((entry, idx) => {
    const trailingPunct = entry.token.match(/([,.;:!?…—–-]+["')\]”’]*)$/)?.[1] ?? "";
    const core = trailingPunct ? entry.token.slice(0, entry.token.length - trailingPunct.length) : entry.token;
    const nextStart = idx + 1 < rawTokens.length ? rawTokens[idx + 1].start : end;
    const between = source.slice(entry.end, nextStart);
    return {
      start: entry.start,
      end: entry.end,
      word: core || entry.token,
      trailing: trailingPunct + between,
    };
  });
}

export function parsePacerPreferences(raw: string | null): PacerPreferences {
  if (!raw) return { ...defaultPacerPreferences };
  try {
    const parsed = JSON.parse(raw) as Partial<PacerPreferences>;
    return {
      wpm: typeof parsed.wpm === "number" ? clampWpm(parsed.wpm) : defaultPacerPreferences.wpm,
      spotlight: typeof parsed.spotlight === "boolean" ? parsed.spotlight : defaultPacerPreferences.spotlight,
      rampEnabled: typeof parsed.rampEnabled === "boolean" ? parsed.rampEnabled : defaultPacerPreferences.rampEnabled,
      rampTargetWpm:
        typeof parsed.rampTargetWpm === "number"
          ? clampWpm(parsed.rampTargetWpm)
          : defaultPacerPreferences.rampTargetWpm,
    };
  } catch {
    return { ...defaultPacerPreferences };
  }
}

export function serializePacerPreferences(prefs: PacerPreferences): string {
  return JSON.stringify({
    wpm: clampWpm(prefs.wpm),
    spotlight: Boolean(prefs.spotlight),
    rampEnabled: Boolean(prefs.rampEnabled),
    rampTargetWpm: clampWpm(prefs.rampTargetWpm),
  });
}
