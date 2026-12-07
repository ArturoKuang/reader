import Foundation
import ReaderModels
import ReaderFormats

/// Reserved voice identifier representing sibling audiobook playback in Read Aloud menus.
public enum AudiobookVoiceSelection {
    public static let identifier = "reader.audiobook"

    public static func isAudiobook(_ identifier: String?) -> Bool {
        identifier == self.identifier
    }
}

/// Discovered sibling audiobook asset next to an open book.
public struct AudiobookMedia: Equatable, Hashable, Sendable {
    public let audioPath: String
    /// Pre-computed alignment sidecar (`<audioBase>.sync.json`), if present on disk.
    public let syncMapPath: String?
    public let displayTitle: String
    public let narrator: String?

    public var hasPrecomputedSync: Bool { syncMapPath != nil }

    public var menuLabel: String {
        let raw = (narrator?.isEmpty == false ? narrator! : displayTitle)
        let clipped = raw.count > 44 ? String(raw.prefix(43)) + "…" : raw
        return "Audiobook — \(clipped)"
    }

    public init(
        audioPath: String,
        syncMapPath: String?,
        displayTitle: String,
        narrator: String? = nil
    ) {
        self.audioPath = audioPath
        self.syncMapPath = syncMapPath
        self.displayTitle = displayTitle
        self.narrator = narrator
    }
}

/// Locates sibling audiobooks (`audio/<slug>.m4b`, etc.) and `.sync.json` maps next to a book.
public enum AudiobookDiscovery {
    public static let supportedExtensions: [String] = [
        "m4b", "m4a", "mp3", "opus", "ogg", "aac", "flac"
    ]

    /// Looks for a sibling audiobook next to `bookPath`:
    /// 1. `<bookDir>/audio/*.{m4b,m4a,mp3,...}` (preferring `.m4b` matching folder or book stem)
    /// 2. `<bookDir>/<bookStem>.{m4b,m4a,mp3,...}`
    public static func discover(forBookPath bookPath: String, fs: FileSystem = LocalFileSystem()) -> AudiobookMedia? {
        let bookURL = URL(fileURLWithPath: bookPath)
        let bookDir = bookURL.deletingLastPathComponent().path
        let bookStem = bookURL.deletingPathExtension().lastPathComponent.lowercased()
        let folderSlug = URL(fileURLWithPath: bookDir).lastPathComponent.lowercased()

        var candidates: [String] = []
        let audioDir = Paths.join(bookDir, "audio")
        if fs.isDirectory(audioDir), let entries = try? fs.list(audioDir) {
            for name in entries where !name.hasPrefix(".") {
                let path = Paths.join(audioDir, name)
                guard !fs.isDirectory(path) else { continue }
                let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
                if supportedExtensions.contains(ext) {
                    candidates.append(path)
                }
            }
        }

        if candidates.isEmpty, fs.isDirectory(bookDir), let entries = try? fs.list(bookDir) {
            for name in entries where !name.hasPrefix(".") {
                let path = Paths.join(bookDir, name)
                guard !fs.isDirectory(path) else { continue }
                let url = URL(fileURLWithPath: name)
                let ext = url.pathExtension.lowercased()
                let stem = url.deletingPathExtension().lastPathComponent.lowercased()
                if supportedExtensions.contains(ext), stem == bookStem || stem == folderSlug {
                    candidates.append(path)
                }
            }
        }

        guard let chosen = selectBestCandidate(candidates, folderSlug: folderSlug, bookStem: bookStem) else {
            return nil
        }

        let syncPath = discoverSyncMapPath(forAudioPath: chosen, fs: fs)
        let noteMeta = parseAudiobookNoteMetadata(bookDir: bookDir, fs: fs)
        let fallbackTitle = URL(fileURLWithPath: chosen).deletingPathExtension().lastPathComponent

        return AudiobookMedia(
            audioPath: chosen,
            syncMapPath: syncPath,
            displayTitle: noteMeta.title ?? fallbackTitle,
            narrator: noteMeta.narrator
        )
    }

    public static func discoverSyncMapPath(forAudioPath audioPath: String, fs: FileSystem = LocalFileSystem()) -> String? {
        let url = URL(fileURLWithPath: audioPath)
        let base = url.deletingPathExtension().path
        let primary = base + ".sync.json"
        if fs.exists(primary), !fs.isDirectory(primary) { return primary }
        let full = audioPath + ".sync.json"
        if fs.exists(full), !fs.isDirectory(full) { return full }
        return nil
    }

