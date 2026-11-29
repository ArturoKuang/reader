import assert from "node:assert/strict";
import { readdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import {
  parseHighlightsDocument,
  parseMarksDocument,
  parseNotesDocument,
  parseWordsDocument,
  renderHighlightsDocument,
  renderMarksDocument,
  renderNotesDocument,
  renderWordsDocument,
} from "./index";
import type {
  HighlightsDocument,
  MarksDocument,
  NotesDocument,
  WordsDocument,
} from "./types";
import { codePointsOf, normalizeWord, wordId } from "./wordId";

const REPO_ROOT = join(dirname(fileURLToPath(import.meta.url)), "..", "..", "..", "..");
const SIDECAR_FIXTURES_ROOT = join(REPO_ROOT, "docs", "sync-design", "spec", "fixtures", "sidecar");
const WORD_ID_FIXTURE_PATH = join(REPO_ROOT, "docs", "sync-design", "spec", "fixtures", "word-id", "normalize.json");

const REQUIRED_CASES = [
  "all-entry-types",
  "comment-escape",
  "crlf",
  "empty-file",
  "extras-roundtrip",
  "highlight-colors",
  "large-2000",
  "malformed-json",
  "orphan-block",
  "unicode-emoji-combining",
] as const;

interface ExpectedCase {
  notes?: NotesDocument;
  highlights?: HighlightsDocument;
  words?: WordsDocument;
  marks?: MarksDocument;
}

const discoveredCases = readdirSync(SIDECAR_FIXTURES_ROOT, { withFileTypes: true })
  .filter((entry) => entry.isDirectory())
  .map((entry) => entry.name)
  .sort();

test("sidecar fixture directory contains every required case", () => {
  for (const required of REQUIRED_CASES) {
    assert.equal(discoveredCases.includes(required), true, `missing required fixture case: ${required}`);
  }
});

for (const caseName of discoveredCases) {
  test(`sidecar fixture: ${caseName}`, () => {
    const caseDir = join(SIDECAR_FIXTURES_ROOT, caseName);
    const inputDir = join(caseDir, "input");
    const canonicalDir = join(caseDir, "canonical");
    const expected = JSON.parse(readFileSync(join(caseDir, "expected.json"), "utf8")) as ExpectedCase;

    const inputFiles = readdirSync(inputDir).sort();
    const canonicalFiles = readdirSync(canonicalDir).sort();
    assert.deepEqual(inputFiles, canonicalFiles, `${caseName}: input/ and canonical/ files must match`);
    assert.equal(inputFiles.length > 0, true, `${caseName}: must contain at least one file`);

    const checkKind = <T extends { frontMatter: unknown; entries: unknown[]; warnings: string[] }>(
      filename: string,
      expectedDoc: T | undefined,
      parse: (text: string) => T,
      render: (doc: T) => string,
    ): void => {
      const hasFile = inputFiles.includes(filename);
      assert.equal(hasFile, expectedDoc !== undefined, `${caseName}: mismatch between ${filename} and expected.json`);
      if (!hasFile || !expectedDoc) return;

      const inputText = readFileSync(join(inputDir, filename), "utf8");
      const canonicalBytes = readFileSync(join(canonicalDir, filename));
      const canonicalText = canonicalBytes.toString("utf8");

      // Rule 1: parse(input) == expected.json (including warnings / ignored blocks)
      const parsedInput = parse(inputText);
      assert.deepEqual(parsedInput, expectedDoc, `${caseName}/${filename}: parse(input) != expected.json`);

      // Rule 2: write(expected.json) is byte-identical to canonical/
      const rendered = Buffer.from(render(expectedDoc), "utf8");
      assert.equal(
        rendered.equals(canonicalBytes),
        true,
        `${caseName}/${filename}: write(expected.json) differs from canonical/`,
      );

      // Rule 3: parse(canonical) == expected.json (zero warnings) and re-write gives identical bytes
      const parsedCanonical = parse(canonicalText);
      assert.deepEqual(
        parsedCanonical,
        { frontMatter: expectedDoc.frontMatter, entries: expectedDoc.entries, warnings: [] },
        `${caseName}/${filename}: parse(canonical) != expected.json`,
      );
      const rewritten = Buffer.from(render(parsedCanonical), "utf8");
      assert.equal(
        rewritten.equals(canonicalBytes),
        true,
        `${caseName}/${filename}: re-write(parse(canonical)) differs from canonical/`,
      );

      // Sorting stability: reversing entries still renders byte-identically to canonical/
      const reversed = { ...expectedDoc, entries: [...expectedDoc.entries].reverse() };
      const reversedRendered = Buffer.from(render(reversed), "utf8");
      assert.equal(
        reversedRendered.equals(canonicalBytes),
        true,
        `${caseName}/${filename}: reversed render differs from canonical/`,
      );
    };

    checkKind("notes.md", expected.notes, parseNotesDocument, renderNotesDocument);
    checkKind("highlights.md", expected.highlights, parseHighlightsDocument, renderHighlightsDocument);
    checkKind("words.md", expected.words, parseWordsDocument, renderWordsDocument);
    checkKind("marks.md", expected.marks, parseMarksDocument, renderMarksDocument);
  });
}

test("phone highlight sidecar parser preserves note key untouched via extras", () => {
  const md = [
    "---",
    "reader: highlights",
    "version: 1",
    "document: Book.pdf",
    "fingerprint: sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
    "---",
    "",
    "# Highlights · Book",
    "",
    "## p. 1",
    '<!-- reader {"color":1,"id":"h_1","note":"n_1","page":1,"prefix":"","quote":"hello","suffix":""} -->',
    "> hello",
    "",
  ].join("\n");
  const parsed = parseHighlightsDocument(md);
  assert.equal(parsed.warnings.length, 0);
  assert.equal(parsed.entries.length, 1);
  assert.equal(parsed.entries[0].extras.note, "n_1");
  assert.equal(renderHighlightsDocument(parsed), md);
});

test("shared word-id/normalize.json fixture matches normalizeWord and wordId", () => {
  const fixture = JSON.parse(readFileSync(WORD_ID_FIXTURE_PATH, "utf8")) as {
    cases: {
      name: string;
      inputCodepoints: string[];
      expectedCodepoints: string[];
      wordId: string | null;
    }[];
  };
  assert.equal(fixture.cases.length >= 27, true);
  for (const vector of fixture.cases) {
    const inputCodes = vector.inputCodepoints.map((cp) => Number.parseInt(cp.slice(2), 16));
    const expectedCodes = vector.expectedCodepoints.map((cp) => Number.parseInt(cp.slice(2), 16));
    const input = inputCodes.length === 0 ? "" : String.fromCodePoint(...inputCodes);
    const normalized = normalizeWord(input);
    assert.deepEqual(codePointsOf(normalized), expectedCodes, vector.name);
    assert.equal(wordId(input), vector.wordId, vector.name);
  }
});
