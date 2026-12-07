import Foundation
import ReaderModels
import ReaderFormats

public enum SidecarFileKind: String, CaseIterable, Hashable, Sendable {
    case notes = "notes.md"
    case highlights = "highlights.md"
    case words = "words.md"
    case marks = "marks.md"
    case state = "state.json"
}

/// Content-digest snapshot of a `.reader` sidecar directory, used to detect external edits.
public struct SidecarDiskSnapshot: Equatable, Sendable {
    public var digests: [SidecarFileKind: String]

    public init(digests: [SidecarFileKind: String] = [:]) {
        self.digests = digests
    }

    public static func capture(directory: String, fs: FileSystem) -> SidecarDiskSnapshot {
        var digests: [SidecarFileKind: String] = [:]
        for kind in SidecarFileKind.allCases {
            let path = Paths.join(directory, kind.rawValue)
            if fs.exists(path), let data = try? fs.read(path) {
                digests[kind] = SHA256.hex(data)
            }
        }
        return SidecarDiskSnapshot(digests: digests)
    }

    public func changedFiles(comparedTo other: SidecarDiskSnapshot) -> Set<SidecarFileKind> {
        var changed: Set<SidecarFileKind> = []
        for kind in SidecarFileKind.allCases {
            if digests[kind] != other.digests[kind] {
                changed.insert(kind)
            }
        }
        return changed
    }
}

public struct SidecarMergeResult: Equatable, Sendable {
    public var package: SidecarPackage
    public var mergedExternalFiles: Set<SidecarFileKind>
    public var conflictCount: Int

    public init(package: SidecarPackage, mergedExternalFiles: Set<SidecarFileKind> = [], conflictCount: Int = 0) {
        self.package = package
        self.mergedExternalFiles = mergedExternalFiles
        self.conflictCount = conflictCount
    }

    public var didMergeExternalChanges: Bool { !mergedExternalFiles.isEmpty }
}

public struct SidecarSaveResult: Equatable, Sendable {
    public var savedPackage: SidecarPackage
    public var diskSnapshot: SidecarDiskSnapshot
    public var merge: SidecarMergeResult

    public init(savedPackage: SidecarPackage, diskSnapshot: SidecarDiskSnapshot, merge: SidecarMergeResult) {
        self.savedPackage = savedPackage
        self.diskSnapshot = diskSnapshot
        self.merge = merge
    }
}

public struct SidecarStateSaveResult: Equatable, Sendable {
    public var savedState: ViewState
    public var stateDigest: String
    public var didMergeExternalChanges: Bool
    public var conflictCount: Int

    public init(savedState: ViewState, stateDigest: String, didMergeExternalChanges: Bool = false, conflictCount: Int = 0) {
        self.savedState = savedState
        self.stateDigest = stateDigest
        self.didMergeExternalChanges = didMergeExternalChanges
        self.conflictCount = conflictCount
    }
}

