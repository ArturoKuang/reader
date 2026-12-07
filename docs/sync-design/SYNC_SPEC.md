# Reader Sync Contract (TailDrive rev 3.2)

The previous rev 3.1 `SYNC_SPEC.md` and `spec/openapi.yaml` drifted from the live
TailDrive rev 3.2 protocol and have been retired to prevent stale-spec confusion.

## Canonical Sources of Truth

- **Mac HTTP client & wire protocol (rev 3.2):**
  [TailDriveAPI.swift](../../Packages/ReaderSync/Sources/ReaderSync/TailDriveAPI.swift) and
  [WireTypes.swift](../../Packages/ReaderSync/Sources/ReaderSync/WireTypes.swift)
- **Phone sync contract & network notes:**
  [NETWORK.md](../../apps/mobile/src/sync/NETWORK.md) and
  [wire.ts](../../apps/mobile/src/sync/wire.ts)
- **Generated JSON Schemas (Draft 2020-12):**
  [make_schemas.py](tools/make_schemas.py) (validated by [validate.py](tools/validate.py)
  and enforced at runtime by `Scripts/synce2e.sh` with `FAKE_VALIDATE=1`)
- **Markdown / Vault mapping contract:**
  [markdown-mapping.md](spec/markdown-mapping.md)
- **Cross-platform fixtures:**
  `spec/fixtures/sidecar/`, `spec/fixtures/word-id/normalize.json`, `spec/fixtures/book-identity/docids.json`
