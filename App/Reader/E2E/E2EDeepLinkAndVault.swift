#if READER_E2E
import AppKit
import Foundation
import ReaderCore

/// Debug-only in-process `openURL` and `linkVault` commands so E2E flows never touch
/// LaunchServices (`open reader://…`) or macOS `NSOpenPanel` (spec §4, §7.5.7, §7.5.8).
enum E2EDeepLinkAndVault {
    static func openURL(urlString: String) throws -> E2EOpenURLResult {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "reader" else {
            throw E2EDriverCommandError(
                code: "invalid_params",
                message: "openURL only accepts 'reader://' URLs, got '\(urlString)'"
            )
        }
        guard let delegate = NSApp.delegate as? AppDelegate else {
            throw E2EDriverCommandError(code: "no_delegate", message: "AppDelegate unavailable for openURL")
        }
        delegate.application(NSApp, open: [url])
        return E2EOpenURLResult(opened: true, url: trimmed)
    }

    static func linkVault(path: String) throws -> E2ELinkVaultResult {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.hasPrefix("/") else {
            throw E2EDriverCommandError(code: "invalid_params", message: "linkVault requires an absolute folder path")
        }
        guard let rawRoot = ProcessInfo.processInfo.environment[ProcessEnvironmentResolver.qaRootKey],
              !rawRoot.isEmpty else {
            throw E2EDriverCommandError(code: "not_isolated", message: "linkVault requires READER_QA_ROOT")
        }
        let canonicalRoot = ProcessEnvironmentResolver.canonicalizePath(rawRoot)
        let canonicalTarget = ProcessEnvironmentResolver.canonicalizePath(trimmed)
        guard ProcessEnvironmentResolver.isSameOrDescendant(canonicalTarget, of: canonicalRoot) else {
            throw E2EDriverCommandError(
                code: "forbidden_path",
                message: "linkVault refuses paths outside READER_QA_ROOT: \(canonicalTarget)"
            )
        }
        guard let controller = E2EWebAndSelection.activeReaderController(windowName: nil) else {
            throw E2EDriverCommandError(code: "no_document", message: "No open Reader document window for linkVault")
        }
        let linked = controller.applyVaultLink(folderPath: canonicalTarget)
        return E2ELinkVaultResult(linked: linked, path: canonicalTarget, notice: controller.session?.notice)
    }
}
#endif
