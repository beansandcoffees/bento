import Foundation
import Testing
@testable import BentoCore

/// State-machine and product-rule tests for the playback orchestration layer,
/// driven entirely through the mock engine (no actual audio).
@Suite("PlaybackViewModel")
@MainActor
struct PlaybackViewModelTests {

    // MARK: - Fixture

    /// Creates a temp root with real, readable fixture files and returns
    /// (root, urls). Real files matter because the view model pre-flights
    /// existence/readability before preparing an asset.
    private func makeRoot(_ label: String) -> URL {
        let root = TestLibraryFactory.makeRoot(label)
        return root
    }

    private func writePlayable(_ url: URL, seconds: Double = 0.3) throws -> URL {
        try TestLibraryFactory.writeSilentAudioFile(url, seconds: seconds)
        return url
    }

    // MARK: - Starting playback

    @Test("Starts playback from an arbitrary index of the snapshot")
    func startFromArbitraryIndex() async throws {
        let root = makeRoot("start")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try writePlayable(root.appendingPathComponent("A.wav"))
        let b = try writePlayable(root.appendingPathComponent("B.wav"), seconds: 0.2)
        let tracks = [PlaybackFixture.track(a), PlaybackFixture.track(b)]

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        vm.startPlayback(tracks: tracks, startIndex: 1)

        try await PlaybackTestAwait.until { vm.state == .playing }
        #expect(vm.currentTrack == tracks[1])
        #expect(vm.duration == 60)
        #expect(engine.preparedURLs == [b])
        #expect(engine.playCount == 1)
        #expect(vm.queue.currentTrack == tracks[1])
    }

    @Test("Starting with an empty track list is a no-op")
    func startWithEmptyList() {
        let vm = PlaybackViewModel(engine: MockPlaybackEngine())
        vm.startPlayback(tracks: [], startIndex: 0)
        #expect(vm.state == .stopped)
        #expect(vm.currentTrack == nil)
        #expect(vm.queue.isEmpty)
    }

    // MARK: - Play/pause/stop transitions

    @Test("Play and pause transition cleanly")
    func playPauseTransitions() async throws {
        let root = makeRoot("pause")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try writePlayable(root.appendingPathComponent("A.wav"))
        let tracks = [PlaybackFixture.track(a)]

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        vm.startPlayback(tracks: tracks, startIndex: 0)
        try await PlaybackTestAwait.until { vm.state == .playing }

        engine.emit(.progress(elapsed: 1.5))
        #expect(vm.elapsed == 1.5)

        vm.togglePlayPause()
        #expect(vm.state == .paused)
        #expect(engine.pauseCount == 1)

        // Periodic ticks are ignored while paused? No: paused is a valid
        // update target (e.g. after seeking), so elapsed may still change.
        engine.emit(.progress(elapsed: 1.6))
        #expect(vm.elapsed == 1.6)

        vm.togglePlayPause()
        #expect(vm.state == .playing)
        #expect(engine.playCount == 2)
    }

    @Test("Stop halts playback, keeps the queue, and Play restarts the track")
    func stopAndRestart() async throws {
        let root = makeRoot("stop")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try writePlayable(root.appendingPathComponent("A.wav"))
        let tracks = [PlaybackFixture.track(a)]

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        vm.startPlayback(tracks: tracks, startIndex: 0)
        try await PlaybackTestAwait.until { vm.state == .playing }
        engine.emit(.progress(elapsed: 12))
        vm.stop()

        #expect(vm.state == .stopped)
        #expect(vm.elapsed == 0)
        #expect(engine.stopCount == 2,
                "one stop from the initial engine switch, one explicit stop")
        #expect(vm.currentTrack == tracks[0], "the last track stays visible")

        // Pause-like engine events must not move the bar after a stop.
        engine.emit(.progress(elapsed: 5))
        #expect(vm.elapsed == 0)

