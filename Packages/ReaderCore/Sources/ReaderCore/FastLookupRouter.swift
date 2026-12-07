import Foundation

public struct WordDefinitionResult: Equatable, Sendable {
    public var partOfSpeech: String
    public var definition: String
    public var inContext: String

    public init(partOfSpeech: String = "", definition: String, inContext: String = "") {
        self.partOfSpeech = partOfSpeech
        self.definition = definition
        self.inContext = inContext
    }
}

public enum WordLookupParser {
    public static func prompt(word: String, sentence: String, bookTitle: String?, section: String?) -> String {
        var lines = [
            "Define the word \"\(word)\" concisely like the macOS Preview dictionary popup.",
            "Return ONLY a JSON object with keys: \"partOfSpeech\" (e.g. noun, verb, adjective), \"definition\" (1 clear, concise sentence), and \"inContext\" (1 short plain-language sentence explaining what it means in the passage below).",
        ]
        if let bookTitle, !bookTitle.isEmpty {
            lines.append("Book: \(bookTitle)")
        }
        if let section, !section.isEmpty {
            lines.append("Section: \(section)")
        }
        if !sentence.isEmpty {
            lines.append("Sentence: \"\(sentence)\"")
        }
        return lines.joined(separator: "\n")
    }

    public static func parse(_ raw: String) -> WordDefinitionResult {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let jsonObj = extractJSON(trimmed) {
            let pos = (jsonObj["partOfSpeech"]?.string ?? jsonObj["part_of_speech"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let def = (jsonObj["definition"]?.string ?? jsonObj["meaning"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let ctx = (jsonObj["inContext"]?.string ?? jsonObj["in_context"]?.string ?? jsonObj["explanation"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !def.isEmpty || !ctx.isEmpty {
                return WordDefinitionResult(partOfSpeech: pos, definition: def.isEmpty ? ctx : def, inContext: ctx)
            }
        }
        // Fallback: split first sentence as definition, remainder as context if multi-paragraph.
        let paragraphs = trimmed
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if paragraphs.count >= 2 {
            return WordDefinitionResult(definition: paragraphs[0], inContext: paragraphs.dropFirst().joined(separator: " "))
        }
        return WordDefinitionResult(definition: trimmed, inContext: "")
    }

    private static func extractJSON(_ text: String) -> [String: JSONValue]? {
        if let parsed = JSONValue.parse(text)?.object { return parsed }
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        return JSONValue.parse(String(text[start...end]))?.object
    }
}

public struct FastLookupCandidate: Equatable, Sendable {
    public var provider: ProviderID
    public var executable: String
    public var model: String
    public var label: String

    public init(provider: ProviderID, executable: String, model: String, label: String) {
        self.provider = provider
        self.executable = executable
        self.model = model
        self.label = label
    }
}

public struct FastLookupProviderStatus: Equatable, Sendable, Identifiable {
    public var id: ProviderID { provider }
    public var provider: ProviderID
    public var label: String
    public var model: String
    public var averageLatencySeconds: TimeInterval?
    public var cooldownUntil: Date?

    public init(
        provider: ProviderID,
        label: String,
        model: String,
        averageLatencySeconds: TimeInterval? = nil,
        cooldownUntil: Date? = nil
    ) {
        self.provider = provider
        self.label = label
        self.model = model
        self.averageLatencySeconds = averageLatencySeconds
        self.cooldownUntil = cooldownUntil
    }
}

public struct FastLookupOutcome: Equatable, Sendable {
    public var result: WordDefinitionResult
    public var provider: ProviderID
    public var providerLabel: String
    public var fallbackFrom: String?
    public var elapsedSeconds: TimeInterval

    public init(
        result: WordDefinitionResult,
        provider: ProviderID,
        providerLabel: String,
        fallbackFrom: String? = nil,
        elapsedSeconds: TimeInterval = 0
    ) {
        self.result = result
        self.provider = provider
        self.providerLabel = providerLabel
        self.fallbackFrom = fallbackFrom
        self.elapsedSeconds = elapsedSeconds
    }
}

/// Picks the fastest available low-effort lookup model among Agy, Sonnet, and Sol 6.2 (or latest Sol),
/// caching observed latency and falling back automatically if a backend fails.
public final class FastLookupRouter: @unchecked Sendable {
    public static let shared = FastLookupRouter()
    private let lock = NSLock()
    private var latencySeconds: [ProviderID: TimeInterval] = [:]
    private var failedUntil: [ProviderID: Date] = [:]

    public init() {}

    public func candidates(
        agyPath: String? = nil,
        claudePath: String?,
        codexPath: String?,
        codexSolModel: String? = nil,
        now: Date = Date()
    ) -> [FastLookupCandidate] {
        var list: [FastLookupCandidate] = []
        if let agyPath, !agyPath.isEmpty {
            list.append(FastLookupCandidate(provider: .agyCLI, executable: agyPath, model: AgyCommand.defaultModel, label: "Agy Neon · low effort"))
        }
        if let claudePath, !claudePath.isEmpty {
            list.append(FastLookupCandidate(provider: .claudeCLI, executable: claudePath, model: "sonnet", label: "Sonnet · low effort"))
        }
        if let codexPath, !codexPath.isEmpty {
            let model = codexSolModel ?? CodexCommand.resolveSolModel(home: NSHomeDirectory())
            let display = model.replacingOccurrences(of: "gpt-", with: "").replacingOccurrences(of: "-sol", with: "")
            let label = display.isEmpty ? "Sol · low effort" : "Sol \(display) · low effort"
            list.append(FastLookupCandidate(provider: .codexCLI, executable: codexPath, model: model, label: label))
        }

        lock.lock()
        let latencies = latencySeconds
        let cooldowns = failedUntil
        lock.unlock()

        // Default speed order before measurements: Agy (0) -> Sonnet (1) -> Sol (2).
        // Healthy providers ordered by measured latency come before providers in failure cooldown.
        func defaultRank(_ provider: ProviderID) -> Double {
            switch provider {
            case .agyCLI: return 100
            case .claudeCLI: return 200
            case .codexCLI: return 300
            default: return 400
            }
        }
        return list.sorted { lhs, rhs in
            let lhsCooling = (cooldowns[lhs.provider] ?? .distantPast) > now
            let rhsCooling = (cooldowns[rhs.provider] ?? .distantPast) > now
            if lhsCooling != rhsCooling { return !lhsCooling }
            let lScore = latencies[lhs.provider] ?? defaultRank(lhs.provider)
            let rScore = latencies[rhs.provider] ?? defaultRank(rhs.provider)
            return lScore < rScore
        }
    }

    public func snapshot(
        agyPath: String? = nil,
        claudePath: String?,
        codexPath: String?,
        codexSolModel: String? = nil,
        now: Date = Date()
    ) -> [FastLookupProviderStatus] {
        let ranked = candidates(
            agyPath: agyPath,
            claudePath: claudePath,
            codexPath: codexPath,
            codexSolModel: codexSolModel,
            now: now
        )
        lock.lock()
        let latencies = latencySeconds
        let cooldowns = failedUntil
        lock.unlock()
        return ranked.map { candidate in
            let until = cooldowns[candidate.provider].flatMap { $0 > now ? $0 : nil }
            return FastLookupProviderStatus(
                provider: candidate.provider,
                label: candidate.label,
                model: candidate.model,
                averageLatencySeconds: latencies[candidate.provider],
                cooldownUntil: until
            )
        }
    }

    public func resetCooldowns() {
        lock.lock()
        failedUntil.removeAll()
        lock.unlock()
    }

    public func recordSuccess(provider: ProviderID, elapsed: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        if let prev = latencySeconds[provider] {
            latencySeconds[provider] = prev * 0.6 + elapsed * 0.4
        } else {
            latencySeconds[provider] = elapsed
        }
        failedUntil[provider] = nil
    }

    public func recordFailure(provider: ProviderID, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        failedUntil[provider] = now.addingTimeInterval(300)
    }

    public func lookup(
        word: String,
        sentence: String,
        bookTitle: String?,
        section: String?,
        candidates: [FastLookupCandidate],
        workingDirectory: String,
        runner: CommandRunning,
        timeout: TimeInterval = 45
    ) throws -> (result: WordDefinitionResult, providerLabel: String, provider: ProviderID) {
        let outcome = try lookupWithMetadata(
            word: word,
            sentence: sentence,
            bookTitle: bookTitle,
            section: section,
            candidates: candidates,
            workingDirectory: workingDirectory,
            runner: runner,
            timeout: timeout
        )
        return (outcome.result, outcome.providerLabel, outcome.provider)
    }

    public func lookupWithMetadata(
        word: String,
        sentence: String,
        bookTitle: String?,
        section: String?,
        candidates: [FastLookupCandidate],
        workingDirectory: String,
        runner: CommandRunning,
        timeout: TimeInterval = 45
    ) throws -> FastLookupOutcome {
        guard !candidates.isEmpty else {
            throw AIErrorDiagnostic(
                kind: .missingCLI(provider: .agyCLI),
                headline: "Agy, Claude Code, or Codex was not found.",
                recoveryHint: "Install one of the CLIs or set its path in Settings → AI."
            )
        }
        let prompt = WordLookupParser.prompt(word: word, sentence: sentence, bookTitle: bookTitle, section: section)
        var lastError: Error = ReaderFailure("No fast lookup model responded.")
        var firstFailedLabel: String?
        for candidate in candidates {
            let invocation: CLIInvocation
            switch candidate.provider {
            case .agyCLI:
                invocation = AgyCommand.fastLookupInvocation(
                    executable: candidate.executable,
                    prompt: prompt,
                    workingDirectory: workingDirectory,
                    model: candidate.model,
                    effort: "low"
                )
            case .claudeCLI:
                invocation = ClaudeCommand.fastLookupInvocation(
                    executable: candidate.executable,
                    prompt: prompt,
                    workingDirectory: workingDirectory,
                    model: candidate.model,
                    effort: "low"
                )
            case .codexCLI:
                invocation = CodexCommand.fastLookupInvocation(
                    executable: candidate.executable,
                    prompt: prompt,
                    workingDirectory: workingDirectory,
                    model: candidate.model,
                    effort: "low"
                )
            default:
                continue
            }
            let started = Date()
            let output: CommandResult
            do {
                output = try runner.run(invocation, timeout: timeout) { _ in }
            } catch {
                recordFailure(provider: candidate.provider)
                if firstFailedLabel == nil { firstFailedLabel = candidate.label }
                lastError = AIErrorDiagnostic.from(error, provider: candidate.provider)
                continue
            }
            if output.cancelled { throw AIErrorDiagnostic.cancelled() }
            if output.timedOut {
                recordFailure(provider: candidate.provider)
                if firstFailedLabel == nil { firstFailedLabel = candidate.label }
                lastError = AIErrorDiagnostic.timeout(provider: candidate.provider, seconds: Int(timeout.rounded()))
                continue
            }
            do {
                let rawText = try Self.extractCLIOutput(provider: candidate.provider, result: output)
                let parsed = WordLookupParser.parse(rawText)
                let elapsed = Date().timeIntervalSince(started)
                recordSuccess(provider: candidate.provider, elapsed: elapsed)
                return FastLookupOutcome(
                    result: parsed,
                    provider: candidate.provider,
                    providerLabel: candidate.label,
                    fallbackFrom: firstFailedLabel,
                    elapsedSeconds: elapsed
                )
            } catch {
                recordFailure(provider: candidate.provider)
                if firstFailedLabel == nil { firstFailedLabel = candidate.label }
                lastError = error
                continue
            }
        }
        throw lastError
    }

    static func extractCLIOutput(provider: ProviderID, result: CommandResult, fallbackStdout: String = "") throws -> String {
        let stdout = result.stdout.isEmpty ? fallbackStdout : result.stdout
        let parsedResult: Result<String, Error> = Result {
            switch provider {
            case .agyCLI: return try CLIOutput.parseAgy(stdout)
            case .claudeCLI: return try CLIOutput.parseClaude(stdout)
            case .codexCLI: return try CLIOutput.parseCodex(stdout)
            default: return ""
            }
        }
        switch parsedResult {
        case .success(let text) where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            if result.exitCode != 0 && provider == .agyCLI {
                throw AIErrorDiagnostic.classifyCLI(provider: provider, exitCode: result.exitCode, stdout: stdout, stderr: result.stderr)
            }
            return text
        case .failure(let parseError):
            if result.exitCode != 0 {
                let structuredMessage = (parseError as? ReaderFailure)?.message
                let isEmptyHint = structuredMessage?.hasSuffix("returned no text.") == true
                throw AIErrorDiagnostic.classifyCLI(
                    provider: provider,
                    exitCode: result.exitCode,
                    stdout: stdout,
                    stderr: result.stderr,
                    parsedError: isEmptyHint ? nil : structuredMessage
                )
            }
            throw AIErrorDiagnostic.classifyCLI(
                provider: provider,
                exitCode: result.exitCode,
                stdout: stdout,
                stderr: result.stderr,
                parsedError: (parseError as? ReaderFailure)?.message
            )
        default:
            throw AIErrorDiagnostic.classifyCLI(provider: provider, exitCode: result.exitCode, stdout: stdout, stderr: result.stderr)
        }
    }
}
