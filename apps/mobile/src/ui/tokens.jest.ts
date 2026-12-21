import { describe, expect, it } from "@jest/globals";
import fs from "node:fs";
import path from "node:path";
import { ORIGINAL_ARTICLE_DARK_BACKGROUND } from "../shared/readingThemes";
import { cardPalette, conflictVersionsLabel, tokens } from "./tokens";

interface SharedTokens {
  highlight: {
    opacity: number;
    default: number;
    palette: { id: number; hex: string }[];
  };
  syncStatus: {
    synced: { dot: string; label: string };
    syncing: { dot: string; label: string };
    offline: { dot: string; label: string };
    conflict: { dot: string; label: string };
    error: { dot: string; label: string };
    storageFull: { dot: string; label: string; detail: string; action: string; bookBadge: string };
  };
  space: number[];
  radius: { chip: number; card: number; sheet: number; highlightBar: number };
  type: Record<string, { size: number; weight: number; lineHeight: number }>;
  touchTarget: { min: number };
}

describe("spec/tokens.json parity", () => {
  const shared = JSON.parse(
    fs.readFileSync(path.resolve(__dirname, "../../../../spec/tokens.json"), "utf8"),
  ) as SharedTokens;

  it("keeps mobile highlight, sync status, spacing, radius, type, and touch target tokens in sync", () => {
    expect(tokens.highlight.opacity).toBe(shared.highlight.opacity);
    expect(tokens.highlight.default).toBe(shared.highlight.default);
    expect(tokens.highlight.palette.map(({ id, hex }) => ({ id, hex }))).toEqual(shared.highlight.palette);

    expect(tokens.syncStatus.synced).toEqual(shared.syncStatus.synced);
    expect(tokens.syncStatus.syncing).toEqual({ dot: shared.syncStatus.syncing.dot, label: shared.syncStatus.syncing.label });
    expect(tokens.syncStatus.offline).toEqual(shared.syncStatus.offline);
    expect(tokens.syncStatus.conflict.dot).toBe(shared.syncStatus.conflict.dot);
    expect(conflictVersionsLabel(2)).toBe(shared.syncStatus.conflict.label);
    expect(tokens.syncStatus.error).toEqual({ dot: shared.syncStatus.error.dot, label: shared.syncStatus.error.label });
    expect(tokens.syncStatus.storageFull).toEqual({
      dot: shared.syncStatus.storageFull.dot,
      label: shared.syncStatus.storageFull.label,
      detail: shared.syncStatus.storageFull.detail,
      action: shared.syncStatus.storageFull.action,
      badge: shared.syncStatus.storageFull.bookBadge,
    });

    expect([...tokens.space]).toEqual(shared.space);
    expect(tokens.radius).toEqual(shared.radius);
    expect(tokens.touchTarget).toBe(shared.touchTarget.min);
    for (const [key, spec] of Object.entries(shared.type)) {
      if (key.startsWith("$")) continue;
      const mobileType = tokens.type[key as keyof typeof tokens.type];
      expect(mobileType.size).toBe(spec.size);
      expect(Number(mobileType.weight)).toBe(spec.weight);
      expect(mobileType.lineHeight).toBe(spec.lineHeight);
    }
  });
});

// Measure the final opaque sRGB values independently of the palette generator.
function contrast(a: string, b: string) {
  function relativeLuminance(hex: string) {
    const [r, g, b] = [1, 3, 5].map((index) => {
      const value = parseInt(hex.slice(index, index + 2), 16) / 255;
      return value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4;
    });
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
  }
  const x = relativeLuminance(a) + 0.05;
  const y = relativeLuminance(b) + 0.05;
  return Math.max(x, y) / Math.min(x, y);
}

describe("reading surface contrast", () => {
  it("keeps text legible on each chrome surface", () => {
    for (const theme of Object.values(tokens.themes)) {
      for (const bg of [theme.paper, theme.canvas, theme.subtle]) {
        for (const ink of [theme.ink, theme.inkSecondary, theme.muted, theme.accent, theme.rust,
          theme.statusReady, theme.statusWarn, theme.statusError]) {
          expect(contrast(bg, ink)).toBeGreaterThanOrEqual(4.5);
        }
      }
      expect(contrast(theme.rust, cardPalette(theme.paper).word)).toBeGreaterThanOrEqual(4.5);
      expect(contrast(theme.accent, theme.accentInk)).toBeGreaterThanOrEqual(4.5);
    }
  });

  it("adapts cards and text marks to reading themes, every gray and saturated papers", () => {
    const papers = new Set([
      ...Object.values(tokens.themes).flatMap(({ paper, canvas }) => [paper, canvas]),
      ...Object.values(tokens.readingThemes).flatMap(({ background, canvas }) => [background, canvas]),
      ORIGINAL_ARTICLE_DARK_BACKGROUND,
    ]);
    for (let level = 0; level < 256; level++) papers.add("#" + level.toString(16).padStart(2, "0").repeat(3));
    const channels = ["00", "33", "66", "99", "cc", "ff"];
    for (const r of channels) for (const g of channels) for (const b of channels) papers.add("#" + r + g + b);
    for (const paper of papers) {
      const c = cardPalette(paper);
      const surfaces = [paper, c.note, c.word, c.noteMark, c.wordMark];
      const worst = (inks: string[]) => Math.min(...inks.flatMap((ink) => surfaces.map((bg) => contrast(bg, ink))));
      expect(worst([c.ink, c.noteInk, c.wordInk, c.muted, c.error])).toBeGreaterThanOrEqual(4.5);
      expect(worst([c.noteEdge, c.wordEdge])).toBeGreaterThanOrEqual(3);
    }
  });
});
