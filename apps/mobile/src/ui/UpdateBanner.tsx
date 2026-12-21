import { useTheme } from "./ThemeContext";
import { Pressable, StyleSheet, Text, View } from "react-native";
import { availableReleaseOf, type UpdateState } from "../updater/controller";
import { layout, PaperAction, typeRamp } from "./Paper";
import { themedStyles } from "./tokens";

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
        <Text style={styles.label} numberOfLines={2}>
          {label}
        </Text>
        <Text style={styles.cta}>{cta}</Text>
      </Pressable>
      <PaperAction testID="update-banner-dismiss" label="Dismiss update banner" icon="close" iconOnly onPress={onDismiss} />
    </View>
  );
}

const sheets = themedStyles((palette) => StyleSheet.create({
  banner: {
    flexDirection: "row", alignItems: "center",
    marginHorizontal: layout.gutter, paddingVertical: 4, minHeight: layout.target,
    backgroundColor: palette.paper, borderBottomWidth: layout.hairline, borderColor: palette.line,
  },
  main: { flex: 1, flexDirection: "row", alignItems: "center", gap: layout.gap, minHeight: layout.target },
  dot: { width: 7, height: 7, borderRadius: 4, backgroundColor: palette.rust },
  label: { ...typeRamp.body, flex: 1, color: palette.ink },
  cta: { ...typeRamp.label, color: palette.accent },
}));
