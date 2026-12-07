import Foundation
@_exported import ReaderSecrets

public enum SyncKeychainAccount {
    public static let credential = "taildrive.credential"
    /// No longer written: the sync database keeps it. Read only to recover a lost database.
    public static let deviceId = "taildrive.deviceId"
    /// No longer written: the sync database keeps it. Read only to recover a lost database.
    public static let serverId = "taildrive.serverId"
}
