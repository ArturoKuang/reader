import type { ReactNode } from "react";
import { Pressable, StyleSheet, Switch, Text, View } from "react-native";
import type { BookFileFormat } from "../../contract/bookIdentity";
import {
  clampFontScale,
  clampPdfZoom,
  DEFAULT_APPEARANCE,
  type PdfLayoutOption,
  type ReadingAppearance,
  type ReadingFontOption,
  type ReadingLineSpacing,
  type ReadingMarginOption,
} from "../../shared/settings";
import { Icon } from "../Icon";
import { layout, PaperAction, typeRamp } from "../Paper";
import { PaperSheet } from "../PaperSheet";
import { ChoiceRow, ThemeChoices } from "../ThemeChoices";
import { useTheme } from "../ThemeContext";

const FONT_OPTIONS: { id: ReadingFontOption; label: string }[] = [
  { id: "original", label: "Original" },
  { id: "serif", label: "Serif" },
  { id: "charter", label: "Charter" },
  { id: "sans", label: "Sans" },
  { id: "mono", label: "Mono" },
];
const SPACING_OPTIONS: { id: ReadingLineSpacing; label: string }[] = [
  { id: "tight", label: "Tight" },
  { id: "comfortable", label: "Comfortable" },
  { id: "loose", label: "Loose" },
];
const MARGIN_OPTIONS: { id: ReadingMarginOption; label: string }[] = [
  { id: "narrow", label: "Narrow" },
  { id: "normal", label: "Normal" },
  { id: "wide", label: "Wide" },
];
const PDF_LAYOUTS: { id: PdfLayoutOption; label: string }[] = [
  { id: "continuous", label: "Continuous" },
  { id: "single", label: "Single page" },
];

