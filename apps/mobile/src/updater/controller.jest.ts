import { describe, expect, it, jest } from "@jest/globals";
import { generateKeyPairSync, sign } from "node:crypto";
import {
  AUTO_CHECK_STORAGE_KEY,
  SKIPPED_BUILD_STORAGE_KEY,
  UpdaterController,
  type FetchBytes,
  type UpdaterStorage,
} from "./controller";
import { ANDROID_APK_ARTIFACT_KEY, buildAppBuildInfo } from "./manifest";
import type { NativeUpdaterBridge } from "./native";

const VALID_SHA = "b".repeat(64);
const MANIFEST_URL = "https://github.com/ArturoKuang/reader/releases/download/mobile-main-latest/manifest.json";
const APK_URL = "https://github.com/ArturoKuang/reader/releases/download/mobile-main-20/Reader-android-deadbee.apk";

function createMemoryStorage(initial: Record<string, string> = {}): UpdaterStorage & { data: Map<string, string> } {
  const data = new Map(Object.entries(initial));
  return {
    data,
    async getItem(key) {
      return data.get(key) ?? null;
    },
    async setItem(key, value) {
      data.set(key, value);
    },
    async removeItem(key) {
      data.delete(key);
    },
  };
}

function createSignedManifestFixture(buildNumber = 20, commitSHA = "deadbeef12345") {
  const { publicKey, privateKey } = generateKeyPairSync("ed25519");
  const spki = publicKey.export({ format: "der", type: "spki" });
  const publicKeyBase64 = spki.subarray(spki.length - 32).toString("base64");
  const manifestBytes = new TextEncoder().encode(
    JSON.stringify({
      schema_version: 1,
      channel: "main",
      version: `1.0.0-main.${buildNumber}+${commitSHA.slice(0, 7)}`,
      build_number: buildNumber,
      commit_sha: commitSHA,
      published_at: "2026-12-07T00:00:00Z",
      release_url: `https://github.com/ArturoKuang/reader/releases/tag/mobile-main-${buildNumber}`,
      notes: "- Polish reader sync",
      artifacts: {
        [ANDROID_APK_ARTIFACT_KEY]: {
          url: APK_URL,
          sha256: VALID_SHA,
          size: 30_000_000,
        },
      },
    }),
  );
  const sigBytes = new TextEncoder().encode(sign(null, manifestBytes, privateKey).toString("base64"));

  const fetchBytes: FetchBytes = async (url) => {
    if (url === MANIFEST_URL) return { status: 200, bytes: manifestBytes };
    if (url === `${MANIFEST_URL}.sig`) return { status: 200, bytes: sigBytes };
    return { status: 404, bytes: new Uint8Array(0) };
  };

  return { publicKeyBase64, manifestBytes, sigBytes, fetchBytes };
}

function createMockBridge(overrides: Partial<NativeUpdaterBridge> = {}): NativeUpdaterBridge {
  return {
    platform: "android",
    canSelfInstall: true,
    getBuildInfo: jest.fn(async () =>
      buildAppBuildInfo({
        marketingVersion: "1.0.0",
        buildNumber: 15,
        channel: "main",
        commitSHA: "1111111aaaaaaa",
      }),
    ),
    downloadAndVerifyApk: jest.fn<NativeUpdaterBridge["downloadAndVerifyApk"]>(
      async (_url, _sha, name, onProgress) => {
        onProgress(0.5);
        onProgress(1);
        return `/data/cache/updates/${name}`;
      },
    ),
    canRequestPackageInstalls: jest.fn(async () => true),
    openInstallPermissionSettings: jest.fn(async () => undefined),
    installApk: jest.fn(async () => undefined),
    cleanupStaleApks: jest.fn(async () => undefined),
    openExternalUrl: jest.fn(async () => undefined),
    ...overrides,
  };
}

