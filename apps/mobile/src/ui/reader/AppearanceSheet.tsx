import { Pressable, ScrollView, StyleSheet, Switch, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { layout, PaperAction, SectionLabel, typeRamp } from "../Paper";
import { ChoiceRow, ThemeChoices } from "../ThemeChoices";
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

export function AppearanceSheet({
  format,
  appearance,
  currentRotation,
  onChange,
  onRotatePdf,
  onClose,
}: {
  format: BookFileFormat;
  appearance: ReadingAppearance;
  currentRotation?: number;
  onChange: (next: ReadingAppearance) => void;
  onRotatePdf?: (delta: 90 | -90) => void;
  onClose: () => void;
}) {
  const { palette } = useTheme();
  const insets = useSafeAreaInsets();
  const isPdf = format === "pdf";

  const scale = isPdf ? appearance.pdfZoom : appearance.fontScale;
  function adjustScale(direction: -1 | 0 | 1) {
    onChange(isPdf
      ? { ...appearance, pdfZoom: direction === 0 ? 1 : clampPdfZoom(scale + 0.15 * direction) }
      : { ...appearance, fontScale: direction === 0 ? 1 : clampFontScale(scale + 0.1 * direction) });
  }

  return (
    <View testID="appearance-sheet" style={[
      styles.sheet, { backgroundColor: palette.paper, borderColor: palette.line },
    ]}>
      <View style={[styles.header, { borderColor: palette.line }]}>
        <Text accessibilityRole="header" style={[styles.title, { color: palette.ink }]}>Appearance</Text>
        <PaperAction label="Reset" testID="appearance-reset" accessibilityLabel="Reset appearance to defaults"
          onPress={() => onChange(DEFAULT_APPEARANCE)} />
        <PaperAction label="Close appearance settings" testID="appearance-close" iconOnly icon="close" onPress={onClose} />
      </View>
      <ScrollView contentContainerStyle={[styles.content, { paddingBottom: Math.max(insets.bottom, layout.gutter) }]}>
        <View style={[styles.section, { borderColor: palette.line }]}>
          <SectionLabel>Theme</SectionLabel>
          <ThemeChoices value={appearance.theme} testPrefix="appearance-theme"
            onChange={(theme) => onChange({ ...appearance, theme })} />
        </View>
        {isPdf ? (
          <View style={[styles.section, { borderColor: palette.line }]}>
            <SectionLabel>Page layout</SectionLabel>
            <ChoiceRow options={PDF_LAYOUTS} value={appearance.pdfLayout} testPrefix="appearance-pdf-layout"
              onChange={(pdfLayout) => onChange({ ...appearance, pdfLayout })} />
          </View>
        ) : null}

        <View style={[styles.section, { borderColor: palette.line }]}>
          <SectionLabel>{isPdf ? "Zoom" : "Text size"}</SectionLabel>
          <View style={styles.stepper}>
            <PaperAction label={isPdf ? "Zoom out" : "Decrease font size"}
              testID={isPdf ? "appearance-zoom-out" : "appearance-font-smaller"}
              icon="minus" iconOnly onPress={() => adjustScale(-1)} />
            <Pressable
              testID={isPdf ? "appearance-zoom-reset" : "appearance-font-reset"}
              accessibilityRole="button"
              accessibilityLabel={isPdf ? "Reset zoom to fit width" : "Reset font size"}
              accessibilityValue={{ text: `${Math.round(scale * 100)}%` }}
              onPress={() => adjustScale(0)} style={styles.value}
            >
              <Text style={[styles.percentage, { color: palette.ink }]}>{Math.round(scale * 100)}%</Text>
            </Pressable>
            <PaperAction label={isPdf ? "Zoom in" : "Increase font size"}
              testID={isPdf ? "appearance-zoom-in" : "appearance-font-larger"}
              icon="add" iconOnly onPress={() => adjustScale(1)} />
          </View>
        </View>

        {isPdf && onRotatePdf ? (
          <View style={[styles.section, { borderColor: palette.line }]}>
            <SectionLabel>{currentRotation ? `Page rotation · ${currentRotation}°` : "Page rotation"}</SectionLabel>
            <View style={styles.actions}>
              <PaperAction testID="appearance-rotate-left" accessibilityLabel="Rotate page left"
                label="↺ Rotate left" onPress={() => onRotatePdf(-90)} />
              <PaperAction testID="appearance-rotate-right" accessibilityLabel="Rotate page right"
                label="↻ Rotate right" onPress={() => onRotatePdf(90)} />
            </View>
          </View>
        ) : null}

        {!isPdf ? (
          <>
            <View style={[styles.section, { borderColor: palette.line }]}>
              <SectionLabel>Font</SectionLabel>
              <ChoiceRow options={FONT_OPTIONS} value={appearance.font} testPrefix="appearance-font"
                onChange={(font) => onChange({ ...appearance, font })} />
            </View>
            <View style={[styles.section, { borderColor: palette.line }]}>
              <SectionLabel>Line spacing</SectionLabel>
              <ChoiceRow options={SPACING_OPTIONS} value={appearance.lineSpacing} testPrefix="appearance-spacing"
                onChange={(lineSpacing) => onChange({ ...appearance, lineSpacing })} />
            </View>
            <View style={[styles.section, { borderColor: palette.line }]}>
              <SectionLabel>Margins</SectionLabel>
              <ChoiceRow options={MARGIN_OPTIONS} value={appearance.margins} testPrefix="appearance-margins"
                onChange={(margins) => onChange({ ...appearance, margins })} />
            </View>
            <View style={styles.switchRow}>
              <Text style={[typeRamp.body, { flexShrink: 1, color: palette.ink }]}>Justify text</Text>
              <Switch testID="appearance-justify" accessibilityLabel="Justify text" hitSlop={8}
                value={appearance.justify} trackColor={{ true: palette.accent }}
                onValueChange={(justify) => onChange({ ...appearance, justify })} />
            </View>
          </>
        ) : null}
      </ScrollView>
    </View>
  );
}

const styles = StyleSheet.create({
  sheet: { flex: 1, borderLeftWidth: layout.hairline },
  header: {
    flexDirection: "row", alignItems: "center", paddingLeft: layout.gutter, paddingRight: 8,
    minHeight: 56, gap: 6, borderBottomWidth: layout.hairline,
  },
  title: { ...typeRamp.heading, flex: 1 },
  content: { paddingHorizontal: layout.gutter },
  section: { gap: 8, paddingVertical: layout.inset, borderBottomWidth: layout.hairline },
  actions: { flexDirection: "row", flexWrap: "wrap", justifyContent: "space-around", columnGap: layout.gap },
  stepper: { flexDirection: "row", alignItems: "center", justifyContent: "center", gap: layout.gap },
  value: { flexShrink: 1, minWidth: 100, minHeight: layout.target, alignItems: "center", justifyContent: "center" },
  percentage: { ...typeRamp.title, fontVariant: ["tabular-nums"] },
  switchRow: {
    flexDirection: "row", alignItems: "center", justifyContent: "space-between", gap: layout.gap,
    paddingVertical: layout.inset, minHeight: layout.target,
  },
});
