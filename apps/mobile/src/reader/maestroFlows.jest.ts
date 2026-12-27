import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { dirname, join, relative, resolve } from "node:path";
import { describe, expect, test } from "@jest/globals";
import { parseAllDocuments } from "yaml";

const MAESTRO_DIR = resolve(__dirname, "../../.maestro");

const REQUIRED_FLOWS = [
  "highlight-smoke.yaml",
  "reading-cards.yaml",
  "playback.yaml",
  "home.yaml",
  "notes-connect.yaml",
  "common/check-pace.yaml",
  "notebook-smoke.yaml",
  "sync-smoke.yaml",
  "corpus-open.yaml",
  "highlight-colors-reopen.yaml",
  "sync-receive-mac-highlight.yaml",
  "sync-conflict-review.yaml",
  "pair-qr-deeplink.yaml",
  "offline-edit-reconnect.yaml",
  "soak-open-close.yaml",
  "common/select-quote.yaml",
  "common/write-note.yaml",
  "common/open-book.yaml",
  "common/close-book.yaml",
  "common/show-controls.yaml",
  "common/open-notebook.yaml",
  "common/pair-server.yaml",
  "common/sync-now.yaml",
  "common/open-close-cycle.yaml",
];

function collectYamlFiles(dir: string): string[] {
  const results: string[] = [];
  for (const entry of readdirSync(dir)) {
    const full = join(dir, entry);
    if (statSync(full).isDirectory()) {
      results.push(...collectYamlFiles(full));
    } else if (entry.endsWith(".yaml") || entry.endsWith(".yml")) {
      results.push(full);
    }
  }
  return results.sort();
}

function walkCommands(commands: unknown[], visitor: (cmd: unknown) => void): void {
  for (const cmd of commands) {
    visitor(cmd);
    if (typeof cmd !== "object" || cmd === null || Array.isArray(cmd)) continue;
    const record = cmd as Record<string, unknown>;
    for (const value of Object.values(record)) {
      if (typeof value === "object" && value !== null && !Array.isArray(value)) {
        const nested = value as Record<string, unknown>;
        if (Array.isArray(nested.commands)) {
          walkCommands(nested.commands, visitor);
        }
      }
    }
  }
}

describe("Maestro phone E2E flows (spec §7.7 & C9.4)", () => {
  const files = collectYamlFiles(MAESTRO_DIR);

  test("contains every required §7.7 flow and shared subflow", () => {
    const relPaths = files.map((file) => relative(MAESTRO_DIR, file));
    for (const required of REQUIRED_FLOWS) {
      expect(relPaths).toContain(required);
    }
  });

  test("every Maestro YAML flow parses cleanly, has header + commands, zero coordinate taps, and valid subflow links", () => {
    for (const file of files) {
      const rel = relative(MAESTRO_DIR, file);
      const source = readFileSync(file, "utf8");
      const docs = parseAllDocuments(source);

      for (const doc of docs) {
        expect({ file: rel, errors: doc.errors.map((err) => err.message) }).toEqual({
          file: rel,
          errors: [],
        });
      }

      expect(docs).toHaveLength(2);
      const header = docs[0]?.toJS() as Record<string, unknown>;
      const steps = docs[1]?.toJS() as unknown;

      expect(typeof header?.appId).toBe("string");
      expect(Array.isArray(steps)).toBe(true);
      expect((steps as unknown[]).length).toBeGreaterThan(0);

      // Zero screen-percentage coordinate taps anywhere in the flow.
      expect(source).not.toMatch(/point:\s*["']?\d+%\s*,\s*\d+%["']?/);

      walkCommands(steps as unknown[], (cmd) => {
        if (typeof cmd !== "object" || cmd === null || Array.isArray(cmd)) return;
        const record = cmd as Record<string, unknown>;

        // Reject any tapOn/longPressOn using screen coordinates (`point:`).
        for (const tapKey of ["tapOn", "longPressOn", "doubleTapOn"]) {
          const target = record[tapKey];
          if (typeof target === "object" && target !== null && !Array.isArray(target)) {
            expect("point" in target).toBe(false);
          }
        }

        // Verify every runFlow file reference resolves to an existing YAML file.
        if ("runFlow" in record) {
          const rf = record.runFlow;
          const targetFile =
            typeof rf === "string"
              ? rf
              : typeof rf === "object" && rf !== null && !Array.isArray(rf) && typeof (rf as Record<string, unknown>).file === "string"
                ? ((rf as Record<string, unknown>).file as string)
                : null;
          if (targetFile) {
            const resolved = resolve(dirname(file), targetFile);
            expect({ flow: rel, subflow: targetFile, exists: existsSync(resolved) }).toEqual({
              flow: rel,
              subflow: targetFile,
              exists: true,
            });
          }
        }
      });
    }
  });

  test("common/select-quote.yaml uses the debug readersync://test/select deep link", () => {
    const content = readFileSync(join(MAESTRO_DIR, "common/select-quote.yaml"), "utf8");
    expect(content).toContain("readersync://test/select?quote=");
    expect(content).toContain('visible: "More"');
  });

  test("soak-open-close.yaml runs a 30x repeat open/close memory loop", () => {
    const docs = parseAllDocuments(readFileSync(join(MAESTRO_DIR, "soak-open-close.yaml"), "utf8"));
    const header = docs[0]?.toJS() as { tags?: string[] };
    const steps = docs[1]?.toJS() as Record<string, unknown>[];
    expect(header.tags).toContain("soak");
    const repeatStep = steps.find((step) => typeof step === "object" && step !== null && "repeat" in step) as
      | { repeat: { times: number } }
      | undefined;
    expect(repeatStep?.repeat.times).toBe(30);
  });
});
