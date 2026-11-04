import Foundation
import Testing
import AVFoundation
@testable import BentoCore

/// Integration tests against the real AVPlayer engine using real audio
/// fixtures. They verify asset preparation, format acceptance, natural end
/// handling, seeking and observer cleanup — never audio *quality*, which is
/// a manual listening test (see M3 report).
@Suite("PlaybackEngine")
@MainActor
struct PlaybackEngineTests {

    private func makeRoot(_ label: String) -> URL {
        TestLibraryFactory.makeRoot(label)
    }

    // MARK: - Format verification (what actually prepares successfully)

    @Test("Real, silent uncompressed containers prepare with correct duration",
          arguments: ["wav", "aiff", "caf"])
    func prepareSucceedsForUncompressedContainers(extension ext: String) async throws {
        let root = makeRoot("fmt-\(ext)")
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Silent.\(ext)")
        try TestLibraryFactory.writeSilentAudioFile(url, seconds: 0.4)

        let engine = AVPlayerPlaybackEngine()
        let duration = try await engine.prepare(url: url)
        #expect(duration > 0.3 && duration < 0.6)
    }

    @Test("AAC and Apple Lossless m4a fixtures prepare successfully",
          arguments: [
            (label: "aac-m4a",
             settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                        AVSampleRateKey: 44100.0,
                        AVNumberOfChannelsKey: 1]),
            (label: "alac-m4a",
             settings: [AVFormatIDKey: kAudioFormatAppleLossless,
                        AVSampleRateKey: 44100.0,
                        AVNumberOfChannelsKey: 1])
          ])
    func prepareSucceedsForCompressedM4A(label: String, settings: [String: Any]) async throws {
        let root = makeRoot("fmt-\(label)")
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Silent.m4a")
        try TestLibraryFactory.writeSilentAudioFile(url, seconds: 0.4,
                                                    fileSettings: settings)

        let engine = AVPlayerPlaybackEngine()
        let duration = try await engine.prepare(url: url)
        #expect(duration > 0.3 && duration < 0.6)
    }

    @Test("Junk content in audio containers and missing files throw instead of crashing",
          arguments: ["flac", "aac", "mp3"])
    func prepareThrowsForUndecodableOrMissing(extension ext: String) async throws {
        let root = makeRoot("junk-\(ext)")
        defer { try? FileManager.default.removeItem(at: root) }

        let engine = AVPlayerPlaybackEngine()

        // Junk bytes with an audio extension: exists, readable, not decodable.
        let junk = try PlaybackFixture.writeJunkFile(
            root.appendingPathComponent("Junk.\(ext)")
        )
        await #expect(throws: (any Error).self) {
            try await engine.prepare(url: junk)
        }

        // A file that never existed.
        let missing = root.appendingPathComponent("Gone.\(ext)")
        await #expect(throws: (any Error).self) {
            try await engine.prepare(url: missing)
        }
    }

    // MARK: - Play, progress, natural end

    @Test("Playback reports progress ticks and the natural end of track")
    func progressAndNaturalEnd() async throws {
        let root = makeRoot("end-event")
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Short.wav")
        try TestLibraryFactory.writeSilentAudioFile(url, seconds: 0.4)

        let recorder = PlaybackEventRecorder()
        let engine = AVPlayerPlaybackEngine()
        engine.setEventHandler { recorder.record($0) }

        _ = try await engine.prepare(url: url)
        engine.play()

        let sawEnd = try await PlaybackTestAwait.until(timeout: 10) {
            recorder.containsFinished()
        }
        #expect(sawEnd, "the 0.4 s fixture finished naturally")
        #expect(recorder.containsProgress())
        #expect(engine.isPlaying == false || recorder.containsFinished())
        engine.stop()
    }

    @Test("Stop releases the item and no late end-of-track event arrives")
    func stopPreventsStaleEndEvents() async throws {
        let root = makeRoot("stop-events")
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Short.wav")
        try TestLibraryFactory.writeSilentAudioFile(url, seconds: 0.4)

        let recorder = PlaybackEventRecorder()
        let engine = AVPlayerPlaybackEngine()
        engine.setEventHandler { recorder.record($0) }

        _ = try await engine.prepare(url: url)
        engine.play()
        // Stop long before the fixture's 0.4 s playback would end.
        try await Task.sleep(nanoseconds: 30_000_000)
        engine.stop()

        #expect(engine.isPlaying == false)
        try await Task.sleep(nanoseconds: 800_000_000)
        #expect(!recorder.containsFinished(), "no finished events after stop")
        #expect(recorder.hasFailure == false)
    }

    @Test("Seek clamps to the item duration")
    func seekClampsToDuration() async throws {
        let root = makeRoot("seek-real")
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Linear.wav")
        try TestLibraryFactory.writeSilentAudioFile(url, seconds: 5.0)

        let engine = AVPlayerPlaybackEngine()
        let duration = try await engine.prepare(url: url)
        #expect(duration > 4.5 && duration < 5.5)

        engine.seek(to: 99)
        let reached = try await PlaybackTestAwait.until(timeout: 5) {
            engine.elapsedSeconds >= 4.5
        }
        #expect(reached, "seek clamped the out-of-range request to ~duration")
        #expect(engine.elapsedSeconds <= duration + 0.1)
        engine.stop()
    }

    @Test("Volume is stored on the player, independent of system volume")
    func volumeRoundTrip() {
        let engine = AVPlayerPlaybackEngine()
        engine.volume = 0.25
        #expect(engine.volume == 0.25)
        engine.volume = 42
        #expect(engine.volume == 1.0)
        engine.volume = -1
        #expect(engine.volume == 0.0)
    }
}
