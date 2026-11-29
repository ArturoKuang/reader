import Foundation

/// All core benchmark families defined in testing spec §7.8.
public enum BenchmarkFamily: String, CaseIterable, Codable, Sendable {
    case fingerprint
    case zipExtract = "zip.extract"
    case epubParse = "epub.parse"
    case bookTextExtract = "bookText.extract"
    case bookTextCacheLoad = "bookText.cacheLoad"
    case reanchorApply = "reanchor.apply"
    case markdownParse = "markdown.parse"
    case markdownRender = "markdown.render"
    case syntaxHighlight = "syntax.highlight"
    case latexRender = "latex.render"
    case sidecarParse = "sidecar.parse"
    case sidecarWrite = "sidecar.write"
    case vaultSync = "vault.sync"
    case ttsPlan = "tts.plan"
    case syncOutbox = "sync.outbox"
}

/// Maps repo-relative changed file paths to the benchmark families they affect (spec §7.8).
public enum BenchmarkSourceMap {
    public struct Rule: Sendable {
        public var pathPrefix: String
        public var families: [BenchmarkFamily]

        public init(pathPrefix: String, families: [BenchmarkFamily]) {
            self.pathPrefix = pathPrefix
            self.families = families
        }
    }

    public static let rules: [Rule] = [
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/SHA256.swift",
             families: [.fingerprint, .sidecarParse, .sidecarWrite]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/ZipArchive.swift",
             families: [.zipExtract, .epubParse, .bookTextExtract, .ttsPlan]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/EPUB.swift",
             families: [.epubParse, .bookTextExtract, .ttsPlan, .reanchorApply]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/EPUBCFI.swift",
             families: [.reanchorApply]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/Prompt.swift",
             families: [.bookTextExtract, .bookTextCacheLoad, .reanchorApply]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/Reanchor.swift",
             families: [.reanchorApply]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/MarkdownParser.swift",
             families: [.markdownParse, .markdownRender, .bookTextExtract]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/MarkdownModel.swift",
             families: [.markdownParse, .markdownRender, .bookTextExtract, .reanchorApply]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/MarkdownHTMLRenderer.swift",
             families: [.markdownRender]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/MarkdownStyles.swift",
             families: [.markdownRender]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/MarkdownWikiLinkResolver.swift",
             families: [.markdownRender]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/SyntaxHighlighter.swift",
             families: [.syntaxHighlight, .markdownRender]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/LaTeXMathRenderer.swift",
             families: [.latexRender, .markdownRender]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/Sidecar.swift",
             families: [.sidecarParse, .sidecarWrite, .reanchorApply]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/MarkdownDocuments.swift",
             families: [.sidecarParse, .sidecarWrite]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/JSONValue.swift",
             families: [.sidecarParse, .sidecarWrite]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/Annotations.swift",
             families: [.sidecarParse, .sidecarWrite, .reanchorApply]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/Models.swift",
             families: [.sidecarParse, .sidecarWrite, .reanchorApply]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/Words.swift",
             families: [.sidecarParse, .sidecarWrite]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/Marks.swift",
             families: [.sidecarParse, .sidecarWrite]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/FileSystem.swift",
             families: [.sidecarParse, .sidecarWrite, .bookTextCacheLoad]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/Paths.swift",
             families: [.sidecarParse, .sidecarWrite, .epubParse]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/OwnedBlocks.swift",
             families: [.vaultSync]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/VaultSync.swift",
             families: [.vaultSync]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/Vault.swift",
             families: [.vaultSync]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/VaultNotes.swift",
             families: [.vaultSync]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/TTSTextPlanner.swift",
             families: [.ttsPlan]),
        Rule(pathPrefix: "Packages/ReaderCore/Sources/ReaderCore/TTSModels.swift",
             families: [.ttsPlan]),
        Rule(pathPrefix: "Packages/ReaderSync/Sources/ReaderSync/SyncStore.swift",
             families: [.syncOutbox]),
        Rule(pathPrefix: "Packages/ReaderSync/Sources/ReaderSync/WireTypes.swift",
             families: [.syncOutbox]),
        Rule(pathPrefix: "Packages/ReaderSync/Sources/ReaderSync/",
             families: [.syncOutbox]),
        Rule(pathPrefix: "Packages/ReaderBench/",
             families: BenchmarkFamily.allCases),
        Rule(pathPrefix: "perf/",
             families: BenchmarkFamily.allCases),
        Rule(pathPrefix: "Scripts/bench.sh",
             families: BenchmarkFamily.allCases),
        Rule(pathPrefix: "Scripts/perf.sh",
             families: BenchmarkFamily.allCases),
    ]

    public static func families(for changedFiles: [String]) -> [BenchmarkFamily] {
        var matched = Set<BenchmarkFamily>()
        for rawPath in changedFiles {
            let path = normalize(rawPath)
            guard !path.isEmpty else { continue }
            var hitSpecific = false
            for rule in rules {
                if path == rule.pathPrefix || path.hasPrefix(rule.pathPrefix) {
                    matched.formUnion(rule.families)
                    hitSpecific = true
                }
            }
            if !hitSpecific,
               path.hasPrefix("Packages/ReaderCore/Sources/ReaderCore/"),
               path.hasSuffix(".swift") {
                matched.formUnion([.sidecarParse, .reanchorApply])
            }
        }
        return BenchmarkFamily.allCases.filter { matched.contains($0) }
    }

    private static func normalize(_ path: String) -> String {
        var cleaned = path.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("./") {
            cleaned.removeFirst(2)
        }
        return cleaned
    }
}
