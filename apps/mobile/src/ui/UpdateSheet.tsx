import { useTheme } from "./ThemeContext";
import {
  ActivityIndicator,
  Modal,
  Pressable,
  ScrollView,
  StyleSheet,
  Switch,
  Text,
  View,
} from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import { isUpdateBusy, type UpdateState } from "../updater/controller";
import { shortSHA, type AppBuildInfo, type UpdateRelease } from "../updater/manifest";
import { themedStyles, tokens } from "./tokens";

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
  const { resolved, reducedMotion } = useTheme();
  const styles = sheets[resolved];
  const insets = useSafeAreaInsets();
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
            <Text style={styles.notesHeading}>Changes</Text>
            <ScrollView style={styles.notesScroll}>
              <Text testID="update-release-notes" style={styles.notesText}>
                {release.notes}
              </Text>
            </ScrollView>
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
    <Modal transparent animationType={reducedMotion ? "none" : "slide"} visible={visible} onRequestClose={busy ? undefined : onClose}>
      <View style={styles.modalRoot}>
        <Pressable
          accessibilityRole="button"
          accessibilityLabel="Dismiss update sheet"
          testID="update-sheet-backdrop"
          disabled={busy}
          onPress={onClose}
          style={styles.backdrop}
        />
        <View
          testID="update-sheet"
          accessibilityLabel="update sheet"
          style={[styles.sheet, { paddingBottom: insets.bottom + 16 }]}
        >
          <View style={styles.handle} />
          <Text testID="update-sheet-headline" style={styles.heading}>
            {headlineFor(state)}
          </Text>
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
              <ActivityIndicator />
              <Text style={styles.copy}>Checking GitHub Releases on main…</Text>
            </View>
          ) : null}

          {state.kind === "upToDate" ? (
            <View style={styles.block}>
              <Text style={styles.copy}>
                You are running the latest build on main ({shortSHA(currentBuild.commitSHA)}).
              </Text>
              <Pressable
                testID="update-check-again"
                accessibilityRole="button"
                accessibilityLabel="Check Again"
                onPress={onCheckForUpdates}
                style={styles.buttonSecondary}
              >
                <Text style={styles.buttonLabelDark}>Check Again</Text>
              </Pressable>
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
                <Pressable
                  testID="update-skip-build"
                  accessibilityRole="button"
                  accessibilityLabel="Skip This Build"
                  onPress={() => {
                    onSkipRelease(state.release);
                    onClose();
                  }}
                  style={[styles.buttonSecondary, styles.flexButton]}
                >
                  <Text style={styles.buttonLabelDark}>Skip This Build</Text>
                </Pressable>
                <Pressable
                  testID="update-later"
                  accessibilityRole="button"
                  accessibilityLabel="Later"
                  onPress={onClose}
                  style={[styles.buttonSecondary, styles.flexButton]}
                >
                  <Text style={styles.buttonLabelDark}>Later</Text>
                </Pressable>
              </View>
            </View>
          ) : null}

          {state.kind === "downloading" ? (
            <View style={styles.block}>
              {state.progress !== null ? (
                <>
                  <View style={styles.track}>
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
                  <ActivityIndicator />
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
              <Pressable
                testID="update-install-action"
                accessibilityRole="button"
                accessibilityLabel="Install Update"
                onPress={() => onDownloadAndInstall(state.release)}
                style={styles.buttonSecondary}
              >
                <Text style={styles.buttonLabelDark}>Install Update</Text>
              </Pressable>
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
              <Pressable
                testID="update-later"
                accessibilityRole="button"
                accessibilityLabel="Later"
                onPress={onClose}
                style={styles.buttonSecondary}
              >
                <Text style={styles.buttonLabelDark}>Later</Text>
              </Pressable>
            </View>
          ) : null}

          {state.kind === "installing" ? (
            <View style={styles.inlineRow}>
              <ActivityIndicator />
              <Text style={styles.copy}>Opening Android package installer…</Text>
            </View>
          ) : null}

          {state.kind === "error" ? (
            <View style={styles.block}>
              <Text testID="update-error-message" style={styles.error}>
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
              <Pressable
                testID="update-close"
                accessibilityRole="button"
                accessibilityLabel="Close"
                onPress={onClose}
                style={styles.buttonSecondary}
              >
                <Text style={styles.buttonLabelDark}>Close</Text>
              </Pressable>
            </View>
          ) : null}

          {!testFlight && (
            <View style={styles.toggleRow}>
              <Text style={styles.toggleLabel}>Check for updates automatically</Text>
              <Switch
                testID="update-auto-check-switch"
                accessibilityLabel="Check for updates automatically"
                value={autoCheckEnabled}
                onValueChange={onToggleAutoCheck}
              />
            </View>
          )}
        </View>
      </View>
    </Modal>
  );
}

const sheets = themedStyles((palette) => StyleSheet.create({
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
  meta: { fontSize: 12, color: palette.muted },
  copy: { fontSize: 14, color: palette.muted, lineHeight: 20 },
  block: { gap: 10 },
  inlineRow: { flexDirection: "row", alignItems: "center", gap: 10, paddingVertical: 8 },
  notesBox: {
    borderWidth: 1,
    borderColor: palette.line,
    borderRadius: 10,
    padding: 10,
    backgroundColor: palette.canvas,
    gap: 4,
  },
  notesHeading: { fontSize: 12, fontWeight: "600", color: palette.ink },
  notesScroll: { maxHeight: 140 },
  notesText: { fontSize: 12, color: palette.ink, lineHeight: 18 },
  linkButton: { alignSelf: "flex-start", minHeight: 32, justifyContent: "center" },
  linkLabel: { fontSize: 13, fontWeight: "600", color: palette.accent },
  track: {
    height: 6,
    borderRadius: 3,
    backgroundColor: palette.line,
    overflow: "hidden",
  },
  fill: {
    height: 6,
    borderRadius: 3,
    backgroundColor: palette.accent,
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
  secondaryRow: { flexDirection: "row", gap: 8 },
  flexButton: { flex: 1 },
  buttonLabel: { color: palette.paper, fontWeight: "600" },
  buttonLabelDark: { color: palette.ink, fontWeight: "600" },
  error: { color: palette.statusError, fontSize: 14, lineHeight: 20 },
  toggleRow: {
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
    borderTopWidth: 1,
    borderTopColor: palette.line,
    paddingTop: tokens.space[2],
    marginTop: tokens.space[1],
    minHeight: tokens.touchTarget,
  },
  toggleLabel: { fontSize: 14, color: palette.ink },
}));
