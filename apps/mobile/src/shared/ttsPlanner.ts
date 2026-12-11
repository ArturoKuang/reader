export interface TtsChunk {
  index: number;
  text: string;
  page?: number;
  spineIndex?: number;
  section?: string;
  /** Estimated speaking duration in seconds at 1.0x speed. */
  estimatedSeconds: number;
}

export interface TtsSliceInput {
  text: string;
  page?: number;
  spineIndex?: number;
  section?: string;
}

export const TTS_SPEED_PRESETS = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0] as const;

const WORDS_PER_SECOND_AT_1X = 2.6;

/** Split book text slices into speakable sentences for Read Aloud, matching desktop TTSTextPlanner. */
export function buildTtsPlan(slices: readonly TtsSliceInput[]): TtsChunk[] {
  const chunks: TtsChunk[] = [];
  for (const slice of slices) {
    const cleaned = slice.text.replace(/\s+/g, " ").trim();
    if (!cleaned) continue;
    const rawSentences = cleaned.split(/(?<=[.!?…])\s+(?=[A-Z0-9"“'(])|(?:\n{2,})/);
    for (const sentence of rawSentences) {
      const trimmed = sentence.trim();
      if (!trimmed) continue;
      // Split very long sentences (>260 chars) on commas/semicolons for responsive playback and scrubbing.
      const subParts = splitLongSentence(trimmed, 260);
      for (const part of subParts) {
        const wordCount = part.split(/\s+/).filter(Boolean).length;
        const estimatedSeconds = Math.max(1.2, wordCount / WORDS_PER_SECOND_AT_1X);
        chunks.push({
          index: chunks.length,
          text: part,
          ...(typeof slice.page === "number" ? { page: slice.page } : {}),
          ...(typeof slice.spineIndex === "number" ? { spineIndex: slice.spineIndex } : {}),
          ...(slice.section ? { section: slice.section } : {}),
          estimatedSeconds,
        });
      }
    }
  }
  return chunks;
}

function splitLongSentence(text: string, maxLen: number): string[] {
  if (text.length <= maxLen) return [text];
  const parts: string[] = [];
  let remaining = text;
  while (remaining.length > maxLen) {
    let splitAt = remaining.lastIndexOf("; ", maxLen);
    if (splitAt < maxLen * 0.4) splitAt = remaining.lastIndexOf(", ", maxLen);
    if (splitAt < maxLen * 0.4) splitAt = remaining.lastIndexOf(" ", maxLen);
    if (splitAt <= 0) splitAt = maxLen;
    parts.push(remaining.slice(0, splitAt + 1).trim());
    remaining = remaining.slice(splitAt + 1).trim();
  }
  if (remaining) parts.push(remaining);
  return parts;
}

export function totalPlanSeconds(chunks: readonly TtsChunk[], rate = 1.0): number {
  const safeRate = rate > 0 ? rate : 1.0;
  return chunks.reduce((sum, item) => sum + item.estimatedSeconds / safeRate, 0);
}

export function elapsedPlanSeconds(chunks: readonly TtsChunk[], currentIndex: number, rate = 1.0): number {
  const safeRate = rate > 0 ? rate : 1.0;
  let sum = 0;
  for (let i = 0; i < Math.min(currentIndex, chunks.length); i += 1) {
    sum += chunks[i]!.estimatedSeconds / safeRate;
  }
  return sum;
}

export function skipBySeconds(
  chunks: readonly TtsChunk[],
  currentIndex: number,
  deltaSeconds: number,
  rate = 1.0,
): number {
  if (chunks.length === 0) return 0;
  const safeRate = rate > 0 ? rate : 1.0;
  const targetSec = Math.max(0, elapsedPlanSeconds(chunks, currentIndex, safeRate) + deltaSeconds);
  let acc = 0;
  for (let i = 0; i < chunks.length; i += 1) {
    acc += chunks[i]!.estimatedSeconds / safeRate;
    if (acc >= targetSec) return i;
  }
  return chunks.length - 1;
}

export function chunkIndexAtFraction(chunks: readonly TtsChunk[], fraction: number): number {
  if (chunks.length === 0) return 0;
  const clamped = Math.min(1, Math.max(0, fraction));
  return Math.min(chunks.length - 1, Math.floor(clamped * chunks.length));
}

export function firstChunkForPage(chunks: readonly TtsChunk[], page: number): number {
  const idx = chunks.findIndex((c) => c.page === page);
  return idx >= 0 ? idx : 0;
}

export function nextSpeedPreset(current: number): number {
  const idx = TTS_SPEED_PRESETS.findIndex((preset) => Math.abs(preset - current) < 0.05);
  return TTS_SPEED_PRESETS[(idx + 1) % TTS_SPEED_PRESETS.length]!;
}

export function formatDuration(seconds: number): string {
  const total = Math.max(0, Math.round(seconds));
  const mins = Math.floor(total / 60);
  const secs = total % 60;
  return `${mins}:${secs < 10 ? "0" : ""}${secs}`;
}
