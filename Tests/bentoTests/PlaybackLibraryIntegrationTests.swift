import Foundation
import Testing
@testable import BentoCore

/// Integration between the M2 library orchestration and the M3 playback
/// layer: scans may run while audio plays, and removing a source flows
/// through the D1 hook into the playback layer.
@Suite("PlaybackLibraryIntegration")
@MainActor
struct PlaybackLibraryIntegrationTests {

    /// Bounded wait for a source to reach the completed scan state.
    private func waitScanCompleted(of viewModel: MusicLibraryViewModel, sourceID: UUID?) async throws {
        for _ in 0 ..< 200 {
            if let sourceID,
               case .completed = viewModel.scanStates[sourceID] {
                return
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        Issue.record("scan did not complete within the allotted time")
    }

    @Test("Rescanning does not interrupt the currently playing track")
    func rescanDoesNotInterruptPlayback() async throws {
        let root = TestLibraryFactory.makeRoot("m3-rescan")
        defer { try? FileManager.default.removeItem(at: root) }
        try TestLibraryFactory.writeSilentAudioFile(
            root.appendingPathComponent("R1.wav"), seconds: 0.4
        )
        try TestLibraryFactory.writeSilentAudioFile(
            root.appendingPathComponent("R2.wav"), seconds: 0.4
        )

        let library = await MusicLibraryViewModel()
        await library.addSource(at: root)
        let sourceID = library.sources.first?.id
        try await waitScanCompleted(of: library, sourceID: sourceID)

        let snapshot = library.allTracks
        #expect(snapshot.count == 2)

        let engine = MockPlaybackEngine()
        let playback = PlaybackViewModel(engine: engine)
        playback.startPlayback(tracks: snapshot, startIndex: 1)
        try await PlaybackTestAwait.until {
            playback.state == .playing && playback.currentTrack == snapshot[1]
        }
        let playingChunk = engine.preparedURLs
        let stopCountBeforeRescan = engine.stopCount

        library.rescan(sourceID: sourceID!)
        try await waitScanCompleted(of: library, sourceID: sourceID)

        #expect(playback.state == .playing, "rescan must never stop playback")
        #expect(playback.currentTrack == snapshot[1])
        #expect(engine.preparedURLs == playingChunk, "no reload of the running track")
        #expect(engine.playCount == 1)
        #expect(engine.stopCount == stopCountBeforeRescan,
                "rescan must not touch the player")
    }

    @Test("Removing a source during playback stops it through the D1 hook")
    func removalHookStopsPlaybackOfRemovedSource() async throws {
        let root = TestLibraryFactory.makeRoot("m3-removal-hook")
        defer { try? FileManager.default.removeItem(at: root) }
        try TestLibraryFactory.writeSilentAudioFile(
            root.appendingPathComponent("L1.wav"), seconds: 0.4
        )
        try TestLibraryFactory.writeSilentAudioFile(
            root.appendingPathComponent("L2.wav"), seconds: 0.4
        )

        let library = await MusicLibraryViewModel()
        await library.addSource(at: root)
        let sourceID = library.sources.first?.id
        try await waitScanCompleted(of: library, sourceID: sourceID)

        let snapshot = library.allTracks
        let engine = MockPlaybackEngine()
        let playback = PlaybackViewModel(engine: engine)
        library.onSourceRemoved = { playback.sourceWasRemoved($0) }

        playback.startPlayback(tracks: snapshot, startIndex: 0)
        try await PlaybackTestAwait.until {
            playback.state == .playing && playback.currentTrack == snapshot[0]
        }

        library.removeSource(id: sourceID!)
        try #require(library.sources.isEmpty)
        #expect(playback.state == .stopped, "the playing source was removed (D1)")
        #expect(playback.currentTrack == nil)
        #expect(playback.queue.isEmpty)
        #expect(engine.isPlaying == false)
        #expect(FileManager.default.fileExists(atPath: root.path),
                "removal must never touch the files on disk")
    }
}