        vm.togglePlayPause()
        try await PlaybackTestAwait.until { vm.state == .playing }
        #expect(engine.playCount == 2)
        #expect(engine.stopCount == 3,
                "restarting releases the previous item before loading again")
        #expect(engine.preparedURLs == [a, a], "restart re-prepares the asset")
    }

    // MARK: - Seeking

    @Test("Seek positions are clamped to the loaded duration")
    func seekClamping() async throws {
        let root = makeRoot("seek")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try writePlayable(root.appendingPathComponent("A.wav"))
        let tracks = [PlaybackFixture.track(a)]

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        vm.startPlayback(tracks: tracks, startIndex: 0)
        try await PlaybackTestAwait.until { vm.state == .playing }

        vm.seek(to: -3)
        #expect(engine.seekTargets == [0])
        #expect(vm.elapsed == 0)

        vm.seek(to: 999)
        #expect(engine.seekTargets == [0, 60])
        #expect(vm.elapsed == 60)

        vm.seek(to: 12.5)
        #expect(engine.seekTargets == [0, 60, 12.5])
        #expect(vm.elapsed == 12.5)

        // Unknown duration (nothing playable loaded) → seek is rejected.
        let vmEmpty = PlaybackViewModel(engine: MockPlaybackEngine())
        vmEmpty.seek(to: 5)
    }

    @Test("Seek is ignored while a track is still loading")
    func seekIgnoredWhileLoading() async throws {
        let root = makeRoot("seek-loading")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try writePlayable(root.appendingPathComponent("A.wav"))
        let b = try writePlayable(root.appendingPathComponent("B.wav"))
        let tracks = [PlaybackFixture.track(a), PlaybackFixture.track(b)]

        let engine = MockPlaybackEngine()
        engine.prepareDelay[a] = 0.4
        let vm = PlaybackViewModel(engine: engine)
        vm.startPlayback(tracks: tracks, startIndex: 0)

        try await PlaybackTestAwait.until { vm.state == .loading }
        vm.seek(to: 10)
        #expect(engine.seekTargets.isEmpty)

        try await PlaybackTestAwait.until { vm.state == .playing }
        vm.seek(to: 10)
        #expect(engine.seekTargets == [10])
    }

    // MARK: - Volume

    @Test("Volume is clamped to 0…1 and reaches the engine")
    func volumeClamping() {
        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        vm.setVolume(-5)
        #expect(vm.volume == 0)
        #expect(engine.volume == 0)
        vm.setVolume(0.5)
        #expect(vm.volume == 0.5)
        vm.setVolume(2)
        #expect(vm.volume == 1)
    }

    // MARK: - Natural end + D3

    @Test("Natural end advances to the next track automatically")
    func naturalEndAdvances() async throws {
        let root = makeRoot("end-advance")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try writePlayable(root.appendingPathComponent("A.wav"))
        let b = try writePlayable(root.appendingPathComponent("B.wav"))
        let tracks = [PlaybackFixture.track(a), PlaybackFixture.track(b)]

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        vm.startPlayback(tracks: tracks, startIndex: 0)
        try await PlaybackTestAwait.until { vm.state == .playing }

        engine.emit(.finished)
        try await PlaybackTestAwait.until { vm.state == .playing && vm.currentTrack == tracks[1] }
        #expect(engine.playCount == 2)
        #expect(engine.preparedURLs == [a, b])
    }

    @Test("End of the final track stops playback without looping (D3)")
    func endOfQueueStops() async throws {
        let root = makeRoot("end-stop")
        defer { try? FileManager.default.removeItem(at: root) }
        let only = try writePlayable(root.appendingPathComponent("Only.wav"))
        let tracks = [PlaybackFixture.track(only)]

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        vm.startPlayback(tracks: tracks, startIndex: 0)
        try await PlaybackTestAwait.until { vm.state == .playing }

        engine.emit(.finished)
        try await PlaybackTestAwait.until { vm.state == .stopped }
        #expect(engine.playCount == 1)
        #expect(vm.currentTrack == tracks[0], "last track remains shown")
        #expect(vm.elapsed == vm.duration, "bar shows the finished position")
    }

    // MARK: - Previous (D2)

    @Test("Previous restarts the current track after more than 3 seconds")
    func previousRestartAfterThreshold() async throws {
        let root = makeRoot("prev-restart")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try writePlayable(root.appendingPathComponent("A.wav"))
        let b = try writePlayable(root.appendingPathComponent("B.wav"))
        let tracks = [PlaybackFixture.track(a), PlaybackFixture.track(b)]

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        vm.startPlayback(tracks: tracks, startIndex: 1)
        try await PlaybackTestAwait.until { vm.state == .playing }
        engine.emit(.progress(elapsed: 3.1))

        vm.skipToPrevious()
        #expect(vm.currentTrack == tracks[1])
        #expect(vm.elapsed == 0)
        #expect(engine.seekTargets == [0], "restart seeks, no re-prepare")
        #expect(engine.preparedURLs == [b])
        #expect(vm.state == .playing)
    }

    @Test("Previous navigates back within the 3-second threshold")
    func previousNavigatesBack() async throws {
        let root = makeRoot("prev-back")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try writePlayable(root.appendingPathComponent("A.wav"))
        let b = try writePlayable(root.appendingPathComponent("B.wav"))
        let tracks = [PlaybackFixture.track(a), PlaybackFixture.track(b)]

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        vm.startPlayback(tracks: tracks, startIndex: 1)
        try await PlaybackTestAwait.until { vm.state == .playing }
        engine.emit(.progress(elapsed: 1.0))

        vm.skipToPrevious()
        try await PlaybackTestAwait.until { vm.currentTrack == tracks[0] && vm.state == .playing }
        #expect(engine.preparedURLs == [b, a], "navigating back loads the new track")
        #expect(engine.seekTargets.isEmpty)
        #expect(vm.state == .playing)
    }

    @Test("Previous at the queue start restarts the first track (D2)")
    func previousAtStartRestarts() async throws {
        let root = makeRoot("prev-first")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try writePlayable(root.appendingPathComponent("A.wav"))
        let tracks = [PlaybackFixture.track(a)]

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        vm.startPlayback(tracks: tracks, startIndex: 0)
        try await PlaybackTestAwait.until { vm.state == .playing }
        engine.emit(.progress(elapsed: 20))

        vm.skipToPrevious()
        #expect(vm.currentTrack == tracks[0])
        #expect(vm.queue.currentIndex == 0)
        #expect(engine.seekTargets == [0])
        #expect(engine.preparedURLs == [a])
    }

    // MARK: - Missing / unplayable files + anti-loop

    @Test("A missing file is skipped automatically without crashing")
    func missingFileSkips() async throws {
        let root = makeRoot("missing")
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = root.appendingPathComponent("Gone.wav")
        let good = try writePlayable(root.appendingPathComponent("Good.wav"))
        let tracks = [PlaybackFixture.track(missing), PlaybackFixture.track(good)]

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        vm.startPlayback(tracks: tracks, startIndex: 0)

        try await PlaybackTestAwait.until { vm.state == .playing && vm.currentTrack == tracks[1] }
        #expect(engine.playCount == 1)
        #expect(engine.preparedURLs == [good])
        #expect(engine.seekTargets.isEmpty)
    }

    @Test("An unplayable file is skipped automatically too")
    func unplayableFileSkips() async throws {
        let root = makeRoot("unplayable")
        defer { try? FileManager.default.removeItem(at: root) }
        let broken = try PlaybackFixture.writeJunkFile(root.appendingPathComponent("Broken.flac"))
        let good = try writePlayable(root.appendingPathComponent("Good.wav"))
        let tracks = [PlaybackFixture.track(broken), PlaybackFixture.track(good)]

        let engine = MockPlaybackEngine()
        engine.prepareOutcomes[broken] = .failure(PlaybackEngineError.notPlayable)
        let vm = PlaybackViewModel(engine: engine)
        vm.startPlayback(tracks: tracks, startIndex: 0)

        try await PlaybackTestAwait.until { vm.state == .playing && vm.currentTrack == tracks[1] }
        #expect(engine.playCount == 1)
    }

    @Test("All-unplayable queues stop with a visible error (anti-loop)")
    func antiLoopStopsEverything() async throws {
        let root = makeRoot("anti-loop")
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = root.appendingPathComponent("Gone.wav")
        let broken = try PlaybackFixture.writeJunkFile(root.appendingPathComponent("Broken.flac"))
        let tracks = [PlaybackFixture.track(missing), PlaybackFixture.track(broken)]

        let engine = MockPlaybackEngine()
        engine.prepareOutcomes[broken] = .failure(PlaybackEngineError.notPlayable)
        let vm = PlaybackViewModel(engine: engine)
        vm.startPlayback(tracks: tracks, startIndex: 0)

        try await PlaybackTestAwait.until {
            if case .failed = vm.state { return true }
            return false
        }
        #expect(engine.playCount == 0, "no track ever reached audio playback")
        // The missing file failed at pre-flight and never reached the engine;
        // the broken file got exactly one prepare attempt.
        #expect(engine.preparedURLs == [broken])
        #expect(engine.isPlaying == false)
        #expect(vm.consecutiveUnplayableCount == 2)
    }

    @Test("A runtime failure mid-track skips forward gracefully")
    func runtimeFailureSkips() async throws {
        let root = makeRoot("runtime-fail")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try writePlayable(root.appendingPathComponent("A.wav"))
        let missing = root.appendingPathComponent("Gone.wav")
        let tracks = [PlaybackFixture.track(a), PlaybackFixture.track(missing)]

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        vm.startPlayback(tracks: tracks, startIndex: 0)
        try await PlaybackTestAwait.until { vm.state == .playing }

        // Engine reports a runtime decode failure for the playing item.
        engine.emit(.failed(message: "decode error"))
        try await PlaybackTestAwait.until {
            if case .failed = vm.state { return true }
            return false
        }
        #expect(engine.playCount == 1, "next track is missing, so nothing plays")
        #expect(engine.preparedURLs == [a])
        #expect(engine.isPlaying == false)
    }

    // MARK: - Stale operations

    @Test("A new playback request invalidates pending operations")
    func staleOperationsInvalidated() async throws {
        let root = makeRoot("stale")
        defer { try? FileManager.default.removeItem(at: root) }
        let slow = try writePlayable(root.appendingPathComponent("Slow.wav"))
        let fast = try writePlayable(root.appendingPathComponent("Fast.wav"))
        let tracks = [PlaybackFixture.track(slow), PlaybackFixture.track(fast)]

        let engine = MockPlaybackEngine()
        engine.prepareDelay[slow] = 0.4
        let vm = PlaybackViewModel(engine: engine)

        vm.startPlayback(tracks: tracks, startIndex: 0)
        vm.startPlayback(tracks: tracks, startIndex: 1)

        try await PlaybackTestAwait.until { vm.state == .playing && vm.currentTrack == tracks[1] }
        #expect(engine.playCount == 1)

        // Give the stale prepare time to land; it must not change anything.
        try await Task.sleep(nanoseconds: 600_000_000)
        #expect(engine.preparedURLs == [slow, fast])
        #expect(engine.playCount == 1)
        #expect(vm.currentTrack == tracks[1])
        #expect(vm.state == .playing)
    }

    // MARK: - D1 source removal

    @Test("Removing the playing track's source stops playback and clears the queue (D1)")
    func removeCurrentSourceStops() async throws {
        let root = makeRoot("d1-current")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try writePlayable(root.appendingPathComponent("A.wav"))
        let b = try writePlayable(root.appendingPathComponent("B.wav"))
        let sourceA = UUID()
        let trackA = Track(sourceID: sourceA, fileURL: a)
        let trackB = Track(sourceID: UUID(), fileURL: b)
        let tracks = [trackA, trackB]

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        vm.startPlayback(tracks: tracks, startIndex: 0)
        try await PlaybackTestAwait.until { vm.state == .playing }

        vm.sourceWasRemoved(sourceA)
        #expect(vm.state == .stopped)
        #expect(vm.currentTrack == nil)
        #expect(vm.duration == nil)
        #expect(vm.elapsed == 0)
        #expect(vm.queue.tracks == [trackB])
        #expect(vm.queue.currentIndex == nil)
        #expect(engine.isPlaying == false)
    }

    @Test("Removing another source keeps playback running (D1)")
    func removeOtherSourceContinues() async throws {
        let root = makeRoot("d1-other")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try writePlayable(root.appendingPathComponent("A.wav"))
        let b = try writePlayable(root.appendingPathComponent("B.wav"))
        let trackA = Track(sourceID: UUID(), fileURL: a)
        let sourceB = UUID()
        let trackB = Track(sourceID: sourceB, fileURL: b)
        let tracks = [trackA, trackB]

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        vm.startPlayback(tracks: tracks, startIndex: 1)
        try await PlaybackTestAwait.until { vm.state == .playing }

        vm.sourceWasRemoved(trackA.sourceID)
        #expect(vm.state == .playing)
        #expect(vm.currentTrack == trackB)
        #expect(vm.queue.tracks == [trackB])
        #expect(vm.queue.currentIndex == 0, "index is remapped into the cleaned snapshot")

        // The cleaned queue still advances and stops correctly.
        engine.emit(.finished)
        try await PlaybackTestAwait.until { vm.state == .stopped }
        #expect(engine.playCount == 1, "no reload of the running track")
    }
}
