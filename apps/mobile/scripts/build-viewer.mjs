// Bundles src/viewer into a string the book viewers embed. Run `npm run build:viewer` after changing it.
// With --check it writes nothing and fails when the committed bundle is out of date.
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { build } from "esbuild";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");

export async function helpViewer() {
  const { outputFiles } = await build({
    entryPoints: [join(root, "src/viewer/index.ts")],
    bundle: true, write: false, minify: true, format: "iife", globalName: "ReaderHelp", target: ["chrome100", "safari16"], charset: "utf8", legalComments: "none",
  });
  // Without \u2028, \u2029 or a closing tag, the text is safe inside a <script>.
  const script = outputFiles[0].text.trim().replace(/<\/script/gi, "<\\/script").replace(/[\u2028\u2029]/g, (mark) => (mark === "\u2028" ? "\\u2028" : "\\u2029"));
  return `/** Generated from src/viewer by scripts/build-viewer.mjs. Do not edit. */\nexport const HELP_VIEWER_SCRIPT = ${JSON.stringify(script)};\n`;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const target = join(root, "src/reader/helpViewer.generated.ts");
  const fresh = await helpViewer();
  if (!process.argv.includes("--check")) writeFileSync(target, fresh);
  else if (readFileSync(target, "utf8") !== fresh) {
    console.error("src/reader/helpViewer.generated.ts is out of date. Run `npm run build:viewer`.");
    process.exitCode = 1;
  }
}
