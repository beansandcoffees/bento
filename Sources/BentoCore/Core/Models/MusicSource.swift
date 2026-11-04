import Foundation

/// A music source location selected by the user (M2: local folder only).
/// The source is a *reference* to a location on disk; it never holds or copies
/// the actual music files. Removal only drops the reference.
public struct MusicSource: Identifiable, Hashable, Sendable {
    public let id: UUID
    /// Folder the user explicitly approved via the native folder picker.
    public let url: URL

    /// Default id for programmatic use (tests, rescans of an existing source).
    public init(id: UUID = UUID(), url: URL) {
        self.id = id
        self.url = url.standardizedFileURL
    }

    /// Human-readable name shown in the UI (folder name, not full path).
    public var name: String {
        let component = url.lastPathComponent
        return component.isEmpty ? url.path : component
    }
}
