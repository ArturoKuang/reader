import Darwin
import Foundation
import ReaderCore
import ReaderTestSupport

private let fm = FileManager.default

private struct Options {
    var repoPath: String
    var check = false
    var tierL = false
    var annotations = false
    var include300MB = false
    var force = false
    var outputDir: String?
}

private func parseOptions(_ args: [String]) throws -> Options {
    guard let repoPath = args.first else {
        throw Failure("missing repository root argument")
    }
    var opts = Options(repoPath: repoPath)
    var index = 1
    while index < args.count {
        switch args[index] {
        case "--check":
            opts.check = true
        case "--tier":
            index += 1
            guard index < args.count else { throw Failure("--tier requires an argument (S, L, or all)") }
            switch args[index].uppercased() {
            case "S": break
            case "L", "ALL": opts.tierL = true
            default: throw Failure("unsupported --tier value '\(args[index])' (expected S, L, or all)")
            }
        case "--annotations":
            opts.annotations = true
        case "--include-300mb":
            opts.include300MB = true
        case "--force":
            opts.force = true
        case "--output":
            index += 1
            guard index < args.count else { throw Failure("--output requires a directory path") }
            opts.outputDir = args[index]
        default:
            throw Failure("unknown option: \(args[index])")
        }
        index += 1
    }
    if opts.include300MB && !opts.tierL {
        throw Failure("--include-300mb must be combined with --tier L (or --tier all)")
    }
    return opts
}

private func fileKind(_ url: URL) throws -> FileAttributeType? {
    do {
        let attrs = try fm.attributesOfItem(atPath: url.path)
        return attrs[.type] as? FileAttributeType
    } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
        [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
        return nil
    }
}

private func inventory(_ root: URL) throws -> Set<String> {
    guard let kind = try fileKind(root) else { return [] }
    try require(kind == .typeDirectory, "\(root.path): expected directory")
    var files = Set<String>()
    func walk(_ dir: URL, prefix: String) throws {
        for name in try fm.contentsOfDirectory(atPath: dir.path).sorted() {
            let url = dir.appendingPathComponent(name)
            switch try fileKind(url) {
            case .typeDirectory: try walk(url, prefix: prefix + name + "/")
            case .typeRegular: files.insert(prefix + name)
            default: throw Failure("\(url.path): expected regular file or directory")
            }
        }
    }
    try walk(root, prefix: "")
    return files
}

/// SHA-256 of the corpus generator sources, used to cache tier L and annotation outputs in `$READER_CORPUS_DIR`.
private func generatorSourceHash(repoRoot: URL) throws -> String {
    let sourcesDir = repoRoot.appendingPathComponent("Scripts/CorpusTool/Sources")
    let wrapperURL = repoRoot.appendingPathComponent("Scripts/make-corpus.swift")
    var listing = ""
    let sourceHashes = try CorpusHash.fileHashes(under: sourcesDir)
    for (path, hash) in sourceHashes.sorted(by: { $0.key < $1.key }) {
        listing += "Sources/\(path)\t\(hash)\n"
    }
    if fm.fileExists(atPath: wrapperURL.path) {
        listing += "make-corpus.swift\t\(try CorpusHash.sha256(of: wrapperURL))\n"
    }
    return CorpusHash.sha256(of: Data(listing.utf8))
}

private func buildTierSAndManifest(repoRoot: URL, check: Bool) throws -> CorpusManifest {
    let testdata = repoRoot.appendingPathComponent("testdata")
    let target = testdata.appendingPathComponent("corpus")
    for url in [testdata, target] {
        let kind = try fileKind(url)
        try require(kind == nil || kind == .typeDirectory, "\(url.path): expected directory")
    }

    let scratch = fm.temporaryDirectory.resolvingSymlinksInPath()
        .appendingPathComponent("reader-corpus-\(UUID().uuidString)")
    try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: scratch) }

    let builder = CorpusBuilder(root: scratch)
    let surveyPDF = try addPDFs(builder)
    try addEPUBs(builder)
    try addMarkdown(builder)
    try addReaderNotesPackage(builder, surveyPDF: surveyPDF)
    let manifest = try builder.finish()

    let expected = try inventory(scratch)
    let smallDir = target.appendingPathComponent("small")
    let actualSmall = Set(try inventory(smallDir).map { "small/" + $0 })
    let extra = actualSmall.subtracting(expected).sorted()
    try require(extra.isEmpty, "Unexpected tier S files under testdata/corpus/small: \(extra.joined(separator: ", "))")

    let manifestName = "manifest.json"
    let manifestKind = try fileKind(target.appendingPathComponent(manifestName))
    try require(manifestKind == nil || manifestKind == .typeRegular, "Invalid manifest.json file type")

    // Write manifest last so an interrupted write leaves a consistent retry state.
    let names = expected.filter { $0 != manifestName }.sorted() + [manifestName]
    for name in names {
        let src = scratch.appendingPathComponent(name)
        let dst = target.appendingPathComponent(name)
        let dstKind = try fileKind(dst)
        try require(dstKind == nil || dstKind == .typeRegular, "\(name): expected regular file")
        let fresh = try Data(contentsOf: src)
        if dstKind == .typeRegular {
            let committed = try Data(contentsOf: dst)
            if committed == fresh { continue }
            if check {
                throw Failure("\(name): mismatch (expected \(CorpusHash.sha256(of: fresh)), found \(CorpusHash.sha256(of: committed)))")
            }
        } else if check {
            throw Failure("\(name): missing committed fixture")
        }
        try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fresh.write(to: dst, options: .atomic)
    }

    // Confirm ReaderTestSupport can load the committed manifest and every tier S hash matches.
    let loaded = try CorpusManifest.load(repoRoot: repoRoot)
    try require(loaded == manifest, "Committed manifest.json failed ReaderTestSupport round-trip")
    let paths = CorpusPaths(repoRoot: repoRoot)
    for book in loaded.books(tier: .small) {
        let actual = try CorpusHash.sha256(of: paths.url(for: book))
        try require(actual == book.sha256, "\(book.id): committed hash mismatch")
    }

    let smallCount = manifest.books(tier: .small).count
    let largeCount = manifest.books(tier: .large).count
    print("\(check ? "Verified" : "Generated") \(smallCount) tier S books (and \(largeCount) tier L manifest entries).")
    return manifest
}

