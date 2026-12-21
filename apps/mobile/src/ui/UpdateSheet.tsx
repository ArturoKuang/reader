import { useTheme } from "./ThemeContext";
import {
  ActivityIndicator,
  Pressable,
  StyleSheet,
  Switch,
  Text,
  View,
} from "react-native";
import { layout, PaperAction, SectionLabel, typeRamp } from "./Paper";
import { PaperSheet } from "./PaperSheet";
import { isUpdateBusy, type UpdateState } from "../updater/controller";
import { shortSHA, type AppBuildInfo, type UpdateRelease } from "../updater/manifest";
import { themedStyles } from "./tokens";

export interface UpdateSheetProps {
  visible: boolean;
  state: UpdateState;
  currentBuild: AppBuildInfo;
  autoCheckEnabled: boolean;
  canSelfInstall: boolean;
  onClose: () => void;
  onCheckForUpdates: () => void;
  onDownloadAndInstall: (release: UpdateRelease) => void;
  onOpenInstallPermissionSettings: () => void;
  onSkipRelease: (release: UpdateRelease) => void;
  onToggleAutoCheck: (enabled: boolean) => void;
  onOpenReleasePage: (release: UpdateRelease) => void;
}

function formatBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) return "";
  if (bytes < 1024 * 1024) return `${Math.max(1, Math.round(bytes / 1024))} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

function headlineFor(state: UpdateState): string {
  switch (state.kind) {
    case "idle":
      return "App Updates";
    case "checking":
      return "Checking for Updates…";
    case "upToDate":
      return "Reader is Up to Date";
    case "available":
      return `Update Available — ${state.release.version}`;
    case "downloading":
      return `Downloading ${state.release.shortSHA}…`;
    case "needsPermission":
      return "Install Permission Needed";
    case "readyToInstall":
      return `Update Ready — ${state.release.version}`;
    case "installing":
      return `Installing ${state.release.shortSHA}…`;
    case "error":
      return "Update Check Failed";
  }
}

export function UpdateSheet({
  visible,
  state,
  currentBuild,
  autoCheckEnabled,
  canSelfInstall,
  onClose,
  onCheckForUpdates,
  onDownloadAndInstall,
  onOpenInstallPermissionSettings,
  onSkipRelease,
  onToggleAutoCheck,
  onOpenReleasePage,
}: UpdateSheetProps) {
  const { resolved, palette } = useTheme();
  const styles = sheets[resolved];
  const busy = isUpdateBusy(state);
  const testFlight = currentBuild.channel === "testflight";

  const releaseDetails = (release: UpdateRelease) => {
    const sizeText = formatBytes(release.artifact.size);
    return (
      <View style={styles.block}>
        <Text style={styles.meta}>
          Build {release.buildNumber} · {release.shortSHA}
          {sizeText ? ` · ${sizeText}` : ""}
        </Text>
        {release.notes.trim() ? (
          <View style={styles.notesBox}>
            <SectionLabel>Changes</SectionLabel>
            <Text testID="update-release-notes" style={styles.notesText}>{release.notes}</Text>
          </View>
        ) : null}
        {release.releaseURL ? (
          <Pressable
            testID="update-github-link"
            accessibilityRole="link"
            accessibilityLabel="View release on GitHub"
            onPress={() => onOpenReleasePage(release)}
            style={styles.linkButton}
          >
            <Text style={styles.linkLabel}>View release on GitHub</Text>
          </Pressable>
        ) : null}
      </View>
    );
  };

  return (
    <PaperSheet name="update" visible={visible} busy={busy} onClose={onClose} title={headlineFor(state)}>
      <Text testID="update-installed-version" style={styles.meta}>
        Installed: {currentBuild.version}
      </Text>

      {testFlight ? (
        <View style={styles.block}>
          <Text style={styles.copy}>
            Open TestFlight and select Reader to check for updates or enable automatic updates.
          </Text>
          <Pressable accessibilityRole="button" onPress={onClose} style={styles.button}>
            <Text style={styles.buttonLabel}>Done</Text>
          </Pressable>
        </View>
      ) : state.kind === "idle" ? (
        <View style={styles.block}>
          <Text style={styles.copy}>
            Checks GitHub Releases on main and verifies the release signature before downloading.
          </Text>
          <Pressable
            testID="update-check-now"
            accessibilityRole="button"
            accessibilityLabel="Check for Updates"
            onPress={onCheckForUpdates}
            style={styles.button}
          >
            <Text style={styles.buttonLabel}>Check for Updates</Text>
          </Pressable>
        </View>
      ) : null}

      {state.kind === "checking" ? (
        <View style={styles.inlineRow}>
          <ActivityIndicator color={palette.accent} />
          <Text style={styles.copy}>Checking GitHub Releases on main…</Text>
        </View>
      ) : null}

      {state.kind === "upToDate" ? (
        <View style={styles.block}>
          <Text style={styles.copy}>
            You are running the latest build on main ({shortSHA(currentBuild.commitSHA)}).
          </Text>
          <PaperAction testID="update-check-again" label="Check Again" onPress={onCheckForUpdates} />
          <Pressable
            testID="update-close"
            accessibilityRole="button"
            accessibilityLabel="Done"
            onPress={onClose}
            style={styles.button}
          >
            <Text style={styles.buttonLabel}>Done</Text>
          </Pressable>
        </View>
      ) : null}

      {state.kind === "available" ? (
        <View style={styles.block}>
          {releaseDetails(state.release)}
          {!canSelfInstall ? (
            <Text style={styles.copy}>
              In-app APK installation is available on Android. Open GitHub Releases to view this build.
            </Text>
          ) : null}
          <Pressable
            testID="update-install-action"
            accessibilityRole="button"
            accessibilityLabel={canSelfInstall ? "Download and Install" : "View Release on GitHub"}
            onPress={() => onDownloadAndInstall(state.release)}
            style={styles.button}
          >
            <Text style={styles.buttonLabel}>
              {canSelfInstall ? "Download & Install" : "View Release on GitHub"}
            </Text>
          </Pressable>
          <View style={styles.secondaryRow}>
            <PaperAction testID="update-skip-build" label="Skip This Build" onPress={() => {
              onSkipRelease(state.release);
              onClose();
            }} />
            <PaperAction testID="update-later" label="Later" onPress={onClose} />
          </View>
        </View>
      ) : null}

      {state.kind === "downloading" ? (
        <View style={styles.block}>
          {state.progress !== null ? (
            <>
              <View style={styles.track} accessible accessibilityRole="progressbar" accessibilityLabel="Downloading update"
                accessibilityValue={{ min: 0, max: 100, now: Math.round(state.progress * 100) }}>
                <View
                  style={[styles.fill, { width: `${Math.round(state.progress * 100)}%` }]}
                />
              </View>
              <Text testID="update-download-progress" style={styles.copy}>
                {Math.round(state.progress * 100)}% downloaded
              </Text>
            </>
          ) : (
            <View style={styles.inlineRow}>
              <ActivityIndicator color={palette.accent} />
              <Text style={styles.copy}>Downloading and verifying APK…</Text>
            </View>
          )}
        </View>
      ) : null}

      {state.kind === "needsPermission" ? (
        <View style={styles.block}>
          <Text style={styles.copy}>
            Update downloaded and verified. Allow Reader to install apps in Android Settings, then return here and tap Install Update.
          </Text>
          <Pressable
            testID="update-open-settings"
            accessibilityRole="button"
            accessibilityLabel="Open Android Settings"
            onPress={onOpenInstallPermissionSettings}
            style={styles.button}
          >
            <Text style={styles.buttonLabel}>Open Android Settings</Text>
          </Pressable>
          <PaperAction testID="update-install-action" label="Install Update" onPress={() => onDownloadAndInstall(state.release)} />
        </View>
      ) : null}

      {state.kind === "readyToInstall" ? (
        <View style={styles.block}>
          <Text style={styles.copy}>
            Downloaded and SHA-256 verified. Tap below to open the Android installer.
          </Text>
          {releaseDetails(state.release)}
          <Pressable
            testID="update-install-action"
            accessibilityRole="button"
            accessibilityLabel="Install Update"
            onPress={() => onDownloadAndInstall(state.release)}
            style={styles.button}
          >
            <Text style={styles.buttonLabel}>Install Update</Text>
          </Pressable>
          <PaperAction testID="update-later" label="Later" onPress={onClose} />
        </View>
      ) : null}

      {state.kind === "installing" ? (
        <View style={styles.inlineRow}>
          <ActivityIndicator color={palette.accent} />
          <Text style={styles.copy}>Opening Android package installer…</Text>
        </View>
      ) : null}

      {state.kind === "error" ? (
        <View style={styles.block}>
          <Text accessibilityLiveRegion="polite" testID="update-error-message" style={styles.error}>
            {state.message}
          </Text>
          <Pressable
            testID="update-try-again"
            accessibilityRole="button"
            accessibilityLabel="Try Again"
            onPress={() => {
              if (state.release) onDownloadAndInstall(state.release);
              else onCheckForUpdates();
            }}
            style={styles.button}
          >
            <Text style={styles.buttonLabel}>Try Again</Text>
          </Pressable>
          <PaperAction testID="update-close" label="Close" onPress={onClose} />
        </View>
      ) : null}

      {!testFlight && (
        <View style={styles.toggleRow}>
          <Text style={styles.toggleLabel}>Check for updates automatically</Text>
          <Switch
            testID="update-auto-check-switch"
            accessibilityLabel="Check for updates automatically"
            hitSlop={8}
            trackColor={{ true: palette.accent }}
            value={autoCheckEnabled}
            onValueChange={onToggleAutoCheck}
          />
        </View>
      )}
    </PaperSheet>
  );
}


const sheets = themedStyles((palette) => StyleSheet.create({
  meta: { ...typeRamp.meta, fontVariant: ["tabular-nums"], color: palette.muted },
  copy: { ...typeRamp.body, color: palette.inkSecondary, flexShrink: 1 },
  block: { gap: layout.gap },
  inlineRow: { flexDirection: "row", alignItems: "center", gap: layout.gap, paddingVertical: 8 },
  notesBox: { gap: 6, paddingTop: layout.inset, borderTopWidth: layout.hairline, borderColor: palette.line },
  notesText: { ...typeRamp.passage, color: palette.ink },
  linkButton: { alignSelf: "flex-start", minHeight: layout.target, justifyContent: "center" },
  linkLabel: { ...typeRamp.label, color: palette.accent },
  track: { height: 5, borderRadius: 3, backgroundColor: palette.line, overflow: "hidden" },
  fill: { height: 5, borderRadius: 3, backgroundColor: palette.accent },
  button: {
    minHeight: layout.target, borderRadius: layout.radius, backgroundColor: palette.ink,
    alignItems: "center", justifyContent: "center", paddingHorizontal: layout.inset,
  },
  secondaryRow: { flexDirection: "row", flexWrap: "wrap", gap: layout.gap, justifyContent: "space-between" },
  buttonLabel: { ...typeRamp.label, color: palette.paper, textAlign: "center" },
  error: { ...typeRamp.body, color: palette.statusError },
  toggleRow: {
    flexDirection: "row", alignItems: "center", justifyContent: "space-between", gap: layout.gap,
    borderTopWidth: layout.hairline, borderTopColor: palette.line, paddingTop: layout.inset,
    minHeight: layout.target,
  },
  toggleLabel: { ...typeRamp.body, flexShrink: 1, color: palette.ink },
}));
