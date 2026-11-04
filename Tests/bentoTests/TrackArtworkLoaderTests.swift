import Foundation
import Testing
import AVFoundation
@testable import BentoCore

@Suite("TrackArtworkLoader")
struct TrackArtworkLoaderTests {

    // MARK: - Real audio fixtures

    @Test("WAV without artwork yields nil")
    func wavWithoutArtwork() async throws {
        let root = TestLibraryFactory.makeRoot("artwork-wav")
        defer { try? FileManager.default.removeItem(at: root) }
        let wav = root.appendingPathComponent("silence.wav")
        try TestLibraryFactory.writeSilentAudioFile(wav, seconds: 0.3)

        let artwork = await TrackArtworkLoader().readArtwork(from: wav)
        #expect(artwork == nil)
    }

    @Test("ID3-tagged MP3 with embedded PNG artwork yields a bounded thumbnail")
    func id3ArtworkMP3() async throws {
        let root = TestLibraryFactory.makeRoot("artwork-id3")
        defer { try? FileManager.default.removeItem(at: root) }
        let png = try #require(ImageFixtures.makePNGData(width: 900, height: 700))
        let mp3 = root.appendingPathComponent("cover.mp3")
        try TestLibraryFactory.writeID3ArtworkMP3(mp3, title: "Cover Track", png: png)

        // Sanity check: the fixture itself must carry the artwork identifier.
        let asset = AVURLAsset(url: mp3)
        let items = try await asset.load(.commonMetadata)
        #expect(AVMetadataItem.metadataItems(
            from: items, filteredByIdentifier: .commonIdentifierArtwork
        ).count > 0)

        let artwork = try #require(
            await TrackArtworkLoader().readArtwork(from: mp3),
            "embedded PNG artwork must decode"
        )
        #expect(artwork.width > 0)
        #expect(artwork.height > 0)
        // Thumbnail must be bounded: no full-resolution decode.
        #expect(artwork.width <= 512)
        #expect(artwork.height <= 512)
        // Aspect ratio is preserved (900×700 → 512×~398).
        #expect(abs(Double(artwork.width) / Double(artwork.height) - 900.0 / 700.0) < 0.05)
    }

    @Test("Corrupted file fails safely with nil")
    func corruptedFileFailsSafely() async throws {
        let root = TestLibraryFactory.makeRoot("artwork-corrupt")
        defer { try? FileManager.default.removeItem(at: root) }
        let corrupt = root.appendingPathComponent("corrupt.mp3")
        try Data([0x37, 0x11, 0xF3, 0x88, 0x00, 0x00]).write(to: corrupt)

        let artwork = await TrackArtworkLoader().readArtwork(from: corrupt)
        #expect(artwork == nil)
    }

    // MARK: - ImageIO decoding path

    @Test("Thumbnail decode bounds the output size")
    func thumbnailBoundsOutputSize() throws {
        let png = try #require(ImageFixtures.makePNGData(width: 900, height: 700))
        let thumbnail = try #require(
            TrackArtworkLoader.makeThumbnail(from: png, maxPixelSize: 512)
        )
        #expect(thumbnail.width <= 512)
        #expect(thumbnail.height <= 512)
    }

    @Test("Corrupt, empty or invalid bitmap payloads fail safely")
    func invalidBitmapPayloadsFailSafely() {
        #expect(TrackArtworkLoader.makeThumbnail(from: Data(repeating: 0x41, count: 256),
                                                 maxPixelSize: 512) == nil)
        #expect(TrackArtworkLoader.makeThumbnail(from: Data(), maxPixelSize: 512) == nil)
        #expect(TrackArtworkLoader.makeThumbnail(from: Data(repeating: 0x41, count: 8),
                                                 maxPixelSize: 0) == nil)
    }
}
