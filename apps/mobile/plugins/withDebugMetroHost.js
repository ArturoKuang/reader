const { withMainActivity } = require("expo/config-plugins");

const MARKER = "// withDebugMetroHost";

// Debug builds only: copy the `debug_http_host` launch extra into the React
// Native dev settings before the bundle loads. Maestro's clearState wipes
// those settings, so E2E flows pass the Metro host on every clean launch
// (see .maestro/common/launch-clean.yaml). Release builds skip this block.
const SNIPPET = `    ${MARKER}
    if (BuildConfig.DEBUG) {
      intent?.getStringExtra("debug_http_host")?.takeIf { it.isNotBlank() }?.let { host ->
        getSharedPreferences(packageName + "_preferences", MODE_PRIVATE)
          .edit()
          .putString("debug_http_host", host)
          .commit()
      }
    }
`;

function withDebugMetroHost(config) {
  return withMainActivity(config, (mod) => {
    if (mod.modResults.language !== "kt") {
      throw new Error("withDebugMetroHost: expected a Kotlin MainActivity");
    }
    let src = mod.modResults.contents;
    if (src.includes(MARKER)) {
      return mod;
    }
    const onCreate = /(override fun onCreate\(savedInstanceState: Bundle\?\) \{\n)/;
    if (!onCreate.test(src)) {
      throw new Error("withDebugMetroHost: MainActivity.onCreate not found");
    }
    src = src.replace(onCreate, `$1${SNIPPET}`);
    mod.modResults.contents = src;
    return mod;
  });
}

module.exports = withDebugMetroHost;
