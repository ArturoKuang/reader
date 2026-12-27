import type { ReadingThemeOption } from "./settings";

export interface ReadingThemeSpec {
  id: ReadingThemeOption;
  label: string;
  background: string;
  canvas: string;
  ink: string;
  secondary: string;
  line: string;
  codeBg: string;
  link: string;
  isDark: boolean;
}

export const readingThemes: Record<ReadingThemeOption, ReadingThemeSpec> = {
  original: {
    id: "original",
    label: "Original",
    background: "#FFFFFF",
    canvas: "#EDEDEA",
    ink: "#23221F",
    secondary: "#6B6A66",
    line: "#E4E3DF",
    codeBg: "#F6F6F4",
    link: "#1F6FD0",
    isDark: false,
  },
  paper: {
    id: "paper",
    label: "Paper",
    background: "#F8F2E4",
    canvas: "#EFE7D6",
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
    background: "#262625",
    canvas: "#1F1F1E",
    ink: "#DCD9D3",
    secondary: "#A6A39D",
    line: "#3F3E3A",
    codeBg: "#30302E",
    link: "#7DB2F5",
    isDark: true,
  },
  night: {
    id: "night",
    label: "Night",
    background: "#191918",
    canvas: "#0F0F0E",
    ink: "#E9E7E2",
    secondary: "#A6A39D",
    line: "#343330",
    codeBg: "#232322",
    link: "#5B9FF0",
    isDark: true,
  },
};

/** The theme a page is shown in. "Original" follows the app into the dark. */
export function pageTheme(chosen: ReadingThemeOption, dark: boolean): ReadingThemeSpec {
  return readingThemes[chosen === "original" && dark ? "night" : chosen];
}
