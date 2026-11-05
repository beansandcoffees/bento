import Foundation

/// Persistent, stable reference to one audio file inside a music source (M5).
///
/// Identity contract:
/// - A `TrackRef` is the pair `(sourceID, relativePath)`. `relativePath` is a
///   POSIX-style ("/"-separated) path relative to the source's root folder.
/// - The same file in the same source produces the same `TrackRef` after a
///   rescan and after an application restart — `Track.id` (a per-scan UUID)
///   must never be used as a persistent identity.
/// - Different sources never collide: the `sourceID` is part of the identity.
/// - The path is stored *lexically* exactly as the scanner enumerated it
///   (Unicode and case preserved). Cases differing only in letter case are
///   distinct values; on a case-insensitive filesystem (APFS default) they
///   denote the same file, which is a rename from the scanner's point of view
///   and therefore resolves as "unavailable" — never autosubstituted.
/// - Symbolic links can never make a relative path escape the source root:
///   `SourceScanner` never follows symlinks and only yields regular files
///   *below* the root.
///
/// Data safety: the persisted value must never encode an escaping path
/// (`..`, absolute paths). Validation happens both on construction and on
/// Codable decoding, so a tampered or corrupted document can never smuggle
/// an escaping reference past the persistence layer.
public struct TrackRef: Hashable, Codable, Sendable {
    /// The music source the file belongs to.
    public let sourceID: UUID
    /// Path relative to the source root, "/"-separated, e.g. `"Album/01 Song.mp3"`.
    public let relativePath: String

    // MARK: - Construction

    /// Creates a reference after validating `relativePath`. Returns nil for
    /// empty, absolute, escaping or otherwise ambiguous paths.
    public init?(sourceID: UUID, relativePath: String) {
        guard let path = Self.validated(relativePath) else { return nil }
        self.sourceID = sourceID
        self.relativePath = path
    }

    /// Computes the relative path of `fileURL` inside the source root
    /// `rootURL`, or nil when the file is not actually contained in the root.
    public static func relativePath(of fileURL: URL, in rootURL: URL) -> String? {
        // standardizedFileURL resolves ".", ".." and redundant separators, so
        // the comparison operates on canonical POSIX paths.
        var rootPath = rootURL.standardizedFileURL.path
        if rootPath.hasSuffix("/") { rootPath.removeLast() }
        let filePath = fileURL.standardizedFileURL.path

        // Fully containment-checked prefix (no lexical "root-evil" trick).
        guard filePath.hasPrefix(rootPath + "/") else { return nil }

        let relative = String(filePath.dropFirst(rootPath.count + 1))
        return validated(relative)
    }

    // MARK: - Validation

    /// Validates a relative path; returns the accepted path or nil.
    ///
    /// Rules:
    /// - non-empty, non-absolute (no leading "/"), no NUL bytes
    /// - no "." / ".." components, no empty components ("a//b", "a/")
    /// - backslashes are ordinary filename characters on POSIX and allowed
    private static func validated(_ raw: String) -> String? {
        guard !raw.isEmpty,
              !raw.hasPrefix("/"),
              !raw.contains("\0")
        else { return nil }

        let components = raw.split(separator: "/", omittingEmptySubsequences: false)
        for component in components {
            switch component {
            case "", ".", "..":
                return nil
            default:
                continue
            }
        }
        return raw
    }
}

// MARK: - Codable (validated)

public extension TrackRef {
    private enum CodingKeys: String, CodingKey {
        case sourceID
        case relativePath
    }

    /// Decodes with the same validation as `init?` — an escaping or malformed
    /// path in a stored document throws instead of silently loading.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sourceID = try container.decode(UUID.self, forKey: .sourceID)
        relativePath = try container.decode(String.self, forKey: .relativePath)
        guard Self.validated(relativePath) == relativePath else {
            throw DecodingError.dataCorruptedError(
                forKey: .relativePath, in: container,
                debugDescription: "TrackRef contains an escaping or malformed relative path"
            )
        }
    }
}
