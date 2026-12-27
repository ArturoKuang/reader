import Foundation
import ReaderModels
import ReaderStorage
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

public struct HTTPRequest: Equatable, Sendable {
    public var url: String
    public var method: String
    public var headers: [String: String]
    public var body: Data

    public init(url: String, method: String, headers: [String: String], body: Data) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
    }
}

public struct HTTPResponse: Equatable, Sendable {
    public var status: Int
    public var body: Data

    public init(status: Int, body: Data) {
        self.status = status
        self.body = body
    }

    public var text: String { String(data: body, encoding: .utf8) ?? "" }
}

public protocol HTTPTransport {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
    func sendStreaming(_ request: HTTPRequest, onLine: @escaping @Sendable (String) -> Void) async throws -> HTTPResponse
}

public extension HTTPTransport {
    func sendStreaming(_ request: HTTPRequest, onLine: @escaping @Sendable (String) -> Void) async throws -> HTTPResponse {
        let response = try await send(request)
        if (200..<300).contains(response.status) {
            for line in response.text.split(separator: "\n", omittingEmptySubsequences: false) {
                onLine(String(line))
            }
        }
        return response
    }
}

public struct URLSessionTransport: HTTPTransport {
    public init() {}

    private func makeURLRequest(_ request: HTTPRequest) throws -> URLRequest {
        guard let url = URL(string: request.url) else { throw ReaderFailure("Bad URL \(request.url)") }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = request.method
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }
        urlRequest.httpBody = request.body
        return urlRequest
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let urlRequest = try makeURLRequest(request)
        let (data, response) = try await URLSession.shared.data(for: urlRequest)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return HTTPResponse(status: status, body: data)
    }

    public func sendStreaming(_ request: HTTPRequest, onLine: @escaping @Sendable (String) -> Void) async throws -> HTTPResponse {
        #if canImport(Darwin)
        let urlRequest = try makeURLRequest(request)
        let (bytes, response) = try await URLSession.shared.bytes(for: urlRequest)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        var collected = ""
        for try await line in bytes.lines {
            try Task.checkCancellation()
            collected += line + "\n"
            if (200..<300).contains(status) {
                onLine(line)
            }
        }
        return HTTPResponse(status: status, body: Data(collected.utf8))
        #else
        return try await send(request)
        #endif
    }
}

public struct CLIInvocation: Equatable, Sendable {
    public var executable: String
    public var arguments: [String]
    public var workingDirectory: String?

    public init(executable: String, arguments: [String], workingDirectory: String? = nil) {
        self.executable = executable
        self.arguments = arguments
        self.workingDirectory = workingDirectory
    }
}

public struct CommandResult: Equatable, Sendable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String
    public var timedOut: Bool
    public var cancelled: Bool

    public init(exitCode: Int32, stdout: String, stderr: String, timedOut: Bool, cancelled: Bool) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
        self.cancelled = cancelled
    }
}

public protocol CommandRunning: AnyObject {
    func run(_ invocation: CLIInvocation, timeout: TimeInterval, onStdout: @escaping (String) -> Void) throws -> CommandResult
    func cancel()
}

public enum ClaudeCommand {
    /// Flags checked against the Claude Code CLI, not the design draft's guess.
    /// `--print` is the non-interactive mode (`-p` is the same flag).
    /// `--tools` restricts the built-in set; `--allowedTools` only auto-approves and does not restrict.
    /// `stream-json` requires `--verbose`. `--permission-mode dontAsk` denies anything
    /// that would otherwise block on a dialog. `--` ends the variadic tool list so the prompt is not swallowed.
    public static let readOnlyTools = "Read,Grep,Glob"

    public static func invocation(executable: String, prompt: String, workingDirectory: String) -> CLIInvocation {
        CLIInvocation(
            executable: executable,
            arguments: [
                "--print",
                "--verbose",
                "--output-format", "stream-json",
                "--no-session-persistence",
                "--strict-mcp-config",
                "--disable-slash-commands",
                "--permission-mode", "dontAsk",
                "--tools", readOnlyTools,
                "--allowedTools", readOnlyTools,
                "--",
                prompt,
            ],
            workingDirectory: workingDirectory
        )
    }

