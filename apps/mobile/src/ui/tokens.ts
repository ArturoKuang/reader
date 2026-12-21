/**
 * Phone design tokens backed by generated `src/contract/tokens.generated.ts`
 * (from `spec/tokens.json`). Files store the 1-based highlight index, not hex.
 */

import {
  SHARED_HIGHLIGHT_DEFAULT,
  SHARED_HIGHLIGHT_OPACITY,
  SHARED_HIGHLIGHT_PALETTE,
  SHARED_RADIUS,
  SHARED_SPACE,
  SHARED_SYNC_STATUS,
  SHARED_TOUCH_TARGET_MIN,
  SHARED_TYPE,
} from "../contract/tokens.generated";

import { readingThemes } from "../shared/readingThemes";
export { cardPalette } from "../shared/cardPalette";
export { readingThemes, type ReadingThemeSpec } from "../shared/readingThemes";
export type { ReadingThemeOption as ReadingThemeId } from "../shared/settings";

const HIGHLIGHT_NAMES = ["Yellow", "Green", "Blue", "Pink", "Purple", "Orange"] as const;

export type ThemeMode = "system" | "light" | "dark";
export type ResolvedTheme = "light" | "dark";

export interface ThemePalette {
  mode: ResolvedTheme;
  canvas: string;
  paper: string;
  subtle: string;
  ink: string;
  inkSecondary: string;
  muted: string;
  line: string;
  accent: string;
  rust: string;
  accentInk: string;
  selection: string;
  statusReady: string;
  statusWarn: string;
  statusError: string;
  ruleAccent: string;
  ruleUser: string;
  codeBg: string;
  backdrop: string;
  playerSurface: string;
  playerBorder: string;
}

export const lightPalette: ThemePalette = {
  mode: "light",
  canvas: "#F5F3ED",
  paper: "#FCFBF8",
  subtle: "#EEEFEA",
  ink: "#252B29",
  inkSecondary: "#434D47",
  muted: "#555F59",
  line: "#D6D7D0",
  accent: "#235E59",
  rust: "#A33F26",
  accentInk: "#FCFBF8",
  selection: "rgba(70, 153, 129, 0.20)",
  statusReady: "#206B40",
  statusWarn: "#884C15",
  statusError: "#A43C30",
  ruleAccent: "#235E59",
  ruleUser: "#6A736E",
  codeBg: "#EFECE6",
  backdrop: "rgba(20, 20, 22, 0.34)",
  playerSurface: "#FCFBF8",
  playerBorder: "#C3D1CB",
};

export const darkPalette: ThemePalette = {
  mode: "dark",
  canvas: "#11161C",
  paper: "#1B2026",
  subtle: "#293239",
  ink: "#EEF2EF",
  inkSecondary: "#C8D3D0",
  muted: "#AEBBB9",
  line: "#3D4A50",
  accent: "#93D4C6",
  rust: "#F5A68D",
  accentInk: "#111719",
  selection: "rgba(70, 153, 129, 0.32)",
  statusReady: "#4ADE80",
  statusWarn: "#FBBF24",
  statusError: "#FFAAA1",
  ruleAccent: "#93D4C6",
  ruleUser: "#98ABA7",
  codeBg: "#26262D",
  backdrop: "rgba(0, 0, 0, 0.56)",
  playerSurface: "#1B2026",
  playerBorder: "#3D4A50",
};

export const tokens = {
  highlight: {
    opacity: SHARED_HIGHLIGHT_OPACITY,
    default: SHARED_HIGHLIGHT_DEFAULT,
    palette: SHARED_HIGHLIGHT_PALETTE.map((swatch, index) => ({
      id: swatch.id,
      hex: swatch.hex,
      name: HIGHLIGHT_NAMES[index] ?? `Color ${swatch.id}`,
    })),
  },
  syncStatus: {
    unpaired: { dot: "#8E8E93", label: "Not paired" },
    synced: SHARED_SYNC_STATUS.synced,
    syncing: SHARED_SYNC_STATUS.syncing,
    offline: SHARED_SYNC_STATUS.offline,
    conflict: { dot: SHARED_SYNC_STATUS.conflict.dot, label: "1 version to review" },
    error: { dot: SHARED_SYNC_STATUS.error.dot, label: SHARED_SYNC_STATUS.error.label },
    storageFull: {
      dot: SHARED_SYNC_STATUS.storageFull.dot,
      label: SHARED_SYNC_STATUS.storageFull.label,
      detail: SHARED_SYNC_STATUS.storageFull.detail,
      action: SHARED_SYNC_STATUS.storageFull.action,
      badge: SHARED_SYNC_STATUS.storageFull.bookBadge,
    },
  },
  space: SHARED_SPACE,
  radius: SHARED_RADIUS,
  type: SHARED_TYPE,
  touchTarget: SHARED_TOUCH_TARGET_MIN,
  muted: lightPalette.muted,
  accent: lightPalette.accent,
  ink: lightPalette.ink,
  paper: lightPalette.paper,
  canvas: lightPalette.canvas,
  line: lightPalette.line,
  selection: lightPalette.selection,
  themes: {
    light: lightPalette,
    dark: darkPalette,
  },
  readingThemes,
};

export function paletteFor(theme: ResolvedTheme): ThemePalette {
  return theme === "dark" ? darkPalette : lightPalette;
}

/** Chip copy for open conflicts. One conflict is one shared record with two device versions. */
export function conflictVersionsLabel(count: number): string {
  return count === 1 ? "1 version to review" : `${count} versions to review`;
}

export function highlightPaint(hex: string): string {
  const value = hex.replace("#", "");
  const red = Number.parseInt(value.slice(0, 2), 16);
  const green = Number.parseInt(value.slice(2, 4), 16);
  const blue = Number.parseInt(value.slice(4, 6), 16);
  return `rgba(${red}, ${green}, ${blue}, ${tokens.highlight.opacity})`;
}

/** Construct the two static StyleSheets once, then select with useTheme().resolved. */
export function themedStyles<T>(create: (palette: ThemePalette) => T) {
  return { light: create(lightPalette), dark: create(darkPalette) };
}
