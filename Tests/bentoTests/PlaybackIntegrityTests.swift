import Foundation
import Testing
import AVFoundation
@testable import BentoCore

/// M3 read-only guarantee: an entire playback session (prepare → play →
/// natural end → automatic advance → stop) must leave the source files
/// byte-identical, in place, and untouched (same rule as the M2 scan tests).
@Suite("PlaybackIntegrity")
@MainActor
struct PlaybackIntegrityTests {

    @Test("Full playback session never modifies, moves or deletes source files")
    func playbackSessionIsReadOnly() async throws {
        let root = TestLibraryFactory.makeRoot("m3-playback-integrity")
        defer { try? FileManager.default.removeItem(at: root) }

        try TestLibraryFactory.writeSilentAudioFile(
            root.appendingPathComponent("First.wav"), seconds: 0.4
        )
        try TestLibraryFactory.writeSilentAudioFile(
            root.appendingPathComponent("Second.m4a"), seconds: 0.3,
            fileSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44100.0,
                AVNumberOfChannelsKey: 1
            ]
        )
        try PlaybackFixture.writeJunkFile(
            root.appendingPathComponent("Broken.flac")
        )

        let first = PlaybackFixture.track(root.appendingPathComponent("First.wav"))
        let second = PlaybackFixture.track(root.appendingPathComponent("Second.m4a"))
        let broken = PlaybackFixture.track(root.appendingPathComponent("Broken.flac"))
        let tracks = [first, second, broken]

        let before = try IntegritySnapshot.capture(root)

        // Real engine; the queue deliberately contains the broken flac so the
        // full failure/skip path is exercised against real files as well.
        let vm = PlaybackViewModel(engine: AVPlayerPlaybackEngine())
        vm.startPlayback(tracks: tracks, startIndex: 0)

        // First track plays, ends naturally, queue advances to the second…
        try await PlaybackTestAwait.until(timeout: 10) {
            vm.currentTrack == second && vm.state == .playing
        }
        // …which also ends naturally. The broken flac is then attempted once,
        // fails to decode, and — as the queue is exhausted — playback gives
        // up with a persistent error state (correct per the M3 rules, and an
        // honest read-only check across the failure path as well).
        try await PlaybackTestAwait.until(timeout: 10) {
            if case .failed = vm.state { return true }
            return false
        }
        #expect(vm.state != .playing && vm.state != .loading,
                "nothing should be loading or active after the queue gave up")
        #expect(vm.currentTrack == broken)

        let after = try IntegritySnapshot.capture(root)
        #expect(before == after, "source files must be untouched by playback")
        #expect(before.firstDifference(against: after) == nil)
        #expect(FileManager.default.fileExists(atPath: root.path),
                "source folder must still exist")
    }
}
