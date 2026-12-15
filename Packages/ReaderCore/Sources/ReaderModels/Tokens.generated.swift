// Generated from spec/tokens.json by Scripts/gen-tokens.py. Do not edit by hand.
import Foundation

public enum SharedTokens {
    public static let version = 2

    public enum Highlight {
        public static let opacity: Double = 0.38
        public static let defaultID: Int = 1
        public static let hex: [String] = ["F2C94C", "6FCF97", "56CCF2", "F28FB1", "BB6BD9", "F2994A"]
    }

    public enum SyncStatus {
        public static let priority: [String] = ["error", "storageFull", "conflict", "offline", "syncing", "synced"]
        public static let syncedDotHex = "27AE60"
        public static let syncedLabel = "Synced"
        public static let syncingDotHex = "2F80ED"
        public static let syncingLabel = "Syncing…"
        public static let syncingAnimates = true
        public static let offlineDotHex = "8E8E93"
        public static let offlineLabel = "Offline, changes saved"
        public static let conflictDotHex = "F2994A"
        public static let conflictLabel = "2 versions to review"
        public static let errorDotHex = "EB5757"
        public static let errorLabel = "Can't reach Mac mini"
        public static let errorAction = "Retry"
        public static let storageFullDotHex = "EB5757"
        public static let storageFullLabel = "Mac mini is full"
        public static let storageFullDetail = "Books paused. Highlights and notes still sync."
        public static let storageFullAction = "Check again"
        public static let storageFullBookBadge = "Waiting for space"
    }
}
