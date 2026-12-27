import Foundation
import ReaderCore

/// Chip states from `spec/tokens.json` v2 (generated in `SharedTokens.SyncStatus`). Priority is the only order that matters.
public enum SyncChipState: String, Equatable, Sendable, CaseIterable {
    case error
    case storageFull
    case conflict
    case offline
    case syncing
    case synced

    /// Something only the reader can put right.
    public var needsAttention: Bool { self == .error || self == .storageFull || self == .conflict }

    public static let priority: [SyncChipState] = SharedTokens.SyncStatus.priority.compactMap(SyncChipState.init(rawValue:))

    public var dotHex: String {
        switch self {
        case .synced: return SharedTokens.SyncStatus.syncedDotHex
        case .syncing: return SharedTokens.SyncStatus.syncingDotHex
        case .offline: return SharedTokens.SyncStatus.offlineDotHex
        case .conflict: return SharedTokens.SyncStatus.conflictDotHex
        case .error: return SharedTokens.SyncStatus.errorDotHex
        case .storageFull: return SharedTokens.SyncStatus.storageFullDotHex
        }
    }

    public func label(conflictCount: Int = 0, waitingBookCount: Int = 0, serverName: String = SyncClientConfiguration.defaultServerName) -> String {
        switch self {
        case .synced: return SharedTokens.SyncStatus.syncedLabel
        case .syncing: return SharedTokens.SyncStatus.syncingLabel
        case .offline: return SharedTokens.SyncStatus.offlineLabel
        case .conflict:
            let n = max(conflictCount, 1)
            return n == 1 ? "1 version to review" : "\(n) versions to review"
        case .error: return "Can't reach \(serverName)"
        case .storageFull: return "\(serverName) is full"
        }
    }

    public var detail: String? {
        switch self {
        case .storageFull: return SharedTokens.SyncStatus.storageFullDetail
        default: return nil
        }
    }

    public var action: String? {
        switch self {
        case .error: return SharedTokens.SyncStatus.errorAction
        case .storageFull: return SharedTokens.SyncStatus.storageFullAction
        default: return nil
        }
    }

    public var bookBadge: String? {
        self == .storageFull ? SharedTokens.SyncStatus.storageFullBookBadge : nil
    }

    public var animates: Bool { self == .syncing && SharedTokens.SyncStatus.syncingAnimates }

    /// Picks the highest-priority active condition. `error` beats `storageFull` beats `conflict`, etc.
    public static func resolve(
        unreachable: Bool,
        storageFull: Bool,
        conflictCount: Int,
        offline: Bool,
        syncing: Bool
    ) -> SyncChipState {
        if unreachable { return .error }
        if storageFull { return .storageFull }
        if conflictCount > 0 { return .conflict }
        if offline { return .offline }
        if syncing { return .syncing }
        return .synced
    }
}

public struct SyncStatusSnapshot: Equatable, Sendable {
    public var state: SyncChipState
    public var conflictCount: Int
    public var waitingBookCount: Int
    public var lastError: String?
    public var hostCaption: String
    public var isPaired: Bool

    public init(
        state: SyncChipState,
        conflictCount: Int = 0,
        waitingBookCount: Int = 0,
        lastError: String? = nil,
        hostCaption: String = "",
        isPaired: Bool = false
    ) {
        self.state = state
        self.conflictCount = conflictCount
        self.waitingBookCount = waitingBookCount
        self.lastError = lastError
        self.hostCaption = hostCaption
        self.isPaired = isPaired
    }

    public var label: String { state.label(conflictCount: conflictCount, waitingBookCount: waitingBookCount) }
    public var detail: String? { state.detail }
    public var action: String? { state.action }
    public var bookBadge: String? { state.bookBadge }
}
