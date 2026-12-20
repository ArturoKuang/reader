import { decodeBase64, verifyEd25519 } from "./ed25519";

export const DEFAULT_MOBILE_MANIFEST_URL =
  "https://github.com/ArturoKuang/reader/releases/download/mobile-main-latest/manifest.json";
export const DEFAULT_UPDATE_PUBLIC_KEY_BASE64 =
  "vu0lKVXUkj0Mwdq+MxQSlshl9UFc+vMZwrFbMj5SLd8=";
export const DEFAULT_ALLOWED_URL_PREFIX =
  "https://github.com/ArturoKuang/reader/releases/download/";
export const ANDROID_APK_ARTIFACT_KEY = "android-apk";

export interface UpdateArtifact {
  readonly url: string;
  readonly sha256: string;
  readonly size: number;
}

export interface UpdateManifest {
  readonly schemaVersion: number;
  readonly channel: string;
  readonly version: string;
  readonly buildNumber: number;
  readonly commitSHA: string;
  readonly publishedAt: string;
  readonly releaseURL: string;
  readonly notes: string;
  readonly artifacts: Readonly<Record<string, UpdateArtifact>>;
}

export interface AppBuildInfo {
  readonly version: string;
  readonly marketingVersion: string;
  readonly buildNumber: number;
  readonly channel: string;
  readonly commitSHA: string;
  readonly builtAt: string;
}

export interface UpdateRelease {
  readonly channel: string;
  readonly version: string;
  readonly buildNumber: number;
  readonly commitSHA: string;
  readonly shortSHA: string;
  readonly publishedAt: string;
  readonly releaseURL: string;
  readonly notes: string;
  readonly artifactKey: string;
  readonly artifact: UpdateArtifact;
}

export type UpdateCheckDecision =
  | { readonly kind: "upToDate" }
  | { readonly kind: "available"; readonly release: UpdateRelease };

export type UpdatePolicyErrorCode =
  | "invalidPublicKey"
  | "invalidSignatureFormat"
  | "signatureVerificationFailed"
  | "unsupportedSchemaVersion"
  | "invalidManifest"
  | "missingArtifact"
  | "invalidArtifactURL"
  | "invalidChecksumFormat";

export class UpdatePolicyError extends Error {
  readonly code: UpdatePolicyErrorCode;

  constructor(code: UpdatePolicyErrorCode, message: string) {
    super(message);
    this.name = "UpdatePolicyError";
    this.code = code;
  }
}

export function shortSHA(commitSHA: string): string {
  const trimmed = commitSHA.trim();
  if (!trimmed || trimmed === "dev") return "dev";
  return trimmed.slice(0, 7);
}

export function isDevBuild(info: AppBuildInfo): boolean {
  const sha = info.commitSHA.trim();
  return info.channel !== "main" || sha.length === 0 || sha === "dev";
}

export function buildAppBuildInfo(raw: {
  marketingVersion?: string;
  buildNumber?: number;
  channel?: string;
  commitSHA?: string;
  builtAt?: string;
  version?: string;
}): AppBuildInfo {
  const marketingVersion = raw.marketingVersion?.trim() || "1.0.0";
  const buildNumber =
    typeof raw.buildNumber === "number" && Number.isInteger(raw.buildNumber) && raw.buildNumber >= 0
      ? raw.buildNumber
      : 0;
  const channel = raw.channel?.trim() || "dev";
  const commitSHA = raw.commitSHA?.trim() || "dev";
  const builtAt = raw.builtAt?.trim() || "";
  const explicitVersion = raw.version?.trim();
  const version = explicitVersion
    ? explicitVersion
    : channel === "main" && commitSHA !== "dev"
      ? `${marketingVersion}-main.${buildNumber}+${commitSHA.slice(0, 7)}`
      : `${marketingVersion} (dev)`;

  return {
    version,
    marketingVersion,
    buildNumber,
    channel,
    commitSHA,
    builtAt,
  };
}

/**
 * Verifies the raw manifest bytes against the base64 Ed25519 signature BEFORE JSON parsing.
 */
