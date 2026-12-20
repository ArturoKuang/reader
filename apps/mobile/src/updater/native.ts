import { Linking, NativeEventEmitter, NativeModules, Platform } from "react-native";
import appConfig from "../../app.json";
import { buildAppBuildInfo, type AppBuildInfo } from "./manifest";

export interface NativeUpdaterBridge {
  readonly platform: "android" | "ios" | "other";
  readonly canSelfInstall: boolean;
  getBuildInfo(): Promise<AppBuildInfo>;
  downloadAndVerifyApk(
    url: string,
    expectedSha256: string,
    fileName: string,
    onProgress: (fraction: number | null) => void,
  ): Promise<string>;
  canRequestPackageInstalls(): Promise<boolean>;
  openInstallPermissionSettings(): Promise<void>;
  installApk(filePath: string): Promise<void>;
  cleanupStaleApks(): Promise<void>;
  openExternalUrl(url: string): Promise<void>;
}

interface ReaderUpdaterNativeModule {
  getBuildInfo(): Promise<{
    marketingVersion?: string;
    buildNumber?: number;
    channel?: string;
    commitSHA?: string;
    builtAt?: string;
    version?: string;
  }>;
  downloadAndVerifyApk(url: string, expectedSha256: string, fileName: string): Promise<string>;
  canRequestPackageInstalls(): Promise<boolean>;
  openInstallPermissionSettings(): Promise<void>;
  installApk(filePath: string): Promise<void>;
  cleanupStaleApks(): Promise<void>;
  addListener(eventName: string): void;
  removeListeners(count: number): void;
}

const PROGRESS_EVENT = "ReaderUpdaterDownloadProgress";

function nativeModule(): ReaderUpdaterNativeModule | null {
  const modules = NativeModules as Record<string, unknown> | undefined;
  const mod = modules?.ReaderUpdater;
  if (!mod || typeof mod !== "object") return null;
  const candidate = mod as Partial<ReaderUpdaterNativeModule>;
  if (typeof candidate.getBuildInfo !== "function") return null;
  return {
    getBuildInfo: candidate.getBuildInfo.bind(mod),
    downloadAndVerifyApk: candidate.downloadAndVerifyApk!.bind(mod),
    canRequestPackageInstalls: candidate.canRequestPackageInstalls!.bind(mod),
    openInstallPermissionSettings: candidate.openInstallPermissionSettings!.bind(mod),
    installApk: candidate.installApk!.bind(mod),
    cleanupStaleApks: candidate.cleanupStaleApks!.bind(mod),
    addListener:
      typeof candidate.addListener === "function" ? candidate.addListener.bind(mod) : () => undefined,
    removeListeners:
      typeof candidate.removeListeners === "function" ? candidate.removeListeners.bind(mod) : () => undefined,
  };
}

function readFallbackBuildInfo(): AppBuildInfo {
  const iosBuild = process.env.EXPO_PUBLIC_READER_IOS_BUILD_NUMBER;
  const iosCommit = process.env.EXPO_PUBLIC_READER_IOS_COMMIT;
  if (Platform.OS === "ios" && iosBuild && iosCommit) {
    return buildAppBuildInfo({
      marketingVersion: appConfig.expo.version,
      buildNumber: Number(iosBuild),
      channel: "testflight",
      commitSHA: iosCommit,
      version: `${appConfig.expo.version} (${iosBuild})`,
    });
  }
  const expo = appConfig.expo as {
    version?: string;
    extra?: {
      readerBuild?: {
        marketingVersion?: string;
        buildNumber?: number;
        channel?: string;
        commitSHA?: string;
        builtAt?: string;
        version?: string;
      };
    };
  };
  const readerBuild = expo.extra?.readerBuild;
  return buildAppBuildInfo({
    marketingVersion: readerBuild?.marketingVersion ?? expo.version ?? "1.0.0",
    buildNumber: readerBuild?.buildNumber ?? 0,
    channel: readerBuild?.channel ?? "dev",
    commitSHA: readerBuild?.commitSHA ?? "dev",
    builtAt: readerBuild?.builtAt ?? "",
    version: readerBuild?.version,
  });
}

export function createNativeUpdaterBridge(): NativeUpdaterBridge {
  const platform: "android" | "ios" | "other" =
    Platform.OS === "android" ? "android" : Platform.OS === "ios" ? "ios" : "other";

  return {
    platform,
    get canSelfInstall(): boolean {
      return platform === "android" && nativeModule() !== null;
    },

    async getBuildInfo(): Promise<AppBuildInfo> {
      const mod = nativeModule();
      if (mod) {
        const raw = await mod.getBuildInfo();
        return buildAppBuildInfo(raw);
      }
      return readFallbackBuildInfo();
    },

    async downloadAndVerifyApk(
      url: string,
      expectedSha256: string,
      fileName: string,
      onProgress: (fraction: number | null) => void,
    ): Promise<string> {
      const mod = nativeModule();
      if (!mod) {
        throw new Error("In-app APK installation is only available in Android native builds.");
      }
      const emitter = new NativeEventEmitter(mod);
      const sub = emitter.addListener(PROGRESS_EVENT, (payload: unknown) => {
        if (typeof payload !== "object" || payload === null) return;
        const fraction = (payload as { fraction?: unknown }).fraction;
        if (typeof fraction === "number" && Number.isFinite(fraction)) {
          onProgress(Math.min(Math.max(fraction, 0), 1));
        } else {
          onProgress(null);
        }
      });
      try {
        return await mod.downloadAndVerifyApk(url, expectedSha256, fileName);
      } finally {
        sub.remove();
      }
    },

    async canRequestPackageInstalls(): Promise<boolean> {
      const mod = nativeModule();
      if (!mod) return false;
      return mod.canRequestPackageInstalls();
    },

    async openInstallPermissionSettings(): Promise<void> {
      const mod = nativeModule();
      if (!mod) return;
      await mod.openInstallPermissionSettings();
    },

    async installApk(filePath: string): Promise<void> {
      const mod = nativeModule();
      if (!mod) {
        throw new Error("In-app APK installation is only available in Android native builds.");
      }
      await mod.installApk(filePath);
    },

    async cleanupStaleApks(): Promise<void> {
      const mod = nativeModule();
      if (!mod) return;
      await mod.cleanupStaleApks();
    },

    async openExternalUrl(url: string): Promise<void> {
      if (!url.toLowerCase().startsWith("https://")) {
        throw new Error(`Refusing to open non-HTTPS release URL: ${url}`);
      }
      await Linking.openURL(url);
    },
  };
}
