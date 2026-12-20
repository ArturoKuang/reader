const fs = require("fs");
const path = require("path");
const {
  withAndroidManifest,
  withAppBuildGradle,
  withDangerousMod,
  withInfoPlist,
  withMainApplication,
} = require("expo/config-plugins");

const GRADLE_MARKER = "// withMobileUpdater";
const MAIN_APP_MARKER = "add(ReaderUpdaterPackage())";
const INSTALL_PERMISSION = "android.permission.REQUEST_INSTALL_PACKAGES";
const FILE_PROVIDER_AUTHORITY = "${applicationId}.reader.updater.fileprovider";

const FILE_PATHS_XML = `<?xml version="1.0" encoding="utf-8"?>
<paths>
  <cache-path name="updates" path="updates/" />
</paths>
`;

const UPDATER_FILE_PROVIDER_KT = `package com.reader

import androidx.core.content.FileProvider

class ReaderUpdaterFileProvider : FileProvider()
`;

const UPDATER_PACKAGE_KT = `package com.reader

import com.facebook.react.ReactPackage
import com.facebook.react.bridge.NativeModule
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.uimanager.ViewManager

class ReaderUpdaterPackage : ReactPackage {
  override fun createNativeModules(reactContext: ReactApplicationContext): List<NativeModule> =
    listOf(ReaderUpdaterModule(reactContext))

  override fun createViewManagers(reactContext: ReactApplicationContext): List<ViewManager<*, *>> =
    emptyList()
}
`;

