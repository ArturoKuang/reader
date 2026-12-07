import Foundation
import SQLite3
import ReaderCore

public struct OutboxItem: Sendable {
    public var changeId: String
    public var batchId: String
    public var bookId: String
    public var kind: RecordKind
    public var recordId: String
    public var baseVersion: Int
    public var deleted: Bool
    public var payloadJSON: Data?
    public var clientTime: String

    public init(changeId: String, batchId: String, bookId: String, kind: RecordKind, recordId: String, baseVersion: Int, deleted: Bool, payloadJSON: Data?, clientTime: String) {
        self.changeId = changeId
        self.batchId = batchId
        self.bookId = bookId
        self.kind = kind
        self.recordId = recordId
        self.baseVersion = baseVersion
        self.deleted = deleted
        self.payloadJSON = payloadJSON
        self.clientTime = clientTime
    }
}

public struct LocalRecordState: Sendable {
    public var bookId: String
    public var kind: RecordKind
    public var recordId: String
    public var serverVersion: Int
    public var dirty: Bool
    public var deleted: Bool
    public var payloadJSON: Data?
    public var pendingProjection: Bool
    public var projectedVersion: Int?
    public var projectedDeleted: Bool?
    public var projectedPayloadJSON: Data?

    /// True when this pending-projection row recorded a complete pre-projection baseline
    /// (`projected_version` and `projected_deleted`). Legacy rows migrated from earlier schemas
    /// (or rows from an interrupted migration) leave these `nil` and must be treated as having
    /// an unknown baseline.
    public var hasPinnedProjectionBaseline: Bool {
        pendingProjection && projectedVersion != nil && projectedDeleted != nil
    }

    public init(
        bookId: String,
        kind: RecordKind,
        recordId: String,
        serverVersion: Int,
        dirty: Bool,
        deleted: Bool,
        payloadJSON: Data?,
        pendingProjection: Bool = false,
        projectedVersion: Int? = nil,
        projectedDeleted: Bool? = nil,
        projectedPayloadJSON: Data? = nil
    ) {
        self.bookId = bookId
        self.kind = kind
        self.recordId = recordId
        self.serverVersion = serverVersion
        self.dirty = dirty
        self.deleted = deleted
        self.payloadJSON = payloadJSON
        self.pendingProjection = pendingProjection
        self.projectedVersion = projectedVersion
        self.projectedDeleted = projectedDeleted
        self.projectedPayloadJSON = projectedPayloadJSON
    }
}

/// Durable sync state kept in Application Support, never in the vault.
public final class SyncStore: @unchecked Sendable {
    public let directory: URL
    private let lock = NSRecursiveLock()
    private var db: OpaquePointer?
    private var transactionDepth = 0

