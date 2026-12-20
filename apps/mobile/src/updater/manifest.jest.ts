import { describe, expect, it } from "@jest/globals";
import { generateKeyPairSync, sign } from "node:crypto";
import {
  ANDROID_APK_ARTIFACT_KEY,
  UpdatePolicyError,
  buildAppBuildInfo,
  evaluateUpdate,
  isDevBuild,
  parseManifestBytes,
  verifyManifestSignature,
  type UpdateManifest,
} from "./manifest";

const VALID_SHA = "a".repeat(64);
const VALID_URL = "https://github.com/ArturoKuang/reader/releases/download/mobile-main-12/Reader-android-abc1234.apk";

function makeManifest(overrides: Partial<UpdateManifest> = {}): UpdateManifest {
  return {
    schemaVersion: 1,
    channel: "main",
    version: "1.0.0-main.12+abc1234",
    buildNumber: 12,
    commitSHA: "abc1234567890",
    publishedAt: "2026-12-07T00:00:00Z",
    releaseURL: "https://github.com/ArturoKuang/reader/releases/tag/mobile-main-12",
    notes: "- Add mobile updates",
    artifacts: {
      [ANDROID_APK_ARTIFACT_KEY]: {
        url: VALID_URL,
        sha256: VALID_SHA,
        size: 42_000_000,
      },
    },
    ...overrides,
  };
}

function makeKeypair() {
  const { publicKey, privateKey } = generateKeyPairSync("ed25519");
  const spki = publicKey.export({ format: "der", type: "spki" });
  const rawPub = spki.subarray(spki.length - 32);
  return {
    publicKeyBase64: rawPub.toString("base64"),
    signBytes: (bytes: Uint8Array) => sign(null, bytes, privateKey).toString("base64"),
  };
}

describe("buildAppBuildInfo", () => {
  it("formats dev and main builds matching ReaderCore.AppBuildInfo", () => {
    const dev = buildAppBuildInfo({ marketingVersion: "1.0.0" });
    expect(isDevBuild(dev)).toBe(true);
    expect(dev.version).toBe("1.0.0 (dev)");

    const prod = buildAppBuildInfo({
      marketingVersion: "1.0.0",
      buildNumber: 42,
      channel: "main",
      commitSHA: "abcdef1234567",
      builtAt: "2026-12-07T00:00:00Z",
    });
    expect(isDevBuild(prod)).toBe(false);
    expect(prod.version).toBe("1.0.0-main.42+abcdef1");
  });
});

describe("verifyManifestSignature & parseManifestBytes", () => {
  it("verifies a valid Ed25519-signed manifest and parses it", () => {
    const { publicKeyBase64, signBytes } = makeKeypair();
    const raw = JSON.stringify({
      schema_version: 1,
      channel: "main",
      version: "1.0.0-main.12+abc1234",
      build_number: 12,
      commit_sha: "abc1234567890",
      published_at: "2026-12-07T00:00:00Z",
      release_url: "https://github.com/ArturoKuang/reader/releases/tag/mobile-main-12",
      notes: "- Hello",
      artifacts: {
        "android-apk": { url: VALID_URL, sha256: VALID_SHA, size: 1024 },
      },
    });
    const bytes = new TextEncoder().encode(raw);
    const sig = signBytes(bytes);

    expect(() => verifyManifestSignature(bytes, sig, publicKeyBase64)).not.toThrow();
    const manifest = parseManifestBytes(bytes);
    expect(manifest.buildNumber).toBe(12);
    expect(manifest.artifacts["android-apk"].sha256).toBe(VALID_SHA);
  });

  it("rejects tampered manifest bytes and malformed signatures", () => {
    const { publicKeyBase64, signBytes } = makeKeypair();
    const bytes = new TextEncoder().encode('{"schema_version":1}');
    const sig = signBytes(bytes);
    const tampered = new TextEncoder().encode('{"schema_version":2}');

    expect(() => verifyManifestSignature(tampered, sig, publicKeyBase64)).toThrow(UpdatePolicyError);
    expect(() => verifyManifestSignature(bytes, "not-base64!!!", publicKeyBase64)).toThrow(UpdatePolicyError);
    expect(() => verifyManifestSignature(bytes, sig, "bad-key")).toThrow(UpdatePolicyError);
  });
});

