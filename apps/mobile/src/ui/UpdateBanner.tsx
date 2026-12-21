import { useTheme } from "./ThemeContext";
import { Pressable, StyleSheet, Text, View } from "react-native";
import { availableReleaseOf, type UpdateState } from "../updater/controller";
import { themedStyles, tokens } from "./tokens";

export function UpdateBanner({
  state,
  onOpen,
  onDismiss,
}: {
  state: UpdateState;
  onOpen: () => void;
  onDismiss: () => void;
}) {
  const styles = sheets[useTheme().resolved];
  const release = availableReleaseOf(state);
  if (!release || state.kind === "installing") return null;

  let label = `Update available (${release.shortSHA})`;
  let cta = "Update";
  if (state.kind === "downloading") {
    label =
      state.progress !== null
        ? `Downloading update… ${Math.round(state.progress * 100)}%`
        : "Downloading update…";
    cta = "Details";
  } else if (state.kind === "readyToInstall") {
    label = `Update ready (${release.shortSHA})`;
    cta = "Install";
  } else if (state.kind === "needsPermission") {
    label = "Allow Reader to install updates";
    cta = "Continue";
  }

  return (
    <View testID="update-banner" style={styles.banner}>
      <Pressable
        testID="update-banner-open"
        accessibilityRole="button"
        accessibilityLabel={`${label}. ${cta}`}
        onPress={onOpen}
        style={styles.main}
      >
        <View style={styles.dot} />
        <Text style={styles.label} numberOfLines={1}>
          {label}
        </Text>
        <Text style={styles.cta}>{cta}</Text>
      </Pressable>
      <Pressable
        testID="update-banner-dismiss"
        accessibilityRole="button"
        accessibilityLabel="Dismiss update banner"
        onPress={onDismiss}
        hitSlop={8}
        style={styles.dismiss}
      >
        <Text style={styles.dismissLabel}>×</Text>
      </Pressable>
    </View>
  );
}

const sheets = themedStyles((palette) => StyleSheet.create({
  banner: {
    flexDirection: "row",
    alignItems: "center",
    marginHorizontal: 14,
    marginTop: tokens.space[2],
    paddingLeft: 12,
    paddingRight: 4,
    minHeight: tokens.touchTarget,
    borderRadius: tokens.radius.card,
    backgroundColor: palette.paper,
    borderWidth: 1,
    borderColor: palette.line,
  },
  main: {
    flex: 1,
    flexDirection: "row",
    alignItems: "center",
    gap: 8,
    minHeight: tokens.touchTarget,
  },
  dot: {
    width: 8,
    height: 8,
    borderRadius: 8,
    backgroundColor: palette.accent,
  },
  label: {
    flex: 1,
    fontSize: 13,
    fontWeight: "500",
    color: palette.ink,
  },
  cta: {
    fontSize: 13,
    fontWeight: "600",
    color: palette.accent,
  },
  dismiss: {
    minWidth: tokens.touchTarget,
    minHeight: tokens.touchTarget,
    alignItems: "center",
    justifyContent: "center",
  },
  dismissLabel: {
    fontSize: 20,
    lineHeight: 22,
    color: palette.muted,
  },
}));
