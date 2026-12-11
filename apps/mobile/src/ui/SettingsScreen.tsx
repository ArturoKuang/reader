import { useEffect, useState } from "react";
import { Pressable, ScrollView, Share, StyleSheet, Switch, Text, TextInput, View } from "react-native";
import AsyncStorage from "@react-native-async-storage/async-storage";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import type { LibraryBook } from "../library/catalog";
import { deleteApiKey, getApiKey, setApiKey } from "../reader/aiKeys";
import { readShelf } from "../reader/shelfWrites";
import {
  DEFAULT_SETTINGS,
  parseSettings,
  serializeSettings,
  SETTINGS_STORAGE_KEY,
  type AIProviderId,
  type AppSettings,
  type ReadingThemeOption,
} from "../shared/settings";
import { TTS_SPEED_PRESETS } from "../shared/ttsPlanner";
import { exportWordsCsv, exportWordsMarkdown, type ExportableWordRow } from "../shared/words";
import { resolveBookAnnotations } from "../sync/bookAnnotations";
import { useSync } from "./sync/SyncProvider";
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
  const [settings, setSettings] = useState<AppSettings>(DEFAULT_SETTINGS);
  const [openaiKey, setOpenaiKey] = useState("");
  const [anthropicKey, setAnthropicKey] = useState("");
  const [hasOpenai, setHasOpenai] = useState(false);
  const [hasAnthropic, setHasAnthropic] = useState(false);
  const [notice, setNotice] = useState<string | null>(null);

  useEffect(() => {
    let cancelled = false;
    void AsyncStorage.getItem(SETTINGS_STORAGE_KEY)
      .then((raw) => {
        if (!cancelled) setSettings(parseSettings(raw));
      })
      .catch(() => {});
    void Promise.all([getApiKey("openai"), getApiKey("anthropic")]).then(([o, a]) => {
      if (cancelled) return;
      setHasOpenai(!!o);
      setHasAnthropic(!!a);
    });
    return () => {
      cancelled = true;
    };
  }, []);

  function updateSettings(next: AppSettings) {
    setSettings(next);
    void AsyncStorage.setItem(SETTINGS_STORAGE_KEY, serializeSettings(next)).catch(() => {});
  }

  async function saveKey(provider: AIProviderId) {
    const value = provider === "openai" ? openaiKey : anthropicKey;
    if (!value.trim()) return;
    await setApiKey(provider, value);
    if (provider === "openai") {
      setHasOpenai(true);
      setOpenaiKey("");
    } else {
      setHasAnthropic(true);
      setAnthropicKey("");
    }
    setNotice(`${provider === "openai" ? "OpenAI" : "Anthropic"} key saved in secure keychain.`);
  }

  async function clearKey(provider: AIProviderId) {
    await deleteApiKey(provider);
    if (provider === "openai") setHasOpenai(false);
    else setHasAnthropic(false);
    setNotice(`${provider === "openai" ? "OpenAI" : "Anthropic"} key removed.`);
  }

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
      <View style={[styles.header, { borderBottomColor: palette.line }]}>
        <Pressable
          testID="settings-back"
          accessibilityRole="button"
          accessibilityLabel="Back"
          onPress={onBack}
          style={styles.back}
        >
          <Text style={[styles.backLabel, { color: palette.ink }]}>‹</Text>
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
          <Text style={[styles.sectionTitle, { color: palette.inkSecondary }]}>Appearance</Text>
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
                      backgroundColor: active ? palette.ink : palette.paper,
                      borderColor: active ? palette.ink : palette.line,
                    },
                  ]}
                >
                  <Text style={[styles.segmentLabel, { color: active ? palette.paper : palette.ink }]}>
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
                    styles.segment,
                    {
                      backgroundColor: active ? palette.ink : palette.paper,
                      borderColor: active ? palette.ink : palette.line,
                    },
                  ]}
                >
                  <Text style={[styles.segmentLabel, { color: active ? palette.paper : palette.ink }]}>
                    {opt.label}
                  </Text>
                </Pressable>
              );
            })}
          </View>
        </View>

        {/* AI Providers */}
        <View style={[styles.section, { borderBottomColor: palette.line }]}>
          <Text style={[styles.sectionTitle, { color: palette.inkSecondary }]}>Ask AI & Word Context</Text>
          <Text style={[styles.helper, { color: palette.inkSecondary }]}>
            API keys are stored only in this device’s secure keychain and never written to plain storage.
          </Text>

          <Text style={[styles.fieldLabel, { color: palette.ink }]}>Default provider</Text>
          <View style={styles.row}>
            {(
              [
                { id: "openai", label: "OpenAI" },
                { id: "anthropic", label: "Claude (Anthropic)" },
              ] as const
            ).map((opt) => {
              const active = settings.aiProvider === opt.id;
              return (
                <Pressable
                  key={opt.id}
                  testID={`settings-ai-provider-${opt.id}`}
                  accessibilityRole="button"
                  accessibilityState={{ selected: active }}
                  onPress={() => updateSettings({ ...settings, aiProvider: opt.id })}
                  style={[
                    styles.segment,
                    {
                      backgroundColor: active ? palette.ink : palette.paper,
                      borderColor: active ? palette.ink : palette.line,
                    },
                  ]}
                >
                  <Text style={[styles.segmentLabel, { color: active ? palette.paper : palette.ink }]}>
                    {opt.label}
                  </Text>
                </Pressable>
              );
            })}
          </View>

          <View style={styles.providerBlock}>
            <View style={styles.providerHeader}>
              <Text style={[styles.fieldLabel, { color: palette.ink }]}>OpenAI API key</Text>
              <Text style={[styles.statusTag, { color: hasOpenai ? palette.statusReady : palette.muted }]}>
                {hasOpenai ? "Configured" : "Not set"}
              </Text>
            </View>
            <View style={styles.keyRow}>
              <TextInput
                testID="settings-openai-key"
                accessibilityLabel="OpenAI API key"
                secureTextEntry
                autoCapitalize="none"
                autoCorrect={false}
                placeholder={hasOpenai ? "Enter new key to replace…" : "sk-…"}
                placeholderTextColor={palette.muted}
                value={openaiKey}
                onChangeText={setOpenaiKey}
                style={[styles.input, { backgroundColor: palette.paper, color: palette.ink, borderColor: palette.line }]}
              />
              <Pressable
                testID="settings-openai-save"
                accessibilityRole="button"
                onPress={() => void saveKey("openai")}
                style={[styles.smallBtn, { backgroundColor: palette.accent }]}
              >
                <Text style={[styles.smallBtnLabel, { color: palette.accentInk }]}>Save</Text>
              </Pressable>
              {hasOpenai ? (
                <Pressable
                  testID="settings-openai-remove"
                  accessibilityRole="button"
                  onPress={() => void clearKey("openai")}
                  style={[styles.smallBtn, { backgroundColor: palette.subtle }]}
                >
                  <Text style={[styles.smallBtnLabel, { color: palette.statusError }]}>Remove</Text>
                </Pressable>
              ) : null}
            </View>
            <TextInput
              testID="settings-openai-model"
              accessibilityLabel="OpenAI model name"
              autoCapitalize="none"
              autoCorrect={false}
              value={settings.openaiModel}
              onChangeText={(value) => updateSettings({ ...settings, openaiModel: value })}
              placeholder="gpt-4.1"
              placeholderTextColor={palette.muted}
              style={[styles.input, { backgroundColor: palette.paper, color: palette.ink, borderColor: palette.line }]}
            />
          </View>

          <View style={styles.providerBlock}>
            <View style={styles.providerHeader}>
              <Text style={[styles.fieldLabel, { color: palette.ink }]}>Anthropic API key</Text>
              <Text style={[styles.statusTag, { color: hasAnthropic ? palette.statusReady : palette.muted }]}>
                {hasAnthropic ? "Configured" : "Not set"}
              </Text>
            </View>
            <View style={styles.keyRow}>
              <TextInput
                testID="settings-anthropic-key"
                accessibilityLabel="Anthropic API key"
                secureTextEntry
                autoCapitalize="none"
                autoCorrect={false}
                placeholder={hasAnthropic ? "Enter new key to replace…" : "sk-ant-…"}
                placeholderTextColor={palette.muted}
                value={anthropicKey}
                onChangeText={setAnthropicKey}
                style={[styles.input, { backgroundColor: palette.paper, color: palette.ink, borderColor: palette.line }]}
              />
              <Pressable
                testID="settings-anthropic-save"
                accessibilityRole="button"
                onPress={() => void saveKey("anthropic")}
                style={[styles.smallBtn, { backgroundColor: palette.accent }]}
              >
                <Text style={[styles.smallBtnLabel, { color: palette.accentInk }]}>Save</Text>
              </Pressable>
              {hasAnthropic ? (
                <Pressable
                  testID="settings-anthropic-remove"
                  accessibilityRole="button"
                  onPress={() => void clearKey("anthropic")}
                  style={[styles.smallBtn, { backgroundColor: palette.subtle }]}
                >
                  <Text style={[styles.smallBtnLabel, { color: palette.statusError }]}>Remove</Text>
                </Pressable>
              ) : null}
            </View>
            <TextInput
              testID="settings-anthropic-model"
              accessibilityLabel="Anthropic model name"
              autoCapitalize="none"
              autoCorrect={false}
              value={settings.anthropicModel}
              onChangeText={(value) => updateSettings({ ...settings, anthropicModel: value })}
              placeholder="claude-sonnet-4-5"
              placeholderTextColor={palette.muted}
              style={[styles.input, { backgroundColor: palette.paper, color: palette.ink, borderColor: palette.line }]}
            />
          </View>
        </View>

        {/* Read Aloud */}
        <View style={[styles.section, { borderBottomColor: palette.line }]}>
          <Text style={[styles.sectionTitle, { color: palette.inkSecondary }]}>Read Aloud</Text>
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
                      backgroundColor: active ? palette.ink : palette.paper,
                      borderColor: active ? palette.ink : palette.line,
                    },
                  ]}
                >
                  <Text style={[styles.segmentLabel, { color: active ? palette.paper : palette.ink }]}>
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

        {/* Vocabulary Export */}
        <View style={[styles.section, { borderBottomColor: palette.line }]}>
          <Text style={[styles.sectionTitle, { color: palette.inkSecondary }]}>Vocabulary Export</Text>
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
          <Text style={[styles.sectionTitle, { color: palette.inkSecondary }]}>Sync with Mac</Text>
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
    borderBottomWidth: 1,
  },
  back: { minWidth: tokens.touchTarget, minHeight: tokens.touchTarget, justifyContent: "center" },
  backLabel: { fontSize: 22 },
  title: { fontSize: tokens.type.heading.size, fontWeight: tokens.type.heading.weight },
  content: { paddingHorizontal: 14, paddingTop: 12, gap: 4 },
  notice: { paddingHorizontal: 12, paddingVertical: 10, borderRadius: 10, fontSize: 13, marginBottom: 8 },
  section: { paddingVertical: 14, gap: 10, borderBottomWidth: 1 },
  sectionTitle: { fontSize: 12, fontWeight: "700", textTransform: "uppercase", letterSpacing: 0.5 },
  fieldLabel: { fontSize: 15, fontWeight: "500" },
  helper: { fontSize: 13, lineHeight: 19 },
  row: { flexDirection: "row", gap: 8 },
  wrapRow: { flexDirection: "row", flexWrap: "wrap", gap: 8 },
  segment: {
    flex: 1,
    minHeight: tokens.touchTarget,
    borderRadius: 10,
    borderWidth: 1,
    alignItems: "center",
    justifyContent: "center",
    paddingHorizontal: 10,
  },
  ratePill: {
    minWidth: 56,
    minHeight: tokens.touchTarget,
    borderRadius: 10,
    borderWidth: 1,
    alignItems: "center",
    justifyContent: "center",
    paddingHorizontal: 10,
  },
  segmentLabel: { fontSize: 14, fontWeight: "500" },
  providerBlock: { gap: 8, marginTop: 4 },
  providerHeader: { flexDirection: "row", justifyContent: "space-between", alignItems: "center" },
  statusTag: { fontSize: 12, fontWeight: "600" },
  keyRow: { flexDirection: "row", gap: 8, alignItems: "center" },
  input: {
    flex: 1,
    minHeight: tokens.touchTarget,
    borderRadius: 10,
    borderWidth: 1,
    paddingHorizontal: 12,
    fontSize: 16,
  },
  smallBtn: {
    minHeight: tokens.touchTarget,
    borderRadius: 10,
    paddingHorizontal: 14,
    alignItems: "center",
    justifyContent: "center",
  },
  smallBtnLabel: { fontSize: 14, fontWeight: "600" },
  switchRow: { flexDirection: "row", alignItems: "center", justifyContent: "space-between", minHeight: tokens.touchTarget },
});
