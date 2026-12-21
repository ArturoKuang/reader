import { View, useColorScheme, type ColorSchemeName } from "react-native";
import type { ReactNode } from "react";
import { StatusBar } from "expo-status-bar";
import { SafeAreaView } from "react-native-safe-area-context";
import { ORIGINAL_ARTICLE_DARK_BACKGROUND, readingThemes } from "../shared/readingThemes";
import { useAppSettings } from "./AppSettingsProvider";
import { ThemeContext, useTheme } from "./ThemeContext";
import { paletteFor, type ReadingThemeId, type ThemePalette } from "./tokens";
import type { LibraryBook } from "../library/catalog";

export function readingPaper(format: LibraryBook["format"] | undefined, id: ReadingThemeId,
  appPalette: ThemePalette, system: ColorSchemeName | null) {
  if (!format) return appPalette;
  const theme = readingThemes[id];
  const article = format === "markdown" || format === "html";
  if (id === "original" && !article) return appPalette;
  const dark = id === "original" ? system === "dark" : theme.isDark;
  const paper = id === "original" && dark ? ORIGINAL_ARTICLE_DARK_BACKGROUND : theme.background;
  return { ...paletteFor(dark ? "dark" : "light"), paper, playerSurface: paper };
}

/** Carry the page through the status bar, player, drawers and bottom safe area.
 * Returning to a list restores the app's own theme without persisting a change. */
export function ReadingPaper({ format, children }: { format?: LibraryBook["format"]; children: ReactNode }) {
  const app = useTheme();
  const { settings, ready } = useAppSettings();
  const palette = readingPaper(ready ? format : undefined, settings.appearance.theme, app.palette, useColorScheme());
  const isDark = palette.mode === "dark";
  return (
    <ThemeContext.Provider value={{ ...app, resolved: palette.mode, palette, isDark }}>
      <SafeAreaView edges={["top", "left", "right"]} style={{ flex: 1, backgroundColor: palette.paper }}>
        <StatusBar style={isDark ? "light" : "dark"} />
        {/* Absolute drawers are relative to the inset content, never the status bar. */}
        <View style={{ flex: 1 }}>{children}</View>
      </SafeAreaView>
    </ThemeContext.Provider>
  );
}