    /// Lightweight, low-latency invocation for word definitions: skips MCP/slash plugins and
    /// uses Sonnet at low effort with no tools or session persistence.
    public static func fastLookupInvocation(
        executable: String,
        prompt: String,
        workingDirectory: String,
        model: String = "sonnet",
        effort: String = "low"
    ) -> CLIInvocation {
        CLIInvocation(
            executable: executable,
            arguments: [
                "--print",
                "--verbose",
                "--output-format", "stream-json",
                "--no-session-persistence",
                "--strict-mcp-config",
                "--disable-slash-commands",
                "--model", model,
                "--effort", effort,
                "--tools", "",
                "--",
                prompt,
            ],
            workingDirectory: workingDirectory
        )
    }
}

public enum CodexCommand {
    /// `codex exec` is the non-interactive command. `--sandbox read-only` keeps it read-only.
    /// `-c approval_policy="never"` prevents blocking prompts (modern `codex exec` rejects `--ask-for-approval`).
    /// `--skip-git-repo-check` allows running in temp workspaces; `--ephemeral` skips session rollout files.
    public static func invocation(executable: String, prompt: String, workingDirectory: String, model: String? = nil, effort: String? = nil) -> CLIInvocation {
        var args = [
            "exec",
            "--sandbox", "read-only",
            "-c", "approval_policy=\"never\"",
            "--skip-git-repo-check",
            "--ephemeral",
            "--json",
        ]
        if let model, !model.isEmpty {
            args.append(contentsOf: ["-m", model])
        }
        if let effort, !effort.isEmpty {
            args.append(contentsOf: ["-c", "model_reasoning_effort=\"\(effort)\""])
        }
        args.append(contentsOf: ["-C", workingDirectory, prompt])
        return CLIInvocation(executable: executable, arguments: args, workingDirectory: workingDirectory)
    }

    public static func fastLookupInvocation(
        executable: String,
        prompt: String,
        workingDirectory: String,
        model: String? = nil,
        effort: String = "low"
    ) -> CLIInvocation {
        let resolvedModel = model ?? resolveSolModel(home: NSHomeDirectory())
        return invocation(executable: executable, prompt: prompt, workingDirectory: workingDirectory, model: resolvedModel, effort: effort)
    }

    private struct SolModelCacheEntry {
        var mtime: Date?
        var size: UInt64?
        var model: String
    }

    private static let solModelLock = NSLock()
    private static var solModelCache: [String: SolModelCacheEntry] = [:]

    /// Resolves the best available Sol model from `~/.codex/models_cache.json`, preferring `gpt-6.2-sol`
    /// and falling back to the highest available `*-sol` slug (e.g. `gpt-6.1-sol`).
    public static func resolveSolModel(home: String, fs: FileSystem = LocalFileSystem()) -> String {
        let cachePath = Paths.join(home, ".codex/models_cache.json")
        if fs is LocalFileSystem {
            let attrs = try? FileManager.default.attributesOfItem(atPath: cachePath)
            let mtime = attrs?[.modificationDate] as? Date
            let size = (attrs?[.size] as? NSNumber)?.uint64Value
            solModelLock.lock()
            if let cached = solModelCache[cachePath], cached.mtime == mtime && cached.size == size {
                solModelLock.unlock()
                return cached.model
            }
            solModelLock.unlock()
            let resolved = parseSolModel(cachePath: cachePath, fs: fs)
            solModelLock.lock()
            solModelCache[cachePath] = SolModelCacheEntry(mtime: mtime, size: size, model: resolved)
            solModelLock.unlock()
            return resolved
        }
        return parseSolModel(cachePath: cachePath, fs: fs)
    }

    private static func parseSolModel(cachePath: String, fs: FileSystem) -> String {
        guard let data = try? fs.read(cachePath),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let models = root["models"] as? [[String: Any]] else {
            return "gpt-6.2-sol"
        }
        let visibleModels = models.filter { ($0["visibility"] as? String) != "hide" }
        let slugs = (visibleModels.isEmpty ? models : visibleModels).compactMap { $0["slug"] as? String }
        if slugs.contains("gpt-6.2-sol") { return "gpt-6.2-sol" }
        let sols = slugs.filter { $0.lowercased().contains("sol") }
        if let best = sols.sorted(by: { lhs, rhs in lhs.localizedStandardCompare(rhs) == .orderedDescending }).first {
            return best
        }
        return slugs.first ?? "gpt-6.2-sol"
    }
}

