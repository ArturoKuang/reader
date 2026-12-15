import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "@jest/globals";
import { setAndroidIntentFilters } from "@expo/config-plugins/build/android/IntentFilters";

interface ManifestAttrMap {
  [key: string]: string | undefined;
}

interface ManifestIntentFilter {
  action?: { $: ManifestAttrMap }[];
  category?: { $: ManifestAttrMap }[];
  data?: { $: ManifestAttrMap }[];
}

interface AndroidIntent {
  action: string;
  categories: readonly string[];
  data?: string;
  mimeType?: string | null;
}

/**
 * Mirrors AOSP `PatternMatcher.matchPattern(pattern, match, PATTERN_SIMPLE_GLOB)`:
 * intentionally non-backtracking on `.*` followed by a literal character, so tests
 * catch Android's multi-dot `pathPattern` quirk on older Android versions.
 */
function matchAndroidSimpleGlob(pattern: string, match: string): boolean {
  const np = pattern.length;
  if (np <= 0) return match.length <= 0;
  const nm = match.length;
  let ip = 0;
  let im = 0;
  let nextChar = pattern[0]!;
  while (ip < np && im < nm) {
    let c = nextChar;
    ip += 1;
    nextChar = ip < np ? pattern[ip]! : "\0";
    const escaped = c === "\\";
    if (escaped) {
      c = nextChar;
      ip += 1;
      nextChar = ip < np ? pattern[ip]! : "\0";
    }
    if (nextChar === "*") {
      if (!escaped && c === ".") {
        if (ip >= np - 1) return true;
        ip += 1;
        nextChar = pattern[ip]!;
        if (nextChar === "\\") {
          ip += 1;
          nextChar = ip < np ? pattern[ip]! : "\0";
        }
        do {
          if (match[im] === nextChar) break;
          im += 1;
        } while (im < nm);
        if (im === nm) return false;
        ip += 1;
        nextChar = ip < np ? pattern[ip]! : "\0";
        im += 1;
      } else {
        do {
          if (match[im] !== c) break;
          im += 1;
        } while (im < nm);
        ip += 1;
        nextChar = ip < np ? pattern[ip]! : "\0";
      }
    } else {
      if (c !== "." && match[im] !== c) return false;
      im += 1;
    }
  }
  if (ip >= np && im >= nm) return true;
  if (ip === np - 2 && pattern[ip] === "." && pattern[ip + 1] === "*") return true;
  return false;
}

function matchMimeType(filterMime: string, intentMime: string): boolean {
  const [fType, fSub] = filterMime.toLowerCase().split("/");
  const [iType, iSub] = intentMime.toLowerCase().split(";")[0]!.trim().split("/");
  if (!fType || !fSub || !iType || !iSub) return false;
  if (fType === "*" && fSub === "*") return true;
  if (fType !== iType) return false;
  return fSub === "*" || fSub === iSub;
}

function matchAuthority(filterHost: string, uriHost: string | null): boolean {
  if (uriHost === null) return false;
  if (filterHost === "*") return true;
  if (filterHost.startsWith("*")) {
    return uriHost.toLowerCase().endsWith(filterHost.slice(1).toLowerCase());
  }
  return uriHost.toLowerCase() === filterHost.toLowerCase();
}

function parseUriParts(raw: string): { scheme: string; host: string | null; path: string } {
  const parsed = new URL(raw);
  const scheme = parsed.protocol.replace(/:$/, "");
  // Android Uri.getPath() decodes percent-encoding, matching DocumentsProvider URIs.
  let decodedPath = parsed.pathname;
  try {
    decodedPath = decodeURIComponent(parsed.pathname);
  } catch {
    // Keep raw pathname if malformed.
  }
  return {
    scheme,
    host: scheme === "file" ? "" : parsed.hostname,
    path: decodedPath,
  };
}

