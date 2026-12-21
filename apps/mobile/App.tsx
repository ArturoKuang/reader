import { SafeAreaProvider } from "react-native-safe-area-context";
import { installCryptoPolyfill } from "./src/sync/cryptoPolyfill";
import { SyncProvider } from "./src/ui/sync/SyncProvider";
import { ThemeProvider } from "./src/ui/ThemeProvider";
import { UpdaterProvider } from "./src/updater/UpdaterProvider";
import { AppSettingsProvider } from "./src/ui/AppSettingsProvider";
import { AppShell } from "./src/ui/AppShell";

installCryptoPolyfill();

export default function App() {
  return (
    <SafeAreaProvider>
      <ThemeProvider>
        <UpdaterProvider>
          <SyncProvider>
            <AppSettingsProvider>
              <AppShell />
            </AppSettingsProvider>
          </SyncProvider>
        </UpdaterProvider>
      </ThemeProvider>
    </SafeAreaProvider>
  );
}