describe("UpdaterController", () => {
  it("leaves TestFlight updates to Apple for both automatic and manual checks", async () => {
    const fetchBytes = jest.fn(createSignedManifestFixture().fetchBytes);
    const controller = new UpdaterController({
      bridge: createMockBridge({
        platform: "ios",
        canSelfInstall: false,
        getBuildInfo: async () => buildAppBuildInfo({ channel: "testflight", buildNumber: 17 }),
      }),
      storage: createMemoryStorage(),
      fetchBytes,
    });
    await controller.checkIfDue();
    await controller.checkForUpdates({ manual: true });
    expect(fetchBytes).not.toHaveBeenCalled();
    expect(controller.getSnapshot().state.kind).toBe("idle");
  });

  it("verifies signature, surfaces available update, downloads with progress, and installs APK", async () => {
    const fixture = createSignedManifestFixture(20);
    const bridge = createMockBridge();
    const storage = createMemoryStorage();
    const controller = new UpdaterController({
      bridge,
      storage,
      fetchBytes: fixture.fetchBytes,
      manifestUrl: MANIFEST_URL,
      publicKeyBase64: fixture.publicKeyBase64,
    });

    await controller.init();
    expect(bridge.cleanupStaleApks).toHaveBeenCalledTimes(1);

    await controller.checkForUpdates({ manual: true });
    const snap = controller.getSnapshot();
    expect(snap.state.kind).toBe("available");
    if (snap.state.kind !== "available") throw new Error("expected available");

    const seenProgress: (number | null)[] = [];
    controller.subscribe(() => {
      const s = controller.getSnapshot().state;
      if (s.kind === "downloading") seenProgress.push(s.progress);
    });

    await controller.downloadAndInstall(snap.state.release);
    expect(seenProgress).toContain(0.5);
    expect(bridge.downloadAndVerifyApk).toHaveBeenCalledWith(
      APK_URL,
      VALID_SHA,
      "Reader-android-20-deadbee.apk",
      expect.any(Function),
    );
    expect(bridge.installApk).toHaveBeenCalledWith("/data/cache/updates/Reader-android-20-deadbee.apk");
    expect(controller.getSnapshot().state.kind).toBe("readyToInstall");
  });

  it("handles Android install-permission gate and reuses verified APK without re-downloading", async () => {
    const fixture = createSignedManifestFixture(20);
    let permissionGranted = false;
    const bridge = createMockBridge({
      canRequestPackageInstalls: jest.fn(async () => permissionGranted),
    });
    const controller = new UpdaterController({
      bridge,
      storage: createMemoryStorage(),
      fetchBytes: fixture.fetchBytes,
      manifestUrl: MANIFEST_URL,
      publicKeyBase64: fixture.publicKeyBase64,
    });

    await controller.checkForUpdates({ manual: true });
    const first = controller.getSnapshot().state;
    if (first.kind !== "available") throw new Error("expected available");

    await controller.downloadAndInstall(first.release);
    expect(controller.getSnapshot().state.kind).toBe("needsPermission");
    expect(bridge.installApk).not.toHaveBeenCalled();

    await controller.openInstallPermissionSettings();
    expect(bridge.openInstallPermissionSettings).toHaveBeenCalledTimes(1);

    permissionGranted = true;
    await controller.recheckInstallPermission();
    expect(controller.getSnapshot().state.kind).toBe("readyToInstall");

    await controller.downloadAndInstall(first.release);
    // Reused the already verified APK — no second download.
    expect(bridge.downloadAndVerifyApk).toHaveBeenCalledTimes(1);
    expect(bridge.installApk).toHaveBeenCalledTimes(1);
  });

  it("rejects tampered manifests before JSON parsing", async () => {
    const fixture = createSignedManifestFixture(20);
    const tamperedBytes = new TextEncoder().encode("{not even json");
    const controller = new UpdaterController({
      bridge: createMockBridge(),
      storage: createMemoryStorage(),
      fetchBytes: async (url) =>
        url === MANIFEST_URL
          ? { status: 200, bytes: tamperedBytes }
          : { status: 200, bytes: fixture.sigBytes },
      manifestUrl: MANIFEST_URL,
      publicKeyBase64: fixture.publicKeyBase64,
    });

    await controller.checkForUpdates({ manual: true });
    const state = controller.getSnapshot().state;
    expect(state.kind).toBe("error");
    if (state.kind === "error") {
      expect(state.message).toMatch(/signature verification failed/i);
    }
  });

  it("stays quiet on background errors and respects skippedBuild until manual check", async () => {
    const fixture = createSignedManifestFixture(20);
    const storage = createMemoryStorage();
    const controller = new UpdaterController({
      bridge: createMockBridge(),
      storage,
      fetchBytes: async () => ({ status: 404, bytes: new Uint8Array(0) }),
      manifestUrl: MANIFEST_URL,
      publicKeyBase64: fixture.publicKeyBase64,
    });

    await controller.checkForUpdates({ manual: false });
    expect(controller.getSnapshot().state.kind).toBe("idle");

    const liveController = new UpdaterController({
      bridge: createMockBridge(),
      storage,
      fetchBytes: fixture.fetchBytes,
      manifestUrl: MANIFEST_URL,
      publicKeyBase64: fixture.publicKeyBase64,
    });
    await liveController.checkForUpdates({ manual: false });
    const available = liveController.getSnapshot().state;
    if (available.kind !== "available") throw new Error("expected available");

    await liveController.skipRelease(available.release);
    expect(storage.data.get(SKIPPED_BUILD_STORAGE_KEY)).toBe("20");
    expect(liveController.getSnapshot().state.kind).toBe("idle");

    // Background check stays skipped.
    await liveController.checkForUpdates({ manual: false });
    expect(liveController.getSnapshot().state.kind).toBe("idle");

    // Manual check clears skip and shows update.
    await liveController.checkForUpdates({ manual: true });
    expect(liveController.getSnapshot().state.kind).toBe("available");
  });

  it("opens GitHub release URL on iOS instead of downloading APK", async () => {
    const fixture = createSignedManifestFixture(20);
    const bridge = createMockBridge({
      platform: "ios",
      canSelfInstall: false,
    });
    const controller = new UpdaterController({
      bridge,
      storage: createMemoryStorage(),
      fetchBytes: fixture.fetchBytes,
      manifestUrl: MANIFEST_URL,
      publicKeyBase64: fixture.publicKeyBase64,
    });

    await controller.checkForUpdates({ manual: true });
    const state = controller.getSnapshot().state;
    if (state.kind !== "available") throw new Error("expected available");

    await controller.downloadAndInstall(state.release);
    expect(bridge.openExternalUrl).toHaveBeenCalledWith(state.release.releaseURL);
    expect(bridge.downloadAndVerifyApk).not.toHaveBeenCalled();
  });

  it("persists autoCheckEnabled and throttles checkIfDue", async () => {
    const fixture = createSignedManifestFixture(20);
    const storage = createMemoryStorage();
    let clock = 1_000_000;
    const fetchSpy = jest.fn(fixture.fetchBytes);
    const controller = new UpdaterController({
      bridge: createMockBridge(),
      storage,
      fetchBytes: fetchSpy,
      manifestUrl: MANIFEST_URL,
      publicKeyBase64: fixture.publicKeyBase64,
      checkIntervalMs: 60_000,
      now: () => clock,
    });

    await controller.init();
    await controller.checkIfDue();
    expect(fetchSpy).toHaveBeenCalledTimes(2);

    // Within interval: no network request.
    clock += 10_000;
    await controller.checkIfDue();
    expect(fetchSpy).toHaveBeenCalledTimes(2);

    // Disable auto-check: never checks even past interval.
    await controller.setAutoCheckEnabled(false);
    expect(storage.data.get(AUTO_CHECK_STORAGE_KEY)).toBe("false");
    clock += 120_000;
    await controller.checkIfDue();
    expect(fetchSpy).toHaveBeenCalledTimes(2);
  });
});
