import Foundation
import ReaderModels
import ReaderStorage

public final class AIRouter {
    public var settings: AISettings
    public var openAIKey: String?
    public var anthropicKey: String?
    public var transport: HTTPTransport
    public var runner: CommandRunning
    public var onDelta: (String) -> Void
    public var onEvent: (AIStreamEvent) -> Void

    public init(
        settings: AISettings,
        openAIKey: String? = nil,
        anthropicKey: String? = nil,
        transport: HTTPTransport,
        runner: CommandRunning,
        onDelta: @escaping (String) -> Void = { _ in },
        onEvent: @escaping (AIStreamEvent) -> Void = { _ in }
    ) {
        self.settings = settings
        self.openAIKey = openAIKey
        self.anthropicKey = anthropicKey
        self.transport = transport
        self.runner = runner
        self.onDelta = onDelta
        self.onEvent = onEvent
    }

    /// Sends immediately. Callers must not add a confirmation step.
    public func answer(
        book: BookText,
        focus: Focus?,
        purpose: AIPurpose,
        history: [ConversationTurn] = [],
        provider override: ProviderID? = nil,
        cliDirectory: String,
        originalBookPath: String? = nil,
        fs: FileSystem,
        timeout: TimeInterval = 180
    ) async throws -> AIResult {
        let provider = resolve(purpose, override: override)
        if provider.isCLI {
            return try runCLI(
                provider: provider,
                book: book,
                focus: focus,
                purpose: purpose,
                history: history,
                directory: cliDirectory,
                originalBookPath: originalBookPath,
                fs: fs,
                timeout: timeout
            )
        }
        let budget = max(256, settings.contextTokens(for: provider) - 4096)
        let prompt = PromptAssembly.assemble(book: book, focus: focus, purpose: purpose, history: history, tokenBudget: budget)
        let text: String
        final class StreamAccumulator: @unchecked Sendable {
            private let lock = NSLock()
            private var value = ""
            func append(_ delta: String) -> String {
                lock.withLock {
                    value += delta
                    return value
                }
            }
            var isEmpty: Bool {
                lock.withLock { value.isEmpty }
            }
        }
        let accumulator = StreamAccumulator()
        let emitTextDelta: @Sendable (String) -> Void = { delta in
            guard !delta.isEmpty else { return }
            let snapshot = accumulator.append(delta)
            self.onEvent(.textDelta(delta))
            self.onDelta(snapshot)
        }

        switch provider {
        case .openai:
            guard let key = openAIKey, !key.isEmpty else { throw AIErrorDiagnostic.missingKey(provider: .openai) }
            let request = OpenAIProvider.request(
                apiKey: key,
                model: settings.openAIModel,
                system: prompt.system,
                user: prompt.user,
                messages: prompt.messages,
                stream: true
            )
            let response = try await transport.sendStreaming(request) { line in
                if let delta = OpenAIProvider.streamDelta(fromLine: line) {
                    emitTextDelta(delta)
                }
            }
            guard (200..<300).contains(response.status) else {
                throw AIErrorDiagnostic.classifyHTTP(provider: .openai, status: response.status, body: response.text)
            }
            text = try OpenAIProvider.parse(response.text)
        case .anthropic:
            guard let key = anthropicKey, !key.isEmpty else { throw AIErrorDiagnostic.missingKey(provider: .anthropic) }
            let request = AnthropicProvider.request(
                apiKey: key,
                model: settings.anthropicModel,
                system: prompt.system,
                user: prompt.user,
                messages: prompt.messages,
                stream: true
            )
            let response = try await transport.sendStreaming(request) { line in
                if let delta = AnthropicProvider.streamDelta(fromLine: line) {
                    emitTextDelta(delta)
                }
            }
            guard (200..<300).contains(response.status) else {
                throw AIErrorDiagnostic.classifyHTTP(provider: .anthropic, status: response.status, body: response.text)
            }
            text = try AnthropicProvider.parse(response.text)
        case .agyCLI, .claudeCLI, .codexCLI:
            throw ReaderFailure("Internal: CLI provider handled elsewhere.")
        }
        if accumulator.isEmpty {
            onEvent(.textDelta(text))
            onDelta(text)
        }
        return AIResult(text: text, provider: provider, providerLabel: ProviderLabels.describe(provider, contextMode: prompt.contextMode), contextMode: prompt.contextMode)
    }

