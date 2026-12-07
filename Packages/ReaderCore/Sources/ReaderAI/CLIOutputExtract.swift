import Foundation
import ReaderStorage
import ReaderModels

extension CLIOutput {
    static func extract(provider: ProviderID, result: CommandResult, fallbackStdout: String = "") throws -> String {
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