private func generateTierLAndAnnotations(
    repoRoot: URL,
    manifest: CorpusManifest,
    opts: Options
) throws {
    let generatedRoot: URL
    if let override = opts.outputDir {
        generatedRoot = override.hasPrefix("/")
            ? URL(fileURLWithPath: override).standardizedFileURL
            : repoRoot.appendingPathComponent(override).standardizedFileURL
    } else {
        generatedRoot = CorpusPaths.resolveGeneratedRoot(repoRoot: repoRoot)
    }
    let paths = CorpusPaths(repoRoot: repoRoot, generatedRoot: generatedRoot)
    try fm.createDirectory(at: generatedRoot, withIntermediateDirectories: true)

    let sourceHash = try generatorSourceHash(repoRoot: repoRoot)
    let stampURL = generatedRoot.appendingPathComponent(".generator-hash")
    let existingStamp = (try? String(contentsOf: stampURL, encoding: .utf8))?
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let cacheMatches = !opts.force && existingStamp == sourceHash

    if opts.tierL {
        let pdf1200 = try requireBook(manifest, id: "pdf-1200p")
        let epub400 = try requireBook(manifest, id: "epub-400ch-5mb")
        let md50k = try requireBook(manifest, id: "markdown-50k-lines")
        let pdf300 = try requireBook(manifest, id: "pdf-300mb")

        let pdf1200URL = paths.url(for: pdf1200)
        if !cacheMatches || !fm.fileExists(atPath: pdf1200URL.path) {
            try generateLarge1200PagePDF(to: pdf1200URL, expected: pdf1200.expect)
            print("Generated \(pdf1200.id) -> \(pdf1200URL.path)")
        } else {
            print("Cached \(pdf1200.id) -> \(pdf1200URL.path)")
        }

        let epub400URL = paths.url(for: epub400)
        if !cacheMatches || !fm.fileExists(atPath: epub400URL.path) {
            try generateLarge400ChapterEPUB(to: epub400URL, expected: epub400.expect)
            print("Generated \(epub400.id) -> \(epub400URL.path)")
        } else {
            print("Cached \(epub400.id) -> \(epub400URL.path)")
        }

        let md50kURL = paths.url(for: md50k)
        if !cacheMatches || !fm.fileExists(atPath: md50kURL.path) {
            try generateLarge50kMarkdown(to: md50kURL, expected: md50k.expect)
            print("Generated \(md50k.id) -> \(md50kURL.path)")
        } else {
            print("Cached \(md50k.id) -> \(md50kURL.path)")
        }

        if opts.include300MB {
            let pdf300URL = paths.url(for: pdf300)
            if !cacheMatches || !fm.fileExists(atPath: pdf300URL.path) {
                try generateLarge300MBPDF(to: pdf300URL)
                print("Generated \(pdf300.id) -> \(pdf300URL.path)")
            } else {
                print("Cached \(pdf300.id) -> \(pdf300URL.path)")
            }
        }
    }

    if opts.tierL || opts.annotations {
        let annotationsMarker = paths.annotationsRoot.appendingPathComponent(".stamp")
        let currentMarker = (try? String(contentsOf: annotationsMarker, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let desiredMarker = "\(sourceHash):tierL=\(opts.tierL):300mb=\(opts.include300MB)"
        if !opts.force && currentMarker == desiredMarker {
            print("Cached annotations -> \(paths.annotationsRoot.path)")
        } else {
            let count = try generateAnnotationPackages(manifest: manifest, paths: paths)
            try fm.createDirectory(at: paths.annotationsRoot, withIntermediateDirectories: true)
            try (desiredMarker + "\n").write(to: annotationsMarker, atomically: true, encoding: .utf8)
            print("Generated \(count) sidecar annotation packages -> \(paths.annotationsRoot.path)")
        }
    }

    try (sourceHash + "\n").write(to: stampURL, atomically: true, encoding: .utf8)
}

private func requireBook(_ manifest: CorpusManifest, id: String) throws -> CorpusBook {
    guard let book = manifest.book(id: id) else {
        throw Failure("Manifest missing expected book id '\(id)'")
    }
    return book
}

private func run() throws {
    let opts = try parseOptions(Array(CommandLine.arguments.dropFirst()))
    let repoRoot = URL(fileURLWithPath: opts.repoPath).standardizedFileURL

    if opts.check {
        _ = try buildTierSAndManifest(repoRoot: repoRoot, check: true)
        return
    }

    let manifest: CorpusManifest
    if !opts.tierL && !opts.annotations {
        manifest = try buildTierSAndManifest(repoRoot: repoRoot, check: false)
    } else if fm.fileExists(atPath: repoRoot.appendingPathComponent(CorpusManifest.relativePath).path) {
        manifest = try CorpusManifest.load(repoRoot: repoRoot)
    } else {
        manifest = try buildTierSAndManifest(repoRoot: repoRoot, check: false)
    }

    if opts.tierL || opts.annotations {
        try generateTierLAndAnnotations(repoRoot: repoRoot, manifest: manifest, opts: opts)
    }
}

do {
    try run()
} catch {
    FileHandle.standardError.write(Data("ReaderCorpus: \(error)\n".utf8))
    exit(1)
}