const UPDATER_MODULE_KT = `package com.reader

import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.SystemClock
import android.provider.Settings
import androidx.core.content.FileProvider
import com.facebook.react.bridge.Arguments
import com.facebook.react.bridge.Promise
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.bridge.ReactContextBaseJavaModule
import com.facebook.react.bridge.ReactMethod
import com.facebook.react.modules.core.DeviceEventManagerModule
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.Executors

class ReaderUpdaterModule(
  private val reactContext: ReactApplicationContext,
) : ReactContextBaseJavaModule(reactContext) {

  private val executor = Executors.newSingleThreadExecutor()

  override fun getName(): String = "ReaderUpdater"

  override fun invalidate() {
    executor.shutdownNow()
    super.invalidate()
  }

  @ReactMethod
  fun addListener(@Suppress("UNUSED_PARAMETER") eventName: String) {
    // Required by NativeEventEmitter.
  }

  @ReactMethod
  fun removeListeners(@Suppress("UNUSED_PARAMETER") count: Double) {
    // Required by NativeEventEmitter.
  }

  @ReactMethod
  fun getBuildInfo(promise: Promise) {
    val map = Arguments.createMap().apply {
      putString("marketingVersion", BuildConfig.VERSION_NAME ?: "1.0.0")
      putInt("buildNumber", BuildConfig.READER_BUILD_NUMBER)
      putString("channel", BuildConfig.READER_CHANNEL)
      putString("commitSHA", BuildConfig.READER_COMMIT_SHA)
      putString("builtAt", BuildConfig.READER_BUILT_AT)
      putString("version", BuildConfig.READER_VERSION)
    }
    promise.resolve(map)
  }

  @ReactMethod
  fun canRequestPackageInstalls(promise: Promise) {
    val allowed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
      reactContext.packageManager.canRequestPackageInstalls()
    } else {
      true
    }
    promise.resolve(allowed)
  }

  @ReactMethod
  fun openInstallPermissionSettings(promise: Promise) {
    try {
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
        val intent = Intent(
          Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
          Uri.parse("package:\${reactContext.packageName}"),
        ).apply {
          addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        reactContext.startActivity(intent)
      }
      promise.resolve(null)
    } catch (error: Exception) {
      promise.reject("E_SETTINGS", error.message ?: "Could not open Android install settings.", error)
    }
  }

  @ReactMethod
  fun downloadAndVerifyApk(
    urlString: String,
    expectedSha256: String,
    fileName: String,
    promise: Promise,
  ) {
    val normalizedSha = expectedSha256.trim().lowercase(Locale.US)
    if (!urlString.startsWith(ALLOWED_URL_PREFIX)) {
      promise.reject("E_UNTRUSTED_URL", "Update artifact URL is not trusted: $urlString")
      return
    }
    if (!SHA256_REGEX.matches(normalizedSha)) {
      promise.reject("E_BAD_CHECKSUM", "Expected SHA-256 digest is invalid.")
      return
    }
    val safeName = sanitizeApkName(fileName)
    if (safeName == null) {
      promise.reject("E_BAD_FILENAME", "Invalid APK file name.")
      return
    }

    executor.execute {
      val updatesDir = updatesDirectory()
      val partFile = File(updatesDir, "$safeName.part")
      val finalFile = File(updatesDir, safeName)
      try {
        if (partFile.exists()) partFile.delete()
        val digest = MessageDigest.getInstance("SHA-256")
        val connection = openTrustedHttpsConnection(urlString)
        try {
          val totalBytes = connection.contentLengthLong
          var downloadedBytes = 0L
          var lastReportMs = 0L
          val buffer = ByteArray(64 * 1024)

          connection.inputStream.use { input ->
            FileOutputStream(partFile).use { output ->
              while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                output.write(buffer, 0, read)
                digest.update(buffer, 0, read)
                downloadedBytes += read
                val now = SystemClock.elapsedRealtime()
                val complete = totalBytes > 0L && downloadedBytes >= totalBytes
                if (now - lastReportMs >= 100L || complete) {
                  lastReportMs = now
                  val fraction = if (totalBytes > 0L) {
                    (downloadedBytes.toDouble() / totalBytes.toDouble()).coerceIn(0.0, 1.0)
                  } else {
                    null
                  }
                  emitProgress(fraction)
                }
              }
            }
          }
        } finally {
          connection.disconnect()
        }

        val actualSha = digest.digest().joinToString("") { "%02x".format(it) }
        if (actualSha != normalizedSha) {
          partFile.delete()
          promise.reject(
            "E_CHECKSUM_MISMATCH",
            "Downloaded APK checksum mismatch (expected \${normalizedSha.take(12)}…, got \${actualSha.take(12)}…).",
          )
          return@execute
        }

        val archiveInfo = readPackageArchiveInfo(partFile)
        if (archiveInfo == null || archiveInfo.packageName != reactContext.packageName) {
          partFile.delete()
          promise.reject(
            "E_INVALID_APK",
            "Downloaded APK is invalid or does not match package \${reactContext.packageName}.",
          )
          return@execute
        }

        if (finalFile.exists()) finalFile.delete()
        if (!partFile.renameTo(finalFile)) {
          partFile.copyTo(finalFile, overwrite = true)
          partFile.delete()
        }
        promise.resolve(finalFile.canonicalPath)
      } catch (error: Exception) {
        partFile.delete()
        promise.reject("E_DOWNLOAD", error.message ?: "Failed to download update APK.", error)
      }
    }
  }

  @ReactMethod
  fun installApk(filePath: String, promise: Promise) {
    try {
      val updatesDir = updatesDirectory().canonicalFile
      val apkFile = File(filePath).canonicalFile
      if (apkFile.parentFile != updatesDir || !apkFile.isFile || !apkFile.name.endsWith(".apk")) {
        promise.reject("E_INVALID_PATH", "Refusing to install APK outside updates cache.")
        return
      }
      val authority = "\${reactContext.packageName}.reader.updater.fileprovider"
      val contentUri = FileProvider.getUriForFile(reactContext, authority, apkFile)
      val intent = Intent(Intent.ACTION_VIEW).apply {
        setDataAndType(contentUri, "application/vnd.android.package-archive")
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
      }
      reactContext.startActivity(intent)
      promise.resolve(null)
    } catch (error: Exception) {
      promise.reject("E_INSTALL", error.message ?: "Could not launch Android installer.", error)
    }
  }

  @ReactMethod
  fun cleanupStaleApks(promise: Promise) {
    executor.execute {
      try {
        val dir = updatesDirectory()
        val cutoff = System.currentTimeMillis() - STALE_AGE_MS
        dir.listFiles()?.forEach { file ->
          if (file.name.endsWith(".part") || file.lastModified() < cutoff) {
            file.delete()
          }
        }
        promise.resolve(null)
      } catch (error: Exception) {
        promise.reject("E_CLEANUP", error.message ?: "Failed to clean stale APKs.", error)
      }
    }
  }

  private fun updatesDirectory(): File =
    File(reactContext.cacheDir, "updates").apply { mkdirs() }

  private fun readPackageArchiveInfo(apkFile: File) =
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
      reactContext.packageManager.getPackageArchiveInfo(
        apkFile.path,
        PackageManager.PackageInfoFlags.of(0L),
      )
    } else {
      @Suppress("DEPRECATION")
      reactContext.packageManager.getPackageArchiveInfo(apkFile.path, 0)
    }

  private fun openTrustedHttpsConnection(initialUrl: String): HttpURLConnection {
    var currentUrl = initialUrl
    repeat(MAX_REDIRECTS + 1) {
      val parsed = URL(currentUrl)
      if (!parsed.protocol.equals("https", ignoreCase = true)) {
        throw SecurityException("Refusing non-HTTPS update URL: $currentUrl")
      }
      val conn = (parsed.openConnection() as HttpURLConnection).apply {
        instanceFollowRedirects = false
        connectTimeout = 20_000
        readTimeout = 60_000
        useCaches = false
        setRequestProperty("User-Agent", "ReaderAndroid/\${BuildConfig.READER_VERSION}")
      }
      val code = conn.responseCode
      if (code in 200..299) {
        return conn
      }
      if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308) {
        val location = conn.getHeaderField("Location")
        conn.disconnect()
        if (location.isNullOrBlank()) {
          throw IllegalStateException("Redirect missing Location header (HTTP $code).")
        }
        currentUrl = URL(parsed, location).toString()
      } else {
        conn.disconnect()
        throw IllegalStateException("Update download returned HTTP $code.")
      }
    }
    throw IllegalStateException("Too many redirects while downloading update.")
  }

  private fun emitProgress(fraction: Double?) {
    if (!reactContext.hasActiveReactInstance()) return
    val params = Arguments.createMap()
    if (fraction != null) {
      params.putDouble("fraction", fraction)
    } else {
      params.putNull("fraction")
    }
    reactContext
      .getJSModule(DeviceEventManagerModule.RCTDeviceEventEmitter::class.java)
      .emit(PROGRESS_EVENT, params)
  }

  private fun sanitizeApkName(name: String): String? {
    val trimmed = name.trim()
    if (!SAFE_APK_NAME.matches(trimmed)) return null
    return trimmed
  }

  companion object {
    private const val PROGRESS_EVENT = "ReaderUpdaterDownloadProgress"
    private const val ALLOWED_URL_PREFIX = "https://github.com/ArturoKuang/reader/releases/download/"
    private const val MAX_REDIRECTS = 5
    private const val STALE_AGE_MS = 60L * 60L * 1000L
    private val SHA256_REGEX = Regex("^[0-9a-f]{64}$")
    private val SAFE_APK_NAME = Regex("^[A-Za-z0-9._-]+\\\\.apk$")
  }
}
`;