/** How the page looks. Half of it stays in view, so each choice shows at once. */
export function AppearanceSheet({
  format,
  appearance,
  currentRotation,
  onChange,
  onRotatePdf,
  onPace,
  onClose,
}: {
  format: BookFileFormat;
  appearance: ReadingAppearance;
  currentRotation?: number;
  onChange: (next: ReadingAppearance) => void;
  onRotatePdf?: (delta: 90 | -90) => void;
  /** Starts the Silent Pacer. Absent for a book it cannot follow. */
  onPace?: () => void;
  onClose: () => void;
}) {
  const { palette } = useTheme();
  const isPdf = format === "pdf";

  const scale = isPdf ? appearance.pdfZoom : appearance.fontScale;
  function adjustScale(direction: -1 | 0 | 1) {
    onChange(isPdf
      ? { ...appearance, pdfZoom: direction === 0 ? 1 : clampPdfZoom(scale + 0.15 * direction) }
      : { ...appearance, fontScale: direction === 0 ? 1 : clampFontScale(scale + 0.1 * direction) });
  }

  return (
    <PaperSheet name="appearance" title={isPdf ? "Page and theme" : "Text size and theme"} half onClose={onClose}
      actions={<PaperAction label="Reset" testID="appearance-reset" accessibilityLabel="Reset appearance to defaults"
        color={palette.muted} onPress={() => onChange(DEFAULT_APPEARANCE)} />}>
      <ThemeChoices value={appearance.theme} testPrefix="appearance-theme" onChange={(theme) => onChange({ ...appearance, theme })} />
      <View style={[styles.stepper, { backgroundColor: palette.subtle }]}>
        <PaperAction label={isPdf ? "Zoom out" : "Decrease font size"} testID={isPdf ? "appearance-zoom-out" : "appearance-font-smaller"}
          icon="minus" iconOnly onPress={() => adjustScale(-1)} />
        <Pressable
          testID={isPdf ? "appearance-zoom-reset" : "appearance-font-reset"}
          accessibilityRole="button"
          accessibilityLabel={isPdf ? "Reset zoom to fit width" : "Reset font size"}
          accessibilityValue={{ text: `${Math.round(scale * 100)}%` }}
          onPress={() => adjustScale(0)} style={styles.value}
        >
          <Text style={[typeRamp.label, styles.percentage, { color: palette.ink }]}>{isPdf ? "Zoom" : "Text size"} {Math.round(scale * 100)}%</Text>
        </Pressable>
        <PaperAction label={isPdf ? "Zoom in" : "Increase font size"} testID={isPdf ? "appearance-zoom-in" : "appearance-font-larger"}
          icon="add" iconOnly onPress={() => adjustScale(1)} />
      </View>

      {isPdf ? (
        <Setting name="Pages">
          <ChoiceRow options={PDF_LAYOUTS} value={appearance.pdfLayout} testPrefix="appearance-pdf-layout"
            onChange={(pdfLayout) => onChange({ ...appearance, pdfLayout })} />
        </Setting>
      ) : (
        <>
          <Setting name="Font">
            <ChoiceRow options={FONT_OPTIONS} value={appearance.font} testPrefix="appearance-font"
              onChange={(font) => onChange({ ...appearance, font })} />
          </Setting>
          <Setting name="Line spacing">
            <ChoiceRow options={SPACING_OPTIONS} value={appearance.lineSpacing} testPrefix="appearance-spacing"
              onChange={(lineSpacing) => onChange({ ...appearance, lineSpacing })} />
          </Setting>
          <Setting name="Margins">
            <ChoiceRow options={MARGIN_OPTIONS} value={appearance.margins} testPrefix="appearance-margins"
              onChange={(margins) => onChange({ ...appearance, margins })} />
          </Setting>
          <View style={styles.row}>
            <Text style={[typeRamp.body, styles.grow, { color: palette.ink }]}>Justify text</Text>
            <Switch testID="appearance-justify" accessibilityLabel="Justify text" hitSlop={8} style={styles.switch}
              value={appearance.justify} trackColor={{ true: palette.accent }}
              onValueChange={(justify) => onChange({ ...appearance, justify })} />
          </View>
        </>
      )}
      {isPdf && onRotatePdf ? (
        <Setting name={currentRotation ? `This page, turned ${currentRotation}°` : "This page"}>
          <View style={styles.actions}>
            <PaperAction testID="appearance-rotate-left" accessibilityLabel="Rotate page left" label="↺ Turn left" onPress={() => onRotatePdf(-90)} />
            <PaperAction testID="appearance-rotate-right" accessibilityLabel="Rotate page right" label="↻ Turn right" onPress={() => onRotatePdf(90)} />
          </View>
        </Setting>
      ) : null}
      {onPace ? (
        <Pressable testID="reader-pacer-toggle" accessibilityRole="button" accessibilityLabel="Silent Pacer" onPress={onPace}
          style={({ pressed }) => [styles.row, pressed && styles.pressed]}>
          <View style={styles.grow}>
            <Text style={[typeRamp.body, { color: palette.ink }]}>Silent Pacer</Text>
            <Text style={[typeRamp.meta, { color: palette.muted }]}>Moves along the lines at your reading speed</Text>
          </View>
          <Icon name="next" size={18} color={palette.muted} />
        </Pressable>
      ) : null}
    </PaperSheet>
  );
}

function Setting({ name, children }: { name: string; children: ReactNode }) {
  const { palette } = useTheme();
  return (
    <View style={styles.setting}>
      <Text accessibilityRole="header" style={[typeRamp.meta, { color: palette.muted }]}>{name}</Text>
      {children}
    </View>
  );
}

const styles = StyleSheet.create({
  setting: { gap: 7, marginTop: 7 },
  stepper: { flexDirection: "row", alignItems: "center", justifyContent: "space-between", borderRadius: 12, paddingHorizontal: 6, marginTop: 5 },
  value: { flex: 1, minHeight: layout.target, alignItems: "center", justifyContent: "center" },
  percentage: { fontVariant: ["tabular-nums"] },
  actions: { flexDirection: "row", flexWrap: "wrap", gap: 18 },
  row: { flexDirection: "row", alignItems: "center", gap: layout.gap, minHeight: 52, marginTop: 4 },
  grow: { flex: 1 },
  switch: { alignSelf: "center" },
  pressed: { opacity: 0.6 },
});
