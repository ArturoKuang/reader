import { Pressable, StyleSheet, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import Svg, { Defs, LinearGradient, Rect, Stop } from "react-native-svg";
import { Glass } from "./Glass";
import { homeKind, TAB_BAR } from "./homeLayout";
import { Icon, type IconName } from "./Icon";
import type { HomeTab } from "./navigation";
import { useTheme } from "./ThemeContext";

const TABS: { id: HomeTab; label: string; icon: IconName }[] = [
  { id: "library", label: "Library", icon: "library" },
  { id: "notes", label: "Notes", icon: "note" },
  { id: "search", label: "Search", icon: "search" },
];

/** The three places of the app, where each platform keeps its own. */
export function HomeTabs({ tab, onTab }: { tab: HomeTab; onTab: (tab: HomeTab) => void }) {
  const { palette } = useTheme();
  const insets = useSafeAreaInsets();
  const button = (id: HomeTab, label: string) => ({
    testID: `tab-${id}`, accessibilityRole: "tab" as const, accessibilityLabel: label,
    accessibilityState: { selected: tab === id }, onPress: () => onTab(id),
  });

  if (homeKind === "android") {
    return (
      <View accessibilityRole="tablist" style={[styles.bar, { height: TAB_BAR + insets.bottom, paddingBottom: insets.bottom, backgroundColor: palette.bar }]}>
        {TABS.map(({ id, label, icon }) => {
          const here = tab === id;
          return (
            <Pressable key={id} {...button(id, label)} style={styles.barTab}>
              <View style={styles.barIcon}>
                {/* Android squares off the corners of a view that changes colour. */}
                <View style={[styles.pill, { backgroundColor: palette.pill, opacity: here ? 1 : 0 }]} />
                <Icon name={icon} size={23} color={here ? palette.ink : palette.muted} />
              </View>
              <Text maxFontSizeMultiplier={1.3} style={[styles.barLabel, { color: here ? palette.ink : palette.muted, fontWeight: here ? "700" : "500" }]}>{label}</Text>
            </Pressable>
          );
        })}
      </View>
    );
  }

  if (homeKind === "ipad") {
    return (
      <View pointerEvents="box-none" style={styles.top}>
        <Glass style={styles.row}>
          {TABS.map(({ id, label }) => (
            <Pressable key={id} {...button(id, label)} style={[styles.padTab, tab === id && { backgroundColor: palette.pill }]}>
              <Text style={[styles.padLabel, { color: tab === id ? palette.rust : palette.ink }]}>{label}</Text>
            </Pressable>
          ))}
        </Glass>
      </View>
    );
  }

  if (tab === "search") return null; // The field takes this row.
  return (
    <>
      <PageFade />
      <View pointerEvents="box-none" style={[styles.floating, { bottom: floatingBottom(insets.bottom) }]}>
        <Glass style={styles.row}>
          {TABS.slice(0, 2).map(({ id, label, icon }) => {
            const color = tab === id ? palette.rust : palette.ink;
            return (
              <Pressable key={id} {...button(id, label)} style={[styles.tab, tab === id && { backgroundColor: `${palette.ink}14` }]}>
                <Icon name={icon} size={24} color={color} />
                <Text maxFontSizeMultiplier={1.3} style={[styles.tabLabel, { color }]}>{label}</Text>
              </Pressable>
            );
          })}
        </Glass>
        <Glass style={styles.round}>
          <Pressable {...button("search", "Search")} style={styles.roundButton}>
            <Icon name="search" size={24} color={palette.ink} />
          </Pressable>
        </Glass>
      </View>
    </>
  );
}

/** How far the floating row is from the bottom of the screen. */
export function floatingBottom(inset: number): number {
  return Math.max(inset - 10, 14);
}

/** The page fades out behind the floating row, so its words never run into the buttons. */
export function PageFade() {
  const { palette } = useTheme();
  const insets = useSafeAreaInsets();
  return (
    <View pointerEvents="none" style={[styles.fade, { height: insets.bottom + 92 }]}>
      <Svg width="100%" height="100%">
        <Defs>
          <LinearGradient id="fade" x1="0" y1="0" x2="0" y2="1">
            <Stop offset="0" stopColor={palette.paper} stopOpacity={0} />
            <Stop offset="0.7" stopColor={palette.paper} stopOpacity={0.94} />
          </LinearGradient>
        </Defs>
        <Rect width="100%" height="100%" fill="url(#fade)" />
      </Svg>
    </View>
  );
}

const styles = StyleSheet.create({
  bar: { position: "absolute", left: 0, right: 0, bottom: 0, paddingTop: 10, paddingHorizontal: 12, flexDirection: "row" },
  barTab: { flex: 1, alignItems: "center", gap: 3 },
  barIcon: { width: 60, height: 32, alignItems: "center", justifyContent: "center" },
  pill: { ...StyleSheet.absoluteFill, borderRadius: 16 },
  barLabel: { fontSize: 12, lineHeight: 16 },
  top: { position: "absolute", top: 12, left: 0, right: 0, alignItems: "center" },
  floating: { position: "absolute", left: 20, right: 20, flexDirection: "row", alignItems: "center", justifyContent: "space-between" },
  row: { flexDirection: "row", borderRadius: 99, padding: 4 },
  tab: { alignItems: "center", paddingTop: 5, paddingBottom: 4, paddingHorizontal: 24, borderRadius: 99, minHeight: 46 },
  tabLabel: { fontSize: 10.5, lineHeight: 13, fontWeight: "600" },
  padTab: { paddingVertical: 11, paddingHorizontal: 22, borderRadius: 99 },
  padLabel: { fontSize: 15, lineHeight: 20, fontWeight: "600" },
  round: { borderRadius: 27 },
  roundButton: { width: 54, height: 54, alignItems: "center", justifyContent: "center" },
  fade: { position: "absolute", left: 0, right: 0, bottom: 0 },
});
