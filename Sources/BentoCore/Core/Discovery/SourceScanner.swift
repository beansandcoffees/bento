import Foundation

/// Recursive file discovery inside one user-selected source folder.
///
/// Guarantees:
/// - Read-only: only enumerates; never creates, modifies or deletes anything.
/// - Cooperative cancellation via Task.isCancelled (throws CancellationError).
/// - Never follows symbolic links, so symlink loops and links pointing outside
///   the folder cannot pull in foreign data.
/// - Missing/unreadable entries are skipped and counted, never fatal.
/// - Cyclic directory trees (rare NAS edge cases) are guarded via
///   (device, inode) pairs: a directory is never walked twice.
public enum SourceScanner {
    /// Progress is reported every N discovered files (coarse; tests rely on it).
    public static let progressStride = 100

    /// Walks `folder` recursively and returns discovered audio files plus
    /// diagnostics. Must run off the main thread (Swift Concurrency).
    public static func scan(
        folder: URL,
        progressStride: Int = SourceScanner.progressStride,
        progress: (@Sendable (Int) -> Void)? = nil
    ) async throws -> ScanOutcome {
        var outcome = ScanOutcome()
        let fm = FileManager.default
        var visitedDirectories = Set<UInt64>()

        // Attributes are fetched on demand via resourceValues.
        let keys: [URLResourceKey] = [
            .isRegularFileKey,
            .isSymbolicLinkKey
        ]

        // NSEnumerator's nextObject() is used directly: Sequence iteration
        // (for-in) is unavailable in async contexts.
        let enumerator = fm.enumerator(
            at: folder,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { url, error in
                outcome.unreadableCount += 1
                if outcome.firstUnreadableError == nil {
                    outcome.firstUnreadableError =
                        "\(error.localizedDescription) – \(url.lastPathComponent)"
                }
                return true                 // keep going; one bad subtree is not fatal
            }
        )

        guard let enumerator else {
            throw ScannerError.sourceNotAccessible(folder)
        }

        var discovered = 0
        while let rawItem = enumerator.nextObject() {
            if Task.isCancelled { throw CancellationError() }
            guard let itemURL = rawItem as? URL else { continue }

            guard let values = try? itemURL.resourceValues(forKeys: Set(keys))
            else { continue }

            // Never follow symbolic links (files or directories).
            if values.isSymbolicLink == true { continue }

            guard values.isRegularFile == true else {
                // Directory: cycle guard so a visited directory is never walked twice.
                if let key = Self.directoryKey(itemURL.path) {
                    if !visitedDirectories.insert(key).inserted {
                        enumerator.skipDescendants()
                    }
                }
                continue
            }

            guard AudioFileFilter.isSupportedAudioFile(itemURL.lastPathComponent)
            else { continue }

            outcome.audioFiles.append(itemURL)
            discovered += 1
            if progressStride > 0,
               discovered % progressStride == 0, let progress {
                progress(discovered)
            }
        }

        if Task.isCancelled { throw CancellationError() }
        progress?(discovered)
        return outcome
    }

    /// (device, inode) pair for the cycle guard. `stat` is metadata-only and
    /// never touches file contents.
    private static func directoryKey(_ path: String) -> UInt64? {
        var status = stat()
        guard stat(path, &status) == 0 else { return nil }
        return (UInt64(status.st_dev) << 32) ^ UInt64(status.st_ino)
    }
}
