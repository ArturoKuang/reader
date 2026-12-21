import { Pressable, ScrollView, StyleSheet, Text, View, useWindowDimensions } from "react-native";
import { type ThemePalette } from "../tokens";
import { Icon, type IconName } from "../Icon";
import { FolioTicks, layout, typeRamp } from "../Paper";
import { Unfold } from "../CardMotion";

interface ChromeProps {
  palette: ThemePalette;
  paper: string;
}

export function ReaderHeader({ palette, paper, title, position, onBack, backLabel, onNotebook, onTools, toolsOpen, bookmarked }: ChromeProps & {
  title: string; position?: string; onBack: () => void; backLabel?: string; onNotebook: () => void;
  onTools: () => void; toolsOpen: boolean; bookmarked: boolean;
}) {
  const { width, fontScale } = useWindowDimensions();
  return (
    <View style={[styles.row, { backgroundColor: paper }]}>
      <View style={styles.left}>
        <Pressable testID="reader-library" accessibilityRole="button" accessibilityLabel={backLabel ?? "Library"}
          style={styles.button} onPress={onBack}>
          <Icon name="back" size={22} color={palette.accent} />
        </Pressable>
        <Pressable testID="reader-tools" accessibilityRole="button" accessibilityLabel="Reading tools"
          accessibilityState={{ expanded: toolsOpen }} onPress={onTools} style={styles.button}>
          <Icon name={toolsOpen ? "close" : "more"} size={20} color={palette.accent} />
        </Pressable>
      </View>
      <View style={[styles.center, styles.title]}>
        <Text testID="reader-title" accessibilityRole="header" numberOfLines={1}
          style={[typeRamp.folio, { color: palette.ink }]}>{title}</Text>
        {position && <Text testID="reader-position" numberOfLines={1}
          style={[typeRamp.meta, { color: palette.inkSecondary }]}>{position}</Text>}
      </View>
      <Pressable testID="reader-notebook" accessibilityRole="button" accessibilityLabel="Notebook"
        onPress={onNotebook} style={styles.right}>
        {width / fontScale >= 346 && fontScale <= 1.12
          ? <Text style={[typeRamp.label, { color: palette.accent }]}>Notebook</Text>
          : <Icon name="notebook" color={palette.accent} />}
      </Pressable>
      {bookmarked && <View style={styles.ribbon} accessible={false} pointerEvents="none">
        <Icon name="bookmark" size={14} filled color={palette.rust} />
      </View>}
    </View>
  );
}

export function ReaderFolio({ palette, progress, position, onContents, onListen, disabled }: {
  palette: ThemePalette; progress?: number; position: string; onContents: () => void; onListen: () => void; disabled: boolean;
}) {
  const { width, fontScale } = useWindowDimensions();
  return (
    <View style={styles.row}>
      <Pressable accessibilityRole="button" accessibilityLabel="Contents, bookmarks and marks"
        testID="reader-tool-contents" onPress={onContents} style={[styles.left, styles.contents]}>
        <Icon name="contents" size={17} color={palette.muted} />
        {progress !== undefined && width / fontScale > 345 && <FolioTicks palette={palette} progress={progress} />}
      </Pressable>
      <Pressable accessibilityRole="button" accessibilityLabel={position} accessibilityHint="Open contents"
        style={[styles.center, styles.button]} onPress={onContents}>
        <Text numberOfLines={1} testID="reader-position" style={[typeRamp.folio, { color: palette.inkSecondary }]}>{position}</Text>
      </Pressable>
      <Pressable testID="reader-tool-tts" accessibilityRole="button" accessibilityLabel="Read Aloud"
        disabled={disabled} onPress={onListen} style={[styles.right, disabled && styles.dim]}>
        <Icon name="waveform" size={19} color={palette.accent} />
        {width / fontScale >= 310 && fontScale <= 1.12 && <Text style={[typeRamp.label, { color: palette.accent }]}>Listen</Text>}
      </Pressable>
    </View>
  );
}

export function ReaderTools({ palette, paper, open, onClose, tools }: ChromeProps & {
  open: boolean; onClose: () => void;
  tools: { id: string; name: IconName; label: string; onPress: () => void; selected?: boolean; disabled?: boolean }[];
}) {
  const { height } = useWindowDimensions();
  return (
    <>
      {open && <Pressable accessibilityRole="button" accessibilityLabel="Dismiss reading tools"
        onPress={onClose} style={[StyleSheet.absoluteFill, { zIndex: 24 }]} />}
      <Unfold open={open} style={styles.menu}>
        <ScrollView accessibilityViewIsModal style={[styles.menuSurface, {
          maxHeight: Math.max(110, height * 0.55), backgroundColor: paper, borderColor: palette.line,
        }]} keyboardShouldPersistTaps="handled">
          {tools.map(({ id, name, label, onPress, selected, disabled }) => (
            <Pressable testID={"reader-" + id} key={id} accessibilityRole="button"
              accessibilityState={{ selected, disabled }} onPress={onPress} disabled={disabled}
              style={({ pressed }) => [styles.tool, disabled && styles.dim, pressed && { backgroundColor: palette.subtle }]}>
              <Icon name={name} size={19} filled={selected} color={selected ? palette.rust : palette.accent} />
              <Text style={[typeRamp.body, { flexShrink: 1, color: palette.ink }]}>{label}</Text>
            </Pressable>
          ))}
        </ScrollView>
      </Unfold>
    </>
  );
}

const styles = StyleSheet.create({
  row: { minHeight: 46, alignItems: "center", flexDirection: "row", paddingHorizontal: 6 },
  left: { alignItems: "center", flexDirection: "row", width: 88, minHeight: layout.target },
  right: { alignItems: "center", flexDirection: "row", justifyContent: "flex-end", gap: 6,
    width: 88, paddingRight: 10, minHeight: layout.target },
  contents: { paddingLeft: 9, gap: 6 },
  center: { flex: 1, marginHorizontal: 3 },
  title: { alignItems: "center" },
  button: { minWidth: layout.target, minHeight: layout.target, alignItems: "center", justifyContent: "center" },
  ribbon: { position: "absolute", left: 38, top: 0 },
  menu: { position: "absolute", left: 2, top: 0, zIndex: 25, width: "85%", maxWidth: 298 },
  menuSurface: { marginHorizontal: 10, marginBottom: 12, paddingVertical: 5, borderRadius: layout.radius,
    borderWidth: layout.hairline, elevation: 4, shadowColor: "#16221E", shadowOpacity: 0.12,
    shadowRadius: 8, shadowOffset: { width: 0, height: 4 } },
  tool: { minHeight: 48, paddingHorizontal: layout.inset, flexDirection: "row", alignItems: "center", gap: layout.gap },
  dim: { opacity: 0.45 },
});