/**
 * Mirrors AOSP `IntentFilter.match(...)`:
 * all `<data>` tags inside ONE `<intent-filter>` merge into shared sets
 * (`schemes`, `hosts`, `paths`, `mimeTypes`), NOT independent tuples.
 */
function matchesAndroidIntentFilter(
  filter: ManifestIntentFilter,
  intent: AndroidIntent,
  options: { apiLevel?: number } = {},
): boolean {
  const apiLevel = options.apiLevel ?? 34;
  const actions = (filter.action ?? []).map((a) => a.$["android:name"]);
  if (!actions.includes(intent.action)) return false;

  const categories = new Set((filter.category ?? []).map((c) => c.$["android:name"]));
  for (const cat of intent.categories) {
    if (!categories.has(cat)) return false;
  }

  const dataEntries = filter.data ?? [];
  const schemes = new Set<string>();
  const hosts = new Set<string>();
  const pathPatterns: string[] = [];
  const pathSuffixes: string[] = [];
  const mimeTypes = new Set<string>();

  for (const entry of dataEntries) {
    const attrs = entry.$;
    if (attrs["android:scheme"]) schemes.add(attrs["android:scheme"]);
    if (attrs["android:host"]) hosts.add(attrs["android:host"]);
    if (attrs["android:pathPattern"]) pathPatterns.push(attrs["android:pathPattern"]);
    if (attrs["android:pathSuffix"] && apiLevel >= 31) pathSuffixes.push(attrs["android:pathSuffix"]);
    if (attrs["android:mimeType"]) mimeTypes.add(attrs["android:mimeType"]);
  }

  const intentMime = intent.mimeType ?? null;
  if (mimeTypes.size > 0) {
    if (!intentMime) return false;
    const typeMatched = [...mimeTypes].some((t) => matchMimeType(t, intentMime));
    if (!typeMatched) return false;
  } else if (intentMime !== null) {
    return false;
  }

  if (schemes.size > 0) {
    if (!intent.data) return false;
    const uri = parseUriParts(intent.data);
    if (!schemes.has(uri.scheme)) return false;

    if (hosts.size > 0) {
      const hostMatched = [...hosts].some((h) => matchAuthority(h, uri.host));
      if (!hostMatched) return false;
    }

    if (pathPatterns.length > 0 || pathSuffixes.length > 0) {
      const patternMatched = pathPatterns.some((p) => matchAndroidSimpleGlob(p, uri.path));
      const suffixMatched = pathSuffixes.some((s) => uri.path.endsWith(s));
      if (!patternMatched && !suffixMatched) return false;
    }
  } else if (intent.data) {
    // Filter with no scheme only matches intents without URI data (unless content/file with mimeType).
    if (mimeTypes.size === 0) return false;
    const uri = parseUriParts(intent.data);
    if (uri.scheme !== "content" && uri.scheme !== "file") return false;
  }

  return true;
}

function loadGeneratedFilters(): ManifestIntentFilter[] {
  const appJsonPath = path.resolve(__dirname, "../../app.json");
  const appJson = JSON.parse(fs.readFileSync(appJsonPath, "utf8")) as { expo: Record<string, unknown> };
  const manifest = {
    manifest: {
      $: { "xmlns:android": "http://schemas.android.com/apk/res/android" },
      application: [
        {
          activity: [
            {
              $: { "android:name": ".MainActivity" },
              "intent-filter": [] as ManifestIntentFilter[],
            },
          ],
        },
      ],
    },
  };
  setAndroidIntentFilters(appJson.expo as never, manifest as never);
  return manifest.manifest.application[0]!.activity[0]!["intent-filter"];
}

