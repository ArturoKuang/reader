import { forwardRef, type ComponentRef, type ReactNode } from "react";
import {
  Platform, Pressable, StyleSheet, Text, TextInput, View, useWindowDimensions,
  type TextInputProps, type TextStyle,
} from "react-native";
import { Icon, type IconName } from "./Icon";
import { useTheme } from "./ThemeContext";
import { tokens, type ThemePalette } from "./tokens";
import { serif, serifStrong } from "./typography";

// Mobile roles compose the shared scale. Never bake colors into typography.
// Serif is for the book: its title, its words, and what it is about. The rest is the phone's own type.
const android = Platform.OS === "android";
export const typeRamp = {
  display: android ? { fontSize: 30, lineHeight: 38, fontWeight: "400" } : { fontSize: 33, lineHeight: 40, fontWeight: "700", letterSpacing: -0.6 },
  heading: android ? { fontSize: 22, lineHeight: 28, fontWeight: "400" } : { fontSize: 20, lineHeight: 26, fontWeight: "600", letterSpacing: -0.3 },
  title: { fontSize: 17, lineHeight: 23, fontWeight: "600" },
  book: { fontFamily: serif, fontSize: 19, lineHeight: 24, fontWeight: serifStrong },
  passage: { fontFamily: serif, fontSize: 18, lineHeight: 26 },
  folio: { fontSize: 15, lineHeight: 20 },
  body: { fontSize: tokens.type.body.size, lineHeight: 23 },
  label: { fontSize: 14, lineHeight: 19, fontWeight: "600" },
  meta: { fontSize: tokens.type.caption.size, lineHeight: tokens.type.caption.lineHeight },
  kicker: { fontSize: 13, lineHeight: 18, fontWeight: "600" },
} satisfies Record<string, TextStyle>;

export const layout = {
  gutter: 22, gap: tokens.space[2], inset: tokens.space[3], radius: tokens.radius.card,
  target: tokens.touchTarget, hairline: StyleSheet.hairlineWidth, maxWidth: 720,
};

export function PaperAction({ label, accessibilityLabel, icon, iconOnly, onPress, disabled, selected, color, testID }: {
  label: string; accessibilityLabel?: string; icon?: IconName; iconOnly?: boolean; onPress: () => void;
  disabled?: boolean; selected?: boolean; color?: string; testID?: string;
}) {
  const { palette } = useTheme();
  const tint = color ?? (selected ? palette.rust : palette.accent);
  return (
    <Pressable testID={testID} accessibilityRole="button" accessibilityLabel={accessibilityLabel ?? label}
      accessibilityState={{ selected, disabled }} disabled={disabled} onPress={onPress}
      style={({ pressed }) => [styles.action, { opacity: disabled ? 0.48 : pressed ? 0.62 : 1 }]}>
      {icon && <Icon name={icon} color={tint} size={iconOnly ? 21 : 17} />}
      {(!iconOnly || !icon) && <Text style={[typeRamp.label, styles.wrap, { color: tint }]}>{label}</Text>}
    </Pressable>
  );
}

export function PaperHeader({ title, onBack, backLabel = "Back", backTestID, trailing }: {
  title: string; onBack: () => void; backLabel?: string; backTestID?: string; trailing?: ReactNode;
}) {
  const { palette } = useTheme();
  const { fontScale, width } = useWindowDimensions();
  const stack = width / fontScale < 330;
  const heading = <Text numberOfLines={2} accessibilityRole="header" style={[typeRamp.heading, styles.heading, { color: palette.ink }]}>{title}</Text>;
  return (
    <View style={[styles.header, { backgroundColor: palette.paper }]}>
      <View style={styles.row}>
        <View style={styles.leading}>
          <PaperAction label={backLabel} testID={backTestID} icon="back" iconOnly onPress={onBack} />
        </View>
        {!stack && heading}
        <View style={styles.trailing}>{trailing}</View>
      </View>
      {stack && heading}
    </View>
  );
}

/** The name of one of the app's places, with what can be done there. */
export function PageTitle({ title, children }: { title: string; children?: ReactNode }) {
  const { palette } = useTheme();
  return (
    <View style={styles.pageTitle}>
      <Text accessibilityRole="header" style={[typeRamp.display, { color: palette.ink }]}>{title}</Text>
      <View style={styles.pageActions}>{children}</View>
    </View>
  );
}

export function SectionLabel({ children }: { children: ReactNode }) {
  const { palette } = useTheme();
  return <Text accessibilityRole="header" style={[typeRamp.kicker, { color: palette.muted }]}>{children}</Text>;
}

export const PaperField = forwardRef<ComponentRef<typeof TextInput>, TextInputProps>(function PaperField({ style, ...props }, ref) {
  const { palette } = useTheme();
  return (
    <View style={[styles.field, { backgroundColor: palette.subtle }]}>
      <Icon name="search" size={18} color={palette.muted} />
      <TextInput ref={ref} placeholderTextColor={palette.muted} selectionColor={palette.accent}
        autoCapitalize="none" autoCorrect={false} clearButtonMode="while-editing"
        style={[styles.input, { color: palette.ink }, style]} {...props} />
    </View>
  );
});

export function FolioTicks({ progress, palette: custom }: { progress: number; palette?: ThemePalette }) {
  const theme = useTheme();
  const palette = custom ?? theme.palette;
  const active = Math.round(Math.min(1, Math.max(0, progress)) * 8);
  return (
    <View style={styles.ticks} accessible={false} importantForAccessibility="no-hide-descendants">
      {Array.from({ length: 9 }, (_, index) => (
        <View key={index} style={{
          width: 2, height: index === active ? 13 : 6, borderRadius: 1,
          backgroundColor: index === active ? palette.rust : index < active ? palette.muted : palette.line,
        }} />
      ))}
    </View>
  );
}

const styles = StyleSheet.create({
  pageTitle: { flexDirection: "row", alignItems: "center", justifyContent: "space-between", minHeight: 48, marginBottom: 14 },
  pageActions: { flexDirection: "row", alignItems: "center", marginRight: -8 },
  header: { paddingHorizontal: 10, paddingBottom: 4 },
  row: { flexDirection: "row", alignItems: "center", minHeight: 52, gap: 4 },
  leading: { flex: 1, minWidth: layout.target, alignItems: "flex-start" },
  trailing: { flex: 1, minWidth: layout.target, flexDirection: "row", justifyContent: "flex-end", flexWrap: "wrap" },
  heading: { textAlign: "center", flexShrink: 1 },
  action: { minHeight: layout.target, minWidth: layout.target, alignItems: "center", justifyContent: "center", flexDirection: "row", gap: 5 },
  wrap: { flexShrink: 1 },
  field: { flexDirection: "row", alignItems: "center", paddingHorizontal: 12, gap: 8, borderRadius: 10 },
  input: { flex: 1, minHeight: layout.target, fontSize: typeRamp.body.fontSize, paddingVertical: 6, paddingHorizontal: 0 },
  ticks: { flexDirection: "row", width: 56, height: 14, justifyContent: "space-between", alignItems: "center" },
});
