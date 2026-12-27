import { View } from "react-native";
import type { ReactNode } from "react";
import { StatusBar } from "expo-status-bar";
import { SafeAreaView } from "react-native-safe-area-context";
import { pageTheme } from "../shared/readingThemes";
import type { ReadingThemeOption } from "../shared/settings";
import { useAppSettings } from "./AppSettingsProvider";
import { ThemeContext, useAppDark, useTheme } from "./ThemeContext";
import { paletteFor, type ThemePalette } from "./tokens";

/** The colors around a page in this theme. */
export function readingPaper(chosen: ReadingThemeOption, dark: boolean): ThemePalette {
  const { id, background, isDark } = pageTheme(chosen, dark);
  const palette = { ...paletteFor(isDark ? "dark" : "light"), paper: background };
  if (id === "paper") return { ...palette, sheet: "#FDF9F0", subtle: "#F0E8D8", bar: "#F0E8D6", pill: "#E2D7C0", line: "#E2D7C3" };
  return id === "quiet" ? { ...palette, sheet: "#32322F", bar: "#2E2D2B" } : palette;
}

/** Carry the open book's page to the controls and sheets over it, and the clock above it.
 * Returning to a list restores the app's own theme without persisting a change. */
export function ReadingPaper({ open, children }: { open: boolean; children: ReactNode }) {
  const app = useTheme();
  const dark = useAppDark();
  const { settings, ready } = useAppSettings();
  const palette = open && ready ? readingPaper(settings.appearance.theme, dark) : app.palette;
  const isDark = palette.mode === "dark";
  return (
    <ThemeContext.Provider value={{ ...app, resolved: palette.mode, palette, isDark }}>
      {/* A book has the whole screen. */}
      <SafeAreaView edges={open ? ["left", "right"] : ["top", "left", "right"]} style={{ flex: 1, backgroundColor: palette.paper }}>
        <StatusBar style={isDark ? "light" : "dark"} />
        {/* Absolute drawers are relative to the inset content, never the status bar. */}
        <View style={{ flex: 1 }}>{children}</View>
      </SafeAreaView>
    </ThemeContext.Provider>
  );
}
