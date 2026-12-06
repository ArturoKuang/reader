#if READER_E2E
import AppKit
import Foundation
import ReaderCore

/// Dispatches all 15 wire protocol commands from `E2ESocketServer` onto the main thread
/// and returns structured JSON response envelopes (spec §7.5.2).
final class E2EDriverRouter {
    static let shared = E2EDriverRouter()

    private init() {}

    func handle(_ request: E2ERequestEnvelope, completion: @escaping (E2EResponseEnvelope) -> Void) {
        let isReadOnlyPoll = request.command == "state"
            || request.command == "signals"
            || request.command == "tree"
            || request.command == "metrics"

        if isReadOnlyPoll {
            E2EIdleTracker.shared.beginDriverPoll()
        }

        DispatchQueue.main.async {
            if !isReadOnlyPoll {
                E2EIdleTracker.shared.noteActivity()
            }
            let finish: (E2EResponseEnvelope) -> Void = { response in
                if isReadOnlyPoll {
                    E2EIdleTracker.shared.endDriverPoll()
                }
                completion(response)
            }
            self.dispatchOnMain(request, finish: finish)
        }
    }

    private func dispatchOnMain(
        _ request: E2ERequestEnvelope,
        finish: @escaping (E2EResponseEnvelope) -> Void
    ) {
        do {
            switch request.command {
            case "tree":
                let window = stringParam("window", in: request.params)
                let result = E2ETreeWalker.shared.buildTree(windowFilter: window)
                finish(try ok(request.id, result))

            case "press":
                let ref = try requireStringParam("ref", in: request.params)
                let result = try E2EInputActions.press(ref: ref)
                finish(try ok(request.id, result))

            case "click":
                let ref = stringParam("ref", in: request.params)
                let point = pointParam("point", in: request.params)
                let window = stringParam("window", in: request.params)
                let count = intParam("count", in: request.params) ?? 1
                let button = stringParam("button", in: request.params) ?? "left"
                let result = try E2EInputActions.click(
                    ref: ref,
                    point: point,
                    windowName: window,
                    count: count,
                    button: button
                )
                finish(try ok(request.id, result))

            case "key":
                let key = try requireStringParam("key", in: request.params)
                let modifiers = stringArrayParam("modifiers", in: request.params)
                let result = try E2EInputActions.key(key: key, modifiers: modifiers)
                finish(try ok(request.id, result))

            case "text":
                let str = try requireStringParam("string", in: request.params)
                let result = E2EInputActions.insertText(str)
                finish(try ok(request.id, result))

            case "menu":
                let path = stringArrayParam("path", in: request.params)
                let result = try E2EInputActions.menu(path: path)
                finish(try ok(request.id, result))

            case "openBook":
                let path = try requireStringParam("path", in: request.params)
                E2EWebAndSelection.openBook(path: path) { outcome in
                    switch outcome {
                    case .success(let result):
                        finish(self.encodeOK(request.id, result))
                    case .failure(let error):
                        finish(self.encodeError(request.id, error))
                    }
                }

            case "openURL":
                let url = try requireStringParam("url", in: request.params)
                let result = try E2EDeepLinkAndVault.openURL(urlString: url)
                finish(try ok(request.id, result))

            case "linkVault":
                let path = try requireStringParam("path", in: request.params)
                let result = try E2EDeepLinkAndVault.linkVault(path: path)
                finish(try ok(request.id, result))

            case "selectQuote":
                let quote = try requireStringParam("quote", in: request.params)
                let prefix = stringParam("prefix", in: request.params)
                let suffix = stringParam("suffix", in: request.params)
                let occurrence = intParam("occurrence", in: request.params)
                E2EWebAndSelection.selectQuote(
                    quote: quote,
                    prefix: prefix,
                    suffix: suffix,
                    occurrence: occurrence
                ) { outcome in
                    switch outcome {
                    case .success(let result):
                        finish(self.encodeOK(request.id, result))
                    case .failure(let error):
                        finish(self.encodeError(request.id, error))
                    }
                }

            case "web":
                let script = try requireStringParam("script", in: request.params)
                let window = stringParam("window", in: request.params)
                E2EWebAndSelection.webQuery(script: script, windowName: window) { outcome in
                    switch outcome {
                    case .success(let result):
                        finish(self.encodeOK(request.id, result))
                    case .failure(let error):
                        finish(self.encodeError(request.id, error))
                    }
                }

            case "signals":
                let since = intParam("since", in: request.params) ?? 0
                let result = E2EMetricsAndSnapshot.signals(since: since)
                finish(try ok(request.id, result))

            case "state":
                let result = E2EMetricsAndSnapshot.state()
                finish(try ok(request.id, result))

            case "snapshot":
                let window = stringParam("window", in: request.params)
                let result = try E2EMetricsAndSnapshot.snapshot(windowName: window)
                finish(try ok(request.id, result))

            case "metrics":
                let timingsOnly = boolParam("timingsOnly", in: request.params) ?? false
                E2EMetricsAndSnapshot.metrics(timingsOnly: timingsOnly) { result in
                    finish(self.encodeOK(request.id, result))
                }

            case "appearance":
                let mode = try requireStringParam("mode", in: request.params)
                let result = try E2EMetricsAndSnapshot.appearance(mode: mode)
                finish(try ok(request.id, result))

            case "quit":
                finish(try ok(request.id, E2EQuitResult(quitting: true)))

            default:
                throw E2EDriverCommandError(code: "unknown_command", message: "Unknown E2E command '\(request.command)'")
            }
        } catch {
            finish(encodeError(request.id, error))
        }
    }

