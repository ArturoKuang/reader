import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { docIdForBook, sniffBookFormat } from "./bookIdentity";

const REPO_ROOT = join(dirname(fileURLToPath(import.meta.url)), "..", "..", "..", "..");
const FIXTURE = join(REPO_ROOT, "docs", "sync-design", "spec", "fixtures", "book-identity", "docids.json");

interface DocIdCase {
  file: string;
  format: "pdf" | "epub";
  docId: string | null;
}

const fixture = JSON.parse(readFileSync(FIXTURE, "utf8")) as { cases: DocIdCase[] };

test("docIds match ReaderCore for every shared fixture file", () => {
  assert.ok(fixture.cases.length >= 20);
  for (const item of fixture.cases) {
    const bytes = new Uint8Array(readFileSync(join(REPO_ROOT, item.file)));
    assert.equal(docIdForBook(item.format, bytes) ?? null, item.docId, item.file);
  }
});

test("format comes from the bytes; other files are not books", () => {
  for (const item of fixture.cases) {
    if (item.file.includes("broken-zip") || item.file.includes("bad-xref")) continue;
    const bytes = new Uint8Array(readFileSync(join(REPO_ROOT, item.file)));
    assert.equal(sniffBookFormat(bytes, "x"), item.format, item.file);
  }
  assert.equal(sniffBookFormat(new TextEncoder().encode("hello"), "notes.txt"), null);
  assert.equal(sniffBookFormat(new TextEncoder().encode("PK\u0003\u0004other"), "a.zip"), null);
});
