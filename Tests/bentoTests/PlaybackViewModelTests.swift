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

    // MARK: - Shuffle & Repeat (feat/shuffle-repeat)

    @Test("Shuffle on keeps the current track and navigates the shuffled order")
    func shuffleToggleKeepsCurrentTrack() async throws {
        let root = makeRoot("shuffle-toggle")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try writePlayable(root.appendingPathComponent("A.wav"))
        let b = try writePlayable(root.appendingPathComponent("B.wav"))
        let c = try writePlayable(root.appendingPathComponent("C.wav"))
        let tracks = [PlaybackFixture.track(a), PlaybackFixture.track(b),
                      PlaybackFixture.track(c)]

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        vm.startPlayback(tracks: tracks, startIndex: 1)
        try await PlaybackTestAwait.until { vm.state == .playing }

        vm.toggleShuffle()
        #expect(vm.shuffleEnabled)
        #expect(vm.currentTrack == tracks[1], "the current track keeps playing")
        #expect(vm.state == .playing)
        #expect(vm.queue.tracks == tracks, "the snapshot/table order is untouched")
        #expect(vm.queue.playOrder?.first == 1, "the current track leads the round")
        #expect(vm.queue.orderPosition == 0)
        #expect(Set(vm.queue.playOrder ?? []) == Set(0 ..< 3), "a full permutation")

        // Next follows the shuffled order.
        vm.skipToNext()
        try await PlaybackTestAwait.until { vm.queue.orderPosition == 1 }
        #expect(vm.currentTrack == tracks[vm.queue.playOrder![1]])

        // Shuffle off: re-anchor at the current track's natural position.
        let currentBefore = vm.currentTrack
        vm.toggleShuffle()
        #expect(!vm.shuffleEnabled)
        #expect(vm.queue.playOrder == nil)
        #expect(vm.queue.orderPosition == nil)
        #expect(vm.currentTrack == currentBefore, "the track keeps playing")
        let naturalIndex = currentBefore.flatMap { current in
            tracks.firstIndex { $0.id == current.id }
        }
        #expect(vm.queue.currentIndex == naturalIndex,
                "navigation resumes from the natural position")
    }

    @Test("Modes are settable before playback and kept across playback contexts")
    func modesSurviveContextSwitches() async throws {
        let root = makeRoot("shuffle-modes")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try writePlayable(root.appendingPathComponent("A.wav"))
        let b = try writePlayable(root.appendingPathComponent("B.wav"))
        let c = try writePlayable(root.appendingPathComponent("C.wav"))
        let firstContext = [PlaybackFixture.track(a), PlaybackFixture.track(b)]
        let secondContext = [PlaybackFixture.track(c), PlaybackFixture.track(b)]

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        #expect(!vm.shuffleEnabled && vm.repeatMode == .off,
                "a fresh session starts with both modes Off (restart rule)")

        // Set BEFORE any playback starts.
        vm.toggleShuffle()
        vm.cycleRepeat()
        #expect(vm.repeatMode == .all)
        #expect(vm.queue.isEmpty)

        // First context: the snapshot receives a shuffled, anchored order.
        vm.startPlayback(tracks: firstContext, startIndex: 1)
        try await PlaybackTestAwait.until { vm.state == .playing }
        #expect(vm.queue.playOrder?.first == 1)
        #expect(vm.repeatMode == .all)

        // Second context (Songs → playlist → source): modes are KEPT.
        vm.startPlayback(tracks: secondContext, startIndex: 0)
        try await PlaybackTestAwait.until { vm.state == .playing }
        #expect(vm.shuffleEnabled)
        #expect(vm.repeatMode == .all)
        #expect(vm.queue.playOrder?.first == 0)
        #expect(vm.queue.count == 2)
    }

    @Test("Repeat One restarts the current track on natural completion only")
    func repeatOneNaturalEndRestarts() async throws {
        let root = makeRoot("repeat-one")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try writePlayable(root.appendingPathComponent("A.wav"))
        let b = try writePlayable(root.appendingPathComponent("B.wav"))
        let tracks = [PlaybackFixture.track(a), PlaybackFixture.track(b)]

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        vm.startPlayback(tracks: tracks, startIndex: 0)
        try await PlaybackTestAwait.until { vm.state == .playing }
        vm.cycleRepeat()                       // off → all
        vm.cycleRepeat()                       // all → one

        // Natural end: the REAL player stops itself at the item's end —
        // the mock models this (isPlaying → false) since the emitted event.
        engine.emit(.finished)
        try await PlaybackTestAwait.until { vm.elapsed == 0 && vm.state == .playing }
        #expect(vm.currentTrack == tracks[0], "the SAME track repeats")
        #expect(engine.seekTargets == [0], "restart seeks, no re-prepare")
        #expect(engine.preparedURLs == [a], "the asset is not reloaded")
        #expect(engine.playCount == 2, "initial play + explicit resume")
        // REGRESSION (Repeat One bug): a seek to 0:00 WITHOUT resumed
        // playback fails here — the engine must audibly resume.
        #expect(engine.isPlaying, "the engine must resume after the seek to zero")

        // SECOND consecutive natural ending: the same track resumes again,
        // still without re-preparing the asset (the item is replayed).
        engine.emit(.finished)
        try await PlaybackTestAwait.until { engine.seekTargets == [0, 0] }
        #expect(vm.currentTrack == tracks[0], "still the same track")
        #expect(engine.playCount == 3, "resumed once more")
        #expect(engine.preparedURLs == [a], "still no re-prepare across rounds")
        #expect(vm.state == .playing)
        #expect(engine.isPlaying, "audible again after the second ending")

        // Explicit Next follows the NORMAL navigation rules...
        vm.skipToNext()
        try await PlaybackTestAwait.until { vm.currentTrack == tracks[1] && vm.state == .playing }
        // ...and stops at the end when no next track exists (no wrap).
        vm.skipToNext()
        try await PlaybackTestAwait.until { vm.state == .stopped }
        #expect(vm.currentTrack == tracks[1], "the last track stays visible")
        #expect(!engine.isPlaying, "D3 stop at the end of the round")
    }

    @Test("Repeat All wraps after the final track on natural completion")
    func repeatAllNaturalEndWraps() async throws {
        let root = makeRoot("repeat-all")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try writePlayable(root.appendingPathComponent("A.wav"))
        let b = try writePlayable(root.appendingPathComponent("B.wav"))
        let tracks = [PlaybackFixture.track(a), PlaybackFixture.track(b)]

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        vm.startPlayback(tracks: tracks, startIndex: 1)
        try await PlaybackTestAwait.until { vm.state == .playing }
        vm.cycleRepeat()                       // off → all

        engine.emit(.finished)
        try await PlaybackTestAwait.until { vm.currentTrack == tracks[0] && vm.state == .playing }
        #expect(vm.state == .playing, "Repeat All never stops at the end")
        #expect(engine.preparedURLs == [b, a])

        // Round completion with Shuffle: a FRESH shuffled round begins.
        vm.toggleShuffle()
        engine.emit(.finished)                 // round position 0 → 1
        try await PlaybackTestAwait.until { vm.queue.orderPosition == 1 && vm.state == .playing }
        engine.emit(.finished)                 // round completes → wrap
        try await PlaybackTestAwait.until { vm.queue.orderPosition == 0 && vm.state == .playing }
        #expect(vm.queue.playOrder?.first == 0, "the wrapped track leads the new round")
        #expect(Set(vm.queue.playOrder ?? []) == Set(0 ..< 2))
        #expect(vm.state == .playing)
    }

    @Test("Repeat All wraps on an explicit Next at the last track")
    func repeatAllExplicitNextWraps() async throws {
        let root = makeRoot("repeat-all-next")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try writePlayable(root.appendingPathComponent("A.wav"))
        let b = try writePlayable(root.appendingPathComponent("B.wav"))
        let tracks = [PlaybackFixture.track(a), PlaybackFixture.track(b)]

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        vm.startPlayback(tracks: tracks, startIndex: 1)
        try await PlaybackTestAwait.until { vm.state == .playing }
        vm.cycleRepeat()                       // off → all

        vm.skipToNext()
        try await PlaybackTestAwait.until { vm.currentTrack == tracks[0] && vm.state == .playing }
        #expect(vm.state == .playing)
        #expect(vm.queue.currentIndex == 0)

        // Repeat Off at the same position preserves the D3 stop.
        vm.cycleRepeat()                       // all → one
        vm.cycleRepeat()                       // one → off
        vm.skipToNext()
        try await PlaybackTestAwait.until { vm.state == .stopped }
    }

    @Test("Single-track queue: every mode behaves predictably")
    func singleTrackModes() async throws {
        let root = makeRoot("single-track-modes")
        defer { try? FileManager.default.removeItem(at: root) }
        let only = try writePlayable(root.appendingPathComponent("Only.wav"))
        let tracks = [PlaybackFixture.track(only)]

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        vm.toggleShuffle()
        vm.cycleRepeat()                       // all
        vm.startPlayback(tracks: tracks, startIndex: 0)
        try await PlaybackTestAwait.until { vm.state == .playing }

        // Shuffle on a single track: the (trivial) order stays valid.
        #expect(vm.queue.playOrder == [0])

        // Repeat All wraps to the same (only) track: a full re-prepare of
        // the restarted round, never a stop.
        engine.emit(.finished)
        try await PlaybackTestAwait.until { engine.preparedURLs.count == 2 }
        #expect(vm.state == .playing)
        #expect(vm.currentTrack == tracks[0])
        #expect(engine.playCount == 2)

        // Repeat One naturally restarts with a seek + explicit resume
        // (no re-prepare — the installed item is replayed).
        vm.cycleRepeat()                       // all → one
        engine.emit(.finished)
        try await PlaybackTestAwait.until { engine.seekTargets.count == 1 }
        #expect(vm.state == .playing)
        #expect(engine.preparedURLs.count == 2, "no re-prepare on Repeat One")
        #expect(engine.playCount == 3, "initial + Repeat All wrap + resume")
        #expect(engine.isPlaying, "audible resume (Repeat One bug regression)")

        // Second consecutive natural ending: the same single track resumes.
        engine.emit(.finished)
        try await PlaybackTestAwait.until { engine.seekTargets.count == 2 }
        #expect(vm.currentTrack == tracks[0])
        #expect(engine.playCount == 4)
        #expect(engine.preparedURLs.count == 2, "still no re-prepare")
        #expect(engine.isPlaying)
    }

    @Test("Empty queues tolerate both mode toggles and never start playback")
    func emptyQueueModes() {
        let vm = PlaybackViewModel(engine: MockPlaybackEngine())
        vm.toggleShuffle()
        #expect(vm.shuffleEnabled, "the mode is settable before playback")
        vm.cycleRepeat()
        #expect(vm.repeatMode == .all)

        vm.startPlayback(tracks: [], startIndex: 0)
        #expect(vm.state == .stopped)
        #expect(vm.currentTrack == nil)
        #expect(vm.queue.isEmpty)

        // Navigation stays inert without a queue.
        vm.skipToNext()
        vm.skipToPrevious()
        #expect(vm.state == .stopped)
    }

    @Test("Repeat All cannot defeat the all-unplayable anti-loop protection")
    func repeatAllAllUnplayableStops() async throws {
        let root = makeRoot("repeat-all-antiloop")
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = root.appendingPathComponent("Gone.wav")
        let broken = try PlaybackFixture.writeJunkFile(root.appendingPathComponent("Broken.flac"))
        let tracks = [PlaybackFixture.track(missing), PlaybackFixture.track(broken)]

        let engine = MockPlaybackEngine()
        engine.prepareOutcomes[broken] = .failure(PlaybackEngineError.notPlayable)
        let vm = PlaybackViewModel(engine: engine)
        vm.cycleRepeat()                       // off → all
        vm.startPlayback(tracks: tracks, startIndex: 0)

        try await PlaybackTestAwait.until {
            if case .failed = vm.state { return true }
            return false
        }
        #expect(engine.playCount == 0, "no track ever reached audio playback")
        #expect(vm.consecutiveUnplayableCount == 2,
                "one failed attempt per track, then the anti-loop stops")
        #expect(engine.isPlaying == false)
    }

    @Test("Source removal during a shuffled round keeps the order consistent (D1)")
    func removalDuringShuffledRound() async throws {
        let root = makeRoot("shuffle-removal")
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try writePlayable(root.appendingPathComponent("A.wav"))
        let b = try writePlayable(root.appendingPathComponent("B.wav"))
        let c = try writePlayable(root.appendingPathComponent("C.wav"))
        let sourceA = UUID()
        let trackA = Track(sourceID: sourceA, fileURL: a)
        let trackB = Track(sourceID: sourceA, fileURL: b)
        let trackC = Track(sourceID: UUID(), fileURL: c)
        let tracks = [trackA, trackB, trackC]

        let engine = MockPlaybackEngine()
        let vm = PlaybackViewModel(engine: engine)
        vm.toggleShuffle()
        vm.startPlayback(tracks: tracks, startIndex: 2)   // current: trackC
        try await PlaybackTestAwait.until { vm.state == .playing }
        #expect(vm.queue.playOrder?.first == 2)

        // Remove source A (trackA/trackB): the current track keeps playing,
        // the shuffled order is remapped to the remaining snapshot.
        vm.sourceWasRemoved(sourceA)
        #expect(vm.state == .playing)
        #expect(vm.currentTrack == trackC)
        #expect(vm.queue.tracks == [trackC])
        #expect(vm.queue.playOrder == [0])
        #expect(vm.queue.orderPosition == 0)

        // Navigation still terminates cleanly on the cleaned snapshot.
        vm.skipToNext()
        try await PlaybackTestAwait.until { vm.state == .stopped }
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