    /// Lightweight health probe for Settings Provider Health Matrix (no `book.txt` staging).
    public func ping(
        provider: ProviderID,
        cliDirectory: String,
        fs: FileSystem,
        timeout: TimeInterval = 25
    ) async throws -> TimeInterval {
        let started = Date()
        switch provider {
        case .openai:
            guard let key = openAIKey, !key.isEmpty else { throw AIErrorDiagnostic.missingKey(provider: .openai) }
            let request = OpenAIProvider.request(
                apiKey: key,
                model: settings.openAIModel,
                system: "Reply with OK.",
                user: "Ping.",
                stream: false,
                maxTokens: 16
            )
            let response = try await transport.send(request)
            guard (200..<300).contains(response.status) else {
                throw AIErrorDiagnostic.classifyHTTP(provider: .openai, status: response.status, body: response.text)
            }
            _ = try OpenAIProvider.parse(response.text)
            return Date().timeIntervalSince(started)
        case .anthropic:
            guard let key = anthropicKey, !key.isEmpty else { throw AIErrorDiagnostic.missingKey(provider: .anthropic) }
            let request = AnthropicProvider.request(
                apiKey: key,
                model: settings.anthropicModel,
                system: "Reply with OK.",
                user: "Ping.",
                stream: false,
                maxTokens: 16
            )
            let response = try await transport.send(request)
            guard (200..<300).contains(response.status) else {
                throw AIErrorDiagnostic.classifyHTTP(provider: .anthropic, status: response.status, body: response.text)
            }
            _ = try AnthropicProvider.parse(response.text)
            return Date().timeIntervalSince(started)
        case .agyCLI, .claudeCLI, .codexCLI:
            let executable = cliExecutable(for: provider)
            guard let executable, !executable.isEmpty else {
                throw AIErrorDiagnostic.missingCLI(provider: provider)
            }
            try fs.createDirectory(cliDirectory)
            let invocation: CLIInvocation
            switch provider {
            case .agyCLI:
                invocation = AgyCommand.invocation(
                    executable: executable,
                    prompt: "Reply with OK.",
                    workingDirectory: cliDirectory,
                    model: settings.agyModel
                )
            case .claudeCLI:
                invocation = ClaudeCommand.fastLookupInvocation(
                    executable: executable,
                    prompt: "Reply with OK.",
                    workingDirectory: cliDirectory,
                    model: "sonnet",
                    effort: "low"
                )
            case .codexCLI:
                invocation = CodexCommand.fastLookupInvocation(
                    executable: executable,
                    prompt: "Reply with OK.",
                    workingDirectory: cliDirectory,
                    model: CodexCommand.resolveSolModel(home: NSHomeDirectory(), fs: fs),
                    effort: "low"
                )
            default:
                throw AIErrorDiagnostic.missingCLI(provider: provider)
            }
            let result = try runner.run(invocation, timeout: timeout) { _ in }
            if result.cancelled { throw AIErrorDiagnostic.cancelled() }
            if result.timedOut { throw AIErrorDiagnostic.timeout(provider: provider, seconds: Int(timeout.rounded())) }
            _ = try CLIOutput.extract(provider: provider, result: result)
            return Date().timeIntervalSince(started)
        }
    }

    public func resolve(_ purpose: AIPurpose, override: ProviderID?) -> ProviderID {
        if let override { return override }
        switch purpose {
        case .explainWord:
            return settings.lookupUsesDefault ? settings.defaultProvider : settings.lookupProvider
        default:
            return settings.defaultProvider
        }
    }

    private func cliExecutable(for provider: ProviderID) -> String? {
        switch provider {
        case .agyCLI: return settings.agyCLIPath
        case .claudeCLI: return settings.claudeCLIPath
        case .codexCLI: return settings.codexCLIPath
        default: return nil
        }
    }

