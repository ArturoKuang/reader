import Foundation

public enum AIErrorKind: Equatable, Sendable {
    case missingKey(provider: ProviderID)
    case missingCLI(provider: ProviderID)
    case notExecutable(provider: ProviderID, path: String)
    case authExpired(provider: ProviderID, loginCommand: String?)
    case rateLimited(provider: ProviderID, retryAfterSeconds: Int?)
    case timeout(provider: ProviderID, seconds: Int)
    case network(provider: ProviderID, detail: String)
    case processFailed(provider: ProviderID, exitCode: Int32)
    case cancelled
}

public struct AIErrorDiagnostic: Error, Equatable, Sendable {
    public var kind: AIErrorKind
    public var headline: String
    public var recoveryHint: String
    public var copyableCommand: String?
    public var technicalDetail: String

    public init(
        kind: AIErrorKind,
        headline: String,
        recoveryHint: String = "",
        copyableCommand: String? = nil,
        technicalDetail: String = ""
    ) {
        self.kind = kind
        self.headline = headline
        self.recoveryHint = recoveryHint
        self.copyableCommand = copyableCommand
        self.technicalDetail = technicalDetail
    }

    public var needsSettings: Bool {
        switch kind {
        case .missingKey, .missingCLI, .notExecutable:
            return true
        case .authExpired(let provider, _):
            return !provider.isCLI
        default:
            return false
        }
    }

    public var userMessage: String {
        if recoveryHint.isEmpty { return headline }
        return "\(headline) \(recoveryHint)"
    }

    public static func missingKey(provider: ProviderID) -> AIErrorDiagnostic {
        AIErrorDiagnostic(
            kind: .missingKey(provider: provider),
            headline: "Add a \(provider.label) API key in Settings.",
            recoveryHint: "Open Settings → AI to enter your key."
        )
    }

    public static func missingCLI(provider: ProviderID) -> AIErrorDiagnostic {
        AIErrorDiagnostic(
            kind: .missingCLI(provider: provider),
            headline: "\(provider.label) was not found.",
            recoveryHint: "Install the CLI or set its path in Settings → AI."
        )
    }

    public static func notExecutable(provider: ProviderID, path: String) -> AIErrorDiagnostic {
        AIErrorDiagnostic(
            kind: .notExecutable(provider: provider, path: path),
            headline: "\(provider.label) at \(path) isn't executable.",
            recoveryHint: "Check the path or click Detect Installed CLIs in Settings → AI.",
            technicalDetail: path
        )
    }

    public static func cancelled() -> AIErrorDiagnostic {
        AIErrorDiagnostic(kind: .cancelled, headline: "Stopped.")
    }

    public static func timeout(provider: ProviderID, seconds: Int) -> AIErrorDiagnostic {
        AIErrorDiagnostic(
            kind: .timeout(provider: provider, seconds: seconds),
            headline: "\(provider.label) timed out after \(seconds)s.",
            recoveryHint: "Try again, shorten the question, or switch providers."
        )
    }

    public static func classifyHTTP(provider: ProviderID, status: Int, body: String) -> AIErrorDiagnostic {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let apiMessage = extractAPIErrorMessage(trimmed)
        let detail = String(trimmed.prefix(500))
        if status == 401 || status == 403 {
            return AIErrorDiagnostic(
                kind: .authExpired(provider: provider, loginCommand: nil),
                headline: "\(provider.label) rejected your API key (HTTP \(status)).",
                recoveryHint: "Check your API key in Settings → AI.",
                technicalDetail: detail
            )
        }
        if status == 429 {
            return AIErrorDiagnostic(
                kind: .rateLimited(provider: provider, retryAfterSeconds: nil),
                headline: "\(provider.label) is rate-limited right now.",
                recoveryHint: "Wait a moment or switch providers.",
                technicalDetail: detail
            )
        }
        let reason = apiMessage ?? "HTTP \(status)"
        return AIErrorDiagnostic(
            kind: .network(provider: provider, detail: reason),
            headline: "\(provider.label): \(reason)",
            recoveryHint: status >= 500 ? "The provider may be experiencing an outage. Try again or switch providers." : "",
            technicalDetail: detail
        )
    }

