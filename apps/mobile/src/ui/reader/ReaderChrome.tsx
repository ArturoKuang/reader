import { useEffect, useState, type ReactNode } from "react";
import { Animated, Pressable, StyleSheet, Text, View, type StyleProp, type ViewStyle } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import Svg, { Defs, LinearGradient, Rect, Stop } from "react-native-svg";
import { Glass } from "../Glass";
import { homeKind } from "../homeLayout";
import { Icon, type IconName } from "../Icon";
import { layout, typeRamp } from "../Paper";
import { useTheme } from "../ThemeContext";

/** Something over the page that comes and goes. While it is away it can be neither touched nor heard. */
export function Floating({ shown, from, style, children }: { shown: boolean; from: number; style?: StyleProp<ViewStyle>; children: ReactNode }) {
  const { reducedMotion } = useTheme();
  const [progress] = useState(() => new Animated.Value(shown ? 1 : 0));
  useEffect(() => {
    if (reducedMotion) {
      progress.setValue(shown ? 1 : 0);
      return;
    }
    const motion = Animated.timing(progress, { toValue: shown ? 1 : 0, duration: 260, useNativeDriver: true, isInteraction: false });
    motion.start();
    return () => motion.stop();
  }, [progress, reducedMotion, shown]);
  return (
    <Animated.View pointerEvents={shown ? "box-none" : "none"} accessibilityElementsHidden={!shown}
      importantForAccessibility={shown ? "auto" : "no-hide-descendants"}
      style={[style, { opacity: progress, transform: [{ translateY: progress.interpolate({ inputRange: [0, 1], outputRange: [from, 0] }) }] }]}>
      {children}
    </Animated.View>
  );
}

export interface ReaderActions {
  onContents: () => void;
  /** Absent when there is nothing to read aloud. */
  onListen?: () => void;
  onAppearance: () => void;
  onNotes: () => void;
}

function Tools({ actions, contents }: { actions: ReaderActions; contents: boolean }) {
  const { palette } = useTheme();
  const tools: [id: string, icon: IconName, label: string, press?: () => void][] = [
    ["reader-tool-tts", "listen", "Read Aloud", actions.onListen],
    ["reader-tool-appearance", "type", "Text size and theme", actions.onAppearance],
    ["reader-notes", "note", "Notes in this book", actions.onNotes],
  ];
  if (contents) tools.unshift(["reader-tool-contents", "contents", "Contents, bookmarks and marks", actions.onContents]);
  return tools.map(([id, icon, label, press]) => (
    <Pressable key={id} testID={id} accessibilityRole="button" accessibilityLabel={label} accessibilityState={{ disabled: !press }} disabled={!press}
      onPress={press} style={({ pressed }) => [styles.tool, !press && styles.dim, pressed && styles.pressed]}>
      <Icon name={icon} size={23} color={palette.ink} />
    </Pressable>
  ));
}

/** The way out of the book, its name where there is room for it, and on an iPad its tools. */
export function ReaderBar({ shown, title, backLabel = "Library", onBack, actions }: {
  shown: boolean; title: string; backLabel?: string; onBack: () => void; actions: ReaderActions;
}) {
  const { palette } = useTheme();
  const insets = useSafeAreaInsets();
  const back = (
    <Pressable testID="reader-library" accessibilityRole="button" accessibilityLabel={backLabel} onPress={onBack}
      style={({ pressed }) => [styles.back, pressed && styles.pressed]}>
      <Icon name="back" size={23} color={palette.ink} />
    </Pressable>
  );
  const name = (style: StyleProp<ViewStyle>, text: object) => (
    <Pressable accessibilityRole="button" accessibilityHint="Opens the contents" onPress={actions.onContents} style={style}>
      <Text testID="reader-title" numberOfLines={1} style={[text, { color: palette.ink }]}>{title}</Text>
    </Pressable>
  );
  if (homeKind === "android") {
    return (
      <Floating shown={shown} from={-10} style={[styles.bar, styles.androidBar, { paddingTop: insets.top + 6, backgroundColor: palette.bar }]}>
        {back}
        {name(styles.androidTitle, styles.androidName)}
      </Floating>
    );
  }
  if (homeKind === "ipad") {
    return (
      <Floating shown={shown} from={-10} style={[styles.bar, styles.padBar, { paddingTop: insets.top + 8 }]}>
        <View style={styles.side}><Glass style={styles.round}>{back}</Glass></View>
        <Glass style={styles.padTitle}>{name(styles.padPress, styles.padName)}</Glass>
        <View style={[styles.side, styles.end]}><Glass style={styles.padTools}><Tools actions={actions} contents={false} /></Glass></View>
      </Floating>
    );
  }
  return (
    <Floating shown={shown} from={-10} style={[styles.bar, styles.phoneBar, { paddingTop: insets.top + 6 }]}>
      <Glass style={styles.round}>{back}</Glass>
    </Floating>
  );
}

/** A phone keeps the tools under the thumb. */
export function ReaderDock({ shown, actions }: { shown: boolean; actions: ReaderActions }) {
  const { palette } = useTheme();
  const insets = useSafeAreaInsets();
  if (homeKind === "ipad") return null;
  const tools = <Tools actions={actions} contents />;
  return homeKind === "android" ? (
    <Floating shown={shown} from={16} style={[styles.androidDock, { paddingBottom: insets.bottom + 8, backgroundColor: palette.bar }]}>{tools}</Floating>
  ) : (
    <Floating shown={shown} from={16}><Glass style={styles.dock}>{tools}</Glass></Floating>
  );
}