public enum AgyCommand {
    public static let defaultModel = AgyDefaults.defaultModel

    /// Session-only settings enforcing read-only execution in headless mode:
    /// disables `auto` mode's workspace edit auto-approval and explicitly denies
    /// file writes, shell commands, MCP tools, and web actions.
    public static let readOnlySettings = #"{"agentMode":"","toolPermission":"request-review","permissions":{"deny":["write_file(*)","command(*)","mcp(*)","read_url(*)","execute_url(*)","download_url(*)"]}}"#

    /// Non-interactive headless Antigravity CLI (`agy`) invocation.
    /// Uses `--print`, `--output-format stream-json`, `--disable-slash-commands`, `--model`, and read-only `--settings`.
    public static func invocation(
        executable: String,
        prompt: String,
        workingDirectory: String,
        model: String? = defaultModel,
        effort: String? = nil
    ) -> CLIInvocation {
        var args = [
            "--print", prompt,
            "--output-format", "stream-json",
            "--disable-slash-commands",
            "--settings", readOnlySettings,
        ]
        if let model, !model.isEmpty {
            args.append(contentsOf: ["--model", model])
        }
        if let effort, !effort.isEmpty {
            args.append(contentsOf: ["--effort", effort])
        }
        return CLIInvocation(executable: executable, arguments: args, workingDirectory: workingDirectory)
    }

    /// Low-effort headless `agy` invocation for fast word lookups.
    public static func fastLookupInvocation(
        executable: String,
        prompt: String,
        workingDirectory: String,
        model: String? = defaultModel,
        effort: String = "low"
    ) -> CLIInvocation {
        invocation(
            executable: executable,
            prompt: prompt,
            workingDirectory: workingDirectory,
            model: model,
            effort: effort
        )
    }
}

public enum CLIOutput {
    /// Claude's stream-json events carry `session_id`. Reader stores it so the next tutor turn can `--resume`.
    public static func claudeSessionID(_ stdout: String) -> String? {
        var found: String?
        for line in stdout.split(separator: "\n") {
            let text = String(line).trimmingCharacters(in: .whitespaces)
            guard let json = JSONValue.parse(text)?.object else { continue }
            if let id = json["session_id"]?.string, !id.isEmpty { found = id }
        }
        return found
    }

    public static func parseClaude(_ stdout: String) throws -> String {
        var assistant = ""
        var result: String?
        var errorMessage: String?
        for line in stdout.split(separator: "\n") {
            let text = String(line).trimmingCharacters(in: .whitespaces)
            guard let json = JSONValue.parse(text)?.object else { continue }
            let type = json["type"]?.string
            if type == "result" {
                if json["is_error"]?.bool == true {
                    errorMessage = json["result"]?.string ?? "Claude Code returned an error."
                } else if let value = json["result"]?.string {
                    result = value
                }
            } else if type == "assistant" {
                assistant += assistantText(json["message"])
            }
        }
        if let errorMessage { throw ReaderFailure(errorMessage) }
        if let result, !result.isEmpty { return result }
        if !assistant.isEmpty { return assistant }
        let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { throw ReaderFailure("Claude Code returned no text.") }
        return trimmed
    }

    public static func parseCodex(_ stdout: String) throws -> String {
        var latest = ""
        var failed: String?
        for line in stdout.split(separator: "\n") {
            let text = String(line).trimmingCharacters(in: .whitespaces)
            guard let json = JSONValue.parse(text)?.object else { continue }
            let type = json["type"]?.string ?? ""
            if type == "turn.failed" || type == "error" {
                failed = json["error"]?["message"]?.string
                    ?? json["message"]?.string
                    ?? json["error"]?.string
                    ?? "Codex failed."
            }
            if let item = json["item"]?.object, item["type"]?.string == "agent_message", let message = item["text"]?.string, !message.isEmpty {
                latest = message
            }
            if type == "agent_message", let message = json["text"]?.string, !message.isEmpty {
                latest = message
            }
        }
        if !latest.isEmpty { return latest }
        if let failed { throw ReaderFailure(failed) }
        let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { throw ReaderFailure("Codex returned no text.") }
        return trimmed
    }