describe("evaluateUpdate", () => {
  const prodBuild = buildAppBuildInfo({
    marketingVersion: "1.0.0",
    buildNumber: 10,
    channel: "main",
    commitSHA: "1111111aaaaaaa",
  });

  it("returns available when remote buildNumber is higher", () => {
    const decision = evaluateUpdate({
      manifest: makeManifest({ buildNumber: 12 }),
      current: prodBuild,
      allowDevUpgrade: false,
    });
    expect(decision.kind).toBe("available");
    if (decision.kind === "available") {
      expect(decision.release.buildNumber).toBe(12);
      expect(decision.release.shortSHA).toBe("abc1234");
    }
  });

  it("returns upToDate on lower buildNumber (anti-downgrade) or identical build+commit", () => {
    expect(
      evaluateUpdate({
        manifest: makeManifest({ buildNumber: 9 }),
        current: prodBuild,
        allowDevUpgrade: false,
      }),
    ).toEqual({ kind: "upToDate" });

    expect(
      evaluateUpdate({
        manifest: makeManifest({ buildNumber: 10, commitSHA: "1111111aaaaaaa" }),
        current: prodBuild,
        allowDevUpgrade: false,
      }),
    ).toEqual({ kind: "upToDate" });
  });

  it("returns available on same buildNumber with different commitSHA", () => {
    const decision = evaluateUpdate({
      manifest: makeManifest({ buildNumber: 10, commitSHA: "2222222bbbbbbb" }),
      current: prodBuild,
      allowDevUpgrade: false,
    });
    expect(decision.kind).toBe("available");
  });

  it("blocks dev upgrades in background checks but allows manual checks", () => {
    const dev = buildAppBuildInfo({ marketingVersion: "1.0.0" });
    expect(
      evaluateUpdate({
        manifest: makeManifest(),
        current: dev,
        allowDevUpgrade: false,
      }),
    ).toEqual({ kind: "upToDate" });

    expect(
      evaluateUpdate({
        manifest: makeManifest(),
        current: dev,
        allowDevUpgrade: true,
      }).kind,
    ).toBe("available");
  });

  it("rejects bad schema, channel, missing artifact, untrusted URL, and bad checksum", () => {
    expect(() =>
      evaluateUpdate({
        manifest: makeManifest({ schemaVersion: 2 }),
        current: prodBuild,
        allowDevUpgrade: false,
      }),
    ).toThrow(/schema version/i);

    expect(() =>
      evaluateUpdate({
        manifest: makeManifest({ channel: "beta" }),
        current: prodBuild,
        allowDevUpgrade: false,
      }),
    ).toThrow(/expected channel 'main'/i);

    expect(() =>
      evaluateUpdate({
        manifest: makeManifest({ artifacts: {} }),
        current: prodBuild,
        allowDevUpgrade: false,
      }),
    ).toThrow(/No release artifact/i);

    expect(() =>
      evaluateUpdate({
        manifest: makeManifest({
          artifacts: {
            [ANDROID_APK_ARTIFACT_KEY]: {
              url: "https://evil.example.com/Reader.apk",
              sha256: VALID_SHA,
              size: 100,
            },
          },
        }),
        current: prodBuild,
        allowDevUpgrade: false,
      }),
    ).toThrow(/not trusted/i);

    expect(() =>
      evaluateUpdate({
        manifest: makeManifest({
          artifacts: {
            [ANDROID_APK_ARTIFACT_KEY]: {
              url: VALID_URL,
              sha256: "not-a-sha",
              size: 100,
            },
          },
        }),
        current: prodBuild,
        allowDevUpgrade: false,
      }),
    ).toThrow(/invalid SHA-256/i);
  });
});