/** The page fades out under the clock, and further down under the way back. */
export function TopFade({ shown, color }: { shown: boolean; color: string }) {
  const insets = useSafeAreaInsets();
  const fade = (id: string, solid: number, strength: number) => (
    <Svg width="100%" height="100%">
      <Defs>
        <LinearGradient id={id} x1="0" y1="0" x2="0" y2="1">
          <Stop offset={solid} stopColor={color} stopOpacity={strength} />
          <Stop offset="1" stopColor={color} stopOpacity={0} />
        </LinearGradient>
      </Defs>
      <Rect width="100%" height="100%" fill={`url(#${id})`} />
    </Svg>
  );
  const clock = insets.top + 12;
  return (
    <View pointerEvents="none" style={styles.fades}>
      <View style={[styles.fade, { height: clock }]}>{fade("clock", Math.max(0, 1 - 14 / clock), 1)}</View>
      {homeKind === "android" ? null : (
        <Floating shown={shown} from={0} style={[styles.fade, { height: insets.top + 76 }]}>{fade("controls", 0.5, 0.9)}</Floating>
      )}
    </View>
  );
}

/** Where the reader is, in a few words. */
export function PlaceLabel({ text, bookmarked, children }: { text?: string; bookmarked?: boolean; children?: ReactNode }) {
  const { palette } = useTheme();
  return (
    <Glass style={styles.place}>
      {bookmarked ? <Icon name="bookmark" size={13} filled color={palette.rust} /> : null}
      {text ? <Text testID="reader-position" numberOfLines={1} style={[styles.placeText, { color: palette.inkSecondary }]}>{text}</Text> : null}
      {children}
    </Glass>
  );
}

/** A way back that stays a moment: all of it is a button, unless it has something to say first. */
export function Pill({ says, action, testID, actionID, onPress }: {
  says?: string; action: string; testID: string; actionID?: string; onPress: () => void;
}) {
  const { palette } = useTheme();
  const look = [styles.pill, { backgroundColor: palette.accent }];
  const label = <Text numberOfLines={1} style={[styles.pillText, says ? styles.strong : null, { color: palette.accentInk }]}>{action}</Text>;
  if (!says) {
    return (
      <Pressable testID={testID} accessibilityRole="button" accessibilityLiveRegion="polite" onPress={onPress}
        style={({ pressed }) => [look, styles.whole, pressed && styles.pressed]}>{label}</Pressable>
    );
  }
  return (
    <View testID={testID} style={look}>
      <Text accessibilityLiveRegion="polite" numberOfLines={2} style={[styles.pillText, styles.says, { color: palette.accentInk }]}>{says}</Text>
      <Pressable testID={actionID} accessibilityRole="button" accessibilityLabel={action} onPress={onPress} style={({ pressed }) => [styles.action, pressed && styles.pressed]}>{label}</Pressable>
    </View>
  );
}

const styles = StyleSheet.create({
  bar: { position: "absolute", top: 0, left: 0, right: 0, zIndex: 12, flexDirection: "row", alignItems: "center" },
  phoneBar: { paddingHorizontal: 16 },
  padBar: { paddingHorizontal: 24, gap: 16 },
  androidBar: { paddingHorizontal: 4, paddingBottom: 6 },
  side: { flex: 1, flexDirection: "row" },
  end: { justifyContent: "flex-end" },
  round: { borderRadius: 23 },
  back: { width: 46, height: 46, alignItems: "center", justifyContent: "center" },
  padTitle: { borderRadius: 99, flexShrink: 1 },
  padPress: { minHeight: 44, justifyContent: "center", paddingHorizontal: 18 },
  padName: { fontSize: 15, lineHeight: 20, fontWeight: "600" },
  padTools: { flexDirection: "row", borderRadius: 99, paddingHorizontal: 6 },
  androidTitle: { flex: 1, minHeight: 48, justifyContent: "center", paddingHorizontal: 6 },
  androidName: { fontSize: 20, lineHeight: 26 },
  dock: { flexDirection: "row", justifyContent: "space-between", width: 248, paddingHorizontal: 12, paddingVertical: 5, borderRadius: 99 },
  androidDock: { alignSelf: "stretch", flexDirection: "row", justifyContent: "space-between", paddingTop: 8, paddingHorizontal: 28 },
  tool: { width: 46, height: 46, alignItems: "center", justifyContent: "center" },
  dim: { opacity: 0.35 },
  pressed: { opacity: 0.55 },
  fades: { ...StyleSheet.absoluteFill, bottom: undefined, zIndex: 10 },
  fade: { position: "absolute", top: 0, left: 0, right: 0 },
  place: { flexDirection: "row", alignItems: "center", gap: 6, borderRadius: 99, paddingHorizontal: 13, minHeight: 30, maxWidth: "88%" },
  placeText: { ...typeRamp.meta, flexShrink: 1, fontVariant: ["tabular-nums"] },
  pill: { flexDirection: "row", alignItems: "center", borderRadius: 99, maxWidth: "92%", minHeight: layout.target, elevation: 6,
    shadowColor: "#000000", shadowOpacity: 0.2, shadowRadius: 14, shadowOffset: { width: 0, height: 5 } },
  whole: { paddingHorizontal: 19 },
  pillText: { fontSize: 14, lineHeight: 19, fontWeight: "500" },
  says: { flexShrink: 1, paddingLeft: 19, paddingVertical: 8 },
  strong: { fontWeight: "700" },
  action: { minHeight: layout.target, justifyContent: "center", paddingLeft: 14, paddingRight: 19 },
});