    public static func classifyCLI(
        provider: ProviderID,
        exitCode: Int32,
        stdout: String,
        stderr: String,
        parsedError: String? = nil
    ) -> AIErrorDiagnostic {
        let cleanErr = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanOut = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let primary = [parsedError, firstMeaningfulLine(cleanErr), firstMeaningfulLine(cleanOut)]
            .compactMap { $0 }
            .first(where: { !$0.isEmpty }) ?? "\(provider.label) exited with status \(exitCode)."
        let combinedLower = ([parsedError ?? "", cleanErr, cleanOut].joined(separator: "\n")).lowercased()
        let technical = [parsedError, cleanErr.isEmpty ? nil : cleanErr, cleanOut.isEmpty ? nil : String(cleanOut.prefix(400))]
            .compactMap { $0 }
            .joined(separator: "\n")

        if combinedLower.contains("no such file or directory") && (combinedLower.contains("node") || combinedLower.contains("env:")) {
            return AIErrorDiagnostic(
                kind: .processFailed(provider: provider, exitCode: exitCode),
                headline: "\(provider.label) couldn't find Node on PATH.",
                recoveryHint: "Verify your Node / CLI path in Settings → AI.",
                technicalDetail: technical
            )
        }

        if combinedLower.contains("not logged in")
            || combinedLower.contains("please run `claude")
            || combinedLower.contains("claude login")
            || combinedLower.contains("codex login")
            || combinedLower.contains("authentication")
            || combinedLower.contains("unauthorized")
            || combinedLower.contains("invalid api key")
            || combinedLower.contains("invalid_api_key")
            || combinedLower.contains("oauth")
            || combinedLower.contains("sign in") {
            let cmd = defaultLoginCommand(for: provider)
            return AIErrorDiagnostic(
                kind: .authExpired(provider: provider, loginCommand: cmd),
                headline: "\(provider.label) isn't signed in.",
                recoveryHint: cmd.map { "Run `\($0)` in Terminal, then retry." } ?? "Sign in from Terminal, then retry.",
                copyableCommand: cmd,
                technicalDetail: technical
            )
        }

        if combinedLower.contains("rate limit")
            || combinedLower.contains("rate_limit")
            || combinedLower.contains("too many requests")
            || combinedLower.contains("429")
            || combinedLower.contains("quota")
            || combinedLower.contains("overloaded") {
            return AIErrorDiagnostic(
                kind: .rateLimited(provider: provider, retryAfterSeconds: nil),
                headline: "\(provider.label) is rate-limited right now.",
                recoveryHint: "Wait a moment or switch to another provider.",
                technicalDetail: technical
            )
        }

        return AIErrorDiagnostic(
            kind: .processFailed(provider: provider, exitCode: exitCode),
            headline: "\(provider.label): \(primary)",
            recoveryHint: "Try again or switch providers.",
            technicalDetail: technical
        )
    }

