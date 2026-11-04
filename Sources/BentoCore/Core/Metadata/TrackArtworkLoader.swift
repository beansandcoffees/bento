import Foundation
import AVFoundation
import ImageIO

/// Reads the embedded artwork of a single audio file on demand (M4).
///
/// Contract:
/// - Strictly read-only (AVAsset metadata load only; files are never written).
/// - Deliberately NOT used during library scans: extracting artwork for every
///   track would slow scans down (especially on network mounts) and waste
///   memory; only the currently playing track needs artwork.
/// - Decoding happens off the main thread via ImageIO and produces a
///   *bounded thumbnail*, so very large embedded covers are never decoded at
///   full resolution.
/// - Missing, corrupt or unsupported artwork yields `nil` — never a thrown
///   error into the caller, mirroring `TrackMetadataReader`'s tolerance.
public struct TrackArtworkLoader: Sendable {

    /// Maximum edge length of the returned thumbnail in pixels.
    public let maxThumbnailPixelSize: Int

    public init(maxThumbnailPixelSize: Int = 512) {
        self.maxThumbnailPixelSize = max(maxThumbnailPixelSize, 64)
    }

    /// nil when the file has no readable embedded artwork (no tag, corrupt
    /// file, or undecodable bitmap payload).
    public func readArtwork(from fileURL: URL) async -> CGImage? {
        let asset = AVURLAsset(url: fileURL)
        let items: [AVMetadataItem]
        do {
            items = try await asset.load(.commonMetadata)
        } catch {
            return nil
        }

        guard let item = AVMetadataItem.metadataItems(
            from: items, filteredByIdentifier: .commonIdentifierArtwork
        ).first else { return nil }

        let data: Data?
        do {
            data = try await item.load(.dataValue)
        } catch {
            return nil
        }
        guard let data, !data.isEmpty else { return nil }

        // Bitmap decoding must not block the main thread; the result is an
        // immutable CGImage, so the detached decode is safe.
        let maxSize = maxThumbnailPixelSize
        return await Task.detached(priority: .utility) {
            Self.makeThumbnail(from: data, maxPixelSize: maxSize)
        }.value
    }

    /// Pure ImageIO decoding: bitmap data → bounded thumbnail.
    /// Returns nil for empty, corrupt or unsupported bitmap payloads.
    static func makeThumbnail(from data: Data, maxPixelSize: Int) -> CGImage? {
        guard !data.isEmpty, maxPixelSize > 0 else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
