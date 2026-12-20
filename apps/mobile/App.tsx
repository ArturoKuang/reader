import { StatusBar } from "expo-status-bar";
import { StyleSheet } from "react-native";
import { SafeAreaProvider, SafeAreaView } from "react-native-safe-area-context";
import { installCryptoPolyfill } from "./src/sync/cryptoPolyfill";
import { SyncProvider } from "./src/ui/sync/SyncProvider";
import { ThemeProvider, useTheme } from "./src/ui/ThemeProvider";
import { UpdaterProvider } from "./src/updater/UpdaterProvider";
import { AppSettingsProvider } from "./src/ui/AppSettingsProvider";
import { AppShell } from "./src/ui/AppShell";

installCryptoPolyfill();

function AppRoot() {
  const { isDark, palette } = useTheme();
  return (
    <SafeAreaView style={[styles.root, { backgroundColor: palette.canvas }]} edges={["top", "left", "right"]}>
      <StatusBar style={isDark ? "light" : "dark"} />
      <SyncProvider>
        <AppSettingsProvider>
          <AppShell />
        </AppSettingsProvider>
      </SyncProvider>
    </SafeAreaView>
  );
}

export default function App() {
  return (
    <SafeAreaProvider>
      <ThemeProvider>
        <UpdaterProvider>
          <AppRoot />
        </UpdaterProvider>
      </ThemeProvider>
    </SafeAreaProvider>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1 },
});
