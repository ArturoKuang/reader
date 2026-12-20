import {
  ANDROID_APK_ARTIFACT_KEY,
  DEFAULT_ALLOWED_URL_PREFIX,
  DEFAULT_MOBILE_MANIFEST_URL,
  DEFAULT_UPDATE_PUBLIC_KEY_BASE64,
  buildAppBuildInfo,
  decodeUtf8,
  evaluateUpdate,
  parseManifestBytes,
  verifyManifestSignature,
  type AppBuildInfo,
  type UpdateRelease,
} from "./manifest";
import type { NativeUpdaterBridge } from "./native";

export type UpdateState =
  | { readonly kind: "idle" }
  | { readonly kind: "checking" }
  | { readonly kind: "upToDate" }
  | { readonly kind: "available"; readonly release: UpdateRelease }
  | { readonly kind: "downloading"; readonly release: UpdateRelease; readonly progress: number | null }
  | { readonly kind: "needsPermission"; readonly release: UpdateRelease; readonly apkPath: string }
  | { readonly kind: "readyToInstall"; readonly release: UpdateRelease; readonly apkPath: string }
  | { readonly kind: "installing"; readonly release: UpdateRelease }
  | { readonly kind: "error"; readonly message: string; readonly release?: UpdateRelease };

export interface UpdaterStorage {
  getItem(key: string): Promise<string | null>;
  setItem(key: string, value: string): Promise<void>;
  removeItem(key: string): Promise<void>;
}

export interface HttpFetchResponse {
  readonly status: number;
  readonly bytes: Uint8Array;
}

export type FetchBytes = (url: string) => Promise<HttpFetchResponse>;

export const AUTO_CHECK_STORAGE_KEY = "reader.updater.autoCheck";
export const SKIPPED_BUILD_STORAGE_KEY = "reader.updater.skippedBuild";
export const LAST_CHECKED_STORAGE_KEY = "reader.updater.lastCheckedAt";

export const DEFAULT_CHECK_INTERVAL_MS = 4 * 60 * 60 * 1000;
export const DEFAULT_INITIAL_CHECK_DELAY_MS = 30 * 1000;

export function isUpdateBusy(state: UpdateState): boolean {
  return state.kind === "checking" || state.kind === "downloading" || state.kind === "installing";
}

export function availableReleaseOf(state: UpdateState): UpdateRelease | null {
  switch (state.kind) {
    case "available":
    case "downloading":
    case "needsPermission":
    case "readyToInstall":
    case "installing":
      return state.release;
    default:
      return null;
  }
}

export function apkFileNameFor(release: UpdateRelease): string {
  const safeSha = release.shortSHA.replace(/[^a-zA-Z0-9_-]/g, "") || "release";
  return `Reader-android-${release.buildNumber}-${safeSha}.apk`;
}

export async function defaultFetchBytes(url: string): Promise<HttpFetchResponse> {
  const response = await fetch(url, {
    method: "GET",
    headers: { "Cache-Control": "no-cache" },
  });
  const buffer = await response.arrayBuffer();
  return { status: response.status, bytes: new Uint8Array(buffer) };
}

export interface UpdaterSnapshot {
  readonly state: UpdateState;
  readonly currentBuild: AppBuildInfo;
  readonly autoCheckEnabled: boolean;
  readonly bannerDismissedBuild: number;
  readonly canSelfInstall: boolean;
  readonly platform: NativeUpdaterBridge["platform"];
  readonly lastCheckedAt: number | null;
}

export interface UpdaterControllerOptions {
  readonly bridge: NativeUpdaterBridge;
  readonly storage: UpdaterStorage;
  readonly fetchBytes?: FetchBytes;
  readonly manifestUrl?: string;
  readonly publicKeyBase64?: string;
  readonly allowedURLPrefix?: string | null;
  readonly artifactKey?: string;
  readonly checkIntervalMs?: number;
  readonly now?: () => number;
}

export class UpdaterController {
  private readonly bridge: NativeUpdaterBridge;
  private readonly storage: UpdaterStorage;
  private readonly fetchBytes: FetchBytes;
  private readonly manifestUrl: string;
  private readonly publicKeyBase64: string;
  private readonly allowedURLPrefix: string | null;
  private readonly artifactKey: string;
  private readonly checkIntervalMs: number;
  private readonly now: () => number;

  private listeners = new Set<() => void>();
  private state: UpdateState = { kind: "idle" };
  private currentBuild: AppBuildInfo = buildAppBuildInfo({ marketingVersion: "1.0.0" });
  private autoCheckEnabled = true;
  private skippedBuild = 0;
  private bannerDismissedBuild = 0;
  private lastCheckedAt: number | null = null;
  private initialized = false;
  private snapshotCache: UpdaterSnapshot | null = null;