    public static func from(_ error: Error, provider: ProviderID) -> AIErrorDiagnostic {
        if let diagnostic = error as? AIErrorDiagnostic { return diagnostic }
        if error is CancellationError { return .cancelled() }
        if let ai = error as? AIError {
            switch ai {
            case .missingKey:
                return .missingKey(provider: provider)
            case .missingCLI:
                return .missingCLI(provider: provider)
            case .failed(_, let detail):
                return AIErrorDiagnostic(
                    kind: .processFailed(provider: provider, exitCode: -1),
                    headline: ai.userMessage,
                    technicalDetail: detail
                )
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return AIErrorDiagnostic(
                kind: .network(provider: provider, detail: error.localizedDescription),
                headline: "Couldn't reach \(provider.label).",
                recoveryHint: "Check your internet connection and try again.",
                technicalDetail: error.localizedDescription
            )
        }
        let message = AIError.displayMessage(for: error)
        if message == "Stopped." { return .cancelled() }
        return AIErrorDiagnostic(
            kind: .processFailed(provider: provider, exitCode: -1),
            headline: message,
            technicalDetail: error.localizedDescription
        )
    }

    private static func defaultLoginCommand(for provider: ProviderID) -> String? {
        switch provider {
        case .agyCLI: return "agy"
        case .claudeCLI: return "claude login"
        case .codexCLI: return "codex login"
        case .openai, .anthropic: return nil
        }
    }

    private static func extractAPIErrorMessage(_ body: String) -> String? {
        guard let json = JSONValue.parse(body)?.object else { return nil }
        if let msg = json["error"]?["message"]?.string, !msg.isEmpty { return msg }
        if let msg = json["message"]?.string, !msg.isEmpty { return msg }
        return nil
    }

    private static func firstMeaningfulLine(_ text: String) -> String? {
        for raw in text.split(separator: "\n") {
            let line = String(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("{") && line.hasSuffix("}") { continue }
            return String(line.prefix(200))
        }
        return nil
    }
}

public enum AIStreamEvent: Equatable, Sendable {
    case phase(String)
    case textDelta(String)
}

public enum AIError: Error, Equatable, Sendable {
    case missingKey(provider: String)
    case missingCLI(name: String)
    case failed(provider: String, detail: String)

    public var userMessage: String {
        switch self {
        case .missingKey(let provider):
            return "Add a \(provider) API key in Settings."
        case .missingCLI(let name):
            return "\(name) was not found. Set its path in Settings."
        case .failed(let provider, let detail):
            return detail.isEmpty ? "\(provider) didn't answer." : "\(provider): \(detail)"
        }
    }

    public var needsSettings: Bool {
        switch self {
        case .missingKey, .missingCLI: return true
        case .failed: return false
        }
    }

    public static func needsSettings(for error: Error) -> Bool {
        if let diagnostic = error as? AIErrorDiagnostic { return diagnostic.needsSettings }
        if let ai = error as? AIError { return ai.needsSettings }
        return false
    }

    public static func displayMessage(for error: Error) -> String {
        if let diagnostic = error as? AIErrorDiagnostic { return diagnostic.headline }
        return (error as? AIError)?.userMessage
            ?? (error as? ReaderFailure)?.message
            ?? error.localizedDescription
    }
}


public final class CLIStreamParser {
    private let provider: ProviderID
    private var remainder = ""
    private var accumulatedText = ""

    public init(provider: ProviderID) {
        self.provider = provider
    }

    public func feed(_ chunk: String) -> [AIStreamEvent] {
        remainder += chunk
        var events: [AIStreamEvent] = []
        while let newline = remainder.firstIndex(of: "\n") {
            let line = String(remainder[..<newline]).trimmingCharacters(in: .whitespacesAndNewlines)
            remainder = String(remainder[remainder.index(after: newline)...])
            if !line.isEmpty {
                events.append(contentsOf: parseLine(line))
            }
        }
        return events
    }

    public func finish() -> [AIStreamEvent] {
        let trailing = remainder.trimmingCharacters(in: .whitespacesAndNewlines)
        remainder = ""
        guard !trailing.isEmpty else { return [] }
        return parseLine(trailing)
    }

    private func parseLine(_ line: String) -> [AIStreamEvent] {
        guard let json = JSONValue.parse(line)?.object else { return [] }
        switch provider {
        case .agyCLI:
            return parseAgyLine(json)
        case .claudeCLI:
            return parseClaudeLine(json)
        case .codexCLI:
            return parseCodexLine(json)
        case .openai, .anthropic:
            return []
        }
    }

    private func parseClaudeLine(_ json: [String: JSONValue]) -> [AIStreamEvent] {
        let type = json["type"]?.string ?? ""
        var events: [AIStreamEvent] = []
        if type == "assistant", let content = json["message"]?["content"]?.array {
            for block in content {
                let blockType = block["type"]?.string ?? ""
                if blockType == "tool_use" {
                    let toolName = block["name"]?.string ?? "tool"
                    let path = block["input"]?["file_path"]?.string ?? block["input"]?["path"]?.string
                    events.append(.phase(Self.describeClaudeTool(name: toolName, path: path)))
                } else if blockType == "text", let text = block["text"]?.string, !text.isEmpty {
                    events.append(contentsOf: emitTextDelta(text, isSnapshot: false))
                }
            }
        } else if type == "content_block_delta", let delta = json["delta"]?["text"]?.string, !delta.isEmpty {
            events.append(contentsOf: emitTextDelta(delta, isSnapshot: false))
        } else if type == "result", json["is_error"]?.bool != true, let final = json["result"]?.string, !final.isEmpty {
            events.append(contentsOf: emitTextDelta(final, isSnapshot: true))
        }
        return events
    }

    private func parseCodexLine(_ json: [String: JSONValue]) -> [AIStreamEvent] {
        let type = json["type"]?.string ?? ""
        if let item = json["item"]?.object {
            let itemType = item["type"]?.string ?? ""
            if itemType == "agent_message", let text = item["text"]?.string, !text.isEmpty {
                return emitTextDelta(text, isSnapshot: true)
            }
            if itemType == "command_execution" || itemType == "file_read" || itemType == "reasoning" {
                return [.phase("Reading book context…")]
            }
        }
        if type == "agent_message", let text = json["text"]?.string, !text.isEmpty {
            return emitTextDelta(text, isSnapshot: true)
        }
        return []
    }

    private func parseAgyLine(_ json: [String: JSONValue]) -> [AIStreamEvent] {
        let event = json["event"]?.string ?? ""
        if event == "step_update", let step = json["step_update"]?.object {
            let stepType = step["step_type"]?.string ?? ""
            if stepType == "tool" {
                let state = step["state"]?.string?.uppercased() ?? ""
                if state != "DONE" {
                    let toolName = step["tool_name"]?.string ?? step["tool_info"]?["name"]?.string ?? "tool"
                    let params = step["tool_info"]?["parameters"]
                    let path = params?["Path"]?.string ?? params?["file_path"]?.string ?? params?["path"]?.string
                    return [.phase(Self.describeAgyTool(name: toolName, path: path))]
                }
                return []
            }
            if stepType == "agent_response", let delta = step["text_delta"]?.string, !delta.isEmpty {
                return emitTextDelta(delta, isSnapshot: false, separateBlocks: false)
            }
            return []
        }
        if event == "result", let result = json["result"]?.object {
            let status = result["status"]?.string?.uppercased()
            if status == nil || status == "SUCCESS",
               let response = result["response"]?.string, !response.isEmpty {
                return emitTextDelta(response, isSnapshot: true)
            }
            return []
        }
        let status = json["status"]?.string?.uppercased()
        if (status == nil || status == "SUCCESS"),
           let response = json["response"]?.string, !response.isEmpty {
            return emitTextDelta(response, isSnapshot: true)
        }
        return []
    }

    private func emitTextDelta(_ text: String, isSnapshot: Bool, separateBlocks: Bool = true) -> [AIStreamEvent] {
        if isSnapshot {
            if text == accumulatedText { return [] }
            if text.hasPrefix(accumulatedText) {
                let delta = String(text.dropFirst(accumulatedText.count))
                accumulatedText = text
                return delta.isEmpty ? [] : [.textDelta(delta)]
            }
            accumulatedText = text
            return [.textDelta(text)]
        } else {
            let needsSeparator = separateBlocks
                && !accumulatedText.isEmpty
                && !accumulatedText.hasSuffix("\n")
                && !accumulatedText.hasSuffix(" ")
                && !text.hasPrefix("\n")
                && !text.hasPrefix(" ")
            let delta = needsSeparator ? "\n\n" + text : text
            accumulatedText += delta
            return [.textDelta(delta)]
        }
    }

    private static func describeAgyTool(name: String, path: String?) -> String {
        let lower = name.lowercased()
        if lower == "read_file" || lower == "view_file" || lower == "read" {
            if let path, !path.isEmpty {
                return "Reading \(Paths.name(path))…"
            }
            return "Reading book…"
        }
        if lower == "grep_search" || lower == "grep" {
            return "Searching book…"
        }
        if lower == "find_by_name" || lower == "list_dir" || lower == "glob" {
            return "Inspecting workspace…"
        }
        return "Using \(name)…"
    }

    private static func describeClaudeTool(name: String, path: String?) -> String {
        let lower = name.lowercased()
        if lower == "read" {
            if let path, !path.isEmpty {
                return "Reading \(Paths.name(path))…"
            }
            return "Reading book…"
        }
        if lower == "grep" {
            return "Searching book…"
        }
        if lower == "glob" {
            return "Inspecting workspace…"
        }
        return "Using \(name)…"
    }
}
