import type { ReactNode } from "react";
import { StyleSheet, View, type StyleProp, type ViewStyle } from "react-native";
import { GlassView, isLiquidGlassAvailable } from "expo-glass-effect";
import { useTheme } from "./ThemeContext";

const liquid = isLiquidGlassAvailable();

/** A control that floats over the page: real glass on an iPhone that has it, paper elsewhere. */
export function Glass({ style, children }: { style?: StyleProp<ViewStyle>; children: ReactNode }) {
  const { palette, resolved } = useTheme();
  if (liquid) {
    // Clear glass takes the color of what is under it, and a white page under a dark app would hide the icons.
    return <GlassView isInteractive colorScheme={resolved} tintColor={`${palette.sheet}CC`} style={style}>{children}</GlassView>;
  }
  return <View style={[styles.paper, { backgroundColor: palette.paper, borderColor: palette.line }, style]}>{children}</View>;
}

const styles = StyleSheet.create({
  paper: {
    borderWidth: StyleSheet.hairlineWidth, elevation: 4,
    shadowColor: "#000000", shadowOpacity: 0.14, shadowRadius: 12, shadowOffset: { width: 0, height: 4 },
  },
});