    public init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("sync.sqlite").path
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(path, &db, flags, nil) != SQLITE_OK {
            if db != nil {
                sqlite3_close(db)
                db = nil
            }
            throw SyncAPIError(status: 0, code: "store", message: "could not open sync.sqlite")
        }
        try exec("PRAGMA busy_timeout = 5000;")
        try exec("PRAGMA journal_mode=WAL;")
        try exec("PRAGMA synchronous=FULL;")
        try createSchema()
        try migrateSchema()
    }

    deinit {
        lock.lock()
        if db != nil {
            sqlite3_close(db)
            db = nil
        }
        lock.unlock()
    }

    private func createSchema() throws {
        try exec("""
        CREATE TABLE IF NOT EXISTS meta (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        """)
        try exec("""
        CREATE TABLE IF NOT EXISTS records (
            book_id TEXT NOT NULL,
            kind TEXT NOT NULL,
            id TEXT NOT NULL,
            server_version INTEGER NOT NULL DEFAULT 0,
            dirty INTEGER NOT NULL DEFAULT 0,
            deleted INTEGER NOT NULL DEFAULT 0,
            payload TEXT,
            seq INTEGER,
            device_id TEXT,
            pending_projection INTEGER NOT NULL DEFAULT 0,
            projected_version INTEGER,
            projected_deleted INTEGER,
            projected_payload TEXT,
            PRIMARY KEY (book_id, kind, id)
        );
        """)
        try exec("""
        CREATE TABLE IF NOT EXISTS outbox (
            change_id TEXT PRIMARY KEY,
            batch_id TEXT NOT NULL,
            book_id TEXT NOT NULL,
            kind TEXT NOT NULL,
            id TEXT NOT NULL,
            base_version INTEGER NOT NULL,
            deleted INTEGER NOT NULL,
            payload TEXT,
            client_time TEXT NOT NULL
        );
        """)
        try exec("""
        CREATE TABLE IF NOT EXISTS books (
            sha256 TEXT PRIMARY KEY,
            book_id TEXT,
            format TEXT,
            title TEXT,
            filename TEXT,
            doc_id TEXT,
            size INTEGER,
            waiting_for_space INTEGER NOT NULL DEFAULT 0,
            file_path TEXT
        );
        """)
        try exec("""
        CREATE TABLE IF NOT EXISTS conflicts (
            conflict_id TEXT PRIMARY KEY,
            book_id TEXT NOT NULL,
            kind TEXT NOT NULL,
            record_id TEXT NOT NULL,
            base_version INTEGER NOT NULL,
            json TEXT NOT NULL
        );
        """)
        try exec("CREATE INDEX IF NOT EXISTS idx_outbox_key ON outbox(book_id, kind, id);")
        try exec("CREATE INDEX IF NOT EXISTS idx_books_book_id ON books(book_id);")
        try exec("CREATE INDEX IF NOT EXISTS idx_books_waiting ON books(waiting_for_space);")
        try exec("CREATE INDEX IF NOT EXISTS idx_conflicts_record ON conflicts(book_id, kind, record_id);")
    }

    private func migrateSchema() throws {
        try inTransaction {
            let recordColumns = tableColumns("records")
            if !recordColumns.contains("seq") {
                try exec("ALTER TABLE records ADD COLUMN seq INTEGER;")
            }
            if !recordColumns.contains("device_id") {
                try exec("ALTER TABLE records ADD COLUMN device_id TEXT;")
            }
            if !recordColumns.contains("pending_projection") {
                try exec("ALTER TABLE records ADD COLUMN pending_projection INTEGER NOT NULL DEFAULT 0;")
            }
            if !recordColumns.contains("projected_version") {
                try exec("ALTER TABLE records ADD COLUMN projected_version INTEGER;")
            }
            if !recordColumns.contains("projected_deleted") {
                try exec("ALTER TABLE records ADD COLUMN projected_deleted INTEGER;")
            }
            if !recordColumns.contains("projected_payload") {
                try exec("ALTER TABLE records ADD COLUMN projected_payload TEXT;")
            }
            let bookColumns = tableColumns("books")
            if !bookColumns.contains("file_path") {
                try exec("ALTER TABLE books ADD COLUMN file_path TEXT;")
            }
            try exec("CREATE INDEX IF NOT EXISTS idx_records_pending ON records(book_id, pending_projection) WHERE pending_projection = 1;")
        }
    }

    private func tableColumns(_ table: String) -> Set<String> {
        withLock {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &statement, nil) == SQLITE_OK else { return [] }
            var names = Set<String>()
            while sqlite3_step(statement) == SQLITE_ROW {
                if let ptr = sqlite3_column_text(statement, 1) {
                    names.insert(String(cString: ptr))
                }
            }
            return names
        }
    }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    /// Runs `body` inside a SQLite transaction (re-entrant safe). Grouping multi-row
    /// writes avoids hundreds of redundant WAL fsyncs per sync cycle.
    @discardableResult
    public func inTransaction<T>(_ body: () throws -> T) throws -> T {
        try withLock {
            let isOuter = transactionDepth == 0
            if isOuter {
                try exec("BEGIN IMMEDIATE;")
            }
            transactionDepth += 1
            do {
                let result = try body()
                transactionDepth -= 1
                if isOuter {
                    try exec("COMMIT;")
                }
                return result
            } catch {
                transactionDepth -= 1
                if isOuter {
                    try? exec("ROLLBACK;")
                }
                throw error
            }
        }
    }

    public func meta(_ key: String) -> String? {
        withLock {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, "SELECT value FROM meta WHERE key = ?1;", -1, &statement, nil) == SQLITE_OK else { return nil }
            sqlite3_bind_text(statement, 1, key, -1, SQLITE_TRANSIENT)
            guard sqlite3_step(statement) == SQLITE_ROW, let pointer = sqlite3_column_text(statement, 0) else { return nil }
            return String(cString: pointer)
        }
    }

    public func setMeta(_ key: String, _ value: String?) {
        withLock {
            if let value {
                try? exec("INSERT INTO meta(key, value) VALUES (?1, ?2) ON CONFLICT(key) DO UPDATE SET value = excluded.value;", binds: [valueParam(key), valueParam(value)])
            } else {
                try? exec("DELETE FROM meta WHERE key = ?1;", binds: [valueParam(key)])
            }
        }
    }

    public var cursor: Int {
        get { withLock { Int(meta("cursor") ?? "0") ?? 0 } }
        set { withLock { setMeta("cursor", String(newValue)) } }
    }

    public var serverId: String? {
        get { withLock { meta("serverId") } }
        set { withLock { setMeta("serverId", newValue) } }
    }

    public var deviceId: String {
        withLock {
            if let existing = meta("deviceId"), !existing.isEmpty { return existing }
            let created = UUID().uuidString.lowercased()
            setMeta("deviceId", created)
            return created
        }
    }

    public var deviceName: String? {
        get { withLock { meta("deviceName") } }
        set { withLock { setMeta("deviceName", newValue) } }
    }

    public var storageFull: Bool {
        get { withLock { meta("storageFull") == "1" } }
        set { withLock { setMeta("storageFull", newValue ? "1" : "0") } }
    }

    public func record(bookId: String, kind: RecordKind, recordId: String) -> LocalRecordState? {
        withLock {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            let sql = "SELECT server_version, dirty, deleted, payload, pending_projection, projected_version, projected_deleted, projected_payload FROM records WHERE book_id = ?1 AND kind = ?2 AND id = ?3;"
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
            sqlite3_bind_text(statement, 1, bookId, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(statement, 2, kind.rawValue, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(statement, 3, recordId, -1, SQLITE_TRANSIENT)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            let payload: Data? = sqlite3_column_text(statement, 3).map { Data(String(cString: $0).utf8) }
            let projectedVersion: Int? = sqlite3_column_type(statement, 5) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, 5))
            let projectedDeleted: Bool? = sqlite3_column_type(statement, 6) == SQLITE_NULL ? nil : (sqlite3_column_int(statement, 6) != 0)
            let projectedPayload: Data? = sqlite3_column_text(statement, 7).map { Data(String(cString: $0).utf8) }
            return LocalRecordState(
                bookId: bookId,
                kind: kind,
                recordId: recordId,
                serverVersion: Int(sqlite3_column_int64(statement, 0)),
                dirty: sqlite3_column_int(statement, 1) != 0,
                deleted: sqlite3_column_int(statement, 2) != 0,
                payloadJSON: payload,
                pendingProjection: sqlite3_column_int(statement, 4) != 0,
                projectedVersion: projectedVersion,
                projectedDeleted: projectedDeleted,
                projectedPayloadJSON: projectedPayload
            )
        }
    }

    public func records(bookId: String) -> [LocalRecordState] {
        withLock {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            let sql = "SELECT kind, id, server_version, dirty, deleted, payload, pending_projection, projected_version, projected_deleted, projected_payload FROM records WHERE book_id = ?1;"
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
            sqlite3_bind_text(statement, 1, bookId, -1, SQLITE_TRANSIENT)
            var result: [LocalRecordState] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let kindPtr = sqlite3_column_text(statement, 0),
                      let kind = RecordKind(rawValue: String(cString: kindPtr)),
                      let idPtr = sqlite3_column_text(statement, 1) else { continue }
                let payload: Data? = sqlite3_column_text(statement, 5).map { Data(String(cString: $0).utf8) }
                let projectedVersion: Int? = sqlite3_column_type(statement, 7) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, 7))
                let projectedDeleted: Bool? = sqlite3_column_type(statement, 8) == SQLITE_NULL ? nil : (sqlite3_column_int(statement, 8) != 0)
                let projectedPayload: Data? = sqlite3_column_text(statement, 9).map { Data(String(cString: $0).utf8) }
                result.append(LocalRecordState(
                    bookId: bookId,
                    kind: kind,
                    recordId: String(cString: idPtr),
                    serverVersion: Int(sqlite3_column_int64(statement, 2)),
                    dirty: sqlite3_column_int(statement, 3) != 0,
                    deleted: sqlite3_column_int(statement, 4) != 0,
                    payloadJSON: payload,
                    pendingProjection: sqlite3_column_int(statement, 6) != 0,
                    projectedVersion: projectedVersion,
                    projectedDeleted: projectedDeleted,
                    projectedPayloadJSON: projectedPayload
                ))
            }
            return result
        }
    }

    public func upsertRecord(_ state: LocalRecordState) {
        withLock {
            let payload = state.payloadJSON.flatMap { String(data: $0, encoding: .utf8) }
            let projectedPayload = state.projectedPayloadJSON.flatMap { String(data: $0, encoding: .utf8) }
            try? exec(
                """
                INSERT INTO records(book_id, kind, id, server_version, dirty, deleted, payload, pending_projection, projected_version, projected_deleted, projected_payload)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
                ON CONFLICT(book_id, kind, id) DO UPDATE SET
                    server_version = excluded.server_version,
                    dirty = excluded.dirty,
                    deleted = excluded.deleted,
                    payload = excluded.payload,
                    pending_projection = excluded.pending_projection,
                    projected_version = excluded.projected_version,
                    projected_deleted = excluded.projected_deleted,
                    projected_payload = excluded.projected_payload;
                """,
                binds: [
                    valueParam(state.bookId),
                    valueParam(state.kind.rawValue),
                    valueParam(state.recordId),
                    .int(state.serverVersion),
                    .int(state.dirty ? 1 : 0),
                    .int(state.deleted ? 1 : 0),
                    payload.map { .text($0) } ?? .null,
                    .int(state.pendingProjection ? 1 : 0),
                    state.projectedVersion.map { .int($0) } ?? .null,
                    state.projectedDeleted.map { .int($0 ? 1 : 0) } ?? .null,
                    projectedPayload.map { .text($0) } ?? .null,
                ]
            )
        }
    }

    public func recordPulled(_ envelope: RecordEnvelope, payloadJSON: Data?, pendingProjection: Bool) {
        withLock {
            let payload = payloadJSON.flatMap { String(data: $0, encoding: .utf8) }
            let existing = record(bookId: envelope.bookId, kind: envelope.kind, recordId: envelope.recordId)
            let projectedVersion: Int?
            let projectedDeleted: Bool?
            let projectedPayload: String?
            if pendingProjection {
                if let existing, existing.pendingProjection {
                    // Already deferred/pending: keep the pre-projection baseline pinned across
                    // any number of remote updates (including keeping an unknown legacy `nil`
                    // baseline rather than fabricating one from an unprojected remote row).
                    projectedVersion = existing.projectedVersion
                    projectedDeleted = existing.projectedDeleted
                    projectedPayload = existing.projectedPayloadJSON.flatMap { String(data: $0, encoding: .utf8) }
                } else if let existing {
                    projectedVersion = existing.serverVersion
                    projectedDeleted = existing.deleted
                    projectedPayload = existing.payloadJSON.flatMap { String(data: $0, encoding: .utf8) }
                } else {
                    projectedVersion = 0
                    projectedDeleted = true
                    projectedPayload = nil
                }
            } else {
                projectedVersion = nil
                projectedDeleted = nil
                projectedPayload = nil
            }
            try? exec(
                """
                INSERT INTO records(book_id, kind, id, server_version, dirty, deleted, payload, seq, device_id, pending_projection, projected_version, projected_deleted, projected_payload)
                VALUES (?1, ?2, ?3, ?4, 0, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)
                ON CONFLICT(book_id, kind, id) DO UPDATE SET
                    server_version = excluded.server_version,
                    dirty = 0,
                    deleted = excluded.deleted,
                    payload = excluded.payload,
                    seq = excluded.seq,
                    device_id = excluded.device_id,
                    pending_projection = excluded.pending_projection,
                    projected_version = excluded.projected_version,
                    projected_deleted = excluded.projected_deleted,
                    projected_payload = excluded.projected_payload;
                """,
                binds: [
                    valueParam(envelope.bookId),
                    valueParam(envelope.kind.rawValue),
                    valueParam(envelope.recordId),
                    .int(envelope.version),
                    .int(envelope.deleted ? 1 : 0),
                    payload.map { .text($0) } ?? .null,
                    envelope.seq.map { .int($0) } ?? .null,
                    envelope.deviceId.map { .text($0) } ?? .null,
                    .int(pendingProjection ? 1 : 0),
                    projectedVersion.map { .int($0) } ?? .null,
                    projectedDeleted.map { .int($0 ? 1 : 0) } ?? .null,
                    projectedPayload.map { .text($0) } ?? .null,
                ]
            )
        }
    }

    public func pendingProjectionEnvelopes(forBookIds bookIds: Set<String>) -> [RecordEnvelope] {
        guard !bookIds.isEmpty else { return [] }
        return withLock {
            let placeholders = (1...bookIds.count).map { "?\($0)" }.joined(separator: ", ")
            let sql = """
            SELECT book_id, kind, id, server_version, deleted, payload, seq, device_id
            FROM records
            WHERE pending_projection = 1 AND dirty = 0 AND book_id IN (\(placeholders));
            """
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
            for (index, bookId) in bookIds.enumerated() {
                sqlite3_bind_text(statement, Int32(index + 1), bookId, -1, SQLITE_TRANSIENT)
            }
            return readEnvelopes(from: statement)
        }
    }

    public func clearPendingProjection(forBookIds bookIds: Set<String>) {
        guard !bookIds.isEmpty else { return }
        withLock {
            let placeholders = (1...bookIds.count).map { "?\($0)" }.joined(separator: ", ")
            let sql = "UPDATE records SET pending_projection = 0, projected_version = NULL, projected_deleted = NULL, projected_payload = NULL WHERE pending_projection = 1 AND book_id IN (\(placeholders));"
            try? exec(sql, binds: bookIds.map(valueParam))
        }
    }

    public func clearPendingProjection(keys: [(bookId: String, kind: RecordKind, recordId: String)]) {
        guard !keys.isEmpty else { return }
        withLock {
            let sql = "UPDATE records SET pending_projection = 0, projected_version = NULL, projected_deleted = NULL, projected_payload = NULL WHERE book_id = ?1 AND kind = ?2 AND id = ?3;"
            for key in keys {
                try? exec(sql, binds: [valueParam(key.bookId), valueParam(key.kind.rawValue), valueParam(key.recordId)])
            }
        }
    }

    public func setPendingProjection(bookId: String, kind: RecordKind, recordId: String, pending: Bool) {
        withLock {
            let sql = "UPDATE records SET pending_projection = ?1 WHERE book_id = ?2 AND kind = ?3 AND id = ?4;"
            try? exec(sql, binds: [.int(pending ? 1 : 0), valueParam(bookId), valueParam(kind.rawValue), valueParam(recordId)])
        }
    }

    public func positions(forBookIds bookIds: Set<String>) -> [RecordEnvelope] {
        guard !bookIds.isEmpty else { return [] }
        return withLock {
            let placeholders = (1...bookIds.count).map { "?\($0)" }.joined(separator: ", ")
            let sql = """
            SELECT book_id, kind, id, server_version, deleted, payload, seq, device_id
            FROM records
            WHERE kind = 'position' AND deleted = 0 AND book_id IN (\(placeholders));
            """
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
            for (index, bookId) in bookIds.enumerated() {
                sqlite3_bind_text(statement, Int32(index + 1), bookId, -1, SQLITE_TRANSIENT)
            }
            return readEnvelopes(from: statement)
        }
    }

    private func readEnvelopes(from statement: OpaquePointer?) -> [RecordEnvelope] {
        var result: [RecordEnvelope] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let bookPtr = sqlite3_column_text(statement, 0),
                  let kindPtr = sqlite3_column_text(statement, 1),
                  let kind = RecordKind(rawValue: String(cString: kindPtr)),
                  let idPtr = sqlite3_column_text(statement, 2) else { continue }
            let payload: JSONObject?
            if let ptr = sqlite3_column_text(statement, 5),
               let data = String(cString: ptr).data(using: .utf8) {
                payload = try? JSONSupport.jsonObject(from: data)
            } else {
                payload = nil
            }
            let seq: Int? = sqlite3_column_type(statement, 6) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, 6))
            let deviceId: String? = sqlite3_column_text(statement, 7).map { String(cString: $0) }
            result.append(RecordEnvelope(
                bookId: String(cString: bookPtr),
                kind: kind,
                recordId: String(cString: idPtr),
                version: Int(sqlite3_column_int64(statement, 3)),
                baseVersion: max(0, Int(sqlite3_column_int64(statement, 3)) - 1),
                deleted: sqlite3_column_int(statement, 4) != 0,
                deviceId: deviceId,
                changeId: nil,
                clientTime: nil,
                seq: seq,
                payload: payload,
                conflict: nil
            ))
        }
        return result
    }

    public func markClean(bookId: String, kind: RecordKind, recordId: String, version: Int) {
        withLock {
            if var state = record(bookId: bookId, kind: kind, recordId: recordId) {
                state.serverVersion = version
                state.dirty = false
                upsertRecord(state)
            } else {
                upsertRecord(LocalRecordState(bookId: bookId, kind: kind, recordId: recordId, serverVersion: version, dirty: false, deleted: false, payloadJSON: nil))
            }
        }
    }

    public func markCleanIfMatches(bookId: String, kind: RecordKind, recordId: String, expectedPayloadJSON: Data?, expectedDeleted: Bool, version: Int) {
        withLock {
            guard var state = record(bookId: bookId, kind: kind, recordId: recordId) else {
                upsertRecord(LocalRecordState(bookId: bookId, kind: kind, recordId: recordId, serverVersion: version, dirty: false, deleted: expectedDeleted, payloadJSON: expectedPayloadJSON))
                return
            }
            state.serverVersion = version
            if state.deleted == expectedDeleted && (expectedDeleted || state.payloadJSON == expectedPayloadJSON) {
                state.dirty = false
            }
            upsertRecord(state)
        }
    }

    public func clearDirty(bookId: String, kind: RecordKind, recordId: String) {
        withLock {
            try? exec(
                "UPDATE records SET dirty = 0 WHERE book_id = ?1 AND kind = ?2 AND id = ?3;",
                binds: [valueParam(bookId), valueParam(kind.rawValue), valueParam(recordId)]
            )
        }
    }

    public func enqueue(_ item: OutboxItem) {
        withLock {
            let payload = item.payloadJSON.flatMap { String(data: $0, encoding: .utf8) }
            try? exec(
                """
                INSERT OR REPLACE INTO outbox(change_id, batch_id, book_id, kind, id, base_version, deleted, payload, client_time)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9);
                """,
                binds: [
                    valueParam(item.changeId),
                    valueParam(item.batchId),
                    valueParam(item.bookId),
                    valueParam(item.kind.rawValue),
                    valueParam(item.recordId),
                    .int(item.baseVersion),
                    .int(item.deleted ? 1 : 0),
                    payload.map { .text($0) } ?? .null,
                    valueParam(item.clientTime),
                ]
            )
        }
    }

    public func outbox() -> [OutboxItem] {
        withLock {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, "SELECT change_id, batch_id, book_id, kind, id, base_version, deleted, payload, client_time FROM outbox ORDER BY rowid ASC;", -1, &statement, nil) == SQLITE_OK else { return [] }
            var items: [OutboxItem] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                func text(_ index: Int32) -> String {
                    guard let pointer = sqlite3_column_text(statement, index) else { return "" }
                    return String(cString: pointer)
                }
                let payload: Data?
                if let pointer = sqlite3_column_text(statement, 7) {
                    payload = String(cString: pointer).data(using: .utf8)
                } else {
                    payload = nil
                }
                guard let kind = RecordKind(rawValue: text(3)) else { continue }
                items.append(OutboxItem(
                    changeId: text(0),
                    batchId: text(1),
                    bookId: text(2),
                    kind: kind,
                    recordId: text(4),
                    baseVersion: Int(sqlite3_column_int64(statement, 5)),
                    deleted: sqlite3_column_int(statement, 6) != 0,
                    payloadJSON: payload,
                    clientTime: text(8)
                ))
            }
            return items
        }
    }

    public func outboxCount() -> Int {
        withLock {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM outbox;", -1, &statement, nil) == SQLITE_OK else { return 0 }
            guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
            return Int(sqlite3_column_int64(statement, 0))
        }
    }

    public func updateOutboxBatchId(_ batchId: String, forChangeIds changeIds: [String]) {
        guard !changeIds.isEmpty else { return }
        _ = try? inTransaction {
            for id in changeIds {
                try exec("UPDATE outbox SET batch_id = ?1 WHERE change_id = ?2;", binds: [valueParam(batchId), valueParam(id)])
            }
        }
    }

    public func removeOutbox(changeIds: [String]) {
        guard !changeIds.isEmpty else { return }
        _ = try? inTransaction {
            for id in changeIds {
                try exec("DELETE FROM outbox WHERE change_id = ?1;", binds: [valueParam(id)])
            }
        }
    }

    public func mergeOutbox(for key: (bookId: String, kind: RecordKind, recordId: String), into item: OutboxItem) {
        _ = try? inTransaction {
            try exec("DELETE FROM outbox WHERE book_id = ?1 AND kind = ?2 AND id = ?3;", binds: [valueParam(key.bookId), valueParam(key.kind.rawValue), valueParam(key.recordId)])
            enqueue(item)
        }
    }

    public func rememberBook(
        sha256: String,
        bookId: String?,
        format: String,
        title: String,
        filename: String,
        docId: String?,
        size: Int,
        waitingForSpace: Bool,
        filePath: String? = nil
    ) {
        withLock {
            try? exec(
                """
                INSERT INTO books(sha256, book_id, format, title, filename, doc_id, size, waiting_for_space, file_path)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)
                ON CONFLICT(sha256) DO UPDATE SET
                    book_id = COALESCE(excluded.book_id, books.book_id),
                    format = excluded.format,
                    title = excluded.title,
                    filename = excluded.filename,
                    doc_id = excluded.doc_id,
                    size = excluded.size,
                    waiting_for_space = excluded.waiting_for_space,
                    file_path = COALESCE(excluded.file_path, books.file_path);
                """,
                binds: [
                    valueParam(sha256),
                    bookId.map { .text($0) } ?? .null,
                    valueParam(format),
                    valueParam(title),
                    valueParam(filename),
                    docId.map { .text($0) } ?? .null,
                    .int(size),
                    .int(waitingForSpace ? 1 : 0),
                    filePath.map { .text($0) } ?? .null,
                ]
            )
        }
    }

    public func bookId(forSha256 sha256: String) -> String? {
        withLock {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, "SELECT book_id FROM books WHERE sha256 = ?1;", -1, &statement, nil) == SQLITE_OK else { return nil }
            sqlite3_bind_text(statement, 1, sha256, -1, SQLITE_TRANSIENT)
            guard sqlite3_step(statement) == SQLITE_ROW, let pointer = sqlite3_column_text(statement, 0) else { return nil }
            let value = String(cString: pointer)
            return value.isEmpty ? nil : value
        }
    }

    public func isWaitingForSpace(sha256: String) -> Bool {
        withLock {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, "SELECT waiting_for_space FROM books WHERE sha256 = ?1;", -1, &statement, nil) == SQLITE_OK else { return false }
            sqlite3_bind_text(statement, 1, sha256, -1, SQLITE_TRANSIENT)
            guard sqlite3_step(statement) == SQLITE_ROW else { return false }
            return sqlite3_column_int(statement, 0) != 0
        }
    }

    public func waitingBookCount() -> Int {
        withLock {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM books WHERE waiting_for_space = 1;", -1, &statement, nil) == SQLITE_OK else { return 0 }
            guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
            return Int(sqlite3_column_int64(statement, 0))
        }
    }

    public func waitingBooks() -> [(sha256: String, title: String, filename: String, size: Int)] {
        waitingBooksWithPaths().map { ($0.sha256, $0.title, $0.filename, $0.size) }
    }

    public func waitingBooksWithPaths() -> [(sha256: String, title: String, filename: String, size: Int, filePath: String?)] {
        withLock {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, "SELECT sha256, title, filename, size, file_path FROM books WHERE waiting_for_space = 1;", -1, &statement, nil) == SQLITE_OK else { return [] }
            var rows: [(String, String, String, Int, String?)] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                func text(_ i: Int32) -> String {
                    guard let pointer = sqlite3_column_text(statement, i) else { return "" }
                    return String(cString: pointer)
                }
                let pathVal = text(4)
                rows.append((text(0), text(1), text(2), Int(sqlite3_column_int64(statement, 3)), pathVal.isEmpty ? nil : pathVal))
            }
            return rows
        }
    }

    public func clearWaiting(sha256: String) {
        _ = try? inTransaction {
            try exec("UPDATE books SET waiting_for_space = 0 WHERE sha256 = ?1;", binds: [valueParam(sha256)])
            if waitingBookCount() == 0 { storageFull = false }
        }
    }

    public func saveConflict(_ conflict: OpenConflict, json: Data) {
        withLock {
            let text = String(data: json, encoding: .utf8) ?? "{}"
            try? exec(
                """
                INSERT INTO conflicts(conflict_id, book_id, kind, record_id, base_version, json)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                ON CONFLICT(conflict_id) DO UPDATE SET json = excluded.json, base_version = excluded.base_version;
                """,
                binds: [valueParam(conflict.conflictId), valueParam(conflict.bookId), valueParam(conflict.kind.rawValue), valueParam(conflict.recordId), .int(conflict.baseVersion), valueParam(text)]
            )
        }
    }

    public func replaceConflicts(_ items: [(conflict: OpenConflict, json: Data)]) {
        _ = try? inTransaction {
            try exec("DELETE FROM conflicts;")
            for entry in items {
                saveConflict(entry.conflict, json: entry.json)
            }
        }
    }

    public func removeConflict(_ conflictId: String) {
        withLock {
            try? exec("DELETE FROM conflicts WHERE conflict_id = ?1;", binds: [valueParam(conflictId)])
        }
    }

    public func conflicts() -> [OpenConflict] {
        withLock {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, "SELECT json FROM conflicts;", -1, &statement, nil) == SQLITE_OK else { return [] }
            var items: [OpenConflict] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let pointer = sqlite3_column_text(statement, 0),
                      let data = String(cString: pointer).data(using: .utf8),
                      let object = try? JSONSupport.jsonObject(from: data),
                      let conflict = OpenConflict.parse(object) else { continue }
                items.append(conflict)
            }
            return items
        }
    }

    /// Re-bases local state when the server rotates its `serverId` (e.g. restored/fresh server).
    /// Preserves live local records by resetting them to `baseVersion = 0` and re-queueing them
    /// into the outbox instead of silently deleting unpushed user edits.
    public func resetForNewServer() {
        _ = try? inTransaction {
            let ownDeviceId = deviceId
            var liveRecords: [LocalRecordState] = []
            var statement: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT book_id, kind, id, payload FROM records WHERE deleted = 0 AND kind != 'book';", -1, &statement, nil) == SQLITE_OK {
                while sqlite3_step(statement) == SQLITE_ROW {
                    guard let bookPtr = sqlite3_column_text(statement, 0),
                          let kindPtr = sqlite3_column_text(statement, 1),
                          let kind = RecordKind(rawValue: String(cString: kindPtr)),
                          let idPtr = sqlite3_column_text(statement, 2) else { continue }
                    let bookId = String(cString: bookPtr)
                    let recordId = String(cString: idPtr)
                    if kind == .position, recordId != RecordAdapter.positionId(bookId: bookId, deviceId: ownDeviceId) {
                        continue
                    }
                    let payload: Data? = sqlite3_column_text(statement, 3).flatMap { String(cString: $0).data(using: .utf8) }
                    liveRecords.append(LocalRecordState(
                        bookId: bookId,
                        kind: kind,
                        recordId: recordId,
                        serverVersion: 0,
                        dirty: true,
                        deleted: false,
                        payloadJSON: payload
                    ))
                }
            }
            sqlite3_finalize(statement)

            try exec("DELETE FROM outbox;")
            try exec("DELETE FROM conflicts;")
            try exec("DELETE FROM books;")
            try exec("DELETE FROM records WHERE deleted = 1 OR kind = 'book';")
            try exec(
                "DELETE FROM records WHERE kind = 'position' AND id != ('p_' || book_id || '_' || ?1);",
                binds: [valueParam(ownDeviceId)]
            )
            try exec("UPDATE records SET server_version = 0, dirty = 1, seq = NULL, pending_projection = 0, projected_version = NULL, projected_deleted = NULL, projected_payload = NULL;")

            let batchId = newBatchId()
            let now = isoNow()
            for state in liveRecords {
                enqueue(OutboxItem(
                    changeId: newChangeId(),
                    batchId: batchId,
                    bookId: state.bookId,
                    kind: state.kind,
                    recordId: state.recordId,
                    baseVersion: 0,
                    deleted: false,
                    payloadJSON: state.payloadJSON,
                    clientTime: now
                ))
            }
            cursor = 0
            storageFull = false
        }
    }

    // MARK: - SQLite helpers

    private enum Bind {
        case text(String)
        case int(Int)
        case null
    }

    private func valueParam(_ text: String) -> Bind { .text(text) }

    private func exec(_ sql: String, binds: [Bind] = []) throws {
        try withLock {
            if binds.isEmpty {
                var error: UnsafeMutablePointer<CChar>?
                if sqlite3_exec(db, sql, nil, nil, &error) != SQLITE_OK {
                    let message = error.map { String(cString: $0) } ?? "sqlite error"
                    sqlite3_free(error)
                    throw SyncAPIError(status: 0, code: "store", message: message)
                }
                return
            }
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
                let message = db.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "prepare failed"
                throw SyncAPIError(status: 0, code: "store", message: message)
            }
            for (index, bind) in binds.enumerated() {
                let i = Int32(index + 1)
                switch bind {
                case .text(let text): sqlite3_bind_text(statement, i, text, -1, SQLITE_TRANSIENT)
                case .int(let value): sqlite3_bind_int64(statement, i, sqlite3_int64(value))
                case .null: sqlite3_bind_null(statement, i)
                }
            }
            if sqlite3_step(statement) != SQLITE_DONE {
                let message = db.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "exec failed"
                throw SyncAPIError(status: 0, code: "store", message: message)
            }
        }
    }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