  constructor(options: UpdaterControllerOptions) {
    this.bridge = options.bridge;
    this.storage = options.storage;
    this.fetchBytes = options.fetchBytes ?? defaultFetchBytes;
    this.manifestUrl = options.manifestUrl ?? DEFAULT_MOBILE_MANIFEST_URL;
    this.publicKeyBase64 = options.publicKeyBase64 ?? DEFAULT_UPDATE_PUBLIC_KEY_BASE64;
    this.allowedURLPrefix =
      options.allowedURLPrefix === undefined ? DEFAULT_ALLOWED_URL_PREFIX : options.allowedURLPrefix;
    this.artifactKey = options.artifactKey ?? ANDROID_APK_ARTIFACT_KEY;
    this.checkIntervalMs = options.checkIntervalMs ?? DEFAULT_CHECK_INTERVAL_MS;
    this.now = options.now ?? (() => Date.now());
  }

  subscribe(listener: () => void): () => void {
    this.listeners.add(listener);
    return () => {
      this.listeners.delete(listener);
    };
  }

  getSnapshot(): UpdaterSnapshot {
    if (!this.snapshotCache) {
      this.snapshotCache = {
        state: this.state,
        currentBuild: this.currentBuild,
        autoCheckEnabled: this.autoCheckEnabled,
        bannerDismissedBuild: this.bannerDismissedBuild,
        canSelfInstall: this.bridge.canSelfInstall,
        platform: this.bridge.platform,
        lastCheckedAt: this.lastCheckedAt,
      };
    }
    return this.snapshotCache;
  }

  shouldShowBanner(): boolean {
    const release = availableReleaseOf(this.state);
    if (!release) return false;
    if (this.state.kind === "installing") return false;
    return this.bannerDismissedBuild !== release.buildNumber;
  }

  async init(): Promise<void> {
    if (this.initialized) return;
    this.initialized = true;
    const [buildInfo, rawAutoCheck, rawSkipped, rawLastChecked] = await Promise.all([
      this.bridge.getBuildInfo().catch(() => this.currentBuild),
      this.storage.getItem(AUTO_CHECK_STORAGE_KEY).catch(() => null),
      this.storage.getItem(SKIPPED_BUILD_STORAGE_KEY).catch(() => null),
      this.storage.getItem(LAST_CHECKED_STORAGE_KEY).catch(() => null),
    ]);
    this.currentBuild = buildInfo;
    if (rawAutoCheck === "false") this.autoCheckEnabled = false;
    else if (rawAutoCheck === "true") this.autoCheckEnabled = true;

    const parsedSkipped = rawSkipped ? Number.parseInt(rawSkipped, 10) : 0;
    this.skippedBuild = Number.isInteger(parsedSkipped) && parsedSkipped > 0 ? parsedSkipped : 0;

    const parsedLast = rawLastChecked ? Number.parseInt(rawLastChecked, 10) : NaN;
    this.lastCheckedAt = Number.isFinite(parsedLast) && parsedLast > 0 ? parsedLast : null;

    await this.bridge.cleanupStaleApks().catch(() => undefined);
    this.emit();
  }

  async setAutoCheckEnabled(enabled: boolean): Promise<void> {
    this.autoCheckEnabled = enabled;
    await this.storage.setItem(AUTO_CHECK_STORAGE_KEY, enabled ? "true" : "false").catch(() => undefined);
    this.emit();
  }

  dismissBanner(): void {
    const release = availableReleaseOf(this.state);
    if (!release) return;
    this.bannerDismissedBuild = release.buildNumber;
    this.emit();
  }

  async skipRelease(release: UpdateRelease): Promise<void> {
    this.skippedBuild = release.buildNumber;
    this.bannerDismissedBuild = release.buildNumber;
    await this.storage.setItem(SKIPPED_BUILD_STORAGE_KEY, String(release.buildNumber)).catch(() => undefined);
    this.setState({ kind: "idle" });
  }

  async checkIfDue(): Promise<void> {
    if (!this.autoCheckEnabled) return;
    if (isUpdateBusy(this.state)) return;
    if (this.lastCheckedAt !== null && this.now() - this.lastCheckedAt < this.checkIntervalMs) {
      return;
    }
    await this.checkForUpdates({ manual: false });
  }

