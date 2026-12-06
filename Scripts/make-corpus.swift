#!/usr/bin/env swift
import Darwin
import Foundation

let usage = """
usage: Scripts/make-corpus.swift [options]
  (no options)        Generate committed tier S fixtures and testdata/corpus/manifest.json
  --check             Regenerate tier S into a temp folder and verify every manifest hash
  --tier L            Generate tier L books and sidecar annotation sets into $READER_CORPUS_DIR (default build/corpus)
  --annotations       Generate 0/50/2000-entry sidecar annotation packages into $READER_CORPUS_DIR/annotations
  --include-300mb     Also generate the 300 MB image-heavy PDF (requires --tier L)
  --force             Ignore generator-source cache hash and regenerate outputs
  --output <dir>      Override $READER_CORPUS_DIR
"""

let args = Array(CommandLine.arguments.dropFirst())
if args.contains("-h") || args.contains("--help") {
    print(usage)
    exit(0)
}

let scriptsDir = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent()
let repoRoot = scriptsDir.deletingLastPathComponent()

let scratchPath: String
if let swiftpmCache = ProcessInfo.processInfo.environment["READER_SWIFTPM_CACHE"], !swiftpmCache.isEmpty {
    scratchPath = URL(fileURLWithPath: swiftpmCache).appendingPathComponent("CorpusTool").path
} else {
    scratchPath = repoRoot.appendingPathComponent("build/corpus-tool").path
}

func isBinaryFresh(_ binaryPath: String, watching roots: [URL]) -> Bool {
    let fm = FileManager.default
    guard fm.isExecutableFile(atPath: binaryPath),
          let binAttrs = try? fm.attributesOfItem(atPath: binaryPath),
          let binDate = binAttrs[.modificationDate] as? Date else {
        return false
    }
    for root in roots {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir) else { continue }
        if !isDir.boolValue {
            if let attrs = try? fm.attributesOfItem(atPath: root.path),
               let mdate = attrs[.modificationDate] as? Date,
               mdate > binDate {
                return false
            }
            continue
        }
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { continue }
        for case let url as URL in enumerator {
            guard let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  vals.isRegularFile == true,
                  let mdate = vals.contentModificationDate else { continue }
            if mdate > binDate {
                return false
            }
        }
    }
    return true
}

let cachedBinary = URL(fileURLWithPath: scratchPath).appendingPathComponent("debug/ReaderCorpus").path
let watchedInputs = [
    scriptsDir.appendingPathComponent("CorpusTool/Package.swift"),
    scriptsDir.appendingPathComponent("CorpusTool/Sources"),
    repoRoot.appendingPathComponent("Packages/ReaderCore/Package.swift"),
    repoRoot.appendingPathComponent("Packages/ReaderCore/Sources"),
    repoRoot.appendingPathComponent("Packages/ReaderTestSupport/Package.swift"),
    repoRoot.appendingPathComponent("Packages/ReaderTestSupport/Sources"),
]

let process = Process()
if isBinaryFresh(cachedBinary, watching: watchedInputs) {
    process.executableURL = URL(fileURLWithPath: cachedBinary)
    process.arguments = [repoRoot.path] + args
} else {
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    process.arguments = [
        "swift", "run",
        "--package-path", scriptsDir.appendingPathComponent("CorpusTool").path,
        "--scratch-path", scratchPath,
        "ReaderCorpus", repoRoot.path,
    ] + args
}

do {
    try process.run()
    process.waitUntilExit()
    exit(process.terminationStatus)
} catch {
    FileHandle.standardError.write(Data("make-corpus: \(error)\n".utf8))
    exit(1)
}
