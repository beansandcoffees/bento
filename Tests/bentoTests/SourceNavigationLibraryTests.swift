import Foundation
import Testing
@testable import BentoCore

/// M5 Phase 2: source-filtered display and playback — selecting a source in
/// the sidebar must expose ONLY that source's tracks, and the double-click
/// playback queue must be built from THAT source's snapshot alone.
@Suite("SourceNavigationLibrary")
@MainActor
struct SourceNavigationLibraryTests {
    /// Bounded wait for a source to reach the completed scan state.
    private func waitScanCompleted(
        of viewModel: MusicLibraryViewModel, sourceID: UUID
    ) async throws {
        for _ in 0 ..< 200 {
            if case .completed = viewModel.scanStates[sourceID] {
                return
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        Issue.record("scan of source \(sourceID) did not complete within the allotted time")
    }

    /// Registers two real fixture sources and waits until both scans are done.
    @discardableResult
    private func makeTwoSourceLibrary() async throws
        -> (viewModel: MusicLibraryViewModel, sourceA: UUID, sourceB: UUID, rootA: URL, rootB: URL)
    {
        let rootA = TestLibraryFactory.makeRoot("nav-source-a")
        for name in ["B1.wav", "B2.wav", "B3.wav"] {
            try TestLibraryFactory.writeSilentAudioFile(
                rootA.appendingPathComponent(name), seconds: 0.3
            )
        }
        let rootB = TestLibraryFactory.makeRoot("nav-source-b")
        for name in ["C1.wav", "C2.wav"] {
            try TestLibraryFactory.writeSilentAudioFile(
                rootB.appendingPathComponent(name), seconds: 0.3
            )
        }

        let viewModel = MusicLibraryViewModel()
        await viewModel.addSource(at: rootA)
        await viewModel.addSource(at: rootB)
        try await waitScanCompleted(
            of: viewModel,
            sourceID: try #require(viewModel.sources.first { $0.url == rootA.standardizedFileURL }?.id)
        )
        try await waitScanCompleted(
            of: viewModel,
            sourceID: try #require(viewModel.sources.first { $0.url == rootB.standardizedFileURL }?.id)
        )

        let sourceA = try #require(viewModel.sources.first { $0.url == rootA.standardizedFileURL }?.id)
        let sourceB = try #require(viewModel.sources.first { $0.url == rootB.standardizedFileURL }?.id)
        return (viewModel, sourceA, sourceB, rootA, rootB)
    }

    // MARK: - Source-specific filtering

    @Test("sourceTracks exposes only the requested source's tracks")
    func sourceTracksAreScopedToTheirSource() async throws {
        let (viewModel, sourceA, sourceB, rootA, rootB) = try await makeTwoSourceLibrary()
        defer {
            try? FileManager.default.removeItem(at: rootA)
            try? FileManager.default.removeItem(at: rootB)
        }

        let tracksA = viewModel.sourceTracks(for: sourceA)
        let tracksB = viewModel.sourceTracks(for: sourceB)

        #expect(tracksA.count == 3, "source A's own content")
        #expect(tracksB.count == 2, "source B's own content")
        #expect(tracksA.allSatisfy { $0.sourceID == sourceA })
        #expect(tracksB.allSatisfy { $0.sourceID == sourceB })
        #expect(Set(tracksA.map(\.id)).isDisjoint(with: Set(tracksB.map(\.id))),
                "the filtered views must be strictly disjoint")
        #expect(viewModel.sourceTracks(for: UUID()).isEmpty,
                "an unknown source exposes no tracks")
    }

    @Test("The stable TrackRef identity survives source-filtered access")
    func trackRefsViableThroughFilteredView() async throws {
        let (viewModel, sourceA, _, rootA, rootB) = try await makeTwoSourceLibrary()
        defer {
            try? FileManager.default.removeItem(at: rootA)
            try? FileManager.default.removeItem(at: rootB)
        }

        let refs = viewModel.sourceTracks(for: sourceA).compactMap(\.stableRef)
        #expect(refs.count == 3, "every track of the source carries its stable ref")
        #expect(refs.allSatisfy { $0.sourceID == sourceA },
                "stable refs point at the owning source's identity")
    }

    // MARK: - Source-specific playback queue

    @Test("Playback started from a selected source never queues other sources")
    func playbackQueueStaysInsideTheSelectedSource() async throws {
        let (viewModel, sourceA, sourceB, rootA, rootB) = try await makeTwoSourceLibrary()
        defer {
            try? FileManager.default.removeItem(at: rootA)
            try? FileManager.default.removeItem(at: rootB)
        }

        let snapshotA = viewModel.sourceTracks(for: sourceA)
        let snapshotB = viewModel.sourceTracks(for: sourceB)

        let engine = MockPlaybackEngine()
        let playback = PlaybackViewModel(engine: engine)

        // Double-click path: queue built from source A's snapshot only.
        playback.startPlayback(tracks: snapshotA, startIndex: 1)
        try await PlaybackTestAwait.until { playback.state == .playing }

        #expect(playback.currentTrack?.sourceID == sourceA)
        #expect(Set(playback.queue.tracks.map(\.id)) == Set(snapshotA.map(\.id)),
                "queue equals exactly the selected source's snapshot")
        #expect(playback.queue.tracks.allSatisfy { $0.sourceID == sourceA })

        // Advance once (auto-next/next button path) — still inside source A.
        playback.skipToNext()
        try await PlaybackTestAwait.until {
            playback.currentTrack == snapshotA[2]
        }
        #expect(playback.currentTrack?.sourceID == sourceA)

        // Seeding the full library snapshot NEVER happens from the sidebar's
        // source context — assert the B tracks were never touched by the
        // queue built above.
        let bIDs = Set(snapshotB.map(\.id))
        #expect(Set(playback.queue.tracks.map(\.id)).isDisjoint(with: bIDs),
                "source B tracks must not leak into the source A queue")
        let playedURLs = Set(engine.preparedURLs)
        #expect(playedURLs.allSatisfy { url in
            snapshotA.contains { $0.fileURL == url }
        }, "only source A files were prepared")
    }

    @Test("Source B remains playable and intact after removing source A")
    func removalLeavesOtherSourcesPlayableAndNavigationFallbackConsistent() async throws {
        let (viewModel, sourceA, sourceB, rootA, rootB) = try await makeTwoSourceLibrary()
        defer {
            try? FileManager.default.removeItem(at: rootA)
            try? FileManager.default.removeItem(at: rootB)
        }
        let snapshotBBefore = viewModel.sourceTracks(for: sourceB)

        viewModel.removeSource(id: sourceA)

        #expect(viewModel.sourceTracks(for: sourceA).isEmpty)
        #expect(viewModel.sourceTracks(for: sourceB) == snapshotBBefore,
                "the other source's content is untouched by the removal")

        // Navigation fallback (mirrors ContentView wiring): the removed
        // source must no longer be the selection destination.
        let navigation = LibraryNavigationModel(selection: .source(sourceA))
        navigation.handleSourceRemoval(sourceA, remainingSources: viewModel.sources)
        #expect(navigation.selection == .source(sourceB),
                "fallback selects the first remaining source")

        // Playback still starts cleanly from the surviving source.
        let engine = MockPlaybackEngine()
        let playback = PlaybackViewModel(engine: engine)
        playback.startPlayback(tracks: viewModel.sourceTracks(for: sourceB), startIndex: 0)
        try await PlaybackTestAwait.until { playback.state == .playing }
        #expect(playback.currentTrack?.sourceID == sourceB)
    }
}