const GRADLE_PREAMBLE = `${GRADLE_MARKER}
def readerProp = { String propName, String envName, String fallback ->
    def propVal = findProperty(propName)
    if (propVal != null && propVal.toString().trim().length() > 0) {
        return propVal.toString().trim()
    }
    def envVal = System.getenv(envName)
    if (envVal != null && envVal.trim().length() > 0) {
        return envVal.trim()
    }
    return fallback
}
def readerEscapeGradleString = { String value ->
    return value.replace("\\\\", "\\\\\\\\").replace("\\"", "\\\\\\"")
}
def readerChannel = readerProp("readerChannel", "READER_CHANNEL", "dev")
def readerBuildNumberRaw = readerProp("readerBuildNumber", "READER_BUILD_NUMBER", "1")
def readerBuildNumber = (readerBuildNumberRaw.isInteger() && readerBuildNumberRaw.toInteger() > 0) ? readerBuildNumberRaw.toInteger() : 1
def readerCommitSha = readerProp("readerCommitSha", "READER_COMMIT_SHA", "dev")
def readerBuiltAt = readerProp("readerBuiltAt", "READER_BUILT_AT", "")
def readerBaseVersion = readerProp("readerBaseVersion", "READER_BASE_VERSION", "1.0.0")
def readerShortSha = readerCommitSha.length() > 7 ? readerCommitSha.substring(0, 7) : readerCommitSha
def readerDefaultVersion = (readerChannel == "main" && readerCommitSha != "dev") ? "\${readerBaseVersion}-main.\${readerBuildNumber}+\${readerShortSha}" : "\${readerBaseVersion} (dev)"
def readerVersion = readerProp("readerVersion", "READER_VERSION", readerDefaultVersion)
def readerKeystoreFile = readerProp("readerAndroidKeystoreFile", "READER_ANDROID_KEYSTORE_FILE", "")
def readerKeystorePassword = readerProp("readerAndroidKeystorePassword", "READER_ANDROID_KEYSTORE_PASSWORD", "")
def readerKeyAlias = readerProp("readerAndroidKeyAlias", "READER_ANDROID_KEY_ALIAS", "")
def readerKeyPassword = readerProp("readerAndroidKeyPassword", "READER_ANDROID_KEY_PASSWORD", "")
def readerHasReleaseSigning = readerKeystoreFile.length() > 0 && readerKeystorePassword.length() > 0 && readerKeyAlias.length() > 0 && readerKeyPassword.length() > 0
`;

