/**
 * Phone colors from the shared design tokens. Highlight order and opacity
 * match ReaderCore (`HighlightPalette.hex`, `HighlightAppearance.opacity`).
 * Files store the 1-based index, not the hex.
 */

export type ThemeMode = "system" | "light" | "dark";
export type ResolvedTheme = "light" | "dark";
export type ReadingThemeId = "original" | "paper" | "quiet" | "night";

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
  canvas: "#F6F5F3",
  paper: "#FFFFFF",
  subtle: "#ECEAE5",
  ink: "#1C1C1E",
  inkSecondary: "#525258",
  muted: "#5E5E64",
  line: "#DFDDD7",
  accent: "#1D63D8",
  accentInk: "#FFFFFF",
  selection: "rgba(29, 99, 216, 0.16)",
  statusReady: "#157A42",
  statusWarn: "#9A5B00",
  statusError: "#B91C1C",
  ruleAccent: "#1D63D8",
  ruleUser: "#8A8A92",
  codeBg: "#EFECE6",
  backdrop: "rgba(20, 20, 22, 0.34)",
  playerSurface: "#FAF9F6",
  playerBorder: "#DDD9D0",
};

export const darkPalette: ThemePalette = {
  mode: "dark",
  canvas: "#141416",
  paper: "#1E1E22",
  subtle: "#2A2A30",
  ink: "#F4F4F6",
  inkSecondary: "#B4B4BE",
  muted: "#9E9EA8",
  line: "#32323A",
  accent: "#60A5FA",
  accentInk: "#0F172A",
  selection: "rgba(96, 165, 250, 0.22)",
  statusReady: "#4ADE80",
  statusWarn: "#FBBF24",
  statusError: "#F87171",
  ruleAccent: "#60A5FA",
  ruleUser: "#6E6E78",
  codeBg: "#26262D",
  backdrop: "rgba(0, 0, 0, 0.56)",
  playerSurface: "#1E1E22",
  playerBorder: "#34343D",
};

export interface ReadingThemeSpec {
  id: ReadingThemeId;
  label: string;
  background: string;
  ink: string;
  secondary: string;
  line: string;
  codeBg: string;
  link: string;
  isDark: boolean;
}

export const readingThemes: Record<ReadingThemeId, ReadingThemeSpec> = {
  original: {
    id: "original",
    label: "Original",
    background: "#FFFFFF",
    ink: "#1C1C1E",
    secondary: "#525258",
    line: "#E5E3DF",
    codeBg: "#F4F3EF",
    link: "#1D63D8",
    isDark: false,
  },
  paper: {
    id: "paper",
    label: "Paper",
    background: "#F8F2E4",
    ink: "#2B2118",
    secondary: "#6B5B4B",
    line: "#E2D7C3",
    codeBg: "#EFE6D5",
    link: "#8B4513",
    isDark: false,
  },
  quiet: {
    id: "quiet",
    label: "Quiet",
    background: "#1F2329",
    ink: "#D5DAE0",
    secondary: "#8E97A4",
    line: "#323842",
    codeBg: "#282D35",
    link: "#60A5FA",
    isDark: true,
  },
  night: {
    id: "night",
    label: "Night",
    background: "#121214",
    ink: "#E6E6EA",
    secondary: "#9898A2",
    line: "#2C2C32",
    codeBg: "#1E1E24",
    link: "#60A5FA",
    isDark: true,
  },
};

export const tokens = {
  highlight: {
    opacity: 0.38,
    default: 1,
    palette: [
      { id: 1, hex: "#F2C94C", name: "Yellow" },
      { id: 2, hex: "#6FCF97", name: "Green" },
      { id: 3, hex: "#56CCF2", name: "Blue" },
      { id: 4, hex: "#F28FB1", name: "Pink" },
      { id: 5, hex: "#BB6BD9", name: "Purple" },
      { id: 6, hex: "#F2994A", name: "Orange" },
    ],
  },
  syncStatus: {
    unpaired: { dot: "#8E8E93", label: "Not paired" },
    synced: { dot: "#27AE60", label: "Synced" },
    syncing: { dot: "#2F80ED", label: "Syncing…" },
    offline: { dot: "#8E8E93", label: "Offline, changes saved" },
    conflict: { dot: "#F2994A", label: "1 version to review" },
    error: { dot: "#EB5757", label: "Can't reach Mac mini" },
    storageFull: {
      dot: "#EB5757",
      label: "Mac mini is full",
      detail: "Books paused. Highlights and notes still sync.",
      action: "Check again",
      badge: "Waiting for space",
    },
  },
  space: [4, 8, 12, 16, 24, 32] as const,
  radius: { chip: 999, card: 12, sheet: 16, highlightBar: 2 },
  type: {
    title: { size: 22, weight: "600" as const, lineHeight: 28 },
    heading: { size: 17, weight: "600" as const, lineHeight: 22 },
    body: { size: 16, weight: "400" as const, lineHeight: 24 },
    quote: { size: 15, weight: "400" as const, lineHeight: 22 },
    caption: { size: 13, weight: "400" as const, lineHeight: 18 },
  },
  touchTarget: 44,
  muted: "#5E5E64",
  accent: "#1D63D8",
  ink: "#1C1C1E",
  paper: "#FFFFFF",
  canvas: "#F6F5F3",
  line: "#DFDDD7",
  selection: "rgba(29, 99, 216, 0.16)",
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
