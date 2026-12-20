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
  canvas: "#F4F8F6",
  paper: "#FFFFFF",
  subtle: "#E2EEEA",
  ink: "#132F2D",
  inkSecondary: "#435C59",
  muted: "#526966",
  line: "#CADBD5",
  accent: "#006B58",
  accentInk: "#FFFFFF",
  selection: "rgba(0, 107, 88, 0.16)",
  statusReady: "#157A42",
  statusWarn: "#9A5B00",
  statusError: "#B91C1C",
  ruleAccent: "#006B58",
  ruleUser: "#8A8A92",
  codeBg: "#EFECE6",
  backdrop: "rgba(20, 20, 22, 0.34)",
  playerSurface: "#FFFFFF",
  playerBorder: "#BFD4CF",
};

export const darkPalette: ThemePalette = {
  mode: "dark",
  canvas: "#101A1B",
  paper: "#192729",
  subtle: "#273A3C",
  ink: "#F4F4F6",
  inkSecondary: "#B4B4BE",
  muted: "#9E9EA8",
  line: "#344849",
  accent: "#6BE3C2",
  accentInk: "#0F172A",
  selection: "rgba(107, 227, 194, 0.22)",
  statusReady: "#4ADE80",
  statusWarn: "#FBBF24",
  statusError: "#F87171",
  ruleAccent: "#6BE3C2",
  ruleUser: "#6E6E78",
  codeBg: "#26262D",
  backdrop: "rgba(0, 0, 0, 0.56)",
  playerSurface: "#192729",
  playerBorder: "#344849",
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
