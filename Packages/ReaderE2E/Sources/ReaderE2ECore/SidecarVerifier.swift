import Foundation
import ReaderCore

public struct SidecarVerificationResult: Equatable, Sendable {
    public var passed: Bool
    public var resolvedDirectory: String?
    public var failures: [String]
    public var actualSummary: String

    public init(passed: Bool, resolvedDirectory: String?, failures: [String], actualSummary: String) {
        self.passed = passed
        self.resolvedDirectory = resolvedDirectory
        self.failures = failures
        self.actualSummary = actualSummary
    }
}

/// Verifies on-disk sidecar (`.reader`) and vault files using `ReaderCore`'s real parsers (spec §7.5.1).
public enum SidecarVerifier {
    public static func verify(
        assertion: SidecarAssertion,
        session: IsolatedSession,
        storage: StorageMode,
        driverState: AppState?,
        fs: FileSystem = LocalFileSystem()
    ) throws -> SidecarVerificationResult {
        let directory = resolveSidecarDirectory(
            explicitPath: assertion.path,
            session: session,
            storage: storage,
            driverState: driverState,
            fs: fs
        )

        if let expectedExists = assertion.exists {
            let actualExists = directory.map { fs.exists($0) } ?? false
            if expectedExists != actualExists {
                return SidecarVerificationResult(
                    passed: false,
                    resolvedDirectory: directory,
                    failures: ["Expected sidecar exists=\(expectedExists), actual=\(actualExists) (dir=\(directory ?? "<none>"))"],
                    actualSummary: "exists=\(actualExists)"
                )
            }
            if !expectedExists {
                return SidecarVerificationResult(
                    passed: true,
                    resolvedDirectory: directory,
                    failures: [],
                    actualSummary: "exists=false"
                )
            }
        }

        guard let dir = directory, fs.isDirectory(dir) else {
            return SidecarVerificationResult(
                passed: false,
                resolvedDirectory: directory,
                failures: ["Sidecar directory does not exist: \(directory ?? "<unresolved>")"],
                actualSummary: "missing"
            )
        }

        if isVaultBookFolder(dir, fs: fs)
            || (storage == .vault && !fs.exists(Paths.join(dir, "highlights.md")))
            || driverState?.documents.first?.storageMode == "vault" {
            return try verifyVaultFolder(dir, assertion: assertion, fs: fs)
        }
        return try verifySidecarPackage(dir, assertion: assertion, fs: fs)
    }

    /// Produces a human-readable snapshot of all files in a sidecar/vault directory for failure evidence.
    public static func dumpDirectorySummary(
        directory: String?,
        fs: FileSystem = LocalFileSystem()
    ) -> String {
        guard let directory else { return "(no sidecar directory resolved)" }
        guard fs.isDirectory(directory) else { return "(sidecar directory does not exist: \(directory))" }
        var sections: [String] = ["Directory: \(directory)"]
        let files = (try? fs.list(directory)) ?? []
        for file in files {
            let full = Paths.join(directory, file)
            if fs.isDirectory(full) {
                let nested = (try? fs.list(full)) ?? []
                sections.append("[\(file)/] (\(nested.count) item(s)): \(nested.joined(separator: ", "))")
                for child in nested where child.hasSuffix(".md") || child.hasSuffix(".json") {
                    if let text = try? fs.readString(Paths.join(full, child)) {
                        sections.append("--- \(file)/\(child) ---\n\(text)")
                    }
                }
            } else if let text = try? fs.readString(full) {
                sections.append("--- \(file) ---\n\(text)")
            }
        }
        return sections.joined(separator: "\n")
    }

    // MARK: - Resolution

    public static func resolveSidecarDirectory(
        explicitPath: String?,
        session: IsolatedSession,
        storage: StorageMode,
        driverState: AppState?,
        fs: FileSystem = LocalFileSystem()
    ) -> String? {
        if let explicitPath, !explicitPath.isEmpty {
            return explicitPath
        }
        if let reported = driverState?.documents.first?.sidecarFolder, !reported.isEmpty {
            return reported
        }
        guard let bookPath = session.primaryBookPath else { return nil }

        switch storage {
        case .sidecar:
            return Paths.join(Paths.parent(bookPath), Paths.stem(bookPath) + ".reader")

        case .fallback:
            if let hash = session.trackedBookHashes[bookPath] {
                return Paths.join(Paths.join(session.supportDir, "Sidecars"), hash + ".reader")
            }
            let sidecarsRoot = Paths.join(session.supportDir, "Sidecars")
            if let names = try? fs.list(sidecarsRoot),
               let first = names.first(where: { $0.hasSuffix(".reader") }) {
                return Paths.join(sidecarsRoot, first)
            }
            return nil

        case .vault:
            return Paths.parent(bookPath)
        }
    }