    public static func parseAgy(_ stdout: String) throws -> String {
        var streamed = ""
        var resultText: String?
        var errorMessage: String?

        func inspectResultObject(_ obj: [String: JSONValue]) {
            let status = obj["status"]?.string?.uppercased()
            if let error = obj["error"]?.string, !error.isEmpty {
                errorMessage = error
            } else if let status, status != "SUCCESS" {
                errorMessage = "Agy ended with status \(status)."
            }
            if let response = obj["response"]?.string, !response.isEmpty {
                resultText = response
            }
        }

        for line in stdout.split(separator: "\n") {
            let text = String(line).trimmingCharacters(in: .whitespaces)
            guard let json = JSONValue.parse(text)?.object else { continue }
            if let event = json["event"]?.string {
                if event == "result", let resultObj = json["result"]?.object {
                    inspectResultObject(resultObj)
                } else if event == "step_update",
                          let step = json["step_update"]?.object,
                          step["step_type"]?.string == "agent_response",
                          let delta = step["text_delta"]?.string, !delta.isEmpty {
                    streamed += delta
                }
            } else if json["status"] != nil || json["response"] != nil || json["error"] != nil {
                inspectResultObject(json)
            }
        }

        if let errorMessage { throw ReaderFailure(errorMessage) }
        if let resultText, !resultText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return resultText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !streamed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return streamed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { throw ReaderFailure("Agy returned no text.") }
        return trimmed
    }

    private static func assistantText(_ message: JSONValue?) -> String {
        guard let content = message?["content"]?.array else { return "" }
        return content.compactMap { block -> String? in
            guard block["type"]?.string == "text" else { return nil }
            return block["text"]?.string
        }.joined()
    }
}

/// Incremental line-buffered parser for CLI JSONL output (`agy --output-format stream-json`,
/// `claude --output-format stream-json`, `codex exec --json`) that surfaces live tool phases and clean assistant text.
public enum CLIWorkspace {
    public static let prompt = "Answer the question in focus.md. Use book.txt for context and cite pages. Do not modify any files."
    static let promptWithoutCitations = "Answer the question in focus.md. Use book.txt for context. Do not modify any files."

    public static func write(
        directory: String,
        book: BookText,
        focus: Focus?,
        question: String,
        history: [ConversationTurn] = [],
        originalBookPath: String?,
        citesPages: Bool = true,
        fs: FileSystem
    ) throws {
        try fs.createDirectory(directory)
        try fs.writeString(Paths.join(directory, "book.txt"), PromptAssembly.bookFile(book))
        try fs.writeString(Paths.join(directory, "focus.md"), PromptAssembly.focusFile(book: book, focus: focus, question: question, history: history, citesPages: citesPages))
        if let originalBookPath {
            let linkName = Paths.name(originalBookPath)
            if !linkName.isEmpty {
                try? fs.symlink(target: originalBookPath, linkAt: Paths.join(directory, linkName))
            }
        }
    }
}

public enum OpenAIProvider {
    public static func request(
        apiKey: String,
        model: String,
        system: String,
        user: String,
        messages: [ConversationTurn]? = nil,
        stream: Bool,
        maxTokens: Int? = nil
    ) -> HTTPRequest {
        var wireMessages: [[String: String]] = [["role": "system", "content": system]]
        if let messages, !messages.isEmpty {
            wireMessages.append(contentsOf: messages.map { ["role": $0.role.rawValue, "content": $0.text] })
        } else {
            wireMessages.append(["role": "user", "content": user])
        }
        var payload: [String: Any] = [
            "model": model,
            "stream": stream,
            "messages": wireMessages,
        ]
        if let maxTokens {
            payload["max_tokens"] = maxTokens
        }
        let body = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        return HTTPRequest(
            url: "https://api.openai.com/v1/chat/completions",
            method: "POST",
            headers: [
                "Authorization": "Bearer \(apiKey)",
                "Content-Type": "application/json",
            ],
            body: body
        )
    }

    public static func streamDelta(fromLine line: String) -> String? {
        let raw = line.trimmingCharacters(in: .whitespaces)
        guard raw.hasPrefix("data:") else { return nil }
        let payload = raw.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" || payload.isEmpty { return nil }
        guard let json = JSONValue.parse(String(payload)) else { return nil }
        return json["choices"]?.array?.first?["delta"]?["content"]?.string
    }

