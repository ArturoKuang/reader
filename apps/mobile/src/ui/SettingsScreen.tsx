import { StudioSettings } from "./StudioSettings";
import { layout, PaperAction, PaperHeader, SectionLabel, typeRamp } from "./Paper";
import { ChoiceRow, ThemeChoices } from "./ThemeChoices";
import { useState } from "react";
import { ScrollView, Share, StyleSheet, Switch, Text, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import type { LibraryBook } from "../library/catalog";
import { readShelf } from "../reader/shelfWrites";
import { TTS_SPEED_PRESETS } from "../shared/ttsPlanner";
import { exportWordsCsv, exportWordsMarkdown, type ExportableWordRow } from "../shared/words";
import { resolveBookAnnotations } from "../sync/bookAnnotations";
import { useSync } from "./sync/SyncProvider";
import { useAppSettings } from "./AppSettingsProvider";
import { useTheme } from "./ThemeContext";
import type { ThemeMode } from "./tokens";

const APP_THEMES: { id: ThemeMode; label: string }[] = [
  { id: "system", label: "System" },
  { id: "light", label: "Light" },
  { id: "dark", label: "Dark" },
];

const RATES = TTS_SPEED_PRESETS.map((id) => ({ id, label: `${id}×` }));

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
    <View testID="settings-screen" style={[styles.screen, { backgroundColor: palette.paper }]}>
      <PaperHeader title="Settings" onBack={onBack} backLabel="Back" backTestID="settings-back" />
      <ScrollView
        contentContainerStyle={[styles.content, { paddingBottom: Math.max(insets.bottom, 24) }]}
        keyboardShouldPersistTaps="handled" automaticallyAdjustKeyboardInsets
      >
        <View style={[styles.section, { borderBottomColor: palette.line }]}>
          <SectionLabel>Appearance</SectionLabel>
          <Text style={[typeRamp.title, { color: palette.ink }]}>App theme</Text>
          <ChoiceRow options={APP_THEMES} value={mode} testPrefix="settings-theme" onChange={setMode} />
          <Text style={[typeRamp.title, { color: palette.ink }]}>Default reading theme</Text>
          <ThemeChoices value={settings.appearance.theme} testPrefix="settings-reading-theme"
            onChange={(theme) => updateSettings({ ...settings, appearance: { ...settings.appearance, theme } })} />
        </View>

        <View style={[styles.section, { borderBottomColor: palette.line }]}>
          <SectionLabel>Read Aloud</SectionLabel>
          <Text style={[typeRamp.title, { color: palette.ink }]}>Default speed</Text>
          <ChoiceRow options={RATES} testPrefix="settings-tts-rate"
            value={TTS_SPEED_PRESETS.find((rate) => Math.abs(settings.ttsRate - rate) < 0.05) ?? settings.ttsRate}
            onChange={(ttsRate) => updateSettings({ ...settings, ttsRate })} />
          <View style={styles.switchRow}>
            <Text style={[typeRamp.body, { flexShrink: 1, color: palette.ink }]}>Follow along while reading aloud</Text>
            <Switch
              testID="settings-tts-follow" accessibilityLabel="Follow along while reading aloud" hitSlop={8}
              trackColor={{ true: palette.accent }}
              value={settings.ttsFollowAlong}
              onValueChange={(value) => updateSettings({ ...settings, ttsFollowAlong: value })}
            />
          </View>
        </View>

        <StudioSettings />

        <View style={[styles.section, { borderBottomColor: palette.line }]}>
          <SectionLabel>Vocabulary Export</SectionLabel>
          <View style={styles.actions}>
            <PaperAction testID="settings-export-words-md" label="Export Words (Markdown)" icon="share"
              onPress={() => void exportAllWords("markdown")} />
            <PaperAction testID="settings-export-words-csv" label="Export Words (CSV)" icon="share"
              onPress={() => void exportAllWords("csv")} />
          </View>
          {notice ? (
            <Text testID="settings-notice" accessibilityLiveRegion="polite" style={[typeRamp.body, { color: palette.inkSecondary }]}>
              {notice}
            </Text>
          ) : null}
        </View>

        <View style={styles.lastSection}>
          <SectionLabel>Sync with Mac</SectionLabel>
          <Text style={[typeRamp.body, { color: palette.inkSecondary }]}>
            {sync?.isPaired
              ? `Paired · ${sync.status.pendingCount} pending change${sync.status.pendingCount === 1 ? "" : "s"}`
              : "Not paired yet. Tap Not paired at the end of your Library, then scan the code shown in Reader on your Mac."}
          </Text>
          {sync?.isPaired ? (
            <PaperAction testID="settings-sync-now" label="Sync now" onPress={() => void sync.syncNow()} />
          ) : null}
        </View>
      </ScrollView>
    </View>
  );
}

const styles = StyleSheet.create({
  screen: { flex: 1 },
  content: { width: "100%", maxWidth: layout.maxWidth, alignSelf: "center", paddingHorizontal: layout.gutter },
  section: { paddingVertical: layout.gutter, gap: 10, borderBottomWidth: layout.hairline },
  lastSection: { alignItems: "flex-start", paddingVertical: layout.gutter, gap: 10 },
  actions: { alignItems: "flex-start" },
  switchRow: { flexDirection: "row", gap: layout.gap, alignItems: "center", justifyContent: "space-between", minHeight: layout.target },
});
