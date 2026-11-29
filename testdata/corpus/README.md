# Test Corpus

Deterministic test books and sidecar annotation sets for Reader's integration, end-to-end, and performance suites. Copyrighted books are never committed or named in this manifest.

## Tiers

| Tier | Where | Committed | Contents |
| --- | --- | --- | --- |
| **S** | `testdata/corpus/small/` | Yes (each ≤ 64 KiB) | Full format and feature matrix for PDF, EPUB, Markdown (`.md`, `.markdown`, `.mdown`), and `.reader` packages, plus new-edition variants for re-anchoring and broken files |
| **M** | `$READER_CORPUS_DIR/generated/` | No (gitignored) | Optional real public-domain books fetched against pinned SHA-256 hashes (not used by PR checks) |
| **L** | `$READER_CORPUS_DIR/generated/` | No (gitignored) | Large synthetic books: 1,200-page PDF, 400-chapter / 5 MB EPUB, 50,000-line Markdown, and the full-run-only 300 MB image-heavy PDF |
| **Annotations** | `$READER_CORPUS_DIR/annotations/` | No (gitignored) | Generated `.reader` sidecar packages with 0, 50, and 2,000 entries per text-bearing book, written with `ReaderCore.SidecarPackage` |

`$READER_CORPUS_DIR` defaults to `build/corpus`. Tier L and annotation outputs are cached by a SHA-256 of the generator sources in `Scripts/CorpusTool/Sources/` and `Scripts/make-corpus.swift`.

## Commands

```bash
# Regenerate committed tier S books and testdata/corpus/manifest.json
Scripts/make-corpus.swift

# Verify committed tier S books and manifest hashes (what `Scripts/check.sh corpus` runs)
Scripts/make-corpus.swift --check

# Generate tier L books (excluding the 300 MB PDF) and 0/50/2,000-entry annotation sets
Scripts/make-corpus.swift --tier L

# Full run: also generate the 300 MB image-heavy PDF
Scripts/make-corpus.swift --tier L --include-300mb

# Generate only the annotation sidecar packages
Scripts/make-corpus.swift --annotations
```

Every test suite that reads the corpus loads `testdata/corpus/manifest.json` through `Packages/ReaderTestSupport` (`CorpusManifest.load(repoRoot:)` and `CorpusPaths`), never hard-coded paths.