    // MARK: - Envelope & Param Helpers

    private func ok<T: Encodable>(_ id: String, _ payload: T) throws -> E2EResponseEnvelope {
        let json = try E2EWireJSON.fromEncodable(payload)
        return E2EResponseEnvelope(id: id, ok: true, result: json, error: nil)
    }

    private func encodeOK<T: Encodable>(_ id: String, _ payload: T) -> E2EResponseEnvelope {
        do {
            return try ok(id, payload)
        } catch {
            return encodeError(id, error)
        }
    }

    private func encodeError(_ id: String, _ error: Error) -> E2EResponseEnvelope {
        if let cmdErr = error as? E2EDriverCommandError {
            return E2EResponseEnvelope(
                id: id,
                ok: false,
                result: nil,
                error: E2EWireError(code: cmdErr.code, message: cmdErr.message)
            )
        }
        return E2EResponseEnvelope(
            id: id,
            ok: false,
            result: nil,
            error: E2EWireError(code: "error", message: error.localizedDescription)
        )
    }

    private func stringParam(_ key: String, in params: [String: E2EWireJSON]) -> String? {
        params[key]?.value.string
    }

    private func requireStringParam(_ key: String, in params: [String: E2EWireJSON]) throws -> String {
        guard let value = stringParam(key, in: params) else {
            throw E2EDriverCommandError(code: "invalid_params", message: "Missing required string param '\(key)'")
        }
        return value
    }

    private func intParam(_ key: String, in params: [String: E2EWireJSON]) -> Int? {
        params[key]?.value.int
    }

    private func boolParam(_ key: String, in params: [String: E2EWireJSON]) -> Bool? {
        guard case .bool(let flag)? = params[key]?.value else { return nil }
        return flag
    }

    private func stringArrayParam(_ key: String, in params: [String: E2EWireJSON]) -> [String] {
        guard let arr = params[key]?.value.array else { return [] }
        return arr.compactMap(\.string)
    }

    private func pointParam(_ key: String, in params: [String: E2EWireJSON]) -> E2EElementPoint? {
        guard let obj = params[key]?.value.object,
              case .number(let x) = obj["x"],
              case .number(let y) = obj["y"] else { return nil }
        return E2EElementPoint(x: x, y: y)
    }
}
#endif