/// 3-way merge of `.reader` sidecar packages when files changed on disk while a book was open.
public enum SidecarMerge {
    public static func merge(
        base: SidecarPackage,
        local: SidecarPackage,
        disk: SidecarPackage,
        changedFiles: Set<SidecarFileKind>,
        makeID: (String) -> String = { IDs.make($0) }
    ) -> SidecarMergeResult {
        var merged = local
        var conflicts = 0
        var touched: Set<SidecarFileKind> = []

        if changedFiles.contains(.notes) {
            let (notes, c) = mergeEntries(
                base: base.notes.notes,
                local: local.notes.notes,
                disk: disk.notes.notes,
                id: \.id,
                rekeyCopy: { entry in
                    var copy = entry
                    copy.id = makeID("n")
                    return copy
                }
            )
            merged.notes.notes = notes
            merged.notes.preservedBlocks = disk.notes.preservedBlocks
            merged.notes.warnings = disk.notes.warnings
            conflicts += c
            touched.insert(.notes)
        }

        if changedFiles.contains(.highlights) {
            let (highlights, c) = mergeEntries(
                base: base.highlights.highlights,
                local: local.highlights.highlights,
                disk: disk.highlights.highlights,
                id: \.id,
                rekeyCopy: { entry in
                    var copy = entry
                    copy.id = makeID("h")
                    return copy
                }
            )
            merged.highlights.highlights = highlights
            merged.highlights.preservedBlocks = disk.highlights.preservedBlocks
            merged.highlights.warnings = disk.highlights.warnings
            conflicts += c
            touched.insert(.highlights)
        }

        if changedFiles.contains(.words) {
            let (words, c) = mergeWords(
                base: base.words.words,
                local: local.words.words,
                disk: disk.words.words,
                makeID: makeID
            )
            merged.words.words = words
            merged.words.preservedBlocks = disk.words.preservedBlocks
            merged.words.preservedSightings = disk.words.preservedSightings
            merged.words.warnings = disk.words.warnings
            conflicts += c
            touched.insert(.words)
        }

        if changedFiles.contains(.marks) {
            let (marks, c) = mergeEntries(
                base: base.marks.marks,
                local: local.marks.marks,
                disk: disk.marks.marks,
                id: \.id,
                rekeyCopy: { entry in
                    var copy = entry
                    copy.id = makeID("m")
                    return copy
                }
            )
            merged.marks.marks = marks
            merged.marks.preservedBlocks = disk.marks.preservedBlocks
            merged.marks.warnings = disk.marks.warnings
            conflicts += c
            touched.insert(.marks)
        }

        if changedFiles.contains(.state) {
            let (bookmarks, c) = mergeEntries(
                base: base.state.bookmarks,
                local: local.state.bookmarks,
                disk: disk.state.bookmarks,
                id: \.id,
                rekeyCopy: { entry in
                    var copy = entry
                    copy.id = makeID("b")
                    return copy
                }
            )
            merged.state.bookmarks = bookmarks
            merged.state.rotations = mergeDictionary(
                base: base.state.rotations,
                local: local.state.rotations,
                disk: disk.state.rotations
            )
            conflicts += c
            touched.insert(.state)
        }

        return SidecarMergeResult(package: merged, mergedExternalFiles: touched, conflictCount: conflicts)
    }

    /// Detects any on-disk sidecar changes since `baseSnapshot`, merges them with `local`,
    /// writes the merged package to `directory`, and returns the new baseline and digest snapshot.
    public static func saveMergingExternal(
        directory: String,
        base: SidecarPackage,
        baseSnapshot: SidecarDiskSnapshot,
        local: SidecarPackage,
        fs: FileSystem,
        makeID: (String) -> String = { IDs.make($0) }
    ) throws -> SidecarSaveResult {
        let currentDiskSnapshot = SidecarDiskSnapshot.capture(directory: directory, fs: fs)
        let changedFiles: Set<SidecarFileKind>
        if baseSnapshot.digests.isEmpty && !fs.isDirectory(directory) {
            // New package directory not yet created on disk.
            changedFiles = []
        } else {
            changedFiles = baseSnapshot.changedFiles(comparedTo: currentDiskSnapshot)
        }

        let mergeResult: SidecarMergeResult
        if !changedFiles.isEmpty {
            let diskPackage: SidecarPackage
            if fs.isDirectory(directory) {
                diskPackage = try SidecarPackage.read(from: directory, fs: fs)
            } else {
                // The entire `.reader` package directory was deleted externally while the book was open.
                // Treat on-disk state as empty so unchanged entries are respected as deleted while
                // locally edited or newly created entries are preserved per the merge rules.
                diskPackage = SidecarPackage.empty(identity: local.notes.frontMatter)
            }
            mergeResult = merge(
                base: base,
                local: local,
                disk: diskPackage,
                changedFiles: changedFiles,
                makeID: makeID
            )
        } else {
            mergeResult = SidecarMergeResult(package: local)
        }

        try mergeResult.package.write(to: directory, fs: fs)
        let savedSnapshot = SidecarDiskSnapshot.capture(directory: directory, fs: fs)
        return SidecarSaveResult(
            savedPackage: mergeResult.package,
            diskSnapshot: savedSnapshot,
            merge: mergeResult
        )
    }

