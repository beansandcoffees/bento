import Foundation
import AVFoundation

/// Reads display metadata (title, artist, album, duration) from audio files
/// using the modern asynchronous AVFoundation API.
///
/// Contract:
/// - Strictly read-only. AVAsset only reads; nothing is ever written back.
/// - A file that cannot be decoded yields empty metadata (`loaded == false`);
///   it never throws into the caller and never blocks other files.
/// - Missing tags remain nil; the caller (UI) applies filename fallbacks.
public struct TrackMetadataReader: Sendable {
    public struct Metadata: Sendable {
        public var title: String?
        public var artist: String?
        public var album: String?
        public var duration: Double?
        /// false when AVFoundation could not open/parse the file at all
        /// (e.g. corrupted data). The file still appears as a track.
        public var loaded: Bool
    }

    public func read(from fileURL: URL) async -> Metadata {
        let asset = AVURLAsset(url: fileURL)

        let duration: Double?
        let items: [AVMetadataItem]
        do {
            // Both loads throw; a single inner try is sufficient per line.
            duration = Self.validDuration(try await asset.load(.duration))
            items = try await asset.load(.commonMetadata)
        } catch {
            return Metadata(title: nil, artist: nil, album: nil,
                            duration: nil, loaded: false)
        }

        async let title = Self.commonString(for: .commonIdentifierTitle, in: items)
        async let artist = Self.commonString(for: .commonIdentifierArtist, in: items)
        async let album = Self.commonString(for: .commonIdentifierAlbumName, in: items)

        return Metadata(title: await title,
                        artist: await artist,
                        album: await album,
                        duration: duration,
                        loaded: true)
    }

    private static func validDuration(_ time: CMTime) -> Double? {
        guard time.isValid,
              time.isNumeric,
              !time.isIndefinite,
              time.seconds.isFinite,
              time.seconds > 0
        else { return nil }
        return time.seconds
    }

    private static func commonString(
        for identifier: AVMetadataIdentifier,
        in items: [AVMetadataItem]
    ) async -> String? {
        guard let item = AVMetadataItem.metadataItems(
            from: items, filteredByIdentifier: identifier
        ).first else { return nil }
        return try? await item.load(.stringValue)
    }
}
