import { Pressable, ScrollView, StyleSheet, Switch, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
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
  type ReadingThemeOption,
} from "../../shared/settings";
import { useTheme } from "../ThemeProvider";
import { readingThemes, tokens } from "../tokens";

const THEME_OPTIONS: ReadingThemeOption[] = ["original", "paper", "quiet", "night"];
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

  return (
    <View style={styles.overlay} pointerEvents="box-none">
      <Pressable
        testID="appearance-sheet-backdrop"
        accessibilityLabel="Dismiss appearance settings"
        onPress={onClose}
        style={[styles.backdrop, { backgroundColor: palette.backdrop }]}
      />
      <View
        testID="appearance-sheet"
        style={[
          styles.sheet,
          { backgroundColor: palette.paper, borderTopColor: palette.line, paddingBottom: Math.max(insets.bottom, 16) },
        ]}
      >
        <View style={[styles.handle, { backgroundColor: palette.line }]} />
        <View style={styles.header}>
          <Text style={[styles.title, { color: palette.ink }]}>Appearance</Text>
          <Pressable
            testID="appearance-reset"
            accessibilityRole="button"
            accessibilityLabel="Reset appearance to defaults"
            onPress={() => onChange(DEFAULT_APPEARANCE)}
            style={styles.resetBtn}
          >
            <Text style={[styles.resetLabel, { color: palette.accent }]}>Reset</Text>
          </Pressable>
        </View>

        <ScrollView contentContainerStyle={styles.content}>
          <Text style={[styles.sectionLabel, { color: palette.inkSecondary }]}>Theme</Text>
          <View style={styles.row}>
            {THEME_OPTIONS.map((themeId) => {
              const spec = readingThemes[themeId];
              const active = appearance.theme === themeId;
              return (
                <Pressable
                  key={themeId}
                  testID={`appearance-theme-${themeId}`}
                  accessibilityRole="button"
                  accessibilityState={{ selected: active }}
                  accessibilityLabel={`${spec.label} theme`}
                  onPress={() => onChange({ ...appearance, theme: themeId })}
                  style={[
                    styles.themeSwatch,
                    {
                      backgroundColor: spec.background,
                      borderColor: active ? palette.accent : spec.line,
                      borderWidth: active ? 2 : 1,
                    },
                  ]}
                >
                  <Text style={[styles.themeLabel, { color: spec.ink }]}>{spec.label}</Text>
                </Pressable>
              );
            })}
          </View>

          {isPdf ? (
            <>
              <Text style={[styles.sectionLabel, { color: palette.inkSecondary }]}>Page layout</Text>
              <View style={styles.row}>
                {PDF_LAYOUTS.map((option) => {
                  const active = appearance.pdfLayout === option.id;
                  return (
                    <Pressable
                      key={option.id}
                      testID={`appearance-pdf-layout-${option.id}`}
                      accessibilityRole="button"
                      accessibilityState={{ selected: active }}
                      onPress={() => onChange({ ...appearance, pdfLayout: option.id })}
                      style={[
                        styles.segment,
                        {
                          backgroundColor: active ? palette.ink : palette.subtle,
                          borderColor: active ? palette.ink : palette.line,
                        },
                      ]}
                    >
                      <Text style={[styles.segmentLabel, { color: active ? palette.paper : palette.ink }]}>
                        {option.label}
                      </Text>
                    </Pressable>
                  );
                })}
              </View>

              <Text style={[styles.sectionLabel, { color: palette.inkSecondary }]}>Zoom</Text>
              <View style={styles.stepperRow}>
                <Pressable
                  testID="appearance-zoom-out"
                  accessibilityRole="button"
                  accessibilityLabel="Zoom out"
                  onPress={() => onChange({ ...appearance, pdfZoom: clampPdfZoom(appearance.pdfZoom - 0.15) })}
                  style={[styles.stepButton, { backgroundColor: palette.subtle }]}
                >
                  <Text style={[styles.stepText, { color: palette.ink }]}>−</Text>
                </Pressable>
                <Pressable
                  testID="appearance-zoom-reset"
                  accessibilityRole="button"
                  accessibilityLabel="Reset zoom to fit width"
                  onPress={() => onChange({ ...appearance, pdfZoom: 1.0 })}
                  style={styles.valueBadge}
                >
                  <Text style={[styles.valueText, { color: palette.ink }]}>
                    {Math.round(appearance.pdfZoom * 100)}%
                  </Text>
                </Pressable>
                <Pressable
                  testID="appearance-zoom-in"
                  accessibilityRole="button"
                  accessibilityLabel="Zoom in"
                  onPress={() => onChange({ ...appearance, pdfZoom: clampPdfZoom(appearance.pdfZoom + 0.15) })}
                  style={[styles.stepButton, { backgroundColor: palette.subtle }]}
                >
                  <Text style={[styles.stepText, { color: palette.ink }]}>+</Text>
                </Pressable>
              </View>

              {onRotatePdf ? (
                <>
                  <Text style={[styles.sectionLabel, { color: palette.inkSecondary }]}>
                    Page rotation{currentRotation ? ` · ${currentRotation}°` : ""}
                  </Text>
                  <View style={styles.row}>
                    <Pressable
                      testID="appearance-rotate-left"
                      accessibilityRole="button"
                      accessibilityLabel="Rotate page left"
                      onPress={() => onRotatePdf(-90)}
                      style={[styles.segment, { backgroundColor: palette.subtle, borderColor: palette.line }]}
                    >
                      <Text style={[styles.segmentLabel, { color: palette.ink }]}>↺ Rotate left</Text>
                    </Pressable>
                    <Pressable
                      testID="appearance-rotate-right"
                      accessibilityRole="button"
                      accessibilityLabel="Rotate page right"
                      onPress={() => onRotatePdf(90)}
                      style={[styles.segment, { backgroundColor: palette.subtle, borderColor: palette.line }]}
                    >
                      <Text style={[styles.segmentLabel, { color: palette.ink }]}>↻ Rotate right</Text>
                    </Pressable>
                  </View>
                </>
              ) : null}
            </>
          ) : (
            <>
              <Text style={[styles.sectionLabel, { color: palette.inkSecondary }]}>Text size</Text>
              <View style={styles.stepperRow}>
                <Pressable
                  testID="appearance-font-smaller"
                  accessibilityRole="button"
                  accessibilityLabel="Decrease font size"
                  onPress={() => onChange({ ...appearance, fontScale: clampFontScale(appearance.fontScale - 0.1) })}
                  style={[styles.stepButton, { backgroundColor: palette.subtle }]}
                >
                  <Text style={[styles.stepText, { color: palette.ink }]}>A−</Text>
                </Pressable>
                <Pressable
                  testID="appearance-font-reset"
                  accessibilityRole="button"
                  accessibilityLabel="Reset font size"
                  onPress={() => onChange({ ...appearance, fontScale: 1.0 })}
                  style={styles.valueBadge}
                >
                  <Text style={[styles.valueText, { color: palette.ink }]}>
                    {Math.round(appearance.fontScale * 100)}%
                  </Text>
                </Pressable>
                <Pressable
                  testID="appearance-font-larger"
                  accessibilityRole="button"
                  accessibilityLabel="Increase font size"
                  onPress={() => onChange({ ...appearance, fontScale: clampFontScale(appearance.fontScale + 0.1) })}
                  style={[styles.stepButton, { backgroundColor: palette.subtle }]}
                >
                  <Text style={[styles.stepText, { color: palette.ink }]}>A+</Text>
                </Pressable>
              </View>

              <Text style={[styles.sectionLabel, { color: palette.inkSecondary }]}>Font</Text>
              <View style={styles.wrapRow}>
                {FONT_OPTIONS.map((option) => {
                  const active = appearance.font === option.id;
                  return (
                    <Pressable
                      key={option.id}
                      testID={`appearance-font-${option.id}`}
                      accessibilityRole="button"
                      accessibilityState={{ selected: active }}
                      onPress={() => onChange({ ...appearance, font: option.id })}
                      style={[
                        styles.pill,
                        {
                          backgroundColor: active ? palette.ink : palette.subtle,
                          borderColor: active ? palette.ink : palette.line,
                        },
                      ]}
                    >
                      <Text style={[styles.segmentLabel, { color: active ? palette.paper : palette.ink }]}>
                        {option.label}
                      </Text>
                    </Pressable>
                  );
                })}
              </View>

              <Text style={[styles.sectionLabel, { color: palette.inkSecondary }]}>Line spacing</Text>
              <View style={styles.row}>
                {SPACING_OPTIONS.map((option) => {
                  const active = appearance.lineSpacing === option.id;
                  return (
                    <Pressable
                      key={option.id}
                      testID={`appearance-spacing-${option.id}`}
                      accessibilityRole="button"
                      accessibilityState={{ selected: active }}
                      onPress={() => onChange({ ...appearance, lineSpacing: option.id })}
                      style={[
                        styles.segment,
                        {
                          backgroundColor: active ? palette.ink : palette.subtle,
                          borderColor: active ? palette.ink : palette.line,
                        },
                      ]}
                    >
                      <Text style={[styles.segmentLabel, { color: active ? palette.paper : palette.ink }]}>
                        {option.label}
                      </Text>
                    </Pressable>
                  );
                })}
              </View>

              <Text style={[styles.sectionLabel, { color: palette.inkSecondary }]}>Margins</Text>
              <View style={styles.row}>
                {MARGIN_OPTIONS.map((option) => {
                  const active = appearance.margins === option.id;
                  return (
                    <Pressable
                      key={option.id}
                      testID={`appearance-margins-${option.id}`}
                      accessibilityRole="button"
                      accessibilityState={{ selected: active }}
                      onPress={() => onChange({ ...appearance, margins: option.id })}
                      style={[
                        styles.segment,
                        {
                          backgroundColor: active ? palette.ink : palette.subtle,
                          borderColor: active ? palette.ink : palette.line,
                        },
                      ]}
                    >
                      <Text style={[styles.segmentLabel, { color: active ? palette.paper : palette.ink }]}>
                        {option.label}
                      </Text>
                    </Pressable>
                  );
                })}
              </View>

              <View style={[styles.switchRow, { borderTopColor: palette.line }]}>
                <Text style={[styles.switchLabel, { color: palette.ink }]}>Justify text</Text>
                <Switch
                  testID="appearance-justify"
                  accessibilityLabel="Justify text"
                  value={appearance.justify}
                  onValueChange={(value) => onChange({ ...appearance, justify: value })}
                />
              </View>
            </>
          )}
        </ScrollView>
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  overlay: { position: "absolute", top: 0, right: 0, bottom: 0, left: 0, justifyContent: "flex-end", zIndex: 20 },
  backdrop: { position: "absolute", top: 0, right: 0, bottom: 0, left: 0 },
  sheet: {
    borderTopLeftRadius: tokens.radius.sheet,
    borderTopRightRadius: tokens.radius.sheet,
    borderTopWidth: 1,
    paddingHorizontal: 16,
    paddingTop: 10,
    maxHeight: "78%",
  },
  handle: { width: 36, height: 4, borderRadius: 2, alignSelf: "center", marginBottom: 8 },
  header: { flexDirection: "row", alignItems: "center", justifyContent: "space-between", marginBottom: 6 },
  title: { fontSize: tokens.type.heading.size, fontWeight: tokens.type.heading.weight },
  resetBtn: { minHeight: tokens.touchTarget, justifyContent: "center", paddingHorizontal: 8 },
  resetLabel: { fontSize: 15, fontWeight: "600" },
  content: { gap: 10, paddingBottom: 12 },
  sectionLabel: { fontSize: 12, fontWeight: "600", textTransform: "uppercase", letterSpacing: 0.4, marginTop: 4 },
  row: { flexDirection: "row", gap: 8 },
  wrapRow: { flexDirection: "row", flexWrap: "wrap", gap: 8 },
  themeSwatch: {
    flex: 1,
    minHeight: tokens.touchTarget,
    borderRadius: 10,
    alignItems: "center",
    justifyContent: "center",
    paddingHorizontal: 6,
  },
  themeLabel: { fontSize: 13, fontWeight: "600" },
  segment: {
    flex: 1,
    minHeight: tokens.touchTarget,
    borderRadius: 10,
    borderWidth: 1,
    alignItems: "center",
    justifyContent: "center",
    paddingHorizontal: 8,
  },
  pill: {
    minHeight: tokens.touchTarget,
    borderRadius: 10,
    borderWidth: 1,
    alignItems: "center",
    justifyContent: "center",
    paddingHorizontal: 14,
  },
  segmentLabel: { fontSize: 14, fontWeight: "500" },
  stepperRow: { flexDirection: "row", alignItems: "center", gap: 10 },
  stepButton: {
    flex: 1,
    minHeight: tokens.touchTarget,
    borderRadius: 10,
    alignItems: "center",
    justifyContent: "center",
  },
  stepText: { fontSize: 17, fontWeight: "600" },
  valueBadge: { minWidth: 72, minHeight: tokens.touchTarget, alignItems: "center", justifyContent: "center" },
  valueText: { fontSize: 15, fontWeight: "600", fontVariant: ["tabular-nums"] },
  switchRow: {
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
    paddingTop: 12,
    marginTop: 4,
    borderTopWidth: 1,
    minHeight: tokens.touchTarget,
  },
  switchLabel: { fontSize: 15, fontWeight: "500" },
});