    /// Saves `localState` to `state.json` while merging any external bookmark or rotation
    /// edits made on disk since `baseDigest`.
    public static func saveStateMergingExternal(
        directory: String,
        baseState: ViewState,
        baseDigest: String?,
        localState: ViewState,
        fs: FileSystem,
        makeID: (String) -> String = { IDs.make($0) }
    ) throws -> SidecarStateSaveResult {
        let statePath = Paths.join(directory, SidecarFileKind.state.rawValue)
        let existingData: Data? = fs.exists(statePath) ? (try? fs.read(statePath)) : nil
        let currentDigest = existingData.map { SHA256.hex($0) }

        var mergedState = localState
        var didMerge = false
        var conflicts = 0

        if currentDigest != baseDigest {
            if let existingData, let diskState = try? JSONDecoder().decode(ViewState.self, from: existingData) {
                let (bookmarks, c) = mergeEntries(
                    base: baseState.bookmarks,
                    local: localState.bookmarks,
                    disk: diskState.bookmarks,
                    id: \.id,
                    rekeyCopy: { entry in
                        var copy = entry
                        copy.id = makeID("b")
                        return copy
                    }
                )
                mergedState.bookmarks = bookmarks
                mergedState.rotations = mergeDictionary(
                    base: baseState.rotations,
                    local: localState.rotations,
                    disk: diskState.rotations
                )
                conflicts = c
                didMerge = true
            } else if existingData == nil && baseDigest != nil {
                // `state.json` (or the whole `.reader` package) was deleted externally.
                let (bookmarks, c) = mergeEntries(
                    base: baseState.bookmarks,
                    local: localState.bookmarks,
                    disk: [],
                    id: \.id,
                    rekeyCopy: { entry in
                        var copy = entry
                        copy.id = makeID("b")
                        return copy
                    }
                )
                mergedState.bookmarks = bookmarks
                mergedState.rotations = mergeDictionary(
                    base: baseState.rotations,
                    local: localState.rotations,
                    disk: [:]
                )
                conflicts = c
                didMerge = true
            }
        }

        try fs.createDirectory(directory)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(mergedState)
        try fs.write(statePath, data)
        return SidecarStateSaveResult(
            savedState: mergedState,
            stateDigest: SHA256.hex(data),
            didMergeExternalChanges: didMerge,
            conflictCount: conflicts
        )
    }

    // MARK: - Generic 3-way merge helpers

    private static func mergeEntries<T: Equatable>(
        base: [T],
        local: [T],
        disk: [T],
        id: KeyPath<T, String>,
        rekeyCopy: (T) -> T
    ) -> ([T], Int) {
        let baseByID = Dictionary(base.map { ($0[keyPath: id], $0) }, uniquingKeysWith: { _, last in last })
        let localByID = Dictionary(local.map { ($0[keyPath: id], $0) }, uniquingKeysWith: { _, last in last })
        let diskByID = Dictionary(disk.map { ($0[keyPath: id], $0) }, uniquingKeysWith: { _, last in last })

        var orderedIDs: [String] = []
        var seen: Set<String> = []
        for list in [local, disk, base] {
            for item in list {
                let key = item[keyPath: id]
                if seen.insert(key).inserted {
                    orderedIDs.append(key)
                }
            }
        }

        var result: [T] = []
        var conflicts = 0
        for key in orderedIDs {
            let b = baseByID[key]
            let l = localByID[key]
            let d = diskByID[key]
            switch (b, l, d) {
            case (nil, nil, nil):
                continue
            case (nil, let l?, nil):
                result.append(l)
            case (nil, nil, let d?):
                result.append(d)
            case (nil, let l?, let d?):
                result.append(l)
                if l != d {
                    result.append(rekeyCopy(d))
                    conflicts += 1
                }
            case (let b?, let l?, let d?):
                if l == b && d == b {
                    result.append(b)
                } else if d == b {
                    // Only local changed.
                    result.append(l)
                } else if l == b {
                    // Only external changed — external wins.
                    result.append(d)
                } else if l == d {
                    // Both made the exact same change.
                    result.append(l)
                } else {
                    // Both sides edited differently — keep both copies.
                    result.append(l)
                    result.append(rekeyCopy(d))
                    conflicts += 1
                }
            case (let b?, nil, let d?):
                // Deleted locally. If external did not change it, honor local delete;
                // if external edited it, keep the external edit so work is not lost.
                if d != b {
                    result.append(d)
                    conflicts += 1
                }
            case (let b?, let l?, nil):
                // Deleted externally. If local did not change it, honor external delete;
                // if local edited it, keep the local edit so work is not lost.
                if l != b {
                    result.append(l)
                    conflicts += 1
                }
            case (_?, nil, nil):
                // Deleted on both sides.
                continue
            }
        }
        return (result, conflicts)
    }

