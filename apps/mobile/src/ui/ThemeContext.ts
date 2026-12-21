import { createContext, useContext } from "react";
import { paletteFor, type ResolvedTheme, type ThemeMode, type ThemePalette } from "./tokens";

export interface ThemeContextValue {
  mode: ThemeMode;
  resolved: ResolvedTheme;
  isDark: boolean;
  reducedMotion: boolean;
  palette: ThemePalette;
  setMode: (mode: ThemeMode) => void;
}

const defaultTheme: ThemeContextValue = {
  mode: "light",
  resolved: "light",
  isDark: false,
  reducedMotion: true,
  palette: paletteFor("light"),
  setMode: () => undefined,
};

export const ThemeContext = createContext<ThemeContextValue>(defaultTheme);

export function useTheme(): ThemeContextValue {
  return useContext(ThemeContext);
}
