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

let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
process.arguments = [
    "swift", "run",
    "--package-path", scriptsDir.appendingPathComponent("CorpusTool").path,
    "--scratch-path", repoRoot.appendingPathComponent("build/corpus-tool").path,
    "ReaderCorpus", repoRoot.path,
] + args

do {
    try process.run()
    process.waitUntilExit()
    exit(process.terminationStatus)
} catch {
    FileHandle.standardError.write(Data("make-corpus: \(error)\n".utf8))
    exit(1)
}
