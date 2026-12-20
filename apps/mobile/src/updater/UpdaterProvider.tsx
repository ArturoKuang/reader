import AsyncStorage from "@react-native-async-storage/async-storage";
import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useState,
  useSyncExternalStore,
  type ReactNode,
} from "react";
import { AppState } from "react-native";
import {
  DEFAULT_INITIAL_CHECK_DELAY_MS,
  UpdaterController,
  availableReleaseOf,
  type UpdaterSnapshot,
} from "./controller";
import type { UpdateRelease } from "./manifest";
import { createNativeUpdaterBridge } from "./native";

export interface UpdaterContextValue extends UpdaterSnapshot {
  readonly shouldShowBanner: boolean;
  checkForUpdates(manual: boolean): Promise<void>;
  downloadAndInstall(release: UpdateRelease): Promise<void>;
  openInstallPermissionSettings(): Promise<void>;
  recheckInstallPermission(): Promise<void>;
  skipRelease(release: UpdateRelease): Promise<void>;
  dismissBanner(): void;
  setAutoCheckEnabled(enabled: boolean): Promise<void>;
  openReleasePage(release: UpdateRelease): Promise<void>;
}

const UpdaterContext = createContext<UpdaterContextValue | null>(null);

export function useUpdater(): UpdaterContextValue | null {
  return useContext(UpdaterContext);
}

export function UpdaterProvider({
  children,
  controller: injectedController,
  enableBackgroundChecks = true,
  initialCheckDelayMs = DEFAULT_INITIAL_CHECK_DELAY_MS,
}: {
  children: ReactNode;
  controller?: UpdaterController;
  enableBackgroundChecks?: boolean;
  initialCheckDelayMs?: number;
}) {
  const [{ bridge, controller }] = useState(() => {
    const nextBridge = createNativeUpdaterBridge();
    const nextController =
      injectedController ??
      new UpdaterController({
        bridge: nextBridge,
        storage: AsyncStorage,
      });
    return { bridge: nextBridge, controller: nextController };
  });

  const snapshot = useSyncExternalStore(
    (listener) => controller.subscribe(listener),
    () => controller.getSnapshot(),
    () => controller.getSnapshot(),
  );

  useEffect(() => {
    let cancelled = false;
    let timer: ReturnType<typeof setTimeout> | null = null;
    void controller.init().then(() => {
      if (cancelled || !enableBackgroundChecks) return;
      timer = setTimeout(() => {
        if (!cancelled) void controller.checkIfDue();
      }, initialCheckDelayMs);
    });
    return () => {
      cancelled = true;
      if (timer) clearTimeout(timer);
    };
  }, [controller, enableBackgroundChecks, initialCheckDelayMs]);

  useEffect(() => {
    const subscription = AppState.addEventListener("change", (nextState) => {
      if (nextState !== "active") return;
      void controller.recheckInstallPermission();
      if (enableBackgroundChecks) {
        void controller.checkIfDue();
      }
    });
    return () => subscription.remove();
  }, [controller, enableBackgroundChecks]);

  const openReleasePage = useCallback(
    async (release: UpdateRelease) => {
      await bridge.openExternalUrl(release.releaseURL);
    },
    [bridge],
  );

  const value = useMemo<UpdaterContextValue>(() => {
    const release = availableReleaseOf(snapshot.state);
    const shouldShowBanner =
      release !== null &&
      snapshot.state.kind !== "installing" &&
      snapshot.bannerDismissedBuild !== release.buildNumber;

    return {
      ...snapshot,
      shouldShowBanner,
      checkForUpdates: (manual) => controller.checkForUpdates({ manual }),
      downloadAndInstall: (target) => controller.downloadAndInstall(target),
      openInstallPermissionSettings: () => controller.openInstallPermissionSettings(),
      recheckInstallPermission: () => controller.recheckInstallPermission(),
      skipRelease: (target) => controller.skipRelease(target),
      dismissBanner: () => controller.dismissBanner(),
      setAutoCheckEnabled: (enabled) => controller.setAutoCheckEnabled(enabled),
      openReleasePage,
    };
  }, [controller, openReleasePage, snapshot]);

  return <UpdaterContext.Provider value={value}>{children}</UpdaterContext.Provider>;
}
