import { useCallback, useEffect, useMemo, useState, type ReactNode } from "react";
import { AccessibilityInfo, useColorScheme } from "react-native";
import AsyncStorage from "@react-native-async-storage/async-storage";
import { paletteFor, type ResolvedTheme, type ThemeMode } from "./tokens";

import { ThemeContext, type ThemeContextValue } from "./ThemeContext";
export { useTheme, type ThemeContextValue } from "./ThemeContext";

const THEME_MODE_KEY = "reader.ui.themeMode";

export function ThemeProvider({ children }: { children: ReactNode }) {
  const system = useColorScheme();
  // One native subscription covers the reader and every row in both word lists.
  // Honor Reduce Motion until the device returns its preference.
  const [reducedMotion, setReducedMotion] = useState(true);
  useEffect(() => {
    let current = true;
    const changes = AccessibilityInfo.addEventListener("reduceMotionChanged", (reduced) => {
      current = false;
      setReducedMotion(reduced);
    });
    void AccessibilityInfo.isReduceMotionEnabled()
      .then((reduced) => { if (current) setReducedMotion(reduced); })
      .catch(() => {});
    return () => {
      current = false;
      changes.remove();
    };
  }, []);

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
      reducedMotion,
      isDark: resolved === "dark",
      palette: paletteFor(resolved),
      setMode,
    }),
    [mode, reducedMotion, resolved, setMode],
  );

  return <ThemeContext.Provider value={value}>{children}</ThemeContext.Provider>;
}
