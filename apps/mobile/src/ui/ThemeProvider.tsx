import { createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode } from "react";
import { useColorScheme } from "react-native";
import AsyncStorage from "@react-native-async-storage/async-storage";
import { paletteFor, type ResolvedTheme, type ThemeMode, type ThemePalette } from "./tokens";

const THEME_MODE_KEY = "reader.ui.themeMode";

export interface ThemeContextValue {
  mode: ThemeMode;
  resolved: ResolvedTheme;
  isDark: boolean;
  palette: ThemePalette;
  setMode: (mode: ThemeMode) => void;
}

const defaultTheme: ThemeContextValue = {
  mode: "light",
  resolved: "light",
  isDark: false,
  palette: paletteFor("light"),
  setMode: () => undefined,
};

const ThemeContext = createContext<ThemeContextValue>(defaultTheme);

export function useTheme(): ThemeContextValue {
  return useContext(ThemeContext);
}

export function ThemeProvider({ children }: { children: ReactNode }) {
  const system = useColorScheme();
  const [mode, setModeState] = useState<ThemeMode>("system");

  useEffect(() => {
    let cancelled = false;
    void AsyncStorage.getItem(THEME_MODE_KEY)
      .then((raw) => {
        if (cancelled) return;
        if (raw === "light" || raw === "dark" || raw === "system") {
          setModeState(raw);
        }
      })
      .catch(() => {});
    return () => {
      cancelled = true;
    };
  }, []);

  const setMode = useCallback((next: ThemeMode) => {
    setModeState(next);
    void AsyncStorage.setItem(THEME_MODE_KEY, next).catch(() => {});
  }, []);

  const resolved: ResolvedTheme = mode === "system" ? (system === "dark" ? "dark" : "light") : mode;

  const value = useMemo<ThemeContextValue>(
    () => ({
      mode,
      resolved,
      isDark: resolved === "dark",
      palette: paletteFor(resolved),
      setMode,
    }),
    [mode, resolved, setMode],
  );

  return <ThemeContext.Provider value={value}>{children}</ThemeContext.Provider>;
}
