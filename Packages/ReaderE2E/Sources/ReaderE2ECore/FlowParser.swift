import Foundation
import ReaderCore
import Yams

/// Maestro-compatible YAML flow parser with strict validation (spec §7.5.3).
/// Rejects unknown header keys, unknown step names, and unknown step fields.
public enum FlowParser {
    private static let allowedHeaderKeys: Set<String> = [
        "appId", "name", "tags", "books", "storage", "env",
    ]
    private static let allowedBooksKeys: Set<String> = [
        "formats", "tier", "tiers", "tags", "excludeTags", "ids",
    ]
    private static let allowedSelectorKeys: Set<String> = [
        "text", "id", "index", "childOf", "window", "menu", "web",
        "role", "enabled", "focused", "optional",
    ]
    private static let allowedWebKeys: Set<String> = [
        "highlights", "selector", "count", "text", "script", "equals",
    ]
    private static let allowedWhenKeys: Set<String> = [
        "format", "storage", "visible", "notVisible", "true", "platform",
    ]

    public static func parseFile(at path: String) throws -> FlowFile {
        let content = try String(contentsOfFile: path, encoding: .utf8)
        return try parse(yaml: content, sourcePath: path)
    }

    /// Resolves a `runFlow` file reference relative to `flowDir` (matching `FlowRunner`).
    public static func resolveIncludePath(_ file: String, relativeToDirectory flowDir: String) -> String {
        if file.hasPrefix("/") {
            return URL(fileURLWithPath: file).standardizedFileURL.path
        }
        return URL(fileURLWithPath: flowDir).appendingPathComponent(file).standardizedFileURL.path
    }

    /// Recursively validates that every static `runFlow` include referenced by `flow` exists,
    /// parses cleanly, and does not form a cycle.
    public static func validateIncludes(
        for flow: FlowFile,
        fileManager: FileManager = .default
    ) throws {
        let canonicalRoot = URL(fileURLWithPath: flow.sourcePath).standardizedFileURL.path
        var activeStack: Set<String> = [canonicalRoot]
        try validateIncludes(in: flow.steps, flowPath: canonicalRoot, activeStack: &activeStack, fileManager: fileManager)
    }

    private static func validateIncludes(
        in steps: [FlowStep],
        flowPath: String,
        activeStack: inout Set<String>,
        fileManager: FileManager
    ) throws {
        let flowDir = URL(fileURLWithPath: flowPath).deletingLastPathComponent().path
        for step in steps {
            switch step.kind {
            case .runFlow(let file, let inlineSteps, _):
                if let file, !file.contains("${") {
                    let resolved = resolveIncludePath(file, relativeToDirectory: flowDir)
                    guard fileManager.fileExists(atPath: resolved) else {
                        throw FlowParseError.missingIncludedFlow(
                            path: flowPath,
                            stepIndex: step.index,
                            include: file,
                            resolvedPath: resolved
                        )
                    }
                    if activeStack.contains(resolved) {
                        throw FlowParseError.cyclicFlowInclude(path: flowPath, include: file)
                    }
                    let included = try parseFile(at: resolved)
                    activeStack.insert(resolved)
                    defer { activeStack.remove(resolved) }
                    try validateIncludes(in: included.steps, flowPath: resolved, activeStack: &activeStack, fileManager: fileManager)
                }
                if let inlineSteps {
                    try validateIncludes(in: inlineSteps, flowPath: flowPath, activeStack: &activeStack, fileManager: fileManager)
                }
            case .repeatSteps(_, _, _, _, let commands):
                try validateIncludes(in: commands, flowPath: flowPath, activeStack: &activeStack, fileManager: fileManager)
            default:
                break
            }
        }
    }

    public static func parse(yaml: String, sourcePath: String = "<memory>") throws -> FlowFile {
        let documents = splitDocuments(yaml)
        guard !documents.isEmpty else {
            throw FlowParseError.invalidYAML(path: sourcePath, detail: "Flow file is empty")
        }

        let header: FlowHeader
        let stepsYAML: String

        if documents.count == 1 {
            let loaded = try loadYAML(documents[0], path: sourcePath)
            if let list = loaded as? [Any] {
                header = FlowHeader()
                let steps = try parseStepList(list, path: sourcePath)
                return FlowFile(sourcePath: sourcePath, header: header, steps: steps)
            }
            if loaded is [String: Any] {
                throw FlowParseError.invalidYAML(
                    path: sourcePath,
                    detail: "Flow has a header without a '---' separator and step list"
                )
            }
            throw FlowParseError.invalidYAML(path: sourcePath, detail: "Expected a list of steps or header + '---' + steps")
        } else if documents.count == 2 {
            let headerRaw = try loadYAML(documents[0], path: sourcePath)
            if let headerDict = headerRaw as? [String: Any] {
                header = try parseHeader(headerDict, path: sourcePath)
            } else if headerRaw == nil {
                header = FlowHeader()
            } else {
                throw FlowParseError.invalidYAML(path: sourcePath, detail: "Flow header must be a YAML mapping")
            }
            stepsYAML = documents[1]
        } else {
            throw FlowParseError.invalidYAML(
                path: sourcePath,
                detail: "Expected at most one '---' header/body separator (found \(documents.count) documents)"
            )
        }

        let stepsRaw = try loadYAML(stepsYAML, path: sourcePath)
        guard let list = stepsRaw as? [Any] else {
            if stepsRaw == nil {
                return FlowFile(sourcePath: sourcePath, header: header, steps: [])
            }
            throw FlowParseError.invalidYAML(path: sourcePath, detail: "Flow body after '---' must be a YAML list of steps")
        }
        let steps = try parseStepList(list, path: sourcePath)
        return FlowFile(sourcePath: sourcePath, header: header, steps: steps)
    }

