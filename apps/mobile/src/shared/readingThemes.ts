import type { ReadingThemeOption } from "./settings";

// The original article stylesheet follows the system color scheme.
export const ORIGINAL_ARTICLE_DARK_BACKGROUND = "#1E1E1E";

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
    background: "#FCFBF8",
    canvas: "#F6F5F3",
    ink: "#252B29",
    secondary: "#525258",
    line: "#E5E3DF",
    codeBg: "#F4F3EF",
    link: "#235E59",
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
    background: "#1F2329",
    canvas: "#181B20",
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
    canvas: "#0C0C0E",
    ink: "#E6E6EA",
    secondary: "#9898A2",
    line: "#2C2C32",
    codeBg: "#1E1E24",
    link: "#60A5FA",
    isDark: true,
  },
};
