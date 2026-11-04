import Foundation

/// A track discovered during a scan of a source. Session-only in M2.
/// `title`/`artist`/`album`/`duration` are display data read from the file;
/// anything missing stays nil so the UI can fall back gracefully.
public struct Track: Identifiable, Hashable, Sendable {
    public let id: UUID
    /// Source this discovery belongs to (echo only; Track does not own the file).
    public let sourceID: UUID
    /// Original file location. Read-only by contract. Never copied or changed.
    public let fileURL: URL
    /// Lowercased file extension of the discovered file.
    public let fileExtension: String
    /// Metadata read from the file; all optional.
    public let title: String?
    public let artist: String?
    public let album: String?
    public let duration: Double?

    public init(sourceID: UUID, fileURL: URL, title: String? = nil, artist: String? = nil,
                album: String? = nil, duration: Double? = nil) {
        self.id = UUID()
        self.sourceID = sourceID
        self.fileURL = fileURL
        self.fileExtension = fileURL.pathExtension.lowercased()
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
    }

    /// Filename fallback whenever the file has no readable title metadata.
    public var displayTitle: String {
        title ?? fileURL.deletingPathExtension().lastPathComponent
    }

    /// Duration formatted as m:ss (or h:mm:ss beyond an hour); "—" when unavailable.
    public var durationText: String {
        guard let duration, duration.isFinite, duration > 0 else { return "—" }
        let total = Int(duration.rounded())
        let seconds = total % 60
        let minutes = (total / 60) % 60
        let hours = total / 3600
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }
}
