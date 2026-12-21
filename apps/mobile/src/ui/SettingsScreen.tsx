import { StudioSettings } from "./StudioSettings";
import { serif } from "./typography";
import { Icon } from "./Icon";
import { useState } from "react";
import { Pressable, ScrollView, Share, StyleSheet, Switch, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import type { LibraryBook } from "../library/catalog";
import { readShelf } from "../reader/shelfWrites";
import type { ReadingThemeOption } from "../shared/settings";
import { TTS_SPEED_PRESETS } from "../shared/ttsPlanner";
import { exportWordsCsv, exportWordsMarkdown, type ExportableWordRow } from "../shared/words";
import { resolveBookAnnotations } from "../sync/bookAnnotations";
import { useSync } from "./sync/SyncProvider";
import { useAppSettings } from "./AppSettingsProvider";
import { useTheme } from "./ThemeProvider";
import { tokens, type ThemeMode } from "./tokens";

const APP_THEMES: { id: ThemeMode; label: string }[] = [
  { id: "system", label: "System" },
  { id: "light", label: "Light" },
  { id: "dark", label: "Dark" },
];

const READING_THEMES: { id: ReadingThemeOption; label: string }[] = [
  { id: "original", label: "Original" },
  { id: "paper", label: "Paper" },
  { id: "quiet", label: "Quiet" },
  { id: "night", label: "Night" },
];

export function SettingsScreen({
  books,
  onBack,
}: {
  books: readonly LibraryBook[];
  onBack: () => void;
}) {
  const sync = useSync();
  const { mode, setMode, palette } = useTheme();
  const insets = useSafeAreaInsets();
  const { settings, updateSettings } = useAppSettings();
  const [notice, setNotice] = useState<string | null>(null);

  async function exportAllWords(format: "markdown" | "csv") {
    const rows: ExportableWordRow[] = [];
    for (const book of books) {
      const shelf = await readShelf(book.fingerprint);
      const records = sync?.recordsFor(book.fingerprint) ?? [];
      const resolved = resolveBookAnnotations(
        shelf,
        records,
        sync ? (s) => sync.mergeShelf(s, book.fingerprint) : undefined,
      );
      for (const word of resolved.words) {
        rows.push({ bookTitle: book.title, word });
      }
    }
    if (rows.length === 0) {
      setNotice("No saved words to export yet.");
      return;
    }
    const content = format === "csv" ? exportWordsCsv(rows) : exportWordsMarkdown(rows);
    await Share.share({ message: content, title: format === "csv" ? "Reader-Words.csv" : "Reader-Words.md" });
  }

  return (
    <View testID="settings-screen" style={[styles.screen, { backgroundColor: palette.canvas }]}>
      <View style={[styles.header, { borderBottomColor: palette.line, backgroundColor: palette.paper }]}>
        <Pressable
          testID="settings-back"
          accessibilityRole="button"
          accessibilityLabel="Back"
          onPress={onBack}
          style={styles.back}
        >
          <Icon name="back" size={26} />
        </Pressable>
        <Text style={[styles.title, { color: palette.ink }]}>Settings</Text>
      </View>

      <ScrollView
        contentContainerStyle={[styles.content, { paddingBottom: Math.max(insets.bottom, 24) }]}
        keyboardShouldPersistTaps="handled"
      >
        {notice ? (
          <Text testID="settings-notice" style={[styles.notice, { backgroundColor: palette.subtle, color: palette.ink }]}>
            {notice}
          </Text>
        ) : null}

        {/* Appearance */}
        <View style={[styles.section, { borderBottomColor: palette.line }]}>
          <Text accessibilityRole="header" style={[styles.sectionTitle, { color: palette.ink }]}>Appearance</Text>
          <Text style={[styles.fieldLabel, { color: palette.ink }]}>App theme</Text>
          <View style={styles.row}>
            {APP_THEMES.map((opt) => {
              const active = mode === opt.id;
              return (
                <Pressable
                  key={opt.id}
                  testID={`settings-theme-${opt.id}`}
                  accessibilityRole="button"
                  accessibilityState={{ selected: active }}
                  onPress={() => setMode(opt.id)}
                  style={[
                    styles.segment,
                    {
                      backgroundColor: active ? palette.accent : palette.paper,
                      borderColor: active ? palette.accent : palette.line,
                    },
                  ]}
                >
                  <Text style={[styles.segmentLabel, { color: active ? palette.accentInk : palette.ink }]}>
                    {opt.label}
                  </Text>
                </Pressable>
              );
            })}
          </View>

          <Text style={[styles.fieldLabel, { color: palette.ink }]}>Default reading theme</Text>
          <View style={styles.row}>
            {READING_THEMES.map((opt) => {
              const active = settings.appearance.theme === opt.id;
              return (
                <Pressable
                  key={opt.id}
                  testID={`settings-reading-theme-${opt.id}`}
                  accessibilityRole="button"
                  accessibilityState={{ selected: active }}
                  onPress={() =>
                    updateSettings({
                      ...settings,
                      appearance: { ...settings.appearance, theme: opt.id },
                    })
                  }
                  style={[
                    styles.segment, styles.themeOption,
                    { borderColor: active ? palette.accent : palette.line, backgroundColor: palette.paper },
                  ]}
                >
                  <View style={[styles.swatch, { backgroundColor: tokens.readingThemes[opt.id].background, borderColor: palette.muted }]}>
                    {active ? <Text style={[styles.tick, { color: tokens.readingThemes[opt.id].ink }]}>✓</Text> : null}
                  </View>
                  <Text style={[styles.segmentLabel, { color: active ? palette.accent : palette.ink }]}>
                    {opt.label}
                  </Text>
                </Pressable>
              );
            })}
          </View>
        </View>

        {/* Read Aloud */}
        <View style={[styles.section, { borderBottomColor: palette.line }]}>
          <Text accessibilityRole="header" style={[styles.sectionTitle, { color: palette.ink }]}>Read Aloud</Text>
          <Text style={[styles.fieldLabel, { color: palette.ink }]}>Default speed</Text>
          <View style={styles.wrapRow}>
            {TTS_SPEED_PRESETS.map((rate) => {
              const active = Math.abs(settings.ttsRate - rate) < 0.05;
              return (
                <Pressable
                  key={rate}
                  testID={`settings-tts-rate-${rate}`}
                  accessibilityRole="button"
                  accessibilityState={{ selected: active }}
                  onPress={() => updateSettings({ ...settings, ttsRate: rate })}
                  style={[
                    styles.ratePill,
                    {
                      backgroundColor: active ? palette.accent : palette.paper,
                      borderColor: active ? palette.accent : palette.line,
                    },
                  ]}
                >
                  <Text style={[styles.segmentLabel, { color: active ? palette.accentInk : palette.ink }]}>
                    {rate}×
                  </Text>
                </Pressable>
              );
            })}
          </View>
          <View style={styles.switchRow}>
            <Text style={[styles.fieldLabel, { color: palette.ink }]}>Follow along while reading aloud</Text>
            <Switch
              testID="settings-tts-follow"
              accessibilityLabel="Follow along while reading aloud"
              value={settings.ttsFollowAlong}
              onValueChange={(value) => updateSettings({ ...settings, ttsFollowAlong: value })}
            />
          </View>
        </View>

        <StudioSettings />

        {/* Vocabulary Export */}
        <View style={[styles.section, { borderBottomColor: palette.line }]}>
          <Text accessibilityRole="header" style={[styles.sectionTitle, { color: palette.ink }]}>Vocabulary Export</Text>
          <View style={styles.row}>
            <Pressable
              testID="settings-export-words-md"
              accessibilityRole="button"
              onPress={() => void exportAllWords("markdown")}
              style={[styles.segment, { backgroundColor: palette.paper, borderColor: palette.line }]}
            >
              <Text style={[styles.segmentLabel, { color: palette.ink }]}>Export Words (Markdown)</Text>
            </Pressable>
            <Pressable
              testID="settings-export-words-csv"
              accessibilityRole="button"
              onPress={() => void exportAllWords("csv")}
              style={[styles.segment, { backgroundColor: palette.paper, borderColor: palette.line }]}
            >
              <Text style={[styles.segmentLabel, { color: palette.ink }]}>Export Words (CSV)</Text>
            </Pressable>
          </View>
        </View>

        {/* Sync */}
        <View style={styles.section}>
          <Text accessibilityRole="header" style={[styles.sectionTitle, { color: palette.ink }]}>Sync with Mac</Text>
          <Text style={[styles.helper, { color: palette.inkSecondary }]}>
            {sync?.isPaired
              ? `Paired · ${sync.status.pendingCount} pending change${sync.status.pendingCount === 1 ? "" : "s"}`
              : "Not paired yet. Use the sync chip in Library to scan the QR code from Reader on your Mac."}
          </Text>
          {sync?.isPaired ? (
            <Pressable
              testID="settings-sync-now"
              accessibilityRole="button"
              onPress={() => void sync.syncNow()}
              style={[styles.segment, { backgroundColor: palette.paper, borderColor: palette.line, alignSelf: "flex-start", paddingHorizontal: 18 }]}
            >
              <Text style={[styles.segmentLabel, { color: palette.accent }]}>Sync now</Text>
            </Pressable>
          ) : null}
        </View>
      </ScrollView>
    </View>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1 },
  header: {
    flexDirection: "row",
    alignItems: "center",
    gap: 8,
    paddingHorizontal: 14,
    paddingVertical: 8,
    borderBottomWidth: StyleSheet.hairlineWidth,
  },
  back: { minWidth: tokens.touchTarget, minHeight: tokens.touchTarget, justifyContent: "center" },
  title: { fontFamily: serif, fontSize: 25, letterSpacing: -0.5 },
  content: { paddingHorizontal: 20, paddingTop: 12, gap: 4 },
  notice: { paddingHorizontal: 12, paddingVertical: 10, borderRadius: 10, fontSize: 13, marginBottom: 8 },
  section: { paddingVertical: 20, gap: 14, borderBottomWidth: StyleSheet.hairlineWidth },
  sectionTitle: { fontSize: 17, fontWeight: "600", letterSpacing: -0.3 },
  fieldLabel: { flexShrink: 1, fontSize: 15, fontWeight: "500" },
  helper: { fontSize: 14, lineHeight: 21 },
  row: { flexDirection: "row", flexWrap: "wrap", gap: 8 },
  wrapRow: { flexDirection: "row", flexWrap: "wrap", gap: 8 },
  segment: {
    flexGrow: 1, minWidth: tokens.touchTarget, maxWidth: "100%",
    minHeight: tokens.touchTarget,
    borderRadius: 10,
    borderWidth: 1,
    alignItems: "center",
    justifyContent: "center",
    paddingHorizontal: 10,
  },
  themeOption: { paddingVertical: 8, gap: 6 },
  swatch: { width: 26, height: 26, borderRadius: 13, borderWidth: 1, alignItems: "center", justifyContent: "center" },
  tick: { fontSize: 15, fontWeight: "700" },
  ratePill: {
    minWidth: 56,
    minHeight: tokens.touchTarget,
    borderRadius: 10,
    borderWidth: 1,
    alignItems: "center",
    justifyContent: "center",
    paddingHorizontal: 10,
  },
  segmentLabel: { fontSize: 14, fontWeight: "500", textAlign: "center" },
  switchRow: { flexDirection: "row", alignItems: "center", justifyContent: "space-between", minHeight: tokens.touchTarget },
});