  async checkForUpdates({ manual }: { manual: boolean }): Promise<void> {
    if (isUpdateBusy(this.state)) return;
    if (!this.initialized) await this.init();
    // TestFlight delivers its own builds independently of the signed Android feed.
    if (this.currentBuild.channel === "testflight") return;

    if (manual) {
      this.skippedBuild = 0;
      await this.storage.removeItem(SKIPPED_BUILD_STORAGE_KEY).catch(() => undefined);
      this.setState({ kind: "checking" });
    }

    try {
      const manifestResp = await this.fetchRequired(this.manifestUrl);
      const sigResp = await this.fetchRequired(`${this.manifestUrl}.sig`);

      // Verify Ed25519 signature over raw bytes BEFORE JSON parsing (NoUnverifiedInstall).
      verifyManifestSignature(manifestResp.bytes, decodeUtf8(sigResp.bytes), this.publicKeyBase64);
      const manifest = parseManifestBytes(manifestResp.bytes);
      const decision = evaluateUpdate({
        manifest,
        current: this.currentBuild,
        artifactKey: this.artifactKey,
        allowDevUpgrade: manual,
        allowedURLPrefix: this.allowedURLPrefix,
      });

      const checkedAt = this.now();
      this.lastCheckedAt = checkedAt;
      await this.storage.setItem(LAST_CHECKED_STORAGE_KEY, String(checkedAt)).catch(() => undefined);

      if (decision.kind === "upToDate") {
        if (manual) this.setState({ kind: "upToDate" });
        else this.emit();
        return;
      }

      const release = decision.release;
      if (!manual && this.skippedBuild === release.buildNumber) {
        this.emit();
        return;
      }

      // Keep an already-downloaded verified APK for the exact same release.
      if (
        (this.state.kind === "readyToInstall" || this.state.kind === "needsPermission") &&
        this.state.release.buildNumber === release.buildNumber &&
        this.state.release.commitSHA === release.commitSHA
      ) {
        this.emit();
        return;
      }

      this.setState({ kind: "available", release });
    } catch (cause) {
      if (manual) {
        const message = cause instanceof Error ? cause.message : String(cause);
        this.setState({ kind: "error", message });
      }
    }
  }

  async downloadAndInstall(release: UpdateRelease): Promise<void> {
    if (isUpdateBusy(this.state)) return;

    if (!this.bridge.canSelfInstall) {
      try {
        await this.bridge.openExternalUrl(release.releaseURL);
      } catch (cause) {
        const message = cause instanceof Error ? cause.message : String(cause);
        this.setState({ kind: "error", message, release });
      }
      return;
    }

    // Reuse an already-downloaded & verified APK for the exact same build+commit.
    if (
      (this.state.kind === "readyToInstall" || this.state.kind === "needsPermission") &&
      this.state.release.buildNumber === release.buildNumber &&
      this.state.release.commitSHA === release.commitSHA
    ) {
      await this.installVerifiedApk(release, this.state.apkPath);
      return;
    }

    this.setState({ kind: "downloading", release, progress: null });
    try {
      const apkPath = await this.bridge.downloadAndVerifyApk(
        release.artifact.url,
        release.artifact.sha256,
        apkFileNameFor(release),
        (fraction) => {
          if (this.state.kind === "downloading") {
            this.setState({ kind: "downloading", release, progress: fraction });
          }
        },
      );
      await this.installVerifiedApk(release, apkPath);
    } catch (cause) {
      const message = cause instanceof Error ? cause.message : String(cause);
      this.setState({ kind: "error", message, release });
    }
  }

  async openInstallPermissionSettings(): Promise<void> {
    try {
      await this.bridge.openInstallPermissionSettings();
    } catch (cause) {
      const message = cause instanceof Error ? cause.message : String(cause);
      const release = availableReleaseOf(this.state) ?? undefined;
      this.setState({ kind: "error", message, release });
    }
  }

  async recheckInstallPermission(): Promise<void> {
    if (this.state.kind !== "needsPermission") return;
    const { release, apkPath } = this.state;
    try {
      const allowed = await this.bridge.canRequestPackageInstalls();
      if (allowed) {
        this.setState({ kind: "readyToInstall", release, apkPath });
      }
    } catch {
      // Keep needsPermission state if permission check fails transiently.
    }
  }

  private async installVerifiedApk(release: UpdateRelease, apkPath: string): Promise<void> {
    const canInstall = await this.bridge.canRequestPackageInstalls();
    if (!canInstall) {
      this.setState({ kind: "needsPermission", release, apkPath });
      return;
    }
    this.setState({ kind: "installing", release });
    try {
      await this.bridge.installApk(apkPath);
      // If the user dismisses Android's system installer, keep the verified APK ready to retry.
      this.setState({ kind: "readyToInstall", release, apkPath });
    } catch (cause) {
      const message = cause instanceof Error ? cause.message : String(cause);
      this.setState({ kind: "error", message, release });
    }
  }

  private async fetchRequired(url: string): Promise<HttpFetchResponse> {
    const response = await this.fetchBytes(url);
    if (response.status < 200 || response.status >= 300) {
      if (response.status === 404) {
        throw new Error(`No published mobile release found yet on main (${url}).`);
      }
      throw new Error(`Update server returned HTTP ${response.status} for ${url}.`);
    }
    return response;
  }

  private setState(next: UpdateState): void {
    this.state = next;
    this.emit();
  }

  private emit(): void {
    this.snapshotCache = null;
    for (const listener of this.listeners) {
      listener();
    }
  }
}