describe("Android Open-With and Share intent filters", () => {
  const filters = loadGeneratedFilters();
  const matchesAny = (intent: AndroidIntent, apiLevel = 34) =>
    filters.some((filter) => matchesAndroidIntentFilter(filter, intent, { apiLevel }));

  it("never merges MIME-specific book types with path constraints in the same intent-filter", () => {
    for (const filter of filters) {
      const data = filter.data ?? [];
      const hasSpecificMime = data.some(
        (d) => d.$["android:mimeType"] && d.$["android:mimeType"] !== "*/*",
      );
      const hasPathConstraint = data.some(
        (d) => d.$["android:pathPattern"] || d.$["android:pathSuffix"] || d.$["android:pathPrefix"],
      );
      expect(hasSpecificMime && hasPathConstraint).toBe(false);
    }
  });

  it("matches Markdown Open-With across MIME types, opaque content URIs, multi-dot paths, and file URIs", () => {
    const cases: AndroidIntent[] = [
      {
        action: "android.intent.action.VIEW",
        categories: ["android.intent.category.DEFAULT"],
        data: "content://com.example.files/files/12-a-physicists-history-of-bad-philosophy.md",
        mimeType: "text/markdown",
      },
      {
        action: "android.intent.action.VIEW",
        categories: ["android.intent.category.DEFAULT"],
        data: "content://com.android.providers.downloads.documents/document/42",
        mimeType: "text/markdown",
      },
      {
        action: "android.intent.action.VIEW",
        categories: ["android.intent.category.DEFAULT"],
        data: "content://com.android.providers.downloads.documents/document/42",
        mimeType: "text/x-markdown",
      },
      {
        action: "android.intent.action.VIEW",
        categories: ["android.intent.category.DEFAULT"],
        data: "content://com.android.providers.downloads.documents/document/42",
        mimeType: "text/plain",
      },
      {
        action: "android.intent.action.VIEW",
        categories: ["android.intent.category.DEFAULT"],
        data: "content://com.example.files/files/12-a-physicists-history-of-bad-philosophy.md",
        mimeType: "application/octet-stream",
      },
      {
        action: "android.intent.action.VIEW",
        categories: ["android.intent.category.DEFAULT"],
        data: "content://com.example.files/v1.2.3/12.physicists.history.md",
        mimeType: "application/octet-stream",
      },
      {
        action: "android.intent.action.VIEW",
        categories: ["android.intent.category.DEFAULT"],
        data: "content://com.example.files/files/12-a-physicists-history-of-bad-philosophy.md",
        mimeType: null,
      },
      {
        action: "android.intent.action.VIEW",
        categories: ["android.intent.category.DEFAULT", "android.intent.category.BROWSABLE"],
        data: "file:///storage/emulated/0/Download/12-a-physicists-history-of-bad-philosophy.markdown",
        mimeType: "application/octet-stream",
      },
      {
        action: "android.intent.action.VIEW",
        categories: ["android.intent.category.DEFAULT"],
        data: "file:///storage/emulated/0/Notes/draft.mdown",
        mimeType: null,
      },
    ];

    for (const intent of cases) {
      expect(matchesAny(intent, 34)).toBe(true);
      // Also verify Android 11 (API 30, before pathSuffix existed).
      expect(matchesAny(intent, 30)).toBe(true);
    }
  });

  it("matches PDF and EPUB Open-With for opaque content URIs and generic MIME extensions", () => {
    const cases: AndroidIntent[] = [
      {
        action: "android.intent.action.VIEW",
        categories: ["android.intent.category.DEFAULT"],
        data: "content://com.google.android.apps.docs.storage/enc=abc123",
        mimeType: "application/pdf",
      },
      {
        action: "android.intent.action.VIEW",
        categories: ["android.intent.category.DEFAULT"],
        data: "content://media/external/file/9876",
        mimeType: "application/epub+zip",
      },
      {
        action: "android.intent.action.VIEW",
        categories: ["android.intent.category.DEFAULT", "android.intent.category.BROWSABLE"],
        data: "content://com.example.files/books/v1.0/moby.dick.epub",
        mimeType: "application/octet-stream",
      },
      {
        action: "android.intent.action.VIEW",
        categories: ["android.intent.category.DEFAULT"],
        data: "file:///storage/emulated/0/Books/paper.pdf",
        mimeType: null,
      },
    ];

    for (const intent of cases) {
      expect(matchesAny(intent, 34)).toBe(true);
      expect(matchesAny(intent, 30)).toBe(true);
    }
  });

  it("matches Share (ACTION_SEND) for PDF, EPUB, Markdown, and octet-stream files", () => {
    for (const mimeType of [
      "application/pdf",
      "application/epub+zip",
      "text/markdown",
      "text/x-markdown",
      "text/md",
      "application/markdown",
      "application/octet-stream",
    ]) {
      expect(
        matchesAny({
          action: "android.intent.action.SEND",
          categories: ["android.intent.category.DEFAULT"],
          mimeType,
        }),
      ).toBe(true);
    }
  });

  it("keeps pairing deep links working and rejects unrelated intents", () => {
    expect(
      matchesAny({
        action: "android.intent.action.VIEW",
        categories: ["android.intent.category.DEFAULT", "android.intent.category.BROWSABLE"],
        data: "readersync://pair?v=2&token=abc",
        mimeType: null,
      }),
    ).toBe(true);

    // Must not match web URLs, images, unknown binary non-book files, or plain-text URL shares.
    const rejected: AndroidIntent[] = [
      {
        action: "android.intent.action.VIEW",
        categories: ["android.intent.category.DEFAULT", "android.intent.category.BROWSABLE"],
        data: "https://example.com/12-a-physicists-history-of-bad-philosophy.md",
        mimeType: "text/markdown",
      },
      {
        action: "android.intent.action.VIEW",
        categories: ["android.intent.category.DEFAULT"],
        data: "content://media/external/images/media/123",
        mimeType: "image/jpeg",
      },
      {
        action: "android.intent.action.VIEW",
        categories: ["android.intent.category.DEFAULT"],
        data: "content://com.example.files/files/archive.zip",
        mimeType: "application/octet-stream",
      },
      {
        action: "android.intent.action.SEND",
        categories: ["android.intent.category.DEFAULT"],
        mimeType: "text/plain",
      },
    ];

    for (const intent of rejected) {
      expect(matchesAny(intent, 34)).toBe(false);
    }
  });
});