    // MARK: - Package & Vault Checks

    private static func verifySidecarPackage(
        _ directory: String,
        assertion: SidecarAssertion,
        fs: FileSystem
    ) throws -> SidecarVerificationResult {
        let pkg = try SidecarPackage.read(from: directory, fs: fs)
        let highlights = pkg.highlights.highlights
        let notes = pkg.notes.notes
        let words = pkg.words.words
        let marks = pkg.marks.marks
        let bookmarks = pkg.state.bookmarks

        var failures: [String] = []
        if let expected = assertion.highlights, highlights.count != expected {
            failures.append("highlights: expected \(expected), actual \(highlights.count)")
        }
        if let expected = assertion.notes, notes.count != expected {
            failures.append("notes: expected \(expected), actual \(notes.count)")
        }
        if let expected = assertion.words, words.count != expected {
            failures.append("words: expected \(expected), actual \(words.count)")
        }
        if let expected = assertion.marks, marks.count != expected {
            failures.append("marks: expected \(expected), actual \(marks.count)")
        }
        if let expected = assertion.bookmarks, bookmarks.count != expected {
            failures.append("bookmarks: expected \(expected), actual \(bookmarks.count)")
        }
        if let color = assertion.highlightColor {
            if !highlights.contains(where: { $0.color == color }) {
                failures.append("highlightColor: expected a highlight with color \(color), found colors \(highlights.map(\.color))")
            }
        }
        if let quote = assertion.quote {
            let inHighlights = highlights.contains { $0.quote.contains(quote) }
            let inNotes = notes.contains { $0.quote.contains(quote) }
            if !inHighlights && !inNotes {
                failures.append("quote: expected '\(quote)' in highlights or notes")
            }
        }
        if let body = assertion.noteBody {
            if !notes.contains(where: { $0.body.contains(body) }) {
                failures.append("noteBody: expected '\(body)' in notes")
            }
        }
        if let word = assertion.word {
            let needle = word.lowercased()
            if !words.contains(where: { $0.word.lowercased() == needle }) {
                failures.append("word: expected '\(word)' in words.md")
            }
        }
        if let title = assertion.bookmarkTitle {
            if !bookmarks.contains(where: { $0.title.contains(title) }) {
                failures.append("bookmarkTitle: expected '\(title)' in state.json bookmarks")
            }
        }

        let summary = "highlights=\(highlights.count) notes=\(notes.count) words=\(words.count) marks=\(marks.count) bookmarks=\(bookmarks.count)"
        return SidecarVerificationResult(
            passed: failures.isEmpty,
            resolvedDirectory: directory,
            failures: failures,
            actualSummary: summary
        )
    }

    private static func isVaultBookFolder(_ directory: String, fs: FileSystem) -> Bool {
        if fs.exists(Paths.join(directory, "highlights.md")) || fs.exists(Paths.join(directory, "notes.md")) {
            return false
        }
        return fs.isDirectory(Paths.join(directory, "notes"))
    }

    private static func verifyVaultFolder(
        _ bookFolder: String,
        assertion: SidecarAssertion,
        fs: FileSystem
    ) throws -> SidecarVerificationResult {
        let notesDir = Paths.join(bookFolder, "notes")
        let files = (try? fs.list(notesDir)) ?? []
        var blocks: [VaultNoteBlock] = []
        for file in files where file.hasSuffix(".md") {
            let text = try fs.readString(Paths.join(notesDir, file))
            blocks.append(contentsOf: VaultNoteFile.blocks(text))
        }

        let highlightBlocks = blocks.filter { $0.color != nil }
        let noteBlocks = blocks.filter { !$0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        var failures: [String] = []
        if let expected = assertion.highlights, highlightBlocks.count != expected {
            failures.append("vault highlights: expected \(expected), actual \(highlightBlocks.count)")
        }
        if let expected = assertion.notes, noteBlocks.count != expected {
            failures.append("vault notes: expected \(expected), actual \(noteBlocks.count)")
        }
        if let color = assertion.highlightColor {
            if !highlightBlocks.contains(where: { $0.color == color }) {
                failures.append("vault highlightColor: expected color \(color)")
            }
        }
        if let quote = assertion.quote {
            if !blocks.contains(where: { $0.quote.contains(quote) }) {
                failures.append("vault quote: expected '\(quote)'")
            }
        }
        if let body = assertion.noteBody {
            if !noteBlocks.contains(where: { $0.body.contains(body) }) {
                failures.append("vault noteBody: expected '\(body)'")
            }
        }

        let summary = "vault blocks=\(blocks.count) highlights=\(highlightBlocks.count) notes=\(noteBlocks.count)"
        return SidecarVerificationResult(
            passed: failures.isEmpty,
            resolvedDirectory: bookFolder,
            failures: failures,
            actualSummary: summary
        )
    }
}
