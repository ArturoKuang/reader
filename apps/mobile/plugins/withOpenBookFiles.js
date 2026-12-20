const { withMainActivity } = require("expo/config-plugins");

const MARK = "readerIncomingBook";

const HELPER = `
  override fun onNewIntent(intent: Intent) {
    ${MARK}(intent)
    setIntent(intent)
    super.onNewIntent(intent)
  }

  /**
   * Reader: a PDF, EPUB, or Markdown file shared to Reader (ACTION_SEND) or opened with it
   * (ACTION_VIEW) is copied into cache/Inbox under its display name, and JS Linking receives
   * that file:// URL. Content URIs carry no name JS can read.
   */
  private fun ${MARK}(intent: Intent?) {
    if (intent == null) return
    if ((intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) {
      val scheme = intent.data?.scheme
      if (scheme == "content" || scheme == "file") {
        intent.setDataAndType(null, null)
      }
      return
    }
    val source: Uri? = when (intent.action) {
      Intent.ACTION_SEND -> {
        val extra = if (Build.VERSION.SDK_INT >= 33) {
          intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
          @Suppress("DEPRECATION")
          intent.getParcelableExtra(Intent.EXTRA_STREAM)
        }
        extra ?: intent.clipData?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.uri
      }
      Intent.ACTION_VIEW -> intent.data
      else -> null
    }
    if (source == null) return
    if (source.scheme == "file") {
      if (intent.action == Intent.ACTION_SEND) {
        intent.action = Intent.ACTION_VIEW
        intent.setDataAndType(source, intent.type)
      }
      return
    }
    if (source.scheme != "content") return
    try {
      var name: String? = null
      contentResolver.query(source, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
        if (cursor.moveToFirst()) name = cursor.getString(0)
      }
      val fallback = source.lastPathSegment
        ?.substringAfterLast('/')
        ?.substringAfterLast(':')
        ?.takeIf { it.isNotBlank() }
        ?: "book"
      var safe = (name?.takeIf { it.isNotBlank() } ?: fallback)
        .replace("/", "_")
        .replace("\\\\", "_")
      val mime = (intent.type ?: contentResolver.getType(source))
        ?.substringBefore(';')
        ?.trim()
        ?.lowercase()
      val lowerSafe = safe.lowercase()
      val hasMarkdownExt =
        lowerSafe.endsWith(".md") || lowerSafe.endsWith(".markdown") || lowerSafe.endsWith(".mdown")
      if (!lowerSafe.endsWith(".html") && !lowerSafe.endsWith(".htm") && mime == "text/html") {
        safe = "$safe.html"
      } else if (!hasMarkdownExt && mime in setOf("text/markdown", "text/x-markdown", "text/md", "application/markdown")) {
        safe = "$safe.md"
      }
      val inbox = java.io.File(cacheDir, "Inbox").apply { mkdirs() }
      val copy = java.io.File(inbox, safe)
      contentResolver.openInputStream(source)?.use { input ->
        copy.outputStream().use { output -> input.copyTo(output) }
      } ?: return
      intent.action = Intent.ACTION_VIEW
      intent.setDataAndType(Uri.fromFile(copy), intent.type)
    } catch (error: Exception) {
      if (intent.action == Intent.ACTION_SEND) {
        intent.action = Intent.ACTION_VIEW
        intent.setDataAndType(source, intent.type)
      }
    }
  }
`;

/** Android: Share to Reader and Open with Reader reach JS as a file:// URL of a named Inbox copy. */
function withAndroidIncomingBooks(config) {
  return withMainActivity(config, (mod) => {
    let source = mod.modResults.contents;
    if (mod.modResults.language !== "kt" || source.includes(MARK)) return mod;
    const imports = [
      "import android.content.Intent",
      "import android.net.Uri",
      ...(source.includes("import android.os.Build") ? [] : ["import android.os.Build"]),
      "import android.os.Bundle",
      "import android.provider.OpenableColumns",
    ].join("\n");
    source = source.replace("import android.os.Bundle", imports);
    source = source.replace(
      "override fun onCreate(savedInstanceState: Bundle?) {",
      `override fun onCreate(savedInstanceState: Bundle?) {\n    ${MARK}(intent)`,
    );
    source = source.replace(/\n}\s*$/, `\n${HELPER}}\n`);
    mod.modResults.contents = source;
    return mod;
  });
}

module.exports = function withOpenBookFiles(config) {
  return withAndroidIncomingBooks(config);
};
