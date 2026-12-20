import { describe, expect, it } from "@jest/globals";
import { createRequire } from "node:module";

const require = createRequire(__filename);
const plugin = require("../../plugins/withMobileUpdater.js") as {
  applyBuildGradle(contents: string): string;
  applyMainApplication(contents: string): string;
  applyAndroidManifest(manifest: Record<string, unknown>): Record<string, unknown>;
  FILE_PATHS_XML: string;
  UPDATER_FILE_PROVIDER_KT: string;
  UPDATER_MODULE_KT: string;
  UPDATER_PACKAGE_KT: string;
};

const SAMPLE_GRADLE = `
android {
    defaultConfig {
        applicationId 'com.reader'
        versionCode 1
        versionName "1.0.0"

        buildConfigField "String", "REACT_NATIVE_RELEASE_LEVEL", "\\"stable\\""
    }
    signingConfigs {
        debug {
            storeFile file('debug.keystore')
        }
    }
    buildTypes {
        debug {
            signingConfig signingConfigs.debug
        }
        release {
            signingConfig signingConfigs.debug
        }
    }
}
`;

const SAMPLE_MAIN_APP = `
class MainApplication : Application(), ReactApplication {
  override val reactHost: ReactHost by lazy {
    ExpoReactHostFactory.getDefaultReactHost(
      context = applicationContext,
      packageList =
        PackageList(this).packages.apply {
          // Packages that cannot be autolinked yet can be added manually here
        }
    )
  }
}
`;

describe("withMobileUpdater config plugin", () => {
  it("transforms android/app/build.gradle idempotently with BuildConfig and release signing", () => {
    const once = plugin.applyBuildGradle(SAMPLE_GRADLE);
    expect(once).toContain("READER_BUILD_NUMBER");
    expect(once).toContain("READER_COMMIT_SHA");
    expect(once).toContain("versionCode readerBuildNumber");
    expect(once).toContain("versionName readerBaseVersion");
    expect(once).toContain("readerHasReleaseSigning ? signingConfigs.release : signingConfigs.debug");
    expect(plugin.applyBuildGradle(once)).toBe(once);
  });

  it("registers ReaderUpdaterPackage in MainApplication.kt idempotently", () => {
    const once = plugin.applyMainApplication(SAMPLE_MAIN_APP);
    expect(once).toContain("add(ReaderUpdaterPackage())");
    expect(plugin.applyMainApplication(once)).toBe(once);
  });

  it("adds REQUEST_INSTALL_PACKAGES and dedicated ReaderUpdaterFileProvider idempotently", () => {
    const manifest: {
      manifest: {
        "uses-permission"?: { $: { "android:name": string } }[];
        application: {
          provider?: { $: Record<string, string> }[];
        }[];
      };
    } = {
      manifest: {
        "uses-permission": [{ $: { "android:name": "android.permission.INTERNET" } }],
        application: [{}],
      },
    };
    plugin.applyAndroidManifest(manifest);
    plugin.applyAndroidManifest(manifest);

    const perms = manifest.manifest["uses-permission"] ?? [];
    expect(perms.filter((p) => p.$["android:name"] === "android.permission.REQUEST_INSTALL_PACKAGES")).toHaveLength(1);

    const providers = manifest.manifest.application[0].provider ?? [];
    expect(providers).toHaveLength(1);
    expect(providers[0].$["android:name"]).toBe("com.reader.ReaderUpdaterFileProvider");
    expect(providers[0].$["android:authorities"]).toBe("${applicationId}.reader.updater.fileprovider");
  });

  it("scopes FileProvider strictly to cache updates/ and verifies SHA-256 + packageName in Kotlin", () => {
    expect(plugin.FILE_PATHS_XML).toContain('<cache-path name="updates" path="updates/" />');
    expect(plugin.UPDATER_FILE_PROVIDER_KT).toContain("class ReaderUpdaterFileProvider : FileProvider()");
    expect(plugin.UPDATER_MODULE_KT).toContain('MessageDigest.getInstance("SHA-256")');
    expect(plugin.UPDATER_MODULE_KT).toContain("archiveInfo.packageName != reactContext.packageName");
    expect(plugin.UPDATER_MODULE_KT).toContain("ALLOWED_URL_PREFIX");
  });
});