export function verifyManifestSignature(
  manifestBytes: Uint8Array,
  signatureText: string,
  publicKeyBase64: string = DEFAULT_UPDATE_PUBLIC_KEY_BASE64,
): void {
  const publicKey = decodeBase64(publicKeyBase64.trim());
  if (!publicKey || publicKey.length !== 32) {
    throw new UpdatePolicyError("invalidPublicKey", "Embedded update signing public key is invalid.");
  }
  const signature = decodeBase64(signatureText.trim());
  if (!signature || signature.length !== 64) {
    throw new UpdatePolicyError("invalidSignatureFormat", "Update signature file is malformed.");
  }
  if (!verifyEd25519(manifestBytes, signature, publicKey)) {
    throw new UpdatePolicyError(
      "signatureVerificationFailed",
      "Update manifest signature verification failed.",
    );
  }
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function readString(obj: Record<string, unknown>, key: string): string {
  const value = obj[key];
  if (typeof value !== "string") {
    throw new UpdatePolicyError("invalidManifest", `Invalid update manifest: missing string '${key}'.`);
  }
  return value;
}

function readInteger(obj: Record<string, unknown>, key: string): number {
  const value = obj[key];
  if (typeof value !== "number" || !Number.isInteger(value)) {
    throw new UpdatePolicyError("invalidManifest", `Invalid update manifest: missing integer '${key}'.`);
  }
  return value;
}

export function decodeUtf8(bytes: Uint8Array): string {
  if (typeof TextDecoder === "function") {
    return new TextDecoder("utf-8", { fatal: true }).decode(bytes);
  }
  let out = "";
  for (let i = 0; i < bytes.length; i++) {
    out += String.fromCharCode(bytes[i]);
  }
  return decodeURIComponent(escape(out));
}

export function parseManifestBytes(bytes: Uint8Array): UpdateManifest {
  let parsed: unknown;
  try {
    parsed = JSON.parse(decodeUtf8(bytes));
  } catch (cause) {
    const message = cause instanceof Error ? cause.message : String(cause);
    throw new UpdatePolicyError("invalidManifest", `Invalid update manifest: ${message}`);
  }
  if (!isRecord(parsed)) {
    throw new UpdatePolicyError("invalidManifest", "Invalid update manifest: root must be an object.");
  }

  const rawArtifacts = parsed.artifacts;
  if (!isRecord(rawArtifacts)) {
    throw new UpdatePolicyError("invalidManifest", "Invalid update manifest: missing artifacts map.");
  }

  const artifacts: Record<string, UpdateArtifact> = {};
  for (const [key, entry] of Object.entries(rawArtifacts)) {
    if (!isRecord(entry)) {
      throw new UpdatePolicyError("invalidManifest", `Invalid update manifest: artifact '${key}' is malformed.`);
    }
    const size = readInteger(entry, "size");
    if (size < 0) {
      throw new UpdatePolicyError("invalidManifest", `Invalid update manifest: artifact '${key}' size is negative.`);
    }
    artifacts[key] = {
      url: readString(entry, "url"),
      sha256: readString(entry, "sha256"),
      size,
    };
  }

  return {
    schemaVersion: readInteger(parsed, "schema_version"),
    channel: readString(parsed, "channel"),
    version: readString(parsed, "version"),
    buildNumber: readInteger(parsed, "build_number"),
    commitSHA: readString(parsed, "commit_sha"),
    publishedAt: readString(parsed, "published_at"),
    releaseURL: readString(parsed, "release_url"),
    notes: readString(parsed, "notes"),
    artifacts,
  };
}

const SHA256_HEX = /^[0-9a-f]{64}$/;

/**
 * Evaluates a verified manifest against the installed build.
 * Mirrors `ReaderCore.UpdateEvaluator.evaluate` (anti-downgrade + trusted URL + dev guard).
 */
export function evaluateUpdate({
  manifest,
  current,
  artifactKey = ANDROID_APK_ARTIFACT_KEY,
  allowDevUpgrade,
  allowedURLPrefix = DEFAULT_ALLOWED_URL_PREFIX,
}: {
  manifest: UpdateManifest;
  current: AppBuildInfo;
  artifactKey?: string;
  allowDevUpgrade: boolean;
  allowedURLPrefix?: string | null;
}): UpdateCheckDecision {
  if (manifest.schemaVersion !== 1) {
    throw new UpdatePolicyError(
      "unsupportedSchemaVersion",
      `Unsupported update manifest schema version: ${manifest.schemaVersion}.`,
    );
  }
  if (manifest.channel !== "main") {
    throw new UpdatePolicyError(
      "invalidManifest",
      `Invalid update manifest: expected channel 'main', got '${manifest.channel}'`,
    );
  }
  if (!Number.isInteger(manifest.buildNumber) || manifest.buildNumber <= 0) {
    throw new UpdatePolicyError("invalidManifest", "Invalid update manifest: build_number must be positive");
  }
  if (!manifest.commitSHA.trim()) {
    throw new UpdatePolicyError("invalidManifest", "Invalid update manifest: commit_sha is empty");
  }

  const artifact = manifest.artifacts[artifactKey];
  if (!artifact) {
    throw new UpdatePolicyError(
      "missingArtifact",
      `No release artifact available for this device (${artifactKey}).`,
    );
  }

  if (!artifact.url.toLowerCase().startsWith("https://")) {
    throw new UpdatePolicyError("invalidArtifactURL", `Update artifact URL is not trusted: ${artifact.url}`);
  }
  if (allowedURLPrefix !== null && !artifact.url.startsWith(allowedURLPrefix)) {
    throw new UpdatePolicyError("invalidArtifactURL", `Update artifact URL is not trusted: ${artifact.url}`);
  }

  const normalizedSHA = artifact.sha256.toLowerCase();
  if (!SHA256_HEX.test(normalizedSHA)) {
    throw new UpdatePolicyError(
      "invalidChecksumFormat",
      `Update manifest has an invalid SHA-256 digest: ${artifact.sha256}`,
    );
  }

  const release: UpdateRelease = {
    channel: manifest.channel,
    version: manifest.version,
    buildNumber: manifest.buildNumber,
    commitSHA: manifest.commitSHA,
    shortSHA: shortSHA(manifest.commitSHA),
    publishedAt: manifest.publishedAt,
    releaseURL: manifest.releaseURL,
    notes: manifest.notes,
    artifactKey,
    artifact: {
      url: artifact.url,
      sha256: normalizedSHA,
      size: artifact.size,
    },
  };

  if (isDevBuild(current)) {
    return allowDevUpgrade ? { kind: "available", release } : { kind: "upToDate" };
  }
  if (manifest.buildNumber > current.buildNumber) {
    return { kind: "available", release };
  }
  if (manifest.buildNumber === current.buildNumber && manifest.commitSHA !== current.commitSHA) {
    return { kind: "available", release };
  }
  return { kind: "upToDate" };
}