describe("withOpenBookFiles Expo config plugin", () => {
  it("injects hardened incoming-file handling into Kotlin MainActivity and stays idempotent", async () => {
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    const withOpenBookFiles = require("../../plugins/withOpenBookFiles") as (config: unknown) => {
      mods?: { android?: { mainActivity?: (mod: unknown) => Promise<{ modResults: { contents: string } }> } };
    };
    const sampleMainActivity = [
      "package com.reader",
      "",
      "import android.os.Bundle",
      "import com.facebook.react.ReactActivity",
      "",
      "class MainActivity : ReactActivity() {",
      "  override fun onCreate(savedInstanceState: Bundle?) {",
      "    super.onCreate(null)",
      "  }",
      "}",
      "",
    ].join("\n");

    const configured = withOpenBookFiles({ name: "Reader", slug: "reader" });
    const modFn = configured.mods?.android?.mainActivity;
    expect(typeof modFn).toBe("function");

    const once = await modFn!({
      modResults: { language: "kt", contents: sampleMainActivity },
    });
    const kt = once.modResults.contents;

    expect(kt).toContain("import android.os.Build");
    expect(kt).toContain("import android.content.Intent");
    expect(kt).toContain("import android.provider.OpenableColumns");
    expect(kt).toContain("readerIncomingBook(intent)");
    expect(kt).toContain("setIntent(intent)");
    expect(kt).toContain("FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY");
    expect(kt).toContain("intent.clipData");
    expect(kt).toContain('safe = "$safe.md"');

    const twice = await modFn!({
      modResults: { language: "kt", contents: kt },
    });
    expect(twice.modResults.contents).toBe(kt);
  });
});
