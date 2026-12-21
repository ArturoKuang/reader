import { useTheme } from "../ThemeContext";
import { useState } from "react";
import { Keyboard, KeyboardAvoidingView, Modal, Platform, Pressable, StyleSheet, Text, TextInput, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { conflictVersionsLabel, themedStyles, tokens } from "../tokens";
import type { SyncStatus } from "../../sync/status";
import { ConflictCard } from "./ConflictCard";
import type { OpenConflict } from "../../sync/wire";
import { PairingScan } from "../PairingScan";

const chip = tokens.syncStatus;

function statusLabel(status: SyncStatus): string {
  if (status.state === "conflict") return conflictVersionsLabel(status.conflictCount);
  return chip[status.state].label;
}

export function SyncStatusChip({ status, onPress }: { status: SyncStatus; onPress?: () => void }) {
  const { palette, resolved } = useTheme();
  const styles = sheets[resolved];
  const tone = chip[status.state];
  return (
    <Pressable
      accessibilityRole="button"
      accessibilityLabel={`sync ${status.state}`}
      testID="sync-status-chip"
      onPress={onPress}
      style={[styles.chip, { borderColor: palette.line }]}
    >
      <View style={styles.row}>
        <View style={[styles.dot, { backgroundColor: tone.dot }]} />
        <Text style={[styles.chipLabel, { color: palette.ink }]}>{statusLabel(status)}</Text>
      </View>
    </Pressable>
  );
}

/**
 * Chip plus the pairing / sync sheet, the storage-full actions, and
 * the read-only conflict cards. Mounted from the library header.
 * The opened card is a Modal bottom sheet so the header row never reflows.
 */
export function SyncChrome({
  status,
  conflicts,
  pairingError,
  onCheckAgain,
  onRetry,
  onSyncNow,
  onPair,
  onUnpair,
  onOpenConflict,
  updateSummary,
  updateAvailable,
  onOpenUpdates,
}: {
  status: SyncStatus;
  conflicts: readonly OpenConflict[];
  pairingError?: string | null;
  onCheckAgain?: () => void;
  onRetry?: () => void;
  onSyncNow?: () => void;
  onPair?: (url: string) => void;
  onUnpair?: () => void;
  onOpenConflict?: (conflict: OpenConflict) => void;
  updateSummary?: string;
  updateAvailable?: boolean;
  onOpenUpdates?: () => void;
}) {
  const { palette, resolved, reducedMotion } = useTheme();
  const styles = sheets[resolved];
  const insets = useSafeAreaInsets();
  const [open, setOpen] = useState(false);
  const [url, setUrl] = useState("");
  const [scanning, setScanning] = useState(false);
  const unpaired = status.state === "unpaired";

  function closeSheet() {
    setScanning(false);
    setOpen(false);
  }

  function toggleSheet() {
    if (status.state === "error") onRetry?.();
    setOpen((value) => !value);
  }

  function reviewInNotebook() {
    const conflict = conflicts[0];
    if (!conflict) return;
    closeSheet();
    onOpenConflict?.(conflict);
  }

  return (
    <View>
      <SyncStatusChip status={status} onPress={toggleSheet} />
      <Modal transparent animationType={reducedMotion ? "none" : "slide"} visible={open} onRequestClose={closeSheet}>
        <KeyboardAvoidingView
          style={styles.modalRoot}
          behavior={Platform.OS === "ios" ? "padding" : undefined}
        >
          <Pressable
            accessibilityRole="button"
            accessibilityLabel="Dismiss sync sheet"
            testID="sync-sheet-backdrop"
            onPress={closeSheet}
            style={styles.backdrop}
          />
          <View
            testID="sync-sheet"
            accessibilityLabel="sync sheet"
            style={[styles.sheet, { paddingBottom: insets.bottom + 16 }]}
          >
            <Pressable onPress={() => Keyboard.dismiss()} accessibilityLabel="Dismiss handle">
              <View style={styles.handle} />
            </Pressable>
            {unpaired ? null : <Text style={styles.heading}>Sync</Text>}
            {unpaired ? (
              <View style={styles.block}>
                <Text style={styles.title}>Connect to your Mac</Text>
                <Text style={styles.copy}>
                  In Reader on your Mac, open Settings, then Phone, and scan the code shown there.
                </Text>
                {scanning ? (
                  <PairingScan
                    onCode={(value) => {
                      setScanning(false);
                      setUrl(value);
                      onPair?.(value);
                    }}
                    onCancel={() => setScanning(false)}
                  />
                ) : (
                  <Pressable
                    accessibilityRole="button"
                    accessibilityLabel="Scan code"
                    testID="pair-scan"
                    onPress={() => setScanning(true)}
                    style={styles.button}
                  >
                    <Text style={styles.buttonLabel}>Scan code</Text>
                  </Pressable>
                )}
                <Text style={styles.hint}>Your phone needs Tailscale turned on.</Text>
                <Text style={styles.copy}>Or paste a readersync://pair?v=2 link to connect this phone.</Text>
                <TextInput
                  testID="pair-url-input"
                  accessibilityLabel="Pairing URL"
                  autoCapitalize="none"
                  autoCorrect={false}
                  onChangeText={setUrl}
                  placeholderTextColor={palette.muted}
                  placeholder="readersync://pair?v=2&..."
                  style={styles.input}
                  value={url}
                />
                <Pressable
                  accessibilityRole="button"
                  accessibilityLabel="Pair"
                  testID="pair-submit"
                  onPress={() => onPair?.(url.trim())}
                  style={styles.buttonSecondary}
                >
                  <Text style={styles.buttonLabelDark}>Pair</Text>
                </Pressable>
                {pairingError ? <Text style={styles.error}>{pairingError}</Text> : null}
              </View>
            ) : (
              <View style={styles.block}>
                {status.lastSyncedAt ? <Text>Last synced {status.lastSyncedAt}</Text> : null}
                <Pressable
                  accessibilityRole="button"
                  accessibilityLabel="Sync now"
                  testID="sync-now"
                  onPress={() => onSyncNow?.()}
                  style={styles.button}
                >
                  <Text style={styles.buttonLabel}>Sync now</Text>
                </Pressable>
                <Pressable
                  accessibilityRole="button"
                  accessibilityLabel="Unpair"
                  testID="unpair"
                  onPress={() => onUnpair?.()}
                  style={styles.buttonSecondary}
                >
                  <Text style={styles.buttonLabelDark}>Unpair</Text>
                </Pressable>
              </View>
            )}
            {status.state === "storageFull" ? (
              <View accessibilityLabel="storage full sheet" style={styles.block}>
                <Text>{chip.storageFull.detail}</Text>
                <Text>{status.pausedBookIds.length} books waiting</Text>
                {status.pausedBookIds.map((bookId) => (
                  <Text key={bookId}>
                    {bookId} · {chip.storageFull.badge}
                  </Text>
                ))}
                <Pressable
                  accessibilityRole="button"
                  accessibilityLabel={chip.storageFull.action}
                  testID="sync-storage-check-again"
                  onPress={() => onCheckAgain?.()}
                >
                  <Text>{chip.storageFull.action}</Text>
                </Pressable>
              </View>
            ) : null}
            {conflicts.length > 0 ? (
              <View style={styles.block}>
                {conflicts.map((conflict) => (
                  <ConflictCard key={conflict.conflictId} conflict={conflict} />
                ))}
                {onOpenConflict ? (
                  <Pressable
                    accessibilityRole="button"
                    accessibilityLabel="Review in Notebook"
                    testID="review-in-notebook"
                    onPress={reviewInNotebook}
                    style={styles.buttonSecondary}
                  >
                    <Text style={styles.buttonLabelDark}>Review in Notebook</Text>
                  </Pressable>
                ) : null}
              </View>
            ) : null}
            {onOpenUpdates ? (
              <Pressable
                accessibilityRole="button"
                accessibilityLabel="App Updates"
                testID="sync-sheet-updates"
                onPress={() => {
                  closeSheet();
                  onOpenUpdates();
                }}
                style={styles.updateRow}
              >
                <View style={styles.updateMeta}>
                  <View style={styles.row}>
                    {updateAvailable ? <View style={styles.updateDot} /> : null}
                    <Text style={styles.updateTitle}>
                      {updateAvailable ? "Update available" : "App Updates"}
                    </Text>
                  </View>
                  {updateSummary ? <Text style={styles.hint}>{updateSummary}</Text> : null}
                </View>
                <Text style={styles.updateAction}>Check</Text>
              </Pressable>
            ) : null}
          </View>
        </KeyboardAvoidingView>
      </Modal>
    </View>
  );
}

const sheets = themedStyles((palette) => StyleSheet.create({
  chip: {
    borderWidth: 1,
    borderColor: palette.line,
    borderRadius: tokens.radius.chip,
    paddingHorizontal: 8,
    paddingVertical: 3,
    minHeight: 44,
    justifyContent: "center",
  },
  row: { flexDirection: "row", alignItems: "center", gap: 5 },
  dot: { width: 7, height: 7, borderRadius: 7 },
  chipLabel: { fontSize: 14, fontWeight: "500" },
  modalRoot: { flex: 1, justifyContent: "flex-end" },
  backdrop: {
    ...StyleSheet.absoluteFill,
    backgroundColor: palette.backdrop,
  },
  sheet: {
    backgroundColor: palette.paper,
    borderTopLeftRadius: tokens.radius.sheet,
    borderTopRightRadius: tokens.radius.sheet,
    padding: tokens.space[3],
    gap: tokens.space[2],
  },
  handle: {
    alignSelf: "center",
    width: 36,
    height: 5,
    borderRadius: 3,
    backgroundColor: palette.line,
    marginBottom: tokens.space[1],
  },
  heading: { fontSize: 17, fontWeight: "600", color: palette.ink },
  title: { fontSize: 17, fontWeight: "600", color: palette.ink },
  copy: { fontSize: 14, color: palette.inkSecondary, lineHeight: 20 },
  hint: { fontSize: 12, color: palette.muted },
  block: { gap: 8 },
  input: {
    fontSize: 16,
    minHeight: 44,
    borderWidth: 1,
    borderColor: palette.line,
    borderRadius: 12,
    paddingHorizontal: 12,
    color: palette.ink,
  },
  button: {
    minHeight: 44,
    borderRadius: 12,
    backgroundColor: palette.ink,
    alignItems: "center",
    justifyContent: "center",
    paddingHorizontal: 16,
  },
  buttonSecondary: {
    minHeight: 44,
    borderRadius: 12,
    backgroundColor: palette.paper,
    borderWidth: 1,
    borderColor: palette.line,
    alignItems: "center",
    justifyContent: "center",
    paddingHorizontal: 16,
  },
  buttonLabel: { color: palette.paper, fontWeight: "600" },
  buttonLabelDark: { color: palette.ink, fontWeight: "600" },
  error: { color: palette.statusError },
  updateRow: {
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
    borderTopWidth: 1,
    borderTopColor: palette.line,
    paddingTop: tokens.space[2],
    marginTop: tokens.space[1],
    minHeight: tokens.touchTarget,
  },
  updateMeta: { flex: 1, gap: 2 },
  updateDot: { width: 7, height: 7, borderRadius: 7, backgroundColor: palette.accent },
  updateTitle: { fontSize: 14, fontWeight: "600", color: palette.ink },
  updateAction: { fontSize: 14, fontWeight: "600", color: palette.accent },
}));
