import Foundation
import Testing
@testable import BentoCore

/// M5 Phase 3 tests: My Music collection membership, persistence,
/// resolution of persistent references, and playback from All My Music.
@Suite("MyMusicCollection")
@MainActor
struct MyMusicCollectionTests {

    // MARK: - Helpers

    /// Bounded wait for a source to reach the completed scan state.
    private func waitScanCompleted(
        of viewModel: MusicLibraryViewModel, sourceID: UUID?
    ) async throws {
        guard let sourceID else {
            Issue.record("no source was registered")
            return
        }
        for _ in 0 ..< 200 {
            if case .completed = viewModel.scanStates[sourceID] {
                return
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        Issue.record("scan of source \(sourceID) did not complete within the allotted time")
    }

    /// A Track whose `stableRef` is derived from `root` (no scan required).
    private func makeTrack(named name: String, sourceID: UUID, root: URL) -> Track {
        Track(
            sourceID: sourceID,
            fileURL: root.appendingPathComponent(name),
            sourceRoot: root
        )
    }

    @MainActor
    private struct Fixture {
        let root: URL
        let store: BentoLibraryStore?
        let storeDirectory: URL?
        let viewModel: MusicLibraryViewModel
        let collections: CollectionsViewModel
        let sourceID: UUID

        var tracks: [Track] { viewModel.sourceTracks(for: sourceID) }
        func track(named name: String) -> Track? {
            tracks.first { $0.fileURL.lastPathComponent == name }
        }
    }

    /// Real scanned fixture source; `persistent: true` wires a store backed
    /// by a fresh temporary directory (loaded before collection access).
    private func makeLibrary(
        _ names: [String],
        label: String,
        persistent: Bool
    ) async throws -> Fixture {
        let root = TestLibraryFactory.makeRoot(label)
        for name in names {
            try TestLibraryFactory.writeSilentAudioFile(
                root.appendingPathComponent(name), seconds: 0.3
            )
        }

        let storeDirectory: URL? = persistent ? TestLibraryFactory.makeRoot("\(label)-store") : nil
        let store = try? storeDirectory.map { try BentoLibraryStore(directory: $0) }
        let viewModel = MusicLibraryViewModel(store: store)
        await viewModel.addSource(at: root)
        try await waitScanCompleted(of: viewModel, sourceID: viewModel.sources.first?.id)
        let collections = CollectionsViewModel(store: store)

        return Fixture(
            root: root,
            store: store,
            storeDirectory: storeDirectory,
            viewModel: viewModel,
            collections: collections,
            sourceID: try #require(viewModel.sources.first?.id)
        )
    }

    // MARK: - A. Membership

    @Test("Add a single track to My Music (persistent membership)")
    func addSingleTrack() async throws {
        let fixture = try await makeLibrary(["A Song.wav"], label: "mm-single", persistent: true)
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
            try? FileManager.default.removeItem(at: fixture.storeDirectory ?? fixture.root)
        }

        let track = try #require(fixture.track(named: "A Song.wav"))
        let ref = try #require(track.stableRef)
        let outcome = fixture.collections.addToMyMusic([track])

        #expect(outcome == .persisted)
        #expect(fixture.collections.isMember(track))
        #expect(fixture.collections.myMusicRefs == [ref])
        #expect(fixture.store?.document.myMusic == [ref])
        #expect(fixture.collections.myMusicCount == 1)
    }

    @Test("Add multiple tracks; insertion order is preserved (not alphabetical)")
    func addMultiplePreservesOrder() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav", "C Song.wav"],
            label: "mm-multi", persistent: true
        )
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
            try? FileManager.default.removeItem(at: fixture.storeDirectory ?? fixture.root)
        }

        // Deliberately non-alphabetical batch order: C, A, B.
        let c = try #require(fixture.track(named: "C Song.wav"))
        let a = try #require(fixture.track(named: "A Song.wav"))
        let b = try #require(fixture.track(named: "B Song.wav"))

        let outcome = fixture.collections.addToMyMusic([c, a, b])

        #expect(outcome == .persisted)
        #expect(fixture.collections.myMusicRefs.map(\.relativePath) == [
            "C Song.wav", "A Song.wav", "B Song.wav"
        ])
    }

    @Test("Re-adding an existing member never duplicates (in-batch and across calls)")
    func duplicatePrevention() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav"],
            label: "mm-duplicates", persistent: true
        )
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
            try? FileManager.default.removeItem(at: fixture.storeDirectory ?? fixture.root)
        }

        let a = try #require(fixture.track(named: "A Song.wav"))
        let b = try #require(fixture.track(named: "B Song.wav"))

        // Duplicates inside one batch collapse to first occurrences.
        let firstOutcome = fixture.collections.addToMyMusic([a, b, a])
        #expect(firstOutcome == .persisted)
        #expect(fixture.collections.myMusicCount == 2)

        // Re-adding the same member again changes nothing.
        #expect(fixture.collections.addToMyMusic([a]) == .unchanged)
        #expect(fixture.collections.isMember(a))
        #expect(fixture.collections.myMusicCount == 2)
        #expect(fixture.store?.document.myMusic.count == 2)
    }

    @Test("Remove a single track and multiple tracks; order of the rest is kept")
    func removeSingleAndMultiple() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav", "C Song.wav"],
            label: "mm-remove", persistent: true
        )
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
            try? FileManager.default.removeItem(at: fixture.storeDirectory ?? fixture.root)
        }

        let a = try #require(fixture.track(named: "A Song.wav"))
        let b = try #require(fixture.track(named: "B Song.wav"))
        let c = try #require(fixture.track(named: "C Song.wav"))
        fixture.collections.addToMyMusic([c, a, b])

        #expect(fixture.collections.removeFromMyMusic([a]) == .persisted)
        #expect(fixture.collections.myMusicRefs.map(\.relativePath) ==
            ["C Song.wav", "B Song.wav"], "remaining order intact")

        // Remove multiple at once; non-members in the list are ignored.
        #expect(fixture.collections.removeFromMyMusic([b, c, a]) == .persisted)
        #expect(fixture.collections.myMusicRefs.isEmpty)

        // Removing something that is not a member changes nothing.
        #expect(fixture.collections.removeFromMyMusic([b]) == .unchanged)
        #expect(fixture.collections.myMusicCount == 0)
    }

    @Test("Membership is stable across a rescan that produces new runtime Track ids")
    func membershipSurvivesRescan() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav"],
            label: "mm-rescan", persistent: true
        )
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
            try? FileManager.default.removeItem(at: fixture.storeDirectory ?? fixture.root)
        }

        let oldTracks = fixture.tracks
        fixture.collections.addToMyMusic(oldTracks)

        // Rescan: all Track objects are rebuilt with fresh runtime ids.
        fixture.viewModel.rescan(sourceID: fixture.sourceID)
        try await waitScanCompleted(of: fixture.viewModel, sourceID: fixture.sourceID)

        let newTracks = fixture.tracks
        #expect(newTracks.map(\.stableRef) == oldTracks.map(\.stableRef),
                "stable refs are identical after the rescan")
        #expect(Set(newTracks.map(\.id)) != Set(oldTracks.map(\.id)),
                "runtime ids changed — membership must not rely on them")

        for track in newTracks {
            #expect(fixture.collections.isMember(track),
                    "membership matches by stable ref, not runtime id")
        }
        #expect(fixture.collections.myMusicCount == oldTracks.count)
    }

    @Test("Membership and its insertion order survive an application restart")
    func membershipAndRestorationAfterRestart() async throws {
        let sourceRoot = TestLibraryFactory.makeRoot("mm-restart-source")
        for name in ["A Song.wav", "B Song.wav"] {
            try TestLibraryFactory.writeSilentAudioFile(
                sourceRoot.appendingPathComponent(name), seconds: 0.3
            )
        }
        let storeDirectory = TestLibraryFactory.makeRoot("mm-restart-store")
        defer {
            try? FileManager.default.removeItem(at: sourceRoot)
            try? FileManager.default.removeItem(at: storeDirectory)
        }

        // Session 1: register source, add tracks to My Music.
        let store1 = try BentoLibraryStore(directory: storeDirectory)
        let vm1 = MusicLibraryViewModel(store: store1)
        await vm1.addSource(at: sourceRoot)
        try await waitScanCompleted(of: vm1, sourceID: vm1.sources.first?.id)
        let c1 = CollectionsViewModel(store: store1)
        c1.addToMyMusic(vm1.sourceTracks(for: try #require(vm1.sources.first?.id)))
        let refs1 = c1.myMusicRefs

        // Session 2 (restart): restored source rescans automatically.
        let store2 = try BentoLibraryStore(directory: storeDirectory)
        let vm2 = MusicLibraryViewModel(store: store2)
        try await waitScanCompleted(of: vm2, sourceID: vm2.sources.first?.id)
        let c2 = CollectionsViewModel(store: store2)

        #expect(c2.myMusicRefs == refs1, "membership restored unchanged and in order")
        #expect(c2.myMusicCount == 2)

        // The restored tracks (new runtime ids) resolve to the membership.
        let rows = c2.myMusicRows(using: vm2)
        #expect(rows.count == 2)
        #expect(rows.allSatisfy { $0.isAvailableForDisplay })
        #expect(rows.map(\.stableRef) == refs1)
    }

    @Test("Session-only mode applies membership in memory without persistence")
    func sessionOnlyMembership() async throws {
        let fixture = try await makeLibrary(["A Song.wav"], label: "mm-session", persistent: false)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let track = try #require(fixture.track(named: "A Song.wav"))
        let ref = try #require(track.stableRef)
        let outcome = fixture.collections.addToMyMusic([track])

        #expect(outcome == .appliedSessionOnly)
        #expect(fixture.collections.isMember(track))
        #expect(fixture.collections.myMusicRefs == [ref])
    }

    // MARK: - B. Persistence

    @Test("Write failure is reported honestly and never claims a saved change")
    func writeFailureReportsNotPersisted() throws {
        let storeDirectory = TestLibraryFactory.makeRoot("mm-write-failure")
        defer {
            // Restore permissions before removal.
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: storeDirectory.path
            )
            try? FileManager.default.removeItem(at: storeDirectory)
        }

        let sourceID = UUID()
        let root = URL(fileURLWithPath: "/tmp/bento-mm-fixtures-\(sourceID.uuidString)")
        let store = try BentoLibraryStore(directory: storeDirectory)
        #expect(store.load() == .fresh)
        let collections = CollectionsViewModel(store: store)
        let track = makeTrack(named: "X Song.mp3", sourceID: sourceID, root: root)
        let addedRef = try #require(track.stableRef)

        // Establish a valid on-disk baseline first.
        #expect(store.mutate { $0.sources.append(SourceRecord(url: root)) } == .saved)
        let baseline = try Data(contentsOf: store.primaryFileURL)

        // Make the directory unwritable for the current user.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o444], ofItemAtPath: storeDirectory.path
        )

        let outcome = collections.addToMyMusic([track])
        guard case .notPersisted = outcome else {
            Issue.record("expected .notPersisted, got \(outcome)")
            return
        }
        #expect(collections.persistenceFailureMessage != nil,
                "the change is honestly reported as NOT saved")
        #expect(collections.myMusicRefs == [addedRef],
                "the in-session membership applied, disk write failed")

        // Restore permissions: disk must hold NO partial write (Moon baseline).
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: storeDirectory.path
        )
        #expect(try Data(contentsOf: store.primaryFileURL) == baseline,
                "no partial write reached disk")

        // A later save materializes the in-memory change.
        #expect(store.save() == .saved)
        let verifier = try BentoLibraryStore(directory: storeDirectory)
        #expect(verifier.load() == .loaded)
        #expect(verifier.document.myMusic == [addedRef])
    }

    @Test("Read-only safe mode rejects the change and leaves disk untouched")
    func readOnlyModeRejectsMembershipChange() throws {
        let storeDirectory = TestLibraryFactory.makeRoot("mm-readonly")
        defer { try? FileManager.default.removeItem(at: storeDirectory) }

        let primary = storeDirectory.appendingPathComponent("library.json")
        let backup = storeDirectory.appendingPathComponent("library.json.bak")
        try Data("bento-corrupt-primary-".utf8).write(to: primary)
        try Data("bento-corrupt-backup-".utf8).write(to: backup)
        let primaryBytes = try Data(contentsOf: primary)
        let backupBytes = try Data(contentsOf: backup)

        let store = try BentoLibraryStore(directory: storeDirectory)
        #expect(store.load() == .rejected(.unreadableDocuments))
        #expect(!store.canPersist)

        let collections = CollectionsViewModel(store: store)
        let track = makeTrack(named: "Y Song.mp3", sourceID: UUID(),
                              root: URL(fileURLWithPath: "/tmp/bento-mm-readonly"))

        let outcome = collections.addToMyMusic([track])
        guard case .notPersisted = outcome else {
            Issue.record("expected .notPersisted in read-only mode, got \(outcome)")
            return
        }
        #expect(collections.persistenceFailureMessage != nil)
        #expect(collections.myMusicRefs.isEmpty,
                "the failed membership change is not applied either")

        #expect(try Data(contentsOf: primary) == primaryBytes, "primary untouched")
        #expect(try Data(contentsOf: backup) == backupBytes, "backup untouched")
    }

    @Test("Backup recovery keeps the membership and the next change persists both")
    func backupRecoveryPreservesMembership() throws {
        let storeDirectory = TestLibraryFactory.makeRoot("mm-recovery")
        defer { try? FileManager.default.removeItem(at: storeDirectory) }
        let fixtureRoot = URL(fileURLWithPath: "/tmp/bento-mm-recovery-fixture")

        // Valid last-known-good state with one member.
        let sourceID = UUID()
        let oldTrack = makeTrack(named: "Old Song.mp3", sourceID: sourceID, root: fixtureRoot)
        let recoveredRef = try #require(oldTrack.stableRef)
        let store = try BentoLibraryStore(directory: storeDirectory)
        #expect(store.mutate {
            $0.sources = [SourceRecord(id: sourceID, url: fixtureRoot)]
            $0.myMusic = [recoveredRef]
        } == .saved)

        // Corrupt ONLY the primary.
        try Data("damaged-primary-".utf8).write(to: store.primaryFileURL)

        // Restart: recovery restores the membership from the backup.
        let next = try BentoLibraryStore(directory: storeDirectory)
        #expect(next.load() == .recoveredFromBackup)
        let collections = CollectionsViewModel(store: next)
        #expect(collections.myMusicRefs == [recoveredRef],
                "membership survived via the last-known-good backup")

        // The next user-initiated change persists BOTH the recovered and new data.
        let newTrack = makeTrack(named: "New Song.mp3", sourceID: sourceID, root: fixtureRoot)
        #expect(collections.addToMyMusic([newTrack]) == .persisted)

        let verifier = try BentoLibraryStore(directory: storeDirectory)
        #expect(verifier.load() == .loaded)
        #expect(verifier.document.myMusic == [recoveredRef, try #require(newTrack.stableRef)])
        #expect(verifier.document.sources.first?.id == sourceID,
                "no data loss across the recovery cycle")
    }

    @Test("Collection add/remove/rescan never modify, move or delete audio files")
    func collectionMutationsNeverTouchAudioFiles() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav"],
            label: "mm-integrity", persistent: true
        )
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
            try? FileManager.default.removeItem(at: fixture.storeDirectory ?? fixture.root)
        }

        let before = try IntegritySnapshot.capture(fixture.root)

        let a = try #require(fixture.track(named: "A Song.wav"))
        let b = try #require(fixture.track(named: "B Song.wav"))
        fixture.collections.addToMyMusic([a, b])
        fixture.collections.removeFromMyMusic([a])
        fixture.viewModel.rescan(sourceID: fixture.sourceID)
        try await waitScanCompleted(of: fixture.viewModel, sourceID: fixture.sourceID)

        let after = try IntegritySnapshot.capture(fixture.root)
        #expect(after.firstDifference(against: before) == nil,
                "original audio files unchanged in content, size, mtime and tree")
    }

    // MARK: - C. Resolution

    @Test("An available reference resolves to the currently scanned Track")
    func availableReferenceResolves() throws {
        let root = TestLibraryFactory.makeRoot("mm-resolve-available")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = MusicSource(url: root)
        let track = Track(sourceID: source.id,
                          fileURL: root.appendingPathComponent("Song.mp3"),
                          sourceRoot: root)
        let ref = try #require(track.stableRef)

        let rows = MyMusicResolver.resolve(
            refs: [ref],
            tracksBySource: [source.id: [track]],
            registeredSources: [source],
            retiredSources: [],
            scanStates: [source.id: .completed(tracks: 1, skipped: 0)]
        )

        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row.resolution == .available)
        #expect(row.track?.id == track.id, "resolved row identity equals the runtime Track")
        #expect(row.isAvailableForDisplay)
        #expect(row.availabilityDescription == nil)
        #expect(row.displayTitle == "Song")
    }

    @Test("A missing file resolves as fileMissing with a persisted-reference fallback")
    func missingFileResolvesWithFallback() throws {
        let root = TestLibraryFactory.makeRoot("mm-resolve-missing")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = MusicSource(url: root)
        let ghost = TrackRef(sourceID: source.id, relativePath: "Gone Album/01 Typing.mp3")
        let ref = try #require(ghost)

        let rows = MyMusicResolver.resolve(
            refs: [ref],
            tracksBySource: [source.id: []],
            registeredSources: [source],
            retiredSources: [],
            scanStates: [source.id: .completed(tracks: 4, skipped: 0)]
        )

        let row = try #require(rows.first)
        #expect(row.resolution == .fileMissing)
        #expect(!row.isAvailableForDisplay)
        #expect(row.track == nil)
        #expect(row.displayTitle == "01 Typing", "safe fallback from the stored reference")
        #expect(row.durationText == "—")
        #expect(row.availabilityDescription != nil)
        #expect(row.sourceName == root.lastPathComponent)
    }

    @Test("An offline registered source resolves as sourceOffline")
    func offlineSourceResolvesAsUnavailable() throws {
        let source = MusicSource(url: URL(fileURLWithPath: "/Volumes/offline-nas/Music"))
        let ref = try #require(TrackRef(sourceID: source.id, relativePath: "Song.mp3"))

        let rows = MyMusicResolver.resolve(
            refs: [ref],
            tracksBySource: [:],
            registeredSources: [source],
            retiredSources: [],
            scanStates: [source.id: .unavailable(message: "volume offline")]
        )

        let row = try #require(rows.first)
        #expect(row.resolution == .sourceOffline)
        #expect(!row.isAvailableForDisplay)
        #expect(row.sourceName == "Music")
    }

    @Test("An explicitly removed (retired) source resolves as sourceRemoved; membership persists")
    func removedSourceKeepsMembership() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav"], label: "mm-removed-source", persistent: true
        )
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
            try? FileManager.default.removeItem(at: fixture.storeDirectory ?? fixture.root)
        }

        let a = try #require(fixture.track(named: "A Song.wav"))
        let ref = try #require(a.stableRef)
        fixture.collections.addToMyMusic([a])

        // Explicit source removal must NOT touch the collection membership.
        fixture.viewModel.removeSource(id: fixture.sourceID)
        #expect(fixture.collections.myMusicRefs == [ref],
                "membership untouched by source removal")

        // The rows now resolve as sourceRemoved and stay visible.
        let rows = fixture.collections.myMusicRows(using: fixture.viewModel)
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row.resolution == .sourceRemoved)
        #expect(!row.isAvailableForDisplay)
        #expect(fixture.viewModel.retiredSourceRecords.count == 1,
                "the source record is retired (identity kept for resolution)")
    }

    @Test("A reference to a totally unknown source resolves defensively as unknownSource")
    func unknownSourceResolvesDefensively() throws {
        let ghostSource = UUID()
        let ref = try #require(TrackRef(sourceID: ghostSource, relativePath: "Song.mp3"))

        let rows = MyMusicResolver.resolve(
            refs: [ref],
            tracksBySource: [:],
            registeredSources: [],
            retiredSources: [],
            scanStates: [:]
        )

        let row = try #require(rows.first)
        #expect(row.resolution == .unknownSource)
        #expect(!row.isAvailableForDisplay)
        #expect(row.sourceName == nil)
    }

    // MARK: - D. Playback

    @Test("My Music playback: stored order, unavailable excluded, correct start index")
    func myMusicQueueOrderExcludesUnavailable() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav", "C Song.wav"],
            label: "mm-playback", persistent: true
        )
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
            try? FileManager.default.removeItem(at: fixture.storeDirectory ?? fixture.root)
        }

        // ghosts stays unavailable; insertion order becomes ghost, C, B, A.
        let ghostRef = try #require(TrackRef(
            sourceID: fixture.sourceID, relativePath: "Ghost Song.wav"
        ))
        let c = try #require(fixture.track(named: "C Song.wav"))
        let b = try #require(fixture.track(named: "B Song.wav"))
        let a = try #require(fixture.track(named: "A Song.wav"))
        #expect(fixture.collections.addToMyMusic(refs: [ghostRef]) == .persisted)
        fixture.collections.addToMyMusic([c, b, a])
        #expect(fixture.collections.myMusicRefs.map(\.relativePath) == [
            "Ghost Song.wav", "C Song.wav", "B Song.wav", "A Song.wav"
        ])

        let rows = fixture.collections.myMusicRows(using: fixture.viewModel)
        #expect(rows.first?.isAvailableForDisplay == false,
                "the ghost reference stays visible as unavailable")
        let playable = rows.compactMap(\.track)
        #expect(playable == [c, b, a], "playable snapshot keeps stored insertion order")

        // Double-click B (playable index 1) — the actual view wired behavior.
        let engine = MockPlaybackEngine()
        let playback = PlaybackViewModel(engine: engine)
        let clickedIndex = try #require(rows.firstIndex {
            $0.track?.id == b.id
        })
        #expect(clickedIndex == 2, "B is the third DISPLAYED row (ghost first)")

        let playableIndex = try #require(playable.firstIndex { $0.id == b.id })
        playback.startPlayback(tracks: playable, startIndex: playableIndex)
        _ = try await PlaybackTestAwait.until {
            playback.state == .playing && playback.currentTrack?.id == b.id
        }

        #expect(playback.currentTrack?.id == b.id)
        #expect(playback.queue.tracks.map(\.fileURL.lastPathComponent) ==
            ["C Song.wav", "B Song.wav", "A Song.wav"],
            "queue = available entries only, in stored order")
        #expect(engine.preparedURLs == [b.fileURL], "started exactly once at B")

        // Automatic advancement continues through the stored order.
        playback.skipToNext()
        _ = try await PlaybackTestAwait.until {
            playback.state == .playing && playback.currentTrack?.id == a.id
        }
    }

    @Test("Source playback unchanged: queue equals the source snapshot")
    func sourcePlaybackRegression() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav"],
            label: "mm-source-playback", persistent: true
        )
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
            try? FileManager.default.removeItem(at: fixture.storeDirectory ?? fixture.root)
        }

        let engine = MockPlaybackEngine()
        let playback = PlaybackViewModel(engine: engine)
        let snapshot = fixture.viewModel.sourceTracks(for: fixture.sourceID)
        playback.startPlayback(tracks: snapshot, startIndex: 0)
        _ = try await PlaybackTestAwait.until {
            playback.state == .playing
        }

        #expect(playback.queue.tracks.map(\.id) == snapshot.map(\.id),
                "the source queue is exactly the source snapshot")
        #expect(playback.queue.tracks.first?.fileURL.lastPathComponent == "A Song.wav")
    }

    // MARK: - Context menu planning (pure menu targeting rules)

    /// One fabricated stable ref for planner fixtures (identity only).
    private func makeRef(_ path: String) -> TrackRef? {
        TrackRef(sourceID: UUID(), relativePath: path)
    }

    @Test("Menu planning: empty targets expose no items at all")
    func menuPlanRejectsEmptyTargets() {
        let plan = MyMusicMenuPlanner.plan(
            refs: [], memberFlags: [], allowsAdding: true, allowsRemoving: true
        )
        #expect(!plan.offersAdd, "header/empty-area clicks must not offer Add")
        #expect(!plan.offersRemove, "header/empty-area clicks must not offer Remove")
        #expect(plan.addLabel == nil)
    }

    @Test("Menu planning: non-member target offers Add only, member offers Remove only")
    func menuPlanSingleTargetMembership() {
        let ref = try! self.makeRef("Song.mp3")
        let nonMember = MyMusicMenuPlanner.plan(
            refs: [ref], memberFlags: [false], allowsAdding: true, allowsRemoving: true
        )
        #expect(nonMember.offersAdd)
        #expect(nonMember.addLabel == "Add to My Music")
        #expect(!nonMember.offersRemove)

        let member = MyMusicMenuPlanner.plan(
            refs: [ref], memberFlags: [true], allowsAdding: true, allowsRemoving: true
        )
        #expect(!member.offersAdd, "all-member targets need no Add item")
        #expect(member.offersRemove)
        #expect(member.addLabel == nil)
    }

    @Test("Menu planning (M6.2): mixed multi-selection offers ONLY the counted batch add")
    func menuPlanMixedMultiSelection() {
        let a = try! self.makeRef("A.mp3")
        let b = try! self.makeRef("B.mp3")
        let c = try! self.makeRef("C.mp3")
        // A and B are new; C is already a My Music member.
        let plan = MyMusicMenuPlanner.plan(
            refs: [a, b, c], memberFlags: [false, false, true],
            allowsAdding: true, allowsRemoving: true
        )
        #expect(plan.offersAdd)
        #expect(plan.addLabel == "Add 2 New Songs to My Music",
                "the label reports the accurate NEW count, never the raw selection size")
        #expect(plan.newSongsCount == 2)
        #expect(!plan.offersRemove,
                "M6.2: batch 'Remove from My Music' is never offered for a multi-selection")
    }

    @Test("Menu planning (M6.2): a fully-selected membership offers nothing")
    func menuPlanAllMembersMultiSelection() {
        let a = try! self.makeRef("A.mp3")
        let b = try! self.makeRef("B.mp3")
        let plan = MyMusicMenuPlanner.plan(
            refs: [a, b], memberFlags: [true, true],
            allowsAdding: true, allowsRemoving: true
        )
        #expect(!plan.offersAdd, "no misleading import action or count")
        #expect(plan.addLabel == nil)
        #expect(!plan.offersRemove)
    }

    @Test("Menu planning (M6.2): duplicate and identity-less rows never inflate the count")
    func menuPlanNewCountAccuracy() {
        let a = try! self.makeRef("A.mp3")
        // Same ref twice + an identity-less row (nil stableRef, not importable)
        // + a member: exactly ONE genuinely new song.
        let plan = MyMusicMenuPlanner.plan(
            refs: [a, a, nil, try! self.makeRef("B.mp3")],
            memberFlags: [false, false, false, true],
            allowsAdding: true, allowsRemoving: true
        )
        #expect(plan.offersAdd)
        #expect(plan.addLabel == "Add 1 New Song to My Music")
        #expect(plan.newSongsCount == 1)
    }

    @Test("Menu planning: All My Music context never offers Add")
    func menuPlanMyMusicContext() {
        let ref = try! self.makeRef("Member.mp3")
        let plan = MyMusicMenuPlanner.plan(
            refs: [ref], memberFlags: [true], allowsAdding: false, allowsRemoving: true
        )
        #expect(!plan.offersAdd)
        #expect(plan.offersRemove)
    }

    @Test("Menu item actions update membership and persistence (end-to-end VM path)")
    func menuActionsUpdateMembership() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav"], label: "mm-menu-actions", persistent: true
        )
        defer {
            try? FileManager.default.removeItem(at: fixture.root)
            try? FileManager.default.removeItem(at: fixture.storeDirectory ?? fixture.root)
        }

        let a = try #require(fixture.track(named: "A Song.wav"))
        let aRef = try #require(a.stableRef)
        let b = try #require(fixture.track(named: "B Song.wav"))
        let bRef = try #require(b.stableRef)

        // Simulate the context-menu "Add to My Music" action on a mixed target
        // set (VM de-duplicates; idempotent even for double-add requests).
        let addOutcome = fixture.collections.addToMyMusic([a, b, a])
        #expect(addOutcome == .persisted)
        #expect(fixture.collections.myMusicRefs == [aRef, bRef])

        // M6.2 planner: this target set (multi-selection, all members) offers
        // NOTHING — no add, no batch remove.
        let plan = MyMusicMenuPlanner.plan(
            refs: [aRef, bRef], memberFlags: [true, true],
            allowsAdding: true, allowsRemoving: true
        )
        #expect(!plan.offersAdd)
        #expect(!plan.offersRemove)

        // The single-target removal flows through the CONFIRMED cascade; for
        // an unavailable (membership-only) ghost ref it works identically.
        let unavailableRef = try #require(TrackRef(sourceID: fixture.sourceID, relativePath: "Ghost.wav"))
        let removeOutcome = fixture.collections.removeFromMyMusicEverywhere(
            refs: [aRef, unavailableRef, bRef]
        )
        #expect(removeOutcome == .persisted)
        #expect(fixture.collections.myMusicRefs.isEmpty)
        #expect(fixture.store?.document.myMusic == [],
                "membership change persisted atomically")
    }
}
