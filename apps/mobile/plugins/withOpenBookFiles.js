const { withMainActivity } = require("expo/config-plugins");

const MARK = "readerIncomingBook";

const HELPER = `
  override fun onNewIntent(intent: Intent) {
    ${MARK}(intent)
    super.onNewIntent(intent)
  }

  /**
   * Reader: a PDF or EPUB shared to Reader (ACTION_SEND) or opened with it (ACTION_VIEW)
   * is copied into cache/Inbox under its display name, and JS Linking receives that
   * file:// URL. Content URIs carry no name JS can read.
   */
  private fun ${MARK}(intent: Intent?) {
    if (intent == null) return
    val source: Uri? = when (intent.action) {
      Intent.ACTION_SEND -> if (Build.VERSION.SDK_INT >= 33) {
        intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
      } else {
        @Suppress("DEPRECATION")
        intent.getParcelableExtra(Intent.EXTRA_STREAM)
      }
      Intent.ACTION_VIEW -> intent.data
      else -> null
    }
    if (source == null || source.scheme != "content") return
    try {
      var name: String? = null
      contentResolver.query(source, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
        if (cursor.moveToFirst()) name = cursor.getString(0)
      }
      val safe = (name ?: source.lastPathSegment ?: "book").replace("/", "_")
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
    source = source.replace("import android.os.Bundle", "import android.content.Intent\nimport android.net.Uri\nimport android.os.Bundle\nimport android.provider.OpenableColumns");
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