    private static func wordScalarsEqual(_ lhs: WordEntry, _ rhs: WordEntry) -> Bool {
        lhs.word == rhs.word
            && lhs.definition == rhs.definition
            && lhs.explanation == rhs.explanation
            && lhs.explanationProvider == rhs.explanationProvider
            && lhs.pronunciation == rhs.pronunciation
            && lhs.partOfSpeech == rhs.partOfSpeech
            && lhs.learned == rhs.learned
            && lhs.extras == rhs.extras
    }

    private static func mergeWords(
        base: [WordEntry],
        local: [WordEntry],
        disk: [WordEntry],
        makeID: (String) -> String
    ) -> ([WordEntry], Int) {
        let baseByID = Dictionary(base.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let localByID = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let diskByID = Dictionary(disk.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })

        var orderedIDs: [String] = []
        var seen: Set<String> = []
        for list in [local, disk, base] {
            for item in list {
                if seen.insert(item.id).inserted {
                    orderedIDs.append(item.id)
                }
            }
        }

        var result: [WordEntry] = []
        var conflicts = 0
        for key in orderedIDs {
            let b = baseByID[key]
            let l = localByID[key]
            let d = diskByID[key]
            switch (b, l, d) {
            case (nil, nil, nil):
                continue
            case (nil, let l?, nil):
                result.append(l)
            case (nil, nil, let d?):
                result.append(d)
            case (nil, let l?, let d?):
                if wordScalarsEqual(l, d) {
                    let (lookups, lc) = mergeEntries(
                        base: [],
                        local: l.lookups,
                        disk: d.lookups,
                        id: \.id,
                        rekeyCopy: { var c = $0; c.id = makeID("l"); return c }
                    )
                    var combined = l
                    combined.lookups = lookups
                    result.append(combined)
                    conflicts += lc
                } else {
                    result.append(l)
                    var copy = d
                    copy.id = makeID("w")
                    result.append(copy)
                    conflicts += 1
                }
            case (let b?, let l?, let d?):
                let (lookups, lc) = mergeEntries(
                    base: b.lookups,
                    local: l.lookups,
                    disk: d.lookups,
                    id: \.id,
                    rekeyCopy: { var c = $0; c.id = makeID("l"); return c }
                )
                conflicts += lc
                let localScalarChanged = !wordScalarsEqual(l, b)
                let diskScalarChanged = !wordScalarsEqual(d, b)
                if !localScalarChanged && !diskScalarChanged {
                    var merged = b
                    merged.lookups = lookups
                    result.append(merged)
                } else if !diskScalarChanged {
                    var merged = l
                    merged.lookups = lookups
                    result.append(merged)
                } else if !localScalarChanged {
                    var merged = d
                    merged.lookups = lookups
                    result.append(merged)
                } else if wordScalarsEqual(l, d) {
                    var merged = l
                    merged.lookups = lookups
                    result.append(merged)
                } else {
                    var localMerged = l
                    localMerged.lookups = lookups
                    result.append(localMerged)
                    var diskCopy = d
                    diskCopy.id = makeID("w")
                    result.append(diskCopy)
                    conflicts += 1
                }
            case (let b?, nil, let d?):
                if d != b {
                    result.append(d)
                    conflicts += 1
                }
            case (let b?, let l?, nil):
                if l != b {
                    result.append(l)
                    conflicts += 1
                }
            case (_?, nil, nil):
                continue
            }
        }
        return (result, conflicts)
    }

    private static func mergeDictionary<V: Equatable>(
        base: [String: V],
        local: [String: V],
        disk: [String: V]
    ) -> [String: V] {
        var result: [String: V] = [:]
        let keys = Set(base.keys).union(local.keys).union(disk.keys)
        for key in keys {
            let b = base[key]
            let l = local[key]
            let d = disk[key]
            if l == b {
                if let d { result[key] = d }
            } else if d == b {
                if let l { result[key] = l }
            } else if let l {
                result[key] = l
            } else if let d {
                result[key] = d
            }
        }
        return result
    }
}