    public static func parse(_ body: String) throws -> String {
        if body.contains("data:") {
            var text = ""
            for line in body.split(separator: "\n") {
                if let delta = streamDelta(fromLine: String(line)) {
                    text += delta
                }
            }
            if !text.isEmpty { return text }
        }
        if let json = JSONValue.parse(body), let content = json["choices"]?.array?.first?["message"]?["content"]?.string {
            return content
        }
        throw ReaderFailure("OpenAI returned no text.")
    }
}

public enum AnthropicProvider {
    public static func request(
        apiKey: String,
        model: String,
        system: String,
        user: String,
        messages: [ConversationTurn]? = nil,
        stream: Bool,
        maxTokens: Int = 4096
    ) -> HTTPRequest {
        let wireMessages: [[String: String]]
        if let messages, !messages.isEmpty {
            wireMessages = messages.map { ["role": $0.role.rawValue, "content": $0.text] }
        } else {
            wireMessages = [["role": "user", "content": user]]
        }
        let payload: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "stream": stream,
            "system": system,
            "messages": wireMessages,
        ]
        let body = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        return HTTPRequest(
            url: "https://api.anthropic.com/v1/messages",
            method: "POST",
            headers: [
                "x-api-key": apiKey,
                "anthropic-version": "2023-06-01",
                "Content-Type": "application/json",
            ],
            body: body
        )
    }

    public static func streamDelta(fromLine line: String) -> String? {
        let raw = line.trimmingCharacters(in: .whitespaces)
        guard raw.hasPrefix("data:") else { return nil }
        let payload = raw.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let json = JSONValue.parse(String(payload)) else { return nil }
        if json["type"]?.string == "content_block_delta", let delta = json["delta"]?["text"]?.string {
            return delta
        }
        return nil
    }

    public static func parse(_ body: String) throws -> String {
        if body.contains("content_block_delta") || body.contains("data:") {
            var text = ""
            for line in body.split(separator: "\n") {
                if let delta = streamDelta(fromLine: String(line)) {
                    text += delta
                }
            }
            if !text.isEmpty { return text }
        }
        if let json = JSONValue.parse(body) {
            if let text = json["content"]?.array?.first?["text"]?.string { return text }
            if let message = json["error"]?["message"]?.string { throw ReaderFailure(message) }
        }
        throw ReaderFailure("Anthropic returned no text.")
    }
}

public struct AIResult: Equatable, Sendable {
    public var text: String
    public var provider: ProviderID
    public var providerLabel: String
    public var contextMode: ContextMode

    public init(text: String, provider: ProviderID, providerLabel: String, contextMode: ContextMode) {
        self.text = text
        self.provider = provider
        self.providerLabel = providerLabel
        self.contextMode = contextMode
    }
}

public enum ProviderLabels {
    public static func describe(_ provider: ProviderID, contextMode: ContextMode) -> String {
        let scope: String
        switch (provider, contextMode) {
        case (_, .wholeBook) where provider == .openai:
            scope = "whole book sent, your selection as focus"
        case (_, .chapterPlusPassages) where provider == .openai:
            scope = "current chapter plus related passages (the book is longer than the context window)"
        case (_, .wholeBook) where provider == .anthropic:
            scope = "whole book sent, your selection as focus"
        case (_, .chapterPlusPassages):
            scope = "current chapter plus related passages (the book is longer than the context window)"
        default:
            scope = "whole book sent, your selection as focus"
        }
        switch provider {
        case .openai:
            return "Answered by ChatGPT via the OpenAI API · \(scope)"
        case .anthropic:
            return "Answered by Claude via the Anthropic API · \(scope)"
        case .claudeCLI:
            return "Answered by Claude Code (`claude --print`) · read the whole book, focused on your selection"
        case .codexCLI:
            return "Answered by Codex (`codex exec`) · read the whole book, focused on your selection"
        case .agyCLI:
            return "Answered by Agy (`agy --print`) · read the whole book, focused on your selection"
        }
    }
}

/// Structured word lookup response for the Preview-like definition bubble and Words sidebar.