    private static func selectBestCandidate(_ paths: [String], folderSlug: String, bookStem: String) -> String? {
        guard !paths.isEmpty else { return nil }
        return paths.min { a, b in
            let ra = rank(path: a, folderSlug: folderSlug, bookStem: bookStem)
            let rb = rank(path: b, folderSlug: folderSlug, bookStem: bookStem)
            if ra != rb { return ra < rb }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
    }

    private static func rank(path: String, folderSlug: String, bookStem: String) -> (Int, Int) {
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension.lowercased()
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        let extRank = supportedExtensions.firstIndex(of: ext) ?? supportedExtensions.count
        let nameRank = (stem == folderSlug || stem == bookStem) ? 0 : 1
        return (extRank == 0 ? 0 : 1, nameRank * 100 + extRank)
    }

    private static func parseAudiobookNoteMetadata(bookDir: String, fs: FileSystem) -> (title: String?, narrator: String?) {
        let notePath = Paths.join(bookDir, "audiobook.md")
        guard fs.exists(notePath), !fs.isDirectory(notePath),
              let data = try? fs.read(notePath),
              var raw = String(data: data, encoding: .utf8) else {
            return (nil, nil)
        }
        if raw.hasPrefix("\u{FEFF}") { raw.removeFirst() }
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        guard text.hasPrefix("---\n") else { return (nil, nil) }
        let afterOpening = text.index(text.startIndex, offsetBy: 4)
        let closing = text.range(of: "\n---", range: afterOpening..<text.endIndex)
        guard let closing else { return (nil, nil) }
        let frontmatter = text[afterOpening..<closing.lowerBound]
        var title: String?
        var narrator: String?
        for line in frontmatter.split(separator: "\n") {
            // Skip nested/indented YAML keys so sub-maps never overwrite top-level title/narrator.
            guard let first = line.first, !first.isWhitespace else { continue }
            let trimmed = String(line)
            if let value = parseFrontmatterValue(trimmed, key: "title") {
                title = value
            } else if let value = parseFrontmatterValue(trimmed, key: "narrator") {
                narrator = value
            }
        }
        return (title, narrator)
    }

    private static func parseFrontmatterValue(_ line: String, key: String) -> String? {
        let prefix = key + ":"
        guard line.hasPrefix(prefix) else { return nil }
        var val = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        if val.count >= 2, val.hasPrefix("\""), val.hasSuffix("\"") {
            val = String(val.dropFirst().dropLast())
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
        } else if val.count >= 2, val.hasPrefix("'"), val.hasSuffix("'") {
            val = String(val.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        let lower = val.lowercased()
        if val.isEmpty || lower == "null" || lower == "~" { return nil }
        return val
    }
}

// MARK: - Portable .sync.json Schema

/// Embedded or pre-extracted audiobook chapter boundary.
public struct AudiobookChapterMarker: Codable, Equatable, Hashable, Sendable {
    public let index: Int
    public let title: String
    public let startSec: Double
    public let endSec: Double

    public var durationSec: Double { max(0, endSec - startSec) }

    public init(index: Int, title: String, startSec: Double, endSec: Double) {
        self.index = index
        self.title = title
        self.startSec = startSec
        self.endSec = endSec
    }
}

/// One spoken word with its audio timestamp and acoustic confidence (`0...1`).
///
/// Encodes compactly as `[word, startMs, endMs, confPct]` so a full 20-hour book
/// stays small (~3-4 MB raw JSON) and parses quickly on both macOS and mobile.
public struct AudiobookTimedWord: Equatable, Hashable, Sendable, Codable {
    public let word: String
    public let startSec: Double
    public let endSec: Double
    public let confidence: Float

    public init(word: String, startSec: Double, endSec: Double, confidence: Float = 1.0) {
        self.word = word
        let safeStart = startSec.isFinite ? max(0, startSec) : 0
        let safeEnd = endSec.isFinite ? max(safeStart, endSec) : safeStart
        let safeConf = confidence.isFinite ? min(max(confidence, 0), 1) : 1.0
        self.startSec = safeStart
        self.endSec = safeEnd
        self.confidence = safeConf
    }

    private enum ObjectKeys: String, CodingKey {
        case word, start, end, startSec, endSec, confidence
    }

    public init(from decoder: Decoder) throws {
        if var arr = try? decoder.unkeyedContainer() {
            let word = try arr.decode(String.self)
            let startMs = try arr.decode(Int.self)
            let endMs = try arr.decode(Int.self)
            let confPct = (try? arr.decode(Int.self)) ?? 100
            self.init(
                word: word,
                startSec: Double(startMs) / 1000.0,
                endSec: Double(endMs) / 1000.0,
                confidence: Float(confPct) / 100.0
            )
            return
        }
        let c = try decoder.container(keyedBy: ObjectKeys.self)
        let word = try c.decode(String.self, forKey: .word)
        let start = try c.decodeIfPresent(Double.self, forKey: .startSec) ?? (try c.decode(Double.self, forKey: .start))
        let end = try c.decodeIfPresent(Double.self, forKey: .endSec) ?? (try c.decode(Double.self, forKey: .end))
        let conf = try c.decodeIfPresent(Float.self, forKey: .confidence) ?? 1.0
        self.init(word: word, startSec: start, endSec: end, confidence: conf)
    }

    public func encode(to encoder: Encoder) throws {
        var arr = encoder.unkeyedContainer()
        try arr.encode(word)
        try arr.encode(Int((startSec * 1000.0).rounded()))
        try arr.encode(Int((endSec * 1000.0).rounded()))
        try arr.encode(Int((confidence * 100.0).rounded()))
    }
}

/// Portable, format-agnostic audiobook alignment sidecar (`<slug>.sync.json`).
/// Works across PDF, EPUB, Markdown, and mobile because words are text-anchored
/// rather than tied to a single pagination or DOM layout.
public struct AudiobookSyncMap: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public let version: Int
    public let audioFile: String
    public let audioDurationSec: Double
    public let audioByteSize: Int64?
    public let aligner: String
    public let createdAt: String?
    public var chapters: [AudiobookChapterMarker]
    public var words: [AudiobookTimedWord]

    public init(
        version: Int = AudiobookSyncMap.currentVersion,
        audioFile: String,
        audioDurationSec: Double,
        audioByteSize: Int64? = nil,
        aligner: String,
        createdAt: String? = nil,
        chapters: [AudiobookChapterMarker] = [],
        words: [AudiobookTimedWord] = []
    ) {
        self.version = version
        self.audioFile = audioFile
        self.audioDurationSec = audioDurationSec
        self.audioByteSize = audioByteSize
        self.aligner = aligner
        self.createdAt = createdAt
        self.chapters = chapters
        self.words = words
    }

    public static func load(from path: String, fs: FileSystem = LocalFileSystem()) throws -> AudiobookSyncMap {
        let data = try fs.read(path)
        return try JSONDecoder().decode(AudiobookSyncMap.self, from: data)
    }

    public func save(to path: String, fs: FileSystem = LocalFileSystem()) throws {
        let dir = URL(fileURLWithPath: path).deletingLastPathComponent().path
        if !fs.exists(dir) {
            try fs.createDirectory(dir)
        }
        let data = try JSONEncoder().encode(self)
        try fs.write(path, data)
    }

    /// Replaces timed words overlapping the effective span of `newWords` (bounded within
    /// `[startSec, endSec]`), preserving cleanly aligned interior seam words outside `newWords`.
    public func mergingWindow(
        words newWords: [AudiobookTimedWord],
        startSec: Double,
        endSec: Double
    ) -> AudiobookSyncMap {
        guard !newWords.isEmpty else { return self }
        let sortedNew = newWords.sorted { lhs, rhs in
            if lhs.startSec != rhs.startSec { return lhs.startSec < rhs.startSec }
            return lhs.endSec < rhs.endSec
        }
        let effStart = max(min(startSec, endSec), sortedNew.first!.startSec)
        let effEnd = min(max(startSec, endSec), sortedNew.last!.endSec)
        guard effEnd >= effStart else { return self }
        var copy = self
        let kept = copy.words.filter { w in
            if w.startSec == w.endSec {
                return w.startSec < effStart || w.startSec > effEnd
            }
            return w.endSec <= effStart || w.startSec >= effEnd
        }
        var merged = kept + sortedNew
        merged.sort { lhs, rhs in
            if lhs.startSec != rhs.startSec { return lhs.startSec < rhs.startSec }
            return lhs.endSec < rhs.endSec
        }
        copy.words = merged
        return copy
    }
}
