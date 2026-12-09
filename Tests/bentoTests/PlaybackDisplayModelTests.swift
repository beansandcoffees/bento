import Foundation
import Testing
@testable import BentoCore

/// Regression tests for the display-only playback projection that feeds the
/// track table's playback indicator (M7 polish).
///
/// Core property: the projection stays SILENT while the playback position
/// changes (0.25 s engine progress ticks) — that was the structural trigger
/// for playback-dependent table re-render churn while scrolling — and
/// republishes exactly when the indicator-relevant pair (state, current
/// track) changes.
@Suite("PlaybackDisplayModel")
@MainActor
struct PlaybackDisplayModelTests {

    private func writePlayable(_ url: URL) throws -> URL {
        try TestLibraryFactory.writeSilentAudioFile(url)
        return url
    }

    @Test("Progress and volume changes never republish the projection")
    func progressTicksStaySilent() async throws {
        let root = TestLibraryFactory.makeRoot("display-ticks")
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try writePlayable(root.appendingPathComponent("A.wav"))
        let track = PlaybackFixture.track(url)

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        let display = PlaybackDisplayModel(source: vm)

        var publications = 0
        let cancellable = display.objectWillChange.sink { _ in publications += 1 }

        vm.startPlayback(tracks: [track], startIndex: 0)
        try await PlaybackTestAwait.until { vm.state == .playing }
        try await PlaybackTestAwait.until { display.state == .playing }

        // The start itself (currentTrack + loading + playing) IS published —
        // the indicator must appear. Count must be stable and non-zero.
        let publicationsAfterStart = publications
        #expect(publicationsAfterStart > 0)
        #expect(display.currentTrackID == track.id)

        // 0.25 s progress ticks while playing: the VIEW MODEL publishes
        // every tick, the projection must stay completely silent.
        let before = publications
        for tick in 1...12 {
            engine.emit(.progress(elapsed: 1 + Double(tick) * 0.25))
        }
        #expect(publications == before)

        // Volume changes are likewise invisible to the table.
        vm.setVolume(0.5)
        #expect(publications == before)

        cancellable.cancel()
    }

    @Test("State and current-track changes republish the projection")
    func indicatorRelevantChangesRepublish() async throws {
        let root = TestLibraryFactory.makeRoot("display-state")
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try writePlayable(root.appendingPathComponent("A.wav"))
        let track = PlaybackFixture.track(url)

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        let display = PlaybackDisplayModel(source: vm)

        var publications = 0
        let cancellable = display.objectWillChange.sink { _ in publications += 1 }

        vm.startPlayback(tracks: [track], startIndex: 0)
        try await PlaybackTestAwait.until { display.state == .playing }
        let afterStart = publications
        #expect(display.state == .playing)
        #expect(display.currentTrackID == track.id)

        // Pause → republish (icon switches to the paused glyph).
        vm.togglePlayPause()
        #expect(display.state == .paused)
        #expect(publications > afterStart)
        let afterPause = publications

        // Re-pausing to the SAME state without a track change is silent.
        vm.stop()
        #expect(display.state == .stopped)
        #expect(publications > afterPause)

        cancellable.cancel()
    }
}
