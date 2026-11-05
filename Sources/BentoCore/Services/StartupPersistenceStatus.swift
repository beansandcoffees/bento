import SwiftUI
import BentoCore

/// App confined status of the very first persistence boot path (M5 Phase 6).
///
/// Only states the user must SEE are enumerated; a healthy boot (`.fresh` /
/// `.loaded`) is deliberately absent — it produces NO startup notice at all.
/// The enum is pure protocol-free presentation logic and therefore unit
/// testable, including the promise each message makes:
/// - `recoveredFromBackup` claims loading succeeded AND saving will resume.
/// - Both `rejected…` claims explicitly that nothing was changed/overwritten
///   and that the session runs read-only (changes cannot be saved).
/// - `sessionOnly` honestly says the session cannot persist.
public enum StartupPersistenceStatus: Equatable, Sendable {

    /// No persistent storage could be initialized (`BentoLibraryStore` nil):
    /// the WHOLE session runs memory-only.
    case sessionOnly

    /// The primary `library.json` was unreadable but the `library.json.bak`
    /// was valid: in-memory recovery happened; the next change resaves both.
    case recoveredFromBackup

    /// The document decoded but carries a schema version this build cannot
    /// read (typically a NEWER app version). Read-only safe mode.
    case rejectedUnsupportedSchema(version: Int)

    /// Neither the primary file nor the backup could be read/decoded.
    /// Read-only safe mode.
    case rejectedUnreadable

    /// The v1→v2 schema migration (M6.1) could not complete safely. The
    /// carried failure kind decides what the copy may promise:
    /// - snapshot problems keep the session READ-ONLY (no secured data).
    /// - a failed migration save keeps the migrated state live in memory;
    ///   the original data is safe on disk and a snapshot was created.
    case migrationBlocked(BentoLibraryStore.MigrationFailure)

    /// Concise, non-blocked UI copy. Never claims a failed save succeeded;
    /// never promises automatic repair. Data on disk is described as untouched
    /// wherever that is true (store contract).
    public var explanationText: String {
        switch self {
        case .sessionOnly:
            return "bentō could not open its library storage, so this session runs without saving. Sources, My Music and playlist changes live only in memory and are lost when you quit; your library data on disk was not touched."
        case .recoveredFromBackup:
            return "bentō recovered your library from its backup copy (the main library file was unreadable). Everything is loaded and saving works again from the next change; the damaged file stays untouched until then."
        case .rejectedUnsupportedSchema:
            return "This library file was written by a newer app version, so bentō cannot read it. Nothing was changed or overwritten: the file stays untouched on disk, and this session runs in read-only mode (changes cannot be saved)."
        case .rejectedUnreadable:
            return "bentō cannot read its library file or its backup, so this session runs in read-only mode to protect your data. Nothing was changed or overwritten, and changes cannot be saved."
        case .migrationBlocked(let failure):
            switch failure {
            case .snapshotNotAvailable(let reason):
                return "bentō needs to upgrade your library to the current version, but could not secure a safety copy of your existing data first (\(reason)). Nothing was changed or overwritten, and this session runs in read-only mode (changes cannot be saved) until the problem is solved."
            case .persistenceFailed(let reason):
                return "bentō upgraded your library collections and secured a safety copy of the original data, but saving the upgraded data failed (\(reason)). Your original library data is untouched on disk; the upgrade is active in this session and completes permanently with your next successful change or restart."
            }
        }
    }
}