const BUILD_CONFIG_FIELDS = `        buildConfigField "String", "READER_CHANNEL", "\\"\${readerEscapeGradleString(readerChannel)}\\""
        buildConfigField "int", "READER_BUILD_NUMBER", "\${readerBuildNumber}"
        buildConfigField "String", "READER_COMMIT_SHA", "\\"\${readerEscapeGradleString(readerCommitSha)}\\""
        buildConfigField "String", "READER_BUILT_AT", "\\"\${readerEscapeGradleString(readerBuiltAt)}\\""
        buildConfigField "String", "READER_VERSION", "\\"\${readerEscapeGradleString(readerVersion)}\\""`;

const RELEASE_SIGNING_BLOCK = `        if (readerHasReleaseSigning) {
            release {
                storeFile file(readerKeystoreFile)
                storePassword readerKeystorePassword
                keyAlias readerKeyAlias
                keyPassword readerKeyPassword
            }
        }`;

function applyBuildGradle(contents) {
  if (contents.includes(GRADLE_MARKER)) return contents;
  let next = contents;
  if (!next.includes("android {")) {
    throw new Error("withMobileUpdater: expected 'android {' block in android/app/build.gradle");
  }
  next = next.replace("android {", `${GRADLE_PREAMBLE}\nandroid {`);
  next = next.replace(/versionCode\s+\d+/, "versionCode readerBuildNumber");
  next = next.replace(/versionName\s+"[^"]+"/, "versionName readerBaseVersion");
  next = next.replace(
    /(buildConfigField\s+"String",\s+"REACT_NATIVE_RELEASE_LEVEL",[^\n]+)/,
    `$1\n${BUILD_CONFIG_FIELDS}`,
  );
  next = next.replace(
    /(signingConfigs\s*\{\s*\n\s*debug\s*\{[\s\S]*?\n\s*\})/,
    `$1\n${RELEASE_SIGNING_BLOCK}`,
  );
  next = next.replace(
    /(buildTypes\s*\{[\s\S]*?release\s*\{[\s\S]*?)signingConfig signingConfigs\.debug/,
    "$1signingConfig readerHasReleaseSigning ? signingConfigs.release : signingConfigs.debug",
  );
  return next;
}

function applyMainApplication(contents) {
  if (contents.includes(MAIN_APP_MARKER)) return contents;
  const anchor = "PackageList(this).packages.apply {";
  if (!contents.includes(anchor)) {
    throw new Error("withMobileUpdater: expected PackageList(this).packages.apply in MainApplication.kt");
  }
  return contents.replace(anchor, `${anchor}\n          ${MAIN_APP_MARKER}`);
}

function applyAndroidManifest(manifest) {
  const root = manifest.manifest;
  const permissions = (root["uses-permission"] = root["uses-permission"] ?? []);
  const hasPermission = permissions.some((entry) => entry.$?.["android:name"] === INSTALL_PERMISSION);
  if (!hasPermission) {
    permissions.push({ $: { "android:name": INSTALL_PERMISSION } });
  }

  const app = root.application?.[0];
  if (!app) return manifest;
  const providers = (app.provider = app.provider ?? []);
  const hasProvider = providers.some(
    (entry) => entry.$?.["android:authorities"] === FILE_PROVIDER_AUTHORITY,
  );
  if (!hasProvider) {
    providers.push({
      $: {
        "android:name": "com.reader.ReaderUpdaterFileProvider",
        "android:authorities": FILE_PROVIDER_AUTHORITY,
        "android:exported": "false",
        "android:grantUriPermissions": "true",
      },
      "meta-data": [
        {
          $: {
            "android:name": "android.support.FILE_PROVIDER_PATHS",
            "android:resource": "@xml/reader_updater_file_paths",
          },
        },
      ],
    });
  }
  return manifest;
}

function withAndroidUpdaterFiles(config) {
  return withDangerousMod(config, [
    "android",
    (mod) => {
      const root = mod.modRequest.platformProjectRoot;
      const xmlDir = path.join(root, "app/src/main/res/xml");
      fs.mkdirSync(xmlDir, { recursive: true });
      fs.writeFileSync(path.join(xmlDir, "reader_updater_file_paths.xml"), FILE_PATHS_XML);

      const javaDir = path.join(root, "app/src/main/java/com/reader");
      fs.mkdirSync(javaDir, { recursive: true });
      fs.writeFileSync(path.join(javaDir, "ReaderUpdaterFileProvider.kt"), UPDATER_FILE_PROVIDER_KT);
      fs.writeFileSync(path.join(javaDir, "ReaderUpdaterModule.kt"), UPDATER_MODULE_KT);
      fs.writeFileSync(path.join(javaDir, "ReaderUpdaterPackage.kt"), UPDATER_PACKAGE_KT);
      return mod;
    },
  ]);
}

function withIosBuildMetadata(config) {
  const build = process.env.READER_IOS_BUILD_NUMBER;
  if (build) {
    if (!/^[1-9]\d*$/.test(build)) throw new Error("Invalid Reader iOS build number");
    config.ios = { ...config.ios, buildNumber: build };
  }
  return withInfoPlist(config, (mod) => {
    const channel = process.env.READER_CHANNEL?.trim();
    const commitSha = process.env.READER_COMMIT_SHA?.trim();
    const builtAt = process.env.READER_BUILT_AT?.trim();
    const version = process.env.READER_VERSION?.trim();
    if (build) mod.modResults.CFBundleVersion = build;
    if (channel) mod.modResults.ReaderChannel = channel;
    if (commitSha) mod.modResults.ReaderCommitSHA = commitSha;
    if (builtAt) mod.modResults.ReaderBuiltAt = builtAt;
    if (version) mod.modResults.ReaderVersion = version;
    return mod;
  });
}

function withMobileUpdater(config) {
  let next = withAndroidManifest(config, (mod) => {
    mod.modResults = applyAndroidManifest(mod.modResults);
    return mod;
  });
  next = withAppBuildGradle(next, (mod) => {
    mod.modResults.contents = applyBuildGradle(mod.modResults.contents);
    return mod;
  });
  next = withMainApplication(next, (mod) => {
    if (mod.modResults.language !== "kt") {
      throw new Error("withMobileUpdater: expected Kotlin MainApplication");
    }
    mod.modResults.contents = applyMainApplication(mod.modResults.contents);
    return mod;
  });
  next = withAndroidUpdaterFiles(next);
  next = withIosBuildMetadata(next);
  return next;
}

module.exports = withMobileUpdater;
module.exports.applyBuildGradle = applyBuildGradle;
module.exports.applyMainApplication = applyMainApplication;
module.exports.applyAndroidManifest = applyAndroidManifest;
module.exports.FILE_PATHS_XML = FILE_PATHS_XML;
module.exports.UPDATER_FILE_PROVIDER_KT = UPDATER_FILE_PROVIDER_KT;
module.exports.UPDATER_MODULE_KT = UPDATER_MODULE_KT;
module.exports.UPDATER_PACKAGE_KT = UPDATER_PACKAGE_KT;