    /// Interpolates `${varName}` and `${env.VAR}` references against `variables` and `environment`.
    public static func substitute(
        _ input: String,
        variables: [String: String],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        guard input.contains("${") else { return input }
        var output = ""
        var cursor = input.startIndex
        while cursor < input.endIndex {
            guard let open = input[cursor...].range(of: "${") else {
                output += input[cursor...]
                break
            }
            output += input[cursor..<open.lowerBound]
            guard let close = input[open.upperBound...].firstIndex(of: "}") else {
                output += input[open.lowerBound...]
                break
            }
            let key = String(input[open.upperBound..<close]).trimmingCharacters(in: .whitespaces)
            if let direct = variables[key] {
                output += direct
            } else if key.hasPrefix("env.") {
                let envKey = String(key.dropFirst("env.".count))
                if let val = variables[envKey] ?? environment[envKey] {
                    output += val
                } else {
                    output += "${\(key)}"
                }
            } else {
                output += "${\(key)}"
            }
            cursor = input.index(after: close)
        }
        return output
    }

    // MARK: - Document Splitting

    private static func splitDocuments(_ yaml: String) -> [String] {
        let lines = yaml.components(separatedBy: .newlines)
        var chunks: [String] = []
        var current: [String] = []
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces) == "---" {
                chunks.append(current.joined(separator: "\n"))
                current = []
            } else {
                current.append(line)
            }
        }
        chunks.append(current.joined(separator: "\n"))
        if chunks.count > 1 && chunks[0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            chunks.removeFirst()
        }
        return chunks
    }

    private static func loadYAML(_ text: String, path: String) throws -> Any? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        do {
            return try Yams.load(yaml: text)
        } catch {
            throw FlowParseError.invalidYAML(path: path, detail: String(describing: error))
        }
    }

    // MARK: - Header Parsing

    private static func parseHeader(_ dict: [String: Any], path: String) throws -> FlowHeader {
        for key in dict.keys where !allowedHeaderKeys.contains(key) {
            throw FlowParseError.unknownHeaderKey(path: path, key: key)
        }
        let appId = dict["appId"].map(stringifyScalar)
        let name = dict["name"].map(stringifyScalar)
        let tags = try parseStringList(dict["tags"], key: "tags", path: path) ?? []
        let books = try dict["books"].map { try parseBooksFilter($0, path: path) }
        let storage: [StorageMode]? = try dict["storage"].map { raw in
            let list = try parseStringList(raw, key: "storage", path: path) ?? []
            return try list.map { item in
                guard let mode = StorageMode.parse(item) else {
                    throw FlowParseError.invalidHeaderValue(
                        path: path,
                        key: "storage",
                        detail: "unknown storage mode '\(item)' (expected sidecar, fallback, or vault)"
                    )
                }
                return mode
            }
        }
        var env: [String: String] = [:]
        if let rawEnv = dict["env"] {
            guard let envMap = rawEnv as? [String: Any] else {
                throw FlowParseError.invalidHeaderValue(path: path, key: "env", detail: "expected mapping")
            }
            for (k, v) in envMap {
                env[k] = stringifyScalar(v)
            }
        }
        return FlowHeader(appId: appId, name: name, tags: tags, books: books, storage: storage, env: env)
    }

    private static func parseBooksFilter(_ raw: Any, path: String) throws -> BooksFilter {
        guard let dict = raw as? [String: Any] else {
            throw FlowParseError.invalidHeaderValue(path: path, key: "books", detail: "expected mapping")
        }
        for key in dict.keys where !allowedBooksKeys.contains(key) {
            throw FlowParseError.invalidHeaderValue(path: path, key: "books", detail: "unknown key '\(key)'")
        }
        let formats: [BookFormat]? = try dict["formats"].map { rawFormats in
            let items = try parseStringList(rawFormats, key: "books.formats", path: path) ?? []
            return try items.map { item in
                guard let fmt = BookFormat.parse(item) else {
                    throw FlowParseError.invalidHeaderValue(
                        path: path,
                        key: "books.formats",
                        detail: "unknown format '\(item)'"
                    )
                }
                return fmt
            }
        }
        var tiers: [String] = []
        if let single = dict["tier"] {
            tiers.append(contentsOf: try parseStringList(single, key: "books.tier", path: path) ?? [])
        }
        if let multi = dict["tiers"] {
            tiers.append(contentsOf: try parseStringList(multi, key: "books.tiers", path: path) ?? [])
        }
        let tags = try parseStringList(dict["tags"], key: "books.tags", path: path)
        let excludeTags = try parseStringList(dict["excludeTags"], key: "books.excludeTags", path: path)
        let ids = try parseStringList(dict["ids"], key: "books.ids", path: path)
        return BooksFilter(
            formats: formats,
            tiers: tiers.isEmpty ? nil : tiers,
            tags: tags,
            excludeTags: excludeTags,
            ids: ids
        )
    }

    // MARK: - Step Parsing

    private static func parseStepList(_ list: [Any], path: String) throws -> [FlowStep] {
        var result: [FlowStep] = []
        for (idx, entry) in list.enumerated() {
            result.append(try parseStep(entry, index: idx, path: path))
        }
        return result
    }

    private static func parseStep(_ entry: Any, index: Int, path: String) throws -> FlowStep {
        let name: String
        let value: Any?
        if let bare = entry as? String {
            name = bare
            value = nil
        } else if let dict = entry as? [String: Any], dict.count == 1, let first = dict.first {
            name = first.key
            value = first.value
        } else {
            throw FlowParseError.invalidStep(
                path: path,
                stepIndex: index,
                step: "<entry>",
                detail: "Each step must be a step name string or a single-key YAML mapping"
            )
        }

        let (kind, when) = try decodeStep(name: name, value: value, index: index, path: path)
        return FlowStep(index: index, kind: kind, when: when, rawName: name)
    }

    private static func decodeStep(
        name: String,
        value: Any?,
        index: Int,
        path: String
    ) throws -> (FlowStepKind, FlowCondition?) {
        switch name {
        case "launchApp":
            return try parseLaunchApp(value, index: index, path: path)
        case "stopApp":
            return try parseStopApp(value, index: index, path: path)
        case "tapOn", "doubleTapOn", "longPressOn":
            let (selector, timeout, when) = try parseSelectorStep(value, step: name, index: index, path: path)
            switch name {
            case "tapOn": return (.tapOn(selector: selector, timeout: timeout), when)
            case "doubleTapOn": return (.doubleTapOn(selector: selector, timeout: timeout), when)
            default: return (.longPressOn(selector: selector, timeout: timeout), when)
            }
        case "inputText":
            return try parseInputText(value, index: index, path: path)
        case "eraseText":
            return try parseEraseText(value, index: index, path: path)
        case "pressKey":
            return try parsePressKey(value, index: index, path: path)
        case "assertVisible":
            let (selector, timeout, when) = try parseSelectorStep(value, step: name, index: index, path: path)
            return (.assertVisible(selector: selector, timeout: timeout), when)
        case "assertNotVisible":
            let (selector, timeout, when) = try parseSelectorStep(value, step: name, index: index, path: path)
            return (.assertNotVisible(selector: selector, timeout: timeout), when)
        case "extendedWaitUntil":
            return try parseExtendedWaitUntil(value, index: index, path: path)
        case "scroll":
            return try parseScroll(value, index: index, path: path)
        case "scrollUntilVisible":
            return try parseScrollUntilVisible(value, index: index, path: path)
        case "runFlow":
            return try parseRunFlow(value, index: index, path: path)
        case "repeat":
            return try parseRepeat(value, index: index, path: path)
        case "takeScreenshot":
            return try parseTakeScreenshot(value, index: index, path: path)
        case "openBook":
            return try parseOpenBook(value, index: index, path: path)
        case "openURL":
            return try parseOpenURL(value, index: index, path: path)
        case "linkVault":
            return try parseLinkVault(value, index: index, path: path)
        case "selectQuote":
            return try parseSelectQuote(value, index: index, path: path)
        case "waitForSignal":
            return try parseWaitForSignal(value, index: index, path: path)
        case "assertSidecar":
            return try parseAssertSidecar(value, index: index, path: path)
        case "assertState":
            return try parseAssertState(value, index: index, path: path)
        case "assertSyncServer":
            return try parseAssertSyncServer(value, index: index, path: path)
        case "assertBookUnchanged":
            return try parseAssertBookUnchanged(value, index: index, path: path)
        case "editBookFile":
            return try parseEditBookFile(value, index: index, path: path)
        case "setAppearance":
            return try parseSetAppearance(value, index: index, path: path)
        case "recordMetrics":
            return try parseRecordMetrics(value, index: index, path: path)
        case "sampleMemory":
            return try parseSampleMemory(value, index: index, path: path)
        case "checkLeaks":
            return try parseCheckLeaks(value, index: index, path: path)
        default:
            throw FlowParseError.unknownStep(path: path, stepIndex: index, name: name)
        }
    }

    // MARK: - Individual Step Parsers

    private static func parseLaunchApp(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        guard let value else {
            return (.launchApp(clearState: false, arguments: [], env: [:]), nil)
        }
        let dict = try expectDict(value, step: "launchApp", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["clearState", "arguments", "env", "when"], step: "launchApp", index: index, path: path)
        let clearState = (dict["clearState"] as? Bool) ?? false
        let args = (dict["arguments"] as? [Any])?.map(stringifyScalar) ?? []
        var env: [String: String] = [:]
        if let rawEnv = dict["env"] as? [String: Any] {
            for (k, v) in rawEnv { env[k] = stringifyScalar(v) }
        }
        let when = try dict["when"].map { try parseCondition($0, step: "launchApp", index: index, path: path) }
        return (.launchApp(clearState: clearState, arguments: args, env: env), when)
    }

    private static func parseStopApp(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        guard let value else {
            return (.stopApp(checkLeaks: nil), nil)
        }
        let dict = try expectDict(value, step: "stopApp", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["checkLeaks", "when"], step: "stopApp", index: index, path: path)
        let checkLeaks = dict["checkLeaks"] as? Bool
        let when = try dict["when"].map { try parseCondition($0, step: "stopApp", index: index, path: path) }
        return (.stopApp(checkLeaks: checkLeaks), when)
    }

    private static func parseSelectorStep(
        _ value: Any?,
        step: String,
        index: Int,
        path: String
    ) throws -> (Selector, Double?, FlowCondition?) {
        guard let value else {
            throw FlowParseError.invalidStep(path: path, stepIndex: index, step: step, detail: "Missing selector")
        }
        if let text = value as? String {
            return (Selector(text: text), nil, nil)
        }
        let dict = try expectDict(value, step: step, index: index, path: path)
        let allowed = allowedSelectorKeys.union(["timeout", "when"])
        try rejectUnknownKeys(dict, allowed: allowed, step: step, index: index, path: path)
        let timeout = parseDouble(dict["timeout"])
        let when = try dict["when"].map { try parseCondition($0, step: step, index: index, path: path) }
        let selector = try parseSelectorDict(dict, step: step, index: index, path: path)
        return (selector, timeout, when)
    }

    private static func parseInputText(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        if let str = value as? String {
            return (.inputText(str), nil)
        }
        let dict = try expectDict(value, step: "inputText", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["text", "when"], step: "inputText", index: index, path: path)
        guard let text = dict["text"].map(stringifyScalar) else {
            throw FlowParseError.invalidStep(path: path, stepIndex: index, step: "inputText", detail: "Missing 'text'")
        }
        let when = try dict["when"].map { try parseCondition($0, step: "inputText", index: index, path: path) }
        return (.inputText(text), when)
    }

    private static func parseEraseText(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        guard let value else { return (.eraseText(count: nil), nil) }
        if let count = parseInt(value) {
            return (.eraseText(count: count), nil)
        }
        let dict = try expectDict(value, step: "eraseText", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["charactersToErase", "count", "when"], step: "eraseText", index: index, path: path)
        let count = parseInt(dict["charactersToErase"]) ?? parseInt(dict["count"])
        let when = try dict["when"].map { try parseCondition($0, step: "eraseText", index: index, path: path) }
        return (.eraseText(count: count), when)
    }

    private static func parsePressKey(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        if let key = value as? String {
            return (.pressKey(key: key, modifiers: [], count: 1), nil)
        }
        let dict = try expectDict(value, step: "pressKey", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["key", "modifiers", "count", "when"], step: "pressKey", index: index, path: path)
        guard let key = dict["key"].map(stringifyScalar), !key.isEmpty else {
            throw FlowParseError.invalidStep(path: path, stepIndex: index, step: "pressKey", detail: "Missing 'key'")
        }
        let rawMods = try parseStepStringList(dict["modifiers"], step: "pressKey", key: "modifiers", index: index, path: path) ?? []
        let modifiers: [KeyModifier] = try rawMods.map { raw in
            guard let parsed = KeyModifier.parse(raw) else {
                throw FlowParseError.invalidStep(
                    path: path,
                    stepIndex: index,
                    step: "pressKey",
                    detail: "Unknown modifier '\(raw)' (expected cmd, shift, opt, or ctrl)"
                )
            }
            return parsed
        }
        let count = parseInt(dict["count"]) ?? 1
        let when = try dict["when"].map { try parseCondition($0, step: "pressKey", index: index, path: path) }
        return (.pressKey(key: key, modifiers: modifiers, count: max(1, count)), when)
    }

    private static func parseExtendedWaitUntil(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        let dict = try expectDict(value, step: "extendedWaitUntil", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["visible", "notVisible", "timeout", "when"], step: "extendedWaitUntil", index: index, path: path)
        let visible = try dict["visible"].map { try parseSelectorAny($0, step: "extendedWaitUntil", index: index, path: path) }
        let notVisible = try dict["notVisible"].map { try parseSelectorAny($0, step: "extendedWaitUntil", index: index, path: path) }
        guard visible != nil || notVisible != nil else {
            throw FlowParseError.invalidStep(
                path: path,
                stepIndex: index,
                step: "extendedWaitUntil",
                detail: "Expected 'visible' or 'notVisible'"
            )
        }
        // Maestro specifies timeout in ms when >= 1000 or seconds? Support seconds or ms cleanly:
        // In Reader flows, timeout is in seconds (spec §7.5.4: "default 10 s, timeout: to change").
        let timeout = parseDouble(dict["timeout"]) ?? 10.0
        let when = try dict["when"].map { try parseCondition($0, step: "extendedWaitUntil", index: index, path: path) }
        return (.extendedWaitUntil(visible: visible, notVisible: notVisible, timeout: timeout), when)
    }

    private static func parseScroll(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        guard let value else { return (.scroll(direction: .down, times: 1, target: nil), nil) }
        if let dirRaw = value as? String, let dir = ScrollDirection(rawValue: dirRaw.lowercased()) {
            return (.scroll(direction: dir, times: 1, target: nil), nil)
        }
        let dict = try expectDict(value, step: "scroll", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["direction", "times", "target", "when"], step: "scroll", index: index, path: path)
        let direction: ScrollDirection
        if let raw = dict["direction"] as? String {
            guard let parsed = ScrollDirection(rawValue: raw.lowercased()) else {
                throw FlowParseError.invalidStep(path: path, stepIndex: index, step: "scroll", detail: "Unknown direction '\(raw)'")
            }
            direction = parsed
        } else {
            direction = .down
        }
        let times = max(1, parseInt(dict["times"]) ?? 1)
        let target = try dict["target"].map { try parseSelectorAny($0, step: "scroll", index: index, path: path) }
        let when = try dict["when"].map { try parseCondition($0, step: "scroll", index: index, path: path) }
        return (.scroll(direction: direction, times: times, target: target), when)
    }

    private static func parseScrollUntilVisible(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        let dict = try expectDict(value, step: "scrollUntilVisible", index: index, path: path)
        try rejectUnknownKeys(
            dict,
            allowed: ["element", "direction", "timeout", "maxAttempts", "when"],
            step: "scrollUntilVisible",
            index: index,
            path: path
        )
        guard let rawElement = dict["element"] else {
            throw FlowParseError.invalidStep(path: path, stepIndex: index, step: "scrollUntilVisible", detail: "Missing 'element'")
        }
        let element = try parseSelectorAny(rawElement, step: "scrollUntilVisible", index: index, path: path)
        let direction: ScrollDirection
        if let rawDir = dict["direction"] as? String {
            guard let parsed = ScrollDirection(rawValue: rawDir.lowercased()) else {
                throw FlowParseError.invalidStep(path: path, stepIndex: index, step: "scrollUntilVisible", detail: "Unknown direction '\(rawDir)'")
            }
            direction = parsed
        } else {
            direction = .down
        }
        let timeout = parseDouble(dict["timeout"]) ?? 10.0
        let maxAttempts = max(1, parseInt(dict["maxAttempts"]) ?? 20)
        let when = try dict["when"].map { try parseCondition($0, step: "scrollUntilVisible", index: index, path: path) }
        return (.scrollUntilVisible(element: element, direction: direction, timeout: timeout, maxAttempts: maxAttempts), when)
    }

    private static func parseRunFlow(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        if let file = value as? String {
            return (.runFlow(file: file, inlineSteps: nil, env: [:]), nil)
        }
        let dict = try expectDict(value, step: "runFlow", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["file", "commands", "when", "env"], step: "runFlow", index: index, path: path)
        let file = dict["file"] as? String
        let inlineSteps: [FlowStep]? = try (dict["commands"] as? [Any]).map { try parseStepList($0, path: path) }
        guard file != nil || inlineSteps != nil else {
            throw FlowParseError.invalidStep(path: path, stepIndex: index, step: "runFlow", detail: "Expected 'file' or 'commands'")
        }
        var env: [String: String] = [:]
        if let rawEnv = dict["env"] as? [String: Any] {
            for (k, v) in rawEnv { env[k] = stringifyScalar(v) }
        }
        let when = try dict["when"].map { try parseCondition($0, step: "runFlow", index: index, path: path) }
        return (.runFlow(file: file, inlineSteps: inlineSteps, env: env), when)
    }

    private static func parseRepeat(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        let dict = try expectDict(value, step: "repeat", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["times", "while", "maxIterations", "commands", "when"], step: "repeat", index: index, path: path)
        let times = parseInt(dict["times"])
        let timesExpr: String? = (times == nil) ? (dict["times"] as? String) : nil
        let whileCond: RepeatWhileCondition? = try dict["while"].map { rawWhile in
            let wDict = try expectDict(rawWhile, step: "repeat.while", index: index, path: path)
            try rejectUnknownKeys(wDict, allowed: ["visible", "notVisible", "true"], step: "repeat.while", index: index, path: path)
            let vis = try wDict["visible"].map { try parseSelectorAny($0, step: "repeat.while", index: index, path: path) }
            let notVis = try wDict["notVisible"].map { try parseSelectorAny($0, step: "repeat.while", index: index, path: path) }
            let isTrue = wDict["true"].map(stringifyScalar)
            return RepeatWhileCondition(visible: vis, notVisible: notVis, isTrue: isTrue)
        }
        guard times != nil || timesExpr != nil || whileCond != nil else {
            throw FlowParseError.invalidStep(path: path, stepIndex: index, step: "repeat", detail: "Expected 'times' or 'while'")
        }
        guard let rawCommands = dict["commands"] as? [Any] else {
            throw FlowParseError.invalidStep(path: path, stepIndex: index, step: "repeat", detail: "Missing 'commands' list")
        }
        let commands = try parseStepList(rawCommands, path: path)
        let maxIterations = max(1, parseInt(dict["maxIterations"]) ?? 1000)
        let when = try dict["when"].map { try parseCondition($0, step: "repeat", index: index, path: path) }
        return (.repeatSteps(times: times, timesExpression: timesExpr, whileCondition: whileCond, maxIterations: maxIterations, commands: commands), when)
    }

    private static func parseTakeScreenshot(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        if let name = value as? String {
            return (.takeScreenshot(name: name, window: nil), nil)
        }
        let dict = try expectDict(value, step: "takeScreenshot", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["name", "window", "when"], step: "takeScreenshot", index: index, path: path)
        guard let name = dict["name"].map(stringifyScalar), !name.isEmpty else {
            throw FlowParseError.invalidStep(path: path, stepIndex: index, step: "takeScreenshot", detail: "Missing 'name'")
        }
        let window = dict["window"] as? String
        let when = try dict["when"].map { try parseCondition($0, step: "takeScreenshot", index: index, path: path) }
        return (.takeScreenshot(name: name, window: window), when)
    }

    private static func parseOpenBook(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        guard let value else { return (.openBook(path: nil, bookId: nil, expectError: false, timeout: nil), nil) }
        if let bookPath = value as? String {
            return (.openBook(path: bookPath, bookId: nil, expectError: false, timeout: nil), nil)
        }
        let dict = try expectDict(value, step: "openBook", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["path", "book", "bookId", "expectError", "timeout", "when"], step: "openBook", index: index, path: path)
        let bookPath = (dict["path"] ?? dict["book"]).map(stringifyScalar)
        let bookId = dict["bookId"].map(stringifyScalar)
        let expectError = (dict["expectError"] as? Bool) ?? false
        let timeout = parseDouble(dict["timeout"])
        let when = try dict["when"].map { try parseCondition($0, step: "openBook", index: index, path: path) }
        return (.openBook(path: bookPath, bookId: bookId, expectError: expectError, timeout: timeout), when)
    }

    private static func parseOpenURL(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        if let url = value as? String {
            return (.openURL(url: url, timeout: nil), nil)
        }
        let dict = try expectDict(value, step: "openURL", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["url", "timeout", "when"], step: "openURL", index: index, path: path)
        guard let url = dict["url"].map(stringifyScalar), !url.isEmpty else {
            throw FlowParseError.invalidStep(path: path, stepIndex: index, step: "openURL", detail: "Missing 'url'")
        }
        let timeout = parseDouble(dict["timeout"])
        let when = try dict["when"].map { try parseCondition($0, step: "openURL", index: index, path: path) }
        return (.openURL(url: url, timeout: timeout), when)
    }

    private static func parseLinkVault(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        guard let value else { return (.linkVault(path: nil), nil) }
        if let vaultPath = value as? String {
            return (.linkVault(path: vaultPath), nil)
        }
        let dict = try expectDict(value, step: "linkVault", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["path", "when"], step: "linkVault", index: index, path: path)
        let when = try dict["when"].map { try parseCondition($0, step: "linkVault", index: index, path: path) }
        return (.linkVault(path: dict["path"].map(stringifyScalar)), when)
    }

    private static func parseSelectQuote(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        if let quote = value as? String {
            return (.selectQuote(quote: quote, prefix: nil, suffix: nil, occurrence: nil, timeout: nil), nil)
        }
        let dict = try expectDict(value, step: "selectQuote", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["quote", "prefix", "suffix", "occurrence", "timeout", "when"], step: "selectQuote", index: index, path: path)
        guard let quote = dict["quote"].map(stringifyScalar), !quote.isEmpty else {
            throw FlowParseError.invalidStep(path: path, stepIndex: index, step: "selectQuote", detail: "Missing 'quote'")
        }
        let prefix = dict["prefix"].map(stringifyScalar)
        let suffix = dict["suffix"].map(stringifyScalar)
        let occurrence = parseInt(dict["occurrence"])
        let timeout = parseDouble(dict["timeout"])
        let when = try dict["when"].map { try parseCondition($0, step: "selectQuote", index: index, path: path) }
        return (.selectQuote(quote: quote, prefix: prefix, suffix: suffix, occurrence: occurrence, timeout: timeout), when)
    }

    private static func parseWaitForSignal(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        if let sig = value as? String {
            return (.waitForSignal(name: sig, timeout: nil), nil)
        }
        let dict = try expectDict(value, step: "waitForSignal", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["signal", "name", "timeout", "when"], step: "waitForSignal", index: index, path: path)
        guard let name = (dict["signal"] ?? dict["name"]).map(stringifyScalar), !name.isEmpty else {
            throw FlowParseError.invalidStep(path: path, stepIndex: index, step: "waitForSignal", detail: "Missing 'signal' or 'name'")
        }
        let timeout = parseDouble(dict["timeout"])
        let when = try dict["when"].map { try parseCondition($0, step: "waitForSignal", index: index, path: path) }
        return (.waitForSignal(name: name, timeout: timeout), when)
    }

    private static func parseAssertSidecar(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        let dict = try expectDict(value, step: "assertSidecar", index: index, path: path)
        try rejectUnknownKeys(
            dict,
            allowed: [
                "highlights", "notes", "words", "marks", "bookmarks",
                "highlightColor", "quote", "noteBody", "word", "bookmarkTitle",
                "path", "exists", "when",
            ],
            step: "assertSidecar",
            index: index,
            path: path
        )
        let assertion = SidecarAssertion(
            highlights: parseInt(dict["highlights"]),
            notes: parseInt(dict["notes"]),
            words: parseInt(dict["words"]),
            marks: parseInt(dict["marks"]),
            bookmarks: parseInt(dict["bookmarks"]),
            highlightColor: parseInt(dict["highlightColor"]),
            quote: dict["quote"].map(stringifyScalar),
            noteBody: dict["noteBody"].map(stringifyScalar),
            word: dict["word"].map(stringifyScalar),
            bookmarkTitle: dict["bookmarkTitle"].map(stringifyScalar),
            path: dict["path"].map(stringifyScalar),
            exists: dict["exists"] as? Bool
        )
        let when = try dict["when"].map { try parseCondition($0, step: "assertSidecar", index: index, path: path) }
        return (.assertSidecar(assertion), when)
    }

    private static func parseAssertState(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        let dict = try expectDict(value, step: "assertState", index: index, path: path)
        try rejectUnknownKeys(
            dict,
            allowed: [
                "windows", "documents", "kind", "page", "pageCount",
                "highlights", "notes", "words", "marks", "bookmarks",
                "storageMode", "isDirty", "error", "appearance",
                "panes", "activePane", "ttsStatus", "syncState", "needsReanchor", "notice",
                "timeout", "when",
            ],
            step: "assertState",
            index: index,
            path: path
        )
        let appearance: AppearanceMode? = try dict["appearance"].map { raw in
            let str = stringifyScalar(raw).lowercased()
            guard let mode = AppearanceMode(rawValue: str) else {
                throw FlowParseError.invalidStep(path: path, stepIndex: index, step: "assertState", detail: "Unknown appearance '\(str)'")
            }
            return mode
        }
        let assertion = StateAssertion(
            windows: parseInt(dict["windows"]),
            documents: parseInt(dict["documents"]),
            kind: dict["kind"].map(stringifyScalar),
            page: parseInt(dict["page"]),
            pageCount: parseInt(dict["pageCount"]),
            highlights: parseInt(dict["highlights"]),
            notes: parseInt(dict["notes"]),
            words: parseInt(dict["words"]),
            marks: parseInt(dict["marks"]),
            bookmarks: parseInt(dict["bookmarks"]),
            storageMode: dict["storageMode"].map(stringifyScalar),
            isDirty: dict["isDirty"] as? Bool,
            error: dict["error"].map(stringifyScalar),
            appearance: appearance,
            panes: parseInt(dict["panes"]),
            activePane: parseInt(dict["activePane"]),
            ttsStatus: dict["ttsStatus"].map(stringifyScalar),
            syncState: dict["syncState"].map(stringifyScalar),
            needsReanchor: dict["needsReanchor"] as? Bool,
            notice: dict["notice"].map(stringifyScalar)
        )
        let timeout = parseDouble(dict["timeout"])
        let when = try dict["when"].map { try parseCondition($0, step: "assertState", index: index, path: path) }
        return (.assertState(assertion, timeout: timeout), when)
    }

    private static func parseAssertSyncServer(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        let dict = try expectDict(value, step: "assertSyncServer", index: index, path: path)
        try rejectUnknownKeys(
            dict,
            allowed: [
                "url", "minRecords", "minBooks", "minDevices", "minSeq", "minBlobs",
                "minHighlights", "highlightQuoteContains",
                "maxValidationFailures", "timeout", "when",
            ],
            step: "assertSyncServer",
            index: index,
            path: path
        )
        let assertion = SyncServerAssertion(
            url: dict["url"].map(stringifyScalar),
            minRecords: parseInt(dict["minRecords"]),
            minBooks: parseInt(dict["minBooks"]),
            minDevices: parseInt(dict["minDevices"]),
            minSeq: parseInt(dict["minSeq"]),
            minBlobs: parseInt(dict["minBlobs"]),
            minHighlights: parseInt(dict["minHighlights"]),
            highlightQuoteContains: dict["highlightQuoteContains"].map(stringifyScalar),
            maxValidationFailures: parseInt(dict["maxValidationFailures"]) ?? 0
        )
        let timeout = parseDouble(dict["timeout"])
        let when = try dict["when"].map { try parseCondition($0, step: "assertSyncServer", index: index, path: path) }
        return (.assertSyncServer(assertion, timeout: timeout), when)
    }

    private static func parseAssertBookUnchanged(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        guard let value else { return (.assertBookUnchanged, nil) }
        let dict = try expectDict(value, step: "assertBookUnchanged", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["when"], step: "assertBookUnchanged", index: index, path: path)
        let when = try dict["when"].map { try parseCondition($0, step: "assertBookUnchanged", index: index, path: path) }
        return (.assertBookUnchanged, when)
    }

    private static func parseEditBookFile(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        let dict = try expectDict(value, step: "editBookFile", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["variant", "replaceWith", "append", "replace", "with", "path", "when"], step: "editBookFile", index: index, path: path)
        let targetPath = dict["path"].map(stringifyScalar)
        let when = try dict["when"].map { try parseCondition($0, step: "editBookFile", index: index, path: path) }
        if let variant = dict["variant"].map(stringifyScalar) {
            return (.editBookFile(operation: .variant(variant), path: targetPath), when)
        }
        if let replaceWith = dict["replaceWith"].map(stringifyScalar) {
            return (.editBookFile(operation: .replaceWith(replaceWith), path: targetPath), when)
        }
        if let appendText = dict["append"].map(stringifyScalar) {
            return (.editBookFile(operation: .append(appendText), path: targetPath), when)
        }
        if let target = dict["replace"].map(stringifyScalar), let replacement = dict["with"].map(stringifyScalar) {
            return (.editBookFile(operation: .replaceText(target: target, replacement: replacement), path: targetPath), when)
        }
        throw FlowParseError.invalidStep(
            path: path,
            stepIndex: index,
            step: "editBookFile",
            detail: "Expected 'variant', 'replaceWith', 'append', or 'replace'+'with'"
        )
    }

    private static func parseSetAppearance(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        if let raw = value as? String {
            guard let mode = AppearanceMode(rawValue: raw.lowercased()) else {
                throw FlowParseError.invalidStep(path: path, stepIndex: index, step: "setAppearance", detail: "Expected 'light' or 'dark', got '\(raw)'")
            }
            return (.setAppearance(mode), nil)
        }
        let dict = try expectDict(value, step: "setAppearance", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["mode", "when"], step: "setAppearance", index: index, path: path)
        guard let raw = dict["mode"].map(stringifyScalar), let mode = AppearanceMode(rawValue: raw.lowercased()) else {
            throw FlowParseError.invalidStep(path: path, stepIndex: index, step: "setAppearance", detail: "Expected 'mode: light' or 'mode: dark'")
        }
        let when = try dict["when"].map { try parseCondition($0, step: "setAppearance", index: index, path: path) }
        return (.setAppearance(mode), when)
    }

    private static func parseRecordMetrics(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        if let name = value as? String {
            return (.recordMetrics(name: name), nil)
        }
        let dict = try expectDict(value, step: "recordMetrics", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["name", "when"], step: "recordMetrics", index: index, path: path)
        guard let name = dict["name"].map(stringifyScalar), !name.isEmpty else {
            throw FlowParseError.invalidStep(path: path, stepIndex: index, step: "recordMetrics", detail: "Missing 'name'")
        }
        let when = try dict["when"].map { try parseCondition($0, step: "recordMetrics", index: index, path: path) }
        return (.recordMetrics(name: name), when)
    }

    private static func parseSampleMemory(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        guard let value else { return (.sampleMemory(label: nil), nil) }
        if let label = value as? String {
            return (.sampleMemory(label: label), nil)
        }
        let dict = try expectDict(value, step: "sampleMemory", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["label", "when"], step: "sampleMemory", index: index, path: path)
        let when = try dict["when"].map { try parseCondition($0, step: "sampleMemory", index: index, path: path) }
        return (.sampleMemory(label: dict["label"].map(stringifyScalar)), when)
    }

    private static func parseCheckLeaks(_ value: Any?, index: Int, path: String) throws -> (FlowStepKind, FlowCondition?) {
        guard let value else { return (.checkLeaks(allowlistPath: nil), nil) }
        let dict = try expectDict(value, step: "checkLeaks", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: ["allowlist", "when"], step: "checkLeaks", index: index, path: path)
        let when = try dict["when"].map { try parseCondition($0, step: "checkLeaks", index: index, path: path) }
        return (.checkLeaks(allowlistPath: dict["allowlist"].map(stringifyScalar)), when)
    }

    // MARK: - Selectors & Conditions

    private static func parseSelectorAny(_ raw: Any, step: String, index: Int, path: String) throws -> Selector {
        if let text = raw as? String {
            return Selector(text: text)
        }
        let dict = try expectDict(raw, step: step, index: index, path: path)
        try rejectUnknownKeys(dict, allowed: allowedSelectorKeys, step: step, index: index, path: path)
        return try parseSelectorDict(dict, step: step, index: index, path: path)
    }

    private static func parseSelectorDict(_ dict: [String: Any], step: String, index: Int, path: String) throws -> Selector {
        let childOf = try dict["childOf"].map { try parseSelectorAny($0, step: "\(step).childOf", index: index, path: path) }
        let menu = try parseStepStringList(dict["menu"], step: step, key: "menu", index: index, path: path)
        let web = try dict["web"].map { try parseWebSelector($0, step: step, index: index, path: path) }
        let selector = Selector(
            text: dict["text"].map(stringifyScalar),
            id: dict["id"].map(stringifyScalar),
            index: parseInt(dict["index"]),
            childOf: childOf,
            window: dict["window"].map(stringifyScalar),
            menu: menu,
            web: web,
            role: dict["role"].map(stringifyScalar),
            enabled: dict["enabled"] as? Bool,
            focused: dict["focused"] as? Bool,
            optional: (dict["optional"] as? Bool) ?? false
        )
        if selector.isEmpty {
            throw FlowParseError.invalidStep(
                path: path,
                stepIndex: index,
                step: step,
                detail: "Selector must specify at least one matcher (text, id, menu, web, childOf, role, enabled, or focused)"
            )
        }
        return selector
    }

    private static func parseWebSelector(_ raw: Any, step: String, index: Int, path: String) throws -> WebSelector {
        if let script = raw as? String {
            return WebSelector(script: script)
        }
        let dict = try expectDict(raw, step: "\(step).web", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: allowedWebKeys, step: "\(step).web", index: index, path: path)
        let equals = dict["equals"].map { WireJSON(anyToJSONValue($0)) }
        return WebSelector(
            highlights: parseInt(dict["highlights"]),
            selector: dict["selector"].map(stringifyScalar),
            count: parseInt(dict["count"]),
            text: dict["text"].map(stringifyScalar),
            script: dict["script"].map(stringifyScalar),
            equals: equals
        )
    }

    private static func parseCondition(_ raw: Any, step: String, index: Int, path: String) throws -> FlowCondition {
        let dict = try expectDict(raw, step: "\(step).when", index: index, path: path)
        try rejectUnknownKeys(dict, allowed: allowedWhenKeys, step: "\(step).when", index: index, path: path)
        let formats: [BookFormat]? = try dict["format"].map { rawFmt in
            let items = try parseStepStringList(rawFmt, step: step, key: "when.format", index: index, path: path) ?? []
            return try items.map { item in
                guard let parsed = BookFormat.parse(item) else {
                    throw FlowParseError.invalidStep(path: path, stepIndex: index, step: step, detail: "Unknown format '\(item)' in when")
                }
                return parsed
            }
        }
        let storages: [StorageMode]? = try dict["storage"].map { rawStorage in
            let items = try parseStepStringList(rawStorage, step: step, key: "when.storage", index: index, path: path) ?? []
            return try items.map { item in
                guard let parsed = StorageMode.parse(item) else {
                    throw FlowParseError.invalidStep(path: path, stepIndex: index, step: step, detail: "Unknown storage '\(item)' in when")
                }
                return parsed
            }
        }
        let visible = try dict["visible"].map { try parseSelectorAny($0, step: "\(step).when.visible", index: index, path: path) }
        let notVisible = try dict["notVisible"].map { try parseSelectorAny($0, step: "\(step).when.notVisible", index: index, path: path) }
        let isTrue = dict["true"].map(stringifyScalar)
        let platform = dict["platform"].map(stringifyScalar)
        return FlowCondition(
            formats: formats,
            storages: storages,
            visible: visible,
            notVisible: notVisible,
            isTrue: isTrue,
            platform: platform
        )
    }

    // MARK: - Helpers

    private static func expectDict(_ value: Any?, step: String, index: Int, path: String) throws -> [String: Any] {
        guard let dict = value as? [String: Any] else {
            throw FlowParseError.invalidStep(path: path, stepIndex: index, step: step, detail: "Expected YAML mapping")
        }
        return dict
    }

    private static func rejectUnknownKeys(
        _ dict: [String: Any],
        allowed: Set<String>,
        step: String,
        index: Int,
        path: String
    ) throws {
        for key in dict.keys.sorted() where !allowed.contains(key) {
            throw FlowParseError.unknownStepKey(path: path, stepIndex: index, step: step, key: key)
        }
    }

    private static func parseStringList(_ raw: Any?, key: String, path: String) throws -> [String]? {
        guard let raw else { return nil }
        if let str = raw as? String { return [str] }
        if let arr = raw as? [Any] { return arr.map(stringifyScalar) }
        throw FlowParseError.invalidHeaderValue(path: path, key: key, detail: "expected string or list")
    }

    private static func parseStepStringList(
        _ raw: Any?,
        step: String,
        key: String,
        index: Int,
        path: String
    ) throws -> [String]? {
        guard let raw else { return nil }
        if let str = raw as? String { return [str] }
        if let arr = raw as? [Any] { return arr.map(stringifyScalar) }
        throw FlowParseError.invalidStep(path: path, stepIndex: index, step: step, detail: "'\(key)' must be a string or list")
    }

    private static func parseInt(_ raw: Any?) -> Int? {
        if let intVal = raw as? Int { return intVal }
        if let dblVal = raw as? Double, dblVal.rounded() == dblVal { return Int(dblVal) }
        if let str = raw as? String { return Int(str) }
        return nil
    }

    private static func parseDouble(_ raw: Any?) -> Double? {
        if let dbl = raw as? Double { return dbl }
        if let intVal = raw as? Int { return Double(intVal) }
        if let str = raw as? String { return Double(str) }
        return nil
    }

    private static func stringifyScalar(_ raw: Any) -> String {
        if let str = raw as? String { return str }
        if let intVal = raw as? Int { return String(intVal) }
        if let dblVal = raw as? Double { return String(dblVal) }
        if let boolVal = raw as? Bool { return boolVal ? "true" : "false" }
        return String(describing: raw)
    }

    private static func anyToJSONValue(_ raw: Any) -> JSONValue {
        if let flag = raw as? Bool { return .bool(flag) }
        if let intVal = raw as? Int { return .number(Double(intVal)) }
        if let dblVal = raw as? Double { return .number(dblVal) }
        if let str = raw as? String { return .string(str) }
        if let arr = raw as? [Any] { return .array(arr.map(anyToJSONValue)) }
        if let dict = raw as? [String: Any] { return .object(dict.mapValues(anyToJSONValue)) }
        return .null
    }
}
