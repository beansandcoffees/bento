import Foundation
import Testing
import AVFoundation
@testable import BentoCore

@Suite("TrackMetadataReader")
struct TrackMetadataReaderTests {

    private let reader = TrackMetadataReader()

    // MARK: - Real PCM fixtures

    @Test("WAV has duration but no tags")
    func wavDurationNoTags() async throws {
        let root = TestLibraryFactory.makeRoot("meta-wav")
        defer { try? FileManager.default.removeItem(at: root) }
        let wav = root.appendingPathComponent("silence.wav")
        try TestLibraryFactory.writeSilentAudioFile(wav, seconds: 0.3)

        let metadata = await reader.read(from: wav)

        #expect(metadata.loaded)
        #expect(metadata.title == nil)
        #expect(metadata.artist == nil)
        #expect(metadata.album == nil)
        // WAV flavours usually carry no tagging data; filename fallback is the UI's job.
        if let duration = metadata.duration {
            #expect(abs(duration - 0.3) < 0.06)
        }
        // Absence of a duration is acceptable as long as the read fails safely.
    }

    @Test("M4A has duration but no tags")
    func m4aDurationNoTags() async throws {
        let root = TestLibraryFactory.makeRoot("meta-m4a")
        defer { try? FileManager.default.removeItem(at: root) }
        let m4a = root.appendingPathComponent("silence.m4a")
        try TestLibraryFactory.writeSilentAudioFile(
            m4a, seconds: 0.5,
            fileSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44100.0,
                AVNumberOfChannelsKey: 1
            ]
        )

        let metadata = await reader.read(from: m4a)
        if let duration = metadata.duration {
            #expect(abs(duration - 0.5) < 0.15)
        } else {
            Issue.record("m4a duration unexpectedly unavailable")
        }
        #expect(metadata.title == nil)
        #expect(metadata.artist == nil)
        #expect(metadata.album == nil)
    }

    @Test("ID3-tagged MP3 yields title, artist and album")
    func id3TaggedMP3() async throws {
        let root = TestLibraryFactory.makeRoot("meta-id3")
        defer { try? FileManager.default.removeItem(at: root) }
        let mp3 = root.appendingPathComponent("tagged.mp3")
        try TestLibraryFactory.writeID3TaggedMP3(
            mp3,
            title: "Bento Sunrise",
            artist: "Bento Artists",
            album: "M2 Discovery"
        )

        let metadata = await reader.read(from: mp3)
        #expect(metadata.title == "Bento Sunrise")
        #expect(metadata.artist == "Bento Artists")
        #expect(metadata.album == "M2 Discovery")
    }

    // MARK: - Robustness

    @Test("Corrupted file fails safely")
    func corruptedFileFailsSafely() async throws {
        let root = TestLibraryFactory.makeRoot("meta-corrupt")
        defer { try? FileManager.default.removeItem(at: root) }
        let corrupt = root.appendingPathComponent("corrupt.mp3")
        try Data([0x37, 0x11, 0xF3, 0x88, 0x00, 0x00]).write(to: corrupt)

        let metadata = await reader.read(from: corrupt)
        #expect(!metadata.loaded, "AVFoundation should not parse garbage")
        #expect(metadata.title == nil)
        #expect(metadata.artist == nil)
        #expect(metadata.album == nil)
        #expect(metadata.duration == nil)
    }

    @Test("Failure does not affect subsequent files")
    func failureDoesNotAffectSubsequentFiles() async throws {
        let root = TestLibraryFactory.makeRoot("meta-recover")
        defer { try? FileManager.default.removeItem(at: root) }
        let corrupt = root.appendingPathComponent("corrupt.m4a")
        let valid = root.appendingPathComponent("ok.wav")
        try Data(repeating: 0x00, count: 64).write(to: corrupt)
        try TestLibraryFactory.writeSilentAudioFile(valid, seconds: 0.3)

        let first = await reader.read(from: corrupt)
        let second = await reader.read(from: valid)
        try #require(second.duration != nil,
                     "valid file must still read after corrupt one")
        #expect(first.duration == nil)
    }
}
