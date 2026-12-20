import AsyncStorage from "@react-native-async-storage/async-storage";
import { createContext, useContext, useEffect, useState, type ReactNode } from "react";
import { DEFAULT_SETTINGS, parseSettings, serializeSettings, SETTINGS_STORAGE_KEY, type AppSettings } from "../shared/settings";

const AppSettingsContext = createContext<{
  settings: AppSettings;
  ready: boolean;
  updateSettings: (next: AppSettings) => void;
} | null>(null);

// Keep the selected reading theme available on the first frame of each new book.
export function AppSettingsProvider({ children }: { children: ReactNode }) {
  const [settings, setSettings] = useState<AppSettings | null>(null);

  useEffect(() => {
    let cancelled = false;
    void AsyncStorage.getItem(SETTINGS_STORAGE_KEY)
      .then(parseSettings)
      .catch(() => DEFAULT_SETTINGS)
      .then((saved) => {
        if (!cancelled) setSettings((current) => current ?? saved);
      });
    return () => {
      cancelled = true;
    };
  }, []);

  function updateSettings(next: AppSettings) {
    setSettings(next);
    void AsyncStorage.setItem(SETTINGS_STORAGE_KEY, serializeSettings(next)).catch(() => {});
  }

  return (
    <AppSettingsContext.Provider value={{ settings: settings ?? DEFAULT_SETTINGS, ready: settings !== null, updateSettings }}>
      {children}
    </AppSettingsContext.Provider>
  );
}

export function useAppSettings() {
  const value = useContext(AppSettingsContext);
  if (!value) throw new Error("useAppSettings requires AppSettingsProvider");
  return value;
}
