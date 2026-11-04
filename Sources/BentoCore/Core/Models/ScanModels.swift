import Foundation

/// Lifecycle state of a single source scan, exposed to the UI.
public enum ScanState: Equatable, Sendable {
    case idle
    /// File discovery phase; `discovered` counts audio files found so far.
    case scanning(discovered: Int)
    /// Scan finished; `skipped` counts subfolders/files that could not be read.
    case completed(tracks: Int, skipped: Int)
    /// Scan was cancelled by the user; partially discovered tracks remain visible.
    case cancelled(tracks: Int)
    /// Scan could not run (read errors during enumeration).
    case failed(message: String)
    /// Source no longer exists or is not readable (e.g. volume unmounted).
    case unavailable(message: String)
}

/// Result of the pure file-discovery pass (no metadata yet).
public struct ScanOutcome: Sendable {
    /// Discovered audio file URLs, in enumeration order.
    public var audioFiles: [URL] = []
    /// Number of locations that could not be read (permissions, I/O errors).
    public var unreadableCount: Int = 0
    /// First human-readable error encountered, for reporting.
    public var firstUnreadableError: String?

    public init() {}
}

public enum ScannerError: LocalizedError {
    case sourceNotAccessible(URL)

    public var errorDescription: String? {
        switch self {
        case .sourceNotAccessible(let url):
            return "The folder “\(url.lastPathComponent)” could not be opened."
        }
    }
}
