import Foundation
import ReaderCore

/// Extensible sync error code. Known rev-3 protocol and local error codes are typed;
/// unknown future server codes preserve their exact wire string via `.other(String)`.
public enum SyncErrorCode: RawRepresentable, Equatable, Hashable, Sendable, ExpressibleByStringLiteral {
    case unauthorized
    case forbidden
    case notFound
    case badRequest
    case changeIdReused
    case hashMismatch
    case rangeNotSatisfiable
    case tooLarge
    case alreadyResolved
    case staleBase
    case uploadOffsetMismatch
    case serverBusy
    case useRegister
    case unknownBook
    case badBase
    case notOwner
    case diskFull
    case quotaExceeded
    case network
    case corruptDownload
    case uploadRetryLimit
    case store
    case other(String)

    public init(rawValue: String) {
        switch rawValue {
        case "unauthorized": self = .unauthorized
        case "forbidden": self = .forbidden
        case "not_found": self = .notFound
        case "bad_request": self = .badRequest
        case "change_id_reused": self = .changeIdReused
        case "hash_mismatch": self = .hashMismatch
        case "range_not_satisfiable": self = .rangeNotSatisfiable
        case "too_large": self = .tooLarge
        case "already_resolved": self = .alreadyResolved
        case "stale_base": self = .staleBase
        case "upload_offset_mismatch": self = .uploadOffsetMismatch
        case "server_busy": self = .serverBusy
        case "use_register": self = .useRegister
        case "unknown_book": self = .unknownBook
        case "bad_base": self = .badBase
        case "not_owner": self = .notOwner
        case "disk_full": self = .diskFull
        case "quota_exceeded": self = .quotaExceeded
        case "network": self = .network
        case "corrupt_download": self = .corruptDownload
        case "upload_retry_limit": self = .uploadRetryLimit
        case "store": self = .store
        default: self = .other(rawValue)
        }
    }

    public init(stringLiteral value: String) {
        self.init(rawValue: value)
    }

    public var rawValue: String {
        switch self {
        case .unauthorized: return "unauthorized"
        case .forbidden: return "forbidden"
        case .notFound: return "not_found"
        case .badRequest: return "bad_request"
        case .changeIdReused: return "change_id_reused"
        case .hashMismatch: return "hash_mismatch"
        case .rangeNotSatisfiable: return "range_not_satisfiable"
        case .tooLarge: return "too_large"
        case .alreadyResolved: return "already_resolved"
        case .staleBase: return "stale_base"
        case .uploadOffsetMismatch: return "upload_offset_mismatch"
        case .serverBusy: return "server_busy"
        case .useRegister: return "use_register"
        case .unknownBook: return "unknown_book"
        case .badBase: return "bad_base"
        case .notOwner: return "not_owner"
        case .diskFull: return "disk_full"
        case .quotaExceeded: return "quota_exceeded"
        case .network: return "network"
        case .corruptDownload: return "corrupt_download"
        case .uploadRetryLimit: return "upload_retry_limit"
        case .store: return "store"
        case .other(let raw): return raw
        }
    }
}

public struct SyncAPIError: Error, Equatable, Sendable {
    public var status: Int
    public var errorCode: SyncErrorCode
    public var message: String

    public var code: String {
        get { errorCode.rawValue }
        set { errorCode = SyncErrorCode(rawValue: newValue) }
    }

    public init(status: Int, code: SyncErrorCode, message: String) {
        self.status = status
        self.errorCode = code
        self.message = message
    }

    public init(status: Int, code: String, message: String) {
        self.status = status
        self.errorCode = SyncErrorCode(rawValue: code)
        self.message = message
    }

    public var isDiskFull: Bool { errorCode == .diskFull || status == 507 }
    public var isQuotaExceeded: Bool { errorCode == .quotaExceeded }
    public var isUnauthorized: Bool { status == 401 || errorCode == .unauthorized }
    public var isNetwork: Bool { errorCode == .network }

    public static func parse(status: Int, data: Data) -> SyncAPIError {
        if let object = try? JSONSupport.jsonObject(from: data),
           let error = object.object("error"),
           let code = error.string("code") {
            return SyncAPIError(status: status, code: SyncErrorCode(rawValue: code), message: error.string("message") ?? code)
        }
        let fallback = String(data: data, encoding: .utf8) ?? "HTTP \(status)"
        return SyncAPIError(
            status: status,
            code: status == 0 ? .network : .other("http_\(status)"),
            message: fallback
        )
    }

    public static func network(_ message: String) -> SyncAPIError {
        SyncAPIError(status: 0, code: .network, message: message)
    }
}
