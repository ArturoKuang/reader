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

/**
 * Plain ink on plain paper, so nothing around a book looks like one of its three voices: serif
 * for the book, red for the tutor, yellow for the reader's own words. The Mac's `HelpInk` agrees.
 */
export interface ThemePalette {
  mode: ResolvedTheme;
  canvas: string;
  paper: string;
  subtle: string;
  ink: string;
  inkSecondary: string;
  muted: string;
  line: string;
  /** Buttons and links. They are ink too. */
  accent: string;
  accentInk: string;
  /** The ribbon: where the reader is. */
  rust: string;
  selection: string;
  statusReady: string;
  statusWarn: string;
  statusError: string;
  /** Dims the page behind a sheet. */
  scrim: string;
  /** Sheets, menus and bars, and the handle a sheet is dragged by. */
  sheet: string;
  grip: string;
  /** Android's navigation bar, and the pill behind its chosen tab. */
  bar: string;
  pill: string;
}

export const lightPalette: ThemePalette = {
  mode: "light",
  canvas: "#F6F6F4",
  paper: "#FFFFFF",
  subtle: "#F5F5F3",
  ink: "#23221F",
  inkSecondary: "#494844",
  muted: "#6B6A66",
  line: "#E4E3DF",
  accent: "#23221F",
  accentInk: "#FFFFFF",
  rust: "#C5391F",
  selection: "rgba(35, 120, 226, 0.20)",
  statusReady: "#206B40",
  statusWarn: "#884C15",
  statusError: "#A43C30",
  scrim: "rgba(0, 0, 0, 0.28)",
  sheet: "#FFFFFF",
  grip: "#D8D6D0",
  bar: "#F1EFE9",
  pill: "#E2DFD5",
};

export const darkPalette: ThemePalette = {
  mode: "dark",
  canvas: "#0F0F0E",
  paper: "#191918",
  subtle: "#262625",
  ink: "#E9E7E2",
  inkSecondary: "#CBC8C1",
  muted: "#A6A39D",
  line: "#343330",
  accent: "#E9E7E2",
  accentInk: "#191918",
  rust: "#FF7C65",
  selection: "rgba(75, 150, 245, 0.32)",
  statusReady: "#4ADE80",
  statusWarn: "#FBBF24",
  statusError: "#FFAAA1",
  scrim: "rgba(0, 0, 0, 0.44)",
  sheet: "#262625",
  grip: "#4A4945",
  bar: "#211F1D",
  pill: "#46433B",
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

/** The colors on a sheet: it is the paper there, and what is sunk into it stays a shade apart. */
export function sheetPalette(palette: ThemePalette): ThemePalette {
  return { ...palette, paper: palette.sheet, ...(palette.mode === "dark" ? { subtle: "#373633" } : {}) };
}

/** Construct the two static StyleSheets once, then select with useTheme().resolved. */
export function themedStyles<T>(create: (palette: ThemePalette) => T) {
  return { light: create(lightPalette), dark: create(darkPalette) };
}