    private func runCLI(
        provider: ProviderID,
        book: BookText,
        focus: Focus?,
        purpose: AIPurpose,
        history: [ConversationTurn],
        directory: String,
        originalBookPath: String?,
        fs: FileSystem,
        timeout: TimeInterval
    ) throws -> AIResult {
        guard let executable = cliExecutable(for: provider), !executable.isEmpty else {
            throw AIErrorDiagnostic.missingCLI(provider: provider)
        }
        let invocation = purpose.fitsInPrompt
            ? try inlineInvocation(provider, executable: executable, book: book, focus: focus, purpose: purpose, history: history, directory: directory, fs: fs)
            : try stagedInvocation(provider, executable: executable, book: book, focus: focus, purpose: purpose, history: history, directory: directory, originalBookPath: originalBookPath, fs: fs)
        let streamParser = CLIStreamParser(provider: provider)
        var rawBuffer = ""
        var cleanText = ""
        let result = try runner.run(invocation, timeout: timeout) { chunk in
            rawBuffer += chunk
            for event in streamParser.feed(chunk) {
                switch event {
                case .phase:
                    self.onEvent(event)
                case .textDelta(let delta):
                    cleanText += delta
                    self.onEvent(event)
                    self.onDelta(cleanText)
                }
            }
        }
        for event in streamParser.finish() {
            if case .textDelta(let delta) = event {
                cleanText += delta
                onEvent(event)
                onDelta(cleanText)
            }
        }
        if result.cancelled { throw AIErrorDiagnostic.cancelled() }
        if result.timedOut { throw AIErrorDiagnostic.timeout(provider: provider, seconds: Int(timeout.rounded())) }
        let text = try CLIOutput.extract(provider: provider, result: result, fallbackStdout: rawBuffer)
        return AIResult(text: text, provider: provider, providerLabel: ProviderLabels.describe(provider, contextMode: .wholeBook), contextMode: .wholeBook)
    }

    /// The tutor reads the book from files in its own scratch folder.
    private func stagedInvocation(
        _ provider: ProviderID, executable: String, book: BookText, focus: Focus?, purpose: AIPurpose,
        history: [ConversationTurn], directory: String, originalBookPath: String?, fs: FileSystem
    ) throws -> CLIInvocation {
        onEvent(.phase("Staging workspace…"))
        try CLIWorkspace.write(
            directory: directory,
            book: book,
            focus: focus,
            question: PromptAssembly.questionText(purpose),
            history: history,
            originalBookPath: originalBookPath,
            citesPages: purpose.citesPages,
            fs: fs
        )
        let prompt = purpose.citesPages ? CLIWorkspace.prompt : CLIWorkspace.promptWithoutCitations
        switch provider {
        case .agyCLI:
            return AgyCommand.invocation(executable: executable, prompt: prompt, workingDirectory: directory, model: settings.agyModel)
        case .claudeCLI:
            return ClaudeCommand.invocation(executable: executable, prompt: prompt, workingDirectory: directory)
        case .codexCLI:
            return CodexCommand.invocation(executable: executable, prompt: prompt, workingDirectory: directory)
        default:
            throw ReaderFailure("Not a terminal provider.")
        }
    }

    /// The passage and the text around it go in the prompt, with no files and no tools.
    private func inlineInvocation(
        _ provider: ProviderID, executable: String, book: BookText, focus: Focus?, purpose: AIPurpose,
        history: [ConversationTurn], directory: String, fs: FileSystem
    ) throws -> CLIInvocation {
        try fs.createDirectory(directory)
        let prompt = PromptAssembly.inline(PromptAssembly.assemble(book: book, focus: focus, purpose: purpose, history: history, tokenBudget: 12_000))
        switch provider {
        case .agyCLI:
            return AgyCommand.fastLookupInvocation(executable: executable, prompt: prompt, workingDirectory: directory, model: settings.agyModel)
        case .claudeCLI:
            return ClaudeCommand.fastLookupInvocation(executable: executable, prompt: prompt, workingDirectory: directory)
        case .codexCLI:
            return CodexCommand.fastLookupInvocation(executable: executable, prompt: prompt, workingDirectory: directory)
        default:
            throw ReaderFailure("Not a terminal provider.")
        }
    }
}
