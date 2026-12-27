import { createContext, useContext } from "react";
import { useColorScheme } from "react-native";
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

/** Whether the app is dark, whatever the open book's page looks like. */
export function useAppDark(): boolean {
  const { mode } = useTheme();
  const system = useColorScheme();
  return (mode === "system" ? system : mode) === "dark";
}
