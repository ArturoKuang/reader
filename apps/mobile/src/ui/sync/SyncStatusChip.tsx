import { useTheme } from "../ThemeContext";
import { useState } from "react";
import { Pressable, StyleSheet, Text, TextInput, View } from "react-native";
import { layout, PaperAction, SectionLabel, typeRamp } from "../Paper";
import { PaperSheet } from "../PaperSheet";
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
      style={styles.chip}
    >
      <View style={styles.row}>
        <View style={[styles.dot, { backgroundColor: tone.dot }]} />
        <Text style={[styles.chipLabel, { color: palette.accent }]}>{statusLabel(status)}</Text>
      </View>
    </Pressable>
  );
}

/**
 * Chip plus the pairing / sync sheet, the storage-full actions, and
 * the read-only conflict cards. Opening the modal leaves the shelf in place.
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
  const { palette, resolved } = useTheme();
  const styles = sheets[resolved];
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
      <PaperSheet name="sync" title={unpaired ? "Connect to your Mac" : "Sync"} visible={open} onClose={closeSheet}>
        {unpaired ? (
          <View style={styles.block}>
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
                accessibilityRole="button" accessibilityLabel="Scan code" testID="pair-scan"
                onPress={() => setScanning(true)} style={styles.button}
              >
                <Text style={styles.buttonLabel}>Scan code</Text>
              </Pressable>
            )}
            <Text style={styles.hint}>Your phone needs Tailscale turned on.</Text>
            <Text style={styles.copy}>Or paste a readersync://pair?v=2 link to connect this phone.</Text>
            <View style={styles.pairRow}>
              <TextInput
                testID="pair-url-input"
                accessibilityLabel="Pairing URL"
                autoCapitalize="none" autoCorrect={false}
                onChangeText={setUrl} placeholderTextColor={palette.muted}
                placeholder="readersync://pair?v=2&..." style={styles.input} value={url}
              />
              <Pressable
                accessibilityRole="button" accessibilityLabel="Pair" testID="pair-submit"
                onPress={() => onPair?.(url.trim())} style={styles.buttonSecondary}
              >
                <Text style={styles.buttonLabelDark}>Pair</Text>
              </Pressable>
            </View>
            {pairingError ? <Text accessibilityLiveRegion="polite" style={styles.error}>{pairingError}</Text> : null}
          </View>
        ) : (
          <View style={styles.block}>
            {status.lastSyncedAt ? <Text style={styles.copy}>Last synced {status.lastSyncedAt}</Text> : null}
            <View style={styles.actions}>
              <PaperAction label="Sync now" testID="sync-now" onPress={() => onSyncNow?.()} />
              <PaperAction label="Unpair" testID="unpair" color={palette.statusError} onPress={() => onUnpair?.()} />
            </View>
          </View>
        )}

        {status.state === "storageFull" ? (
          <View accessibilityLabel="storage full sheet" style={styles.block}>
            <Text style={styles.copy}>{chip.storageFull.detail}</Text>
            <SectionLabel>{status.pausedBookIds.length} books waiting</SectionLabel>
            {status.pausedBookIds.map((bookId) => (
              <Text style={styles.hint} key={bookId}>{bookId} · {chip.storageFull.badge}</Text>
            ))}
            <PaperAction label={chip.storageFull.action} testID="sync-storage-check-again" onPress={() => onCheckAgain?.()} />
          </View>
        ) : null}

        {conflicts.length > 0 ? (
          <View>
            {conflicts.map((conflict) => <ConflictCard key={conflict.conflictId} conflict={conflict} />)}
            {onOpenConflict ? (
              <PaperAction label="Review in Notebook" icon="notebook" testID="review-in-notebook" onPress={reviewInNotebook} />
            ) : null}
          </View>
        ) : null}

        {onOpenUpdates ? (
          <Pressable
            accessibilityRole="button" accessibilityLabel="App Updates" testID="sync-sheet-updates"
            onPress={() => {
              closeSheet();
              onOpenUpdates();
            }}
            style={styles.updateRow}
          >
            <View style={styles.updateMeta}>
              <View style={styles.row}>
                {updateAvailable ? <View style={styles.updateDot} /> : null}
                <Text style={styles.updateTitle}>{updateAvailable ? "Update available" : "App Updates"}</Text>
              </View>
              {updateSummary ? <Text style={styles.hint}>{updateSummary}</Text> : null}
            </View>
            <Text style={styles.updateAction}>Check</Text>
          </Pressable>
        ) : null}
      </PaperSheet>
    </View>
  );
}

const sheets = themedStyles((palette) => StyleSheet.create({
  chip: { minHeight: layout.target, justifyContent: "center", paddingVertical: 4 },
  row: { flexDirection: "row", alignItems: "center", gap: 7 },
  dot: { width: 7, height: 7, borderRadius: 7 },
  chipLabel: { ...typeRamp.label, flexShrink: 1 },
  copy: { ...typeRamp.body, color: palette.inkSecondary },
  hint: { ...typeRamp.meta, color: palette.muted },
  block: { gap: layout.gap },
  actions: { flexDirection: "row", justifyContent: "space-between", flexWrap: "wrap", gap: layout.gap },
  pairRow: { flexDirection: "row", alignItems: "center", gap: layout.gap },
  input: {
    ...typeRamp.body, flex: 1, minHeight: layout.target, paddingHorizontal: 0,
    borderBottomWidth: 1, borderColor: palette.muted, color: palette.ink,
  },
  button: {
    minHeight: layout.target, borderRadius: layout.radius, backgroundColor: palette.ink,
    alignItems: "center", justifyContent: "center", paddingHorizontal: layout.inset,
  },
  buttonSecondary: {
    minHeight: layout.target, borderRadius: layout.radius, backgroundColor: palette.paper,
    borderWidth: 1, borderColor: palette.muted, alignItems: "center", justifyContent: "center",
    paddingHorizontal: layout.inset,
  },
  buttonLabel: { ...typeRamp.label, color: palette.paper },
  buttonLabelDark: { ...typeRamp.label, color: palette.accent },
  error: { ...typeRamp.body, color: palette.statusError },
  updateRow: {
    flexDirection: "row", alignItems: "center", justifyContent: "space-between", gap: layout.gap,
    borderTopWidth: layout.hairline, borderTopColor: palette.line, paddingTop: layout.gap, minHeight: layout.target,
  },
  updateMeta: { flex: 1, gap: 2 },
  updateDot: { width: 7, height: 7, borderRadius: 7, backgroundColor: palette.rust },
  updateTitle: { ...typeRamp.title, flexShrink: 1, color: palette.ink },
  updateAction: { ...typeRamp.label, color: palette.accent },
}));
