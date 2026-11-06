import Foundation
import Testing
@testable import BentoCore
@testable import bento

/// M6.2: the CONFIRMED "Remove from My Music" — one atomic mutation removes
/// a TrackRef from `myMusic` AND from every containing playlist; membership
/// in unrelated containers, unrelated tracks, playlist identity/order
/// metadata, unavailable references and (of course) original audio files
/// stay untouched. Combined with the M6.2 menu planner changes, these tests
/// pin the confirmed cascade for persistence/restart, session-only mode,
/// read-only protection, save-failure atomicity and the no-op cases.
@Suite("CascadeRemoval")
@MainActor
struct CascadeRemovalTests {

    // MARK: - Fixture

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

    @MainActor
    private struct Fixture {
        let root: URL
        let storeDirectory: URL
        let store: BentoLibraryStore
        let viewModel: MusicLibraryViewModel
        let playlists: PlaylistsViewModel
        let collections: CollectionsViewModel
        let sourceID: UUID

        var tracks: [Track] { viewModel.sourceTracks(for: sourceID) }
        func track(named name: String) throws -> Track {
            guard let track = tracks.first(where: {
                $0.fileURL.lastPathComponent == name
            }) else {
                Issue.record("track \(name) not found under \(root.path)")
                throw NSError(domain: "fixture", code: 1)
            }
            return track
        }
        /// The ref of a fixture track in source-relative form.
        func ref(named name: String) throws -> TrackRef {
            try #require(try track(named: name).stableRef)
        }
    }

    /// Real scanned fixture source WITH the M6.2 collections↔playlists
    /// coupling wired exactly like the app graph (same store for all).
    private func makeLibrary(
        _ names: [String],
        label: String
    ) async throws -> Fixture {
        let root = TestLibraryFactory.makeRoot(label)
        for name in names {
            try TestLibraryFactory.writeSilentAudioFile(
                root.appendingPathComponent(name), seconds: 0.3
            )
        }

        let storeDirectory = TestLibraryFactory.makeRoot("\(label)-store")
        let store = try BentoLibraryStore(directory: storeDirectory)
        let viewModel = MusicLibraryViewModel(store: store)
        await viewModel.addSource(at: root)
        try await waitScanCompleted(of: viewModel, sourceID: viewModel.sources.first?.id)

        let playlists = PlaylistsViewModel(store: store)
        let collections = CollectionsViewModel(store: store)
        collections.playlists = playlists      // the AppModel wiring

        return Fixture(
            root: root,
            storeDirectory: storeDirectory,
            store: store,
            viewModel: viewModel,
            playlists: playlists,
            collections: collections,
            sourceID: try #require(viewModel.sources.first?.id)
        )
    }

    private func cleanup(_ fixture: Fixture) {
        try? FileManager.default.removeItem(at: fixture.root)
        try? FileManager.default.removeItem(at: fixture.storeDirectory)
    }

    // MARK: - Cascading removal core behavior

    @Test("Cascade removes the ref from My Music AND from every containing playlist — in one mutation")
    func cascadeAcrossMultiplePlaylists() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav", "C Song.wav"], label: "cas-multi"
        )
        defer { cleanup(fixture) }

        let alphaID = try #require(fixture.playlists.createPlaylist(named: "Alpha").playlistID)
        let betaID = try #require(fixture.playlists.createPlaylist(named: "Beta").playlistID)

        // Alpha: [A, B]; Beta: [C, A]. Each add also imports into My Music.
        _ = fixture.playlists.addTracks(
            [try fixture.track(named: "A Song.wav"),
             try fixture.track(named: "B Song.wav")],
            to: alphaID
        )
        _ = fixture.playlists.addTracks(
            [try fixture.track(named: "C Song.wav"),
             try fixture.track(named: "A Song.wav")],
            to: betaID
        )
        // A membership-only unavailable ghost stays untouched by A's removal.
        let ghostRef = try #require(TrackRef(
            sourceID: fixture.sourceID, relativePath: "Ghost Song.wav"
        ))
        _ = fixture.collections.addToMyMusic(refs: [ghostRef])

        // Snapshot metadata & membership BEFORE the cascade.
        let documentBefore = fixture.store.document

        let refA = try fixture.ref(named: "A Song.wav")
        let outcome = fixture.collections.removeFromMyMusicEverywhere(refs: [refA])
        #expect(outcome == .persisted)

        // My Music lost EXACTLY refA; B, C and the ghost remain in order.
        #expect(fixture.store.document.myMusic ==
                [try fixture.ref(named: "B Song.wav"),
                 try fixture.ref(named: "C Song.wav"),
                 ghostRef])
        #expect(fixture.collections.myMusicCount == 3)

        // Every containing playlist lost refA; remaining order preserved.
        let alpha = try #require(fixture.playlists.playlist(withID: alphaID))
        #expect(alpha.trackRefs == [try fixture.ref(named: "B Song.wav")])
        let beta = try #require(fixture.playlists.playlist(withID: betaID))
        #expect(beta.trackRefs == [try fixture.ref(named: "C Song.wav")])

        // Playlist identity metadata (UUID, name, creation date) intact.
        let alphaBefore = try #require(documentBefore.playlists.first { $0.id == alphaID })
        #expect(alpha.name == alphaBefore.name)
        #expect(alpha.dateCreated == alphaBefore.dateCreated)
        let betaBefore = try #require(documentBefore.playlists.first { $0.id == betaID })
        #expect(beta.name == betaBefore.name)
        #expect(beta.dateCreated == betaBefore.dateCreated)

        // Playlist count and order untouched (no structural side effects).
        #expect(fixture.store.document.playlists.map(\.id) == [alphaID, betaID])
    }

    @Test("Persistence and restart: the cascade state survives a fresh store load")
    func cascadeSurvivesRestart() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav"], label: "cas-restart"
        )
        defer { cleanup(fixture) }

        let id = try #require(fixture.playlists.createPlaylist(named: "Rides On").playlistID)
        _ = fixture.playlists.addTracks(
            [try fixture.track(named: "A Song.wav"),
             try fixture.track(named: "B Song.wav")],
            to: id
        )

        #expect(fixture.collections.removeFromMyMusicEverywhere(
            refs: [try fixture.ref(named: "A Song.wav")]
        ) == .persisted)

        // Fresh store over the SAME directory — the restart scenario.
        let reloaded = try BentoLibraryStore(directory: fixture.storeDirectory)
        #expect(reloaded.load() == .loaded)
        #expect(reloaded.document.myMusic == [try fixture.ref(named: "B Song.wav")],
                "removal persisted — no re-import from stale playlist entries")
        #expect(reloaded.document.playlists.first?.trackRefs ==
                [try fixture.ref(named: "B Song.wav")],
                "the playlist cascade persisted equally")
        #expect(reloaded.document.playlists.first?.name == "Rides On")
    }

    @Test("No-op: empty request, non-members and unknown refs change NOTHING (no write)")
    func cascadeNoOpCases() async throws {
        let fixture = try await makeLibrary(["A Song.wav", "B Song.wav"], label: "cas-noop")
        defer { cleanup(fixture) }

        let id = try #require(fixture.playlists.createPlaylist(named: "Untouched").playlistID)
        _ = fixture.playlists.addTracks([try fixture.track(named: "B Song.wav")], to: id)
        _ = fixture.collections.addToMyMusic([try fixture.track(named: "B Song.wav")])
        let documentBefore = fixture.store.document

        // Empty request.
        #expect(fixture.collections.removeFromMyMusicEverywhere(refs: []) == .unchanged)

        // Something neither in My Music nor in any playlist.
        let stranger = try #require(TrackRef(
            sourceID: fixture.sourceID, relativePath: "Stranger Song.wav"
        ))
        #expect(fixture.collections.removeFromMyMusicEverywhere(refs: [stranger]) == .unchanged)

        // A ref that is only a membership would be removable (B) — that is
        // the separate removal case above; here we conclude the no-op path
        // by checking NOTHING was disturbed (no write, no state churn).
        #expect(fixture.store.document == documentBefore,
                "no-op cascades must not touch the working document")
        #expect(fixture.playlists.trackRefs(of: id).count == 1)
        #expect(fixture.collections.myMusicCount == 1)
    }

    @Test("Mixed-membership batch semantics: the cascade removes every target ref at once")
    func cascadeMixedMembershipBatch() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav", "C Song.wav"], label: "cas-mixed"
        )
        defer { cleanup(fixture) }

        let alphaID = try #require(fixture.playlists.createPlaylist(named: "Alpha").playlistID)
        let betaID = try #require(fixture.playlists.createPlaylist(named: "Beta").playlistID)

        _ = fixture.playlists.addTracks(
            [try fixture.track(named: "A Song.wav"),
             try fixture.track(named: "B Song.wav")],
            to: alphaID
        )
        _ = fixture.playlists.addTracks(
            [try fixture.track(named: "C Song.wav")],
            to: betaID
        )
        _ = fixture.collections.addToMyMusic([try fixture.track(named: "C Song.wav")])

        // Remove A (member in Alpha) and C (member in Beta + My Music);
        // B survives everywhere. One call, both targets — the UI's M6.2
        // menu offers this only for single targets, the VM stays a
        // ref-batch primitive (defensive; used by no menu path in bulk).
        let outcome = fixture.collections.removeFromMyMusicEverywhere(refs: [
            try fixture.ref(named: "A Song.wav"),
            try fixture.ref(named: "C Song.wav")
        ])
        #expect(outcome == .persisted)
        #expect(fixture.collections.myMusicRefs == [try fixture.ref(named: "B Song.wav")])
        #expect(fixture.playlists.trackRefs(of: alphaID) ==
                [try fixture.ref(named: "B Song.wav")],
                "A cascaded away, the unrelated B stays in Alpha")
        #expect(fixture.playlists.trackRefs(of: betaID).isEmpty)
        #expect(fixture.playlists.playlistCount == 2,
                "playlists survive the cascade as records (empty, not deleted)")
    }

    @Test("Unavailability is NOT removal: missing/offline references survive a cascade of unrelated tracks")
    func unavailableReferencesSurvive() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav"], label: "cas-unavailable"
        )
        defer { cleanup(fixture) }

        let id = try #require(fixture.playlists.createPlaylist(named: "Mix").playlistID)
        let ghostRef = try #require(TrackRef(
            sourceID: fixture.sourceID, relativePath: "Ghost Song.wav"
        ))
        _ = fixture.collections.addToMyMusic(refs: [ghostRef])
        _ = fixture.collections.addToMyMusic([try fixture.track(named: "B Song.wav")])
        _ = fixture.playlists.addRefs([ghostRef, try fixture.ref(named: "B Song.wav")], to: id)

        // B's file vanishes OUTSIDE bentō (scan hides it; membership stays).
        let refB = try fixture.ref(named: "B Song.wav")
        try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("B Song.wav"))
        fixture.viewModel.rescan(sourceID: fixture.sourceID)
        try await waitScanCompleted(of: fixture.viewModel, sourceID: fixture.sourceID)

        // An unrelated no-op cascade must disturb NOTHING — unavailability
        // is never an excuse to remove data.
        let ghostRemoval = fixture.collections.removeFromMyMusicEverywhere(
            refs: [try #require(TrackRef(
                sourceID: fixture.sourceID, relativePath: "Nonexistent.wav"
            ))]
        )
        #expect(ghostRemoval == .unchanged)

        // Ghost AND the now-unavailable B stay visible members everywhere.
        let rows = fixture.playlists.rows(for: id, using: fixture.viewModel)
        #expect(rows.count == 2)
        #expect(rows.contains { $0.ref == ghostRef && $0.resolution == .fileMissing })
        #expect(rows.contains { $0.ref == refB && $0.resolution == .fileMissing })
        #expect(rows.allSatisfy { !$0.isAvailableForDisplay },
                "both entries are currently unavailable (still visible, never auto-removed)")
        #expect(fixture.collections.isMember(ghostRef))
        #expect(fixture.collections.isMember(refB))
    }

    // MARK: - Atomicity on save failure

    @Test("Save failure: BOTH sides change in memory, disk stays at the pre-cascade state")
    func cascadeSaveFailureStaysAtomic() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav"], label: "cas-fail"
        )
        defer { cleanup(fixture) }

        let alphaID = try #require(fixture.playlists.createPlaylist(named: "Alpha").playlistID)
        let betaID = try #require(fixture.playlists.createPlaylist(named: "Beta").playlistID)
        _ = fixture.playlists.addTracks([try fixture.track(named: "A Song.wav")], to: alphaID)
        _ = fixture.playlists.addTracks(
            [try fixture.track(named: "A Song.wav"),
             try fixture.track(named: "B Song.wav")],
            to: betaID
        )
        let baseline = try Data(contentsOf: fixture.store.primaryFileURL)

        // Make the persistence directory unwritable for the cascade.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o444], ofItemAtPath: fixture.storeDirectory.path
        )
        defer {
            // Restore permissions before removal.
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: fixture.storeDirectory.path
            )
        }

        let outcome = fixture.collections.removeFromMyMusicEverywhere(
            refs: [try fixture.ref(named: "A Song.wav")]
        )
        guard case .notPersisted = outcome else {
            Issue.record("expected .notPersisted, got \(outcome)")
            return
        }
        #expect(fixture.collections.persistenceFailureMessage != nil,
                "the change is honestly reported as NOT saved")

        // In-memory, the ONE mutation carried BOTH sides:
        #expect(fixture.collections.myMusicRefs ==
                [try fixture.ref(named: "B Song.wav")])
        #expect(fixture.playlists.trackRefs(of: alphaID).isEmpty)
        #expect(fixture.playlists.trackRefs(of: betaID) ==
                [try fixture.ref(named: "B Song.wav")])

        // On disk: NOTHING was written — no partial cascade state exists.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: fixture.storeDirectory.path
        )
        #expect(try Data(contentsOf: fixture.store.primaryFileURL) == baseline,
                "no partial write reached disk")

        // The next successful save materializes the combined state.
        #expect(fixture.store.save() == .saved)
        let verifier = try BentoLibraryStore(directory: fixture.storeDirectory)
        #expect(verifier.load() == .loaded)
        #expect(verifier.document.myMusic == [try fixture.ref(named: "B Song.wav")])
        #expect(verifier.document.playlists.first { $0.id == alphaID }?.trackRefs.isEmpty == true)
        #expect(verifier.document.playlists.first { $0.id == betaID }?.trackRefs ==
                [try fixture.ref(named: "B Song.wav")])
    }

    // MARK: - Read-only protection

    @Test("Read-only safe mode (rejected load): nothing applied, disk untouched")
    func cascadeRefusedInRejectedReadOnlyMode() async throws {
        let storeDirectory = TestLibraryFactory.makeRoot("cas-readonly")
        defer { try? FileManager.default.removeItem(at: storeDirectory) }

        // A future schema version puts the store into read-only safe mode.
        let futureJSON = #"{"schemaVersion":99,"sources":[],"myMusic":[],"playlists":[],"retiredSources":[]}"#
        let url = storeDirectory.appendingPathComponent("library.json")
        try futureJSON.data(using: .utf8)!.write(to: url)
        let bytesBefore = try Data(contentsOf: url)

        let store = try BentoLibraryStore(directory: storeDirectory)
        #expect(store.load() == .rejected(.unsupportedSchemaVersion(99)))
        #expect(!store.canPersist)

        let collections = CollectionsViewModel(store: store)
        let ref = try #require(TrackRef(sourceID: UUID(), relativePath: "Song.mp3"))

        // The working document is EMPTY (store contract) — no membership in
        // it, so the cascade is a genuine no-op. Either way: nothing applied,
        // nothing written.
        let outcome = collections.removeFromMyMusicEverywhere(refs: [ref])
        #expect(outcome == .unchanged)
        #expect(store.document.myMusic.isEmpty)
        #expect(try Data(contentsOf: url) == bytesBefore,
                "the future-schema document stays byte-identical")
    }

    @Test("Read-only safe mode (blocked migration): existing membership data cannot be cascaded, disk untouched")
    func cascadeRefusedInBlockedMigrationMode() async throws {
        let storeDirectory = TestLibraryFactory.makeRoot("cas-blocked")
        defer { try? FileManager.default.removeItem(at: storeDirectory) }

        let sourceID = "22222222-2222-2222-2222-222222222222"
        let v1: [UInt8] = Array(
            #"{"schemaVersion":1,"sources":[],"myMusic":[{"sourceID":"\#(sourceID)","relativePath":"Album/Track.mp3"}],"playlists":[{"dateCreated":0,"id":"11111111-1111-1111-1111-111111111111","name":"Imported","trackRefs":[{"sourceID":"\#(sourceID)","relativePath":"Album/Track.mp3"}]}],"retiredSources":[]}"#.utf8
        )
        let url = storeDirectory.appendingPathComponent("library.json")
        try Data(v1).write(to: url)

        // A damaged pre-migration snapshot BLOCKS the migration (read-only).
        try Data("not a document".utf8).write(
            to: storeDirectory.appendingPathComponent("library.json.pre-migration-v1")
        )
        let bytesBefore = try Data(contentsOf: url)

        let store = try BentoLibraryStore(directory: storeDirectory)
        let loadResult = store.load()
        guard case .migrationFailed(.snapshotNotAvailable) = loadResult else {
            Issue.record("expected a blocked migration, got \(String(describing: loadResult))")
            return
        }
        #expect(!store.canPersist)
        // The blocked load keeps the readable ORIGINAL v1 data in memory.
        let documentBefore = store.document

        let ref = try #require(TrackRef(
            sourceID: UUID(uuidString: sourceID)!, relativePath: "Album/Track.mp3"
        ))
        let collections = CollectionsViewModel(store: store)
        let outcome = collections.removeFromMyMusicEverywhere(refs: [ref])
        #expect(outcome == .notPersisted(reason: "persistence is in read-only safe mode"))
        #expect(collections.persistenceFailureMessage !=
                nil, "read-only refusals surface through the existing warning mechanism")
        #expect(store.document == documentBefore,
                "nothing was applied in memory in read-only mode")
        #expect(store.document.myMusic == [ref],
                "the readable data (including membership) must NOT disappear silently")
        #expect(try Data(contentsOf: url) == bytesBefore,
                "the v1 document stays byte-identical on disk")
    }

    // MARK: - Session-only mode

    @Test("Session-only cascade: membership and session playlists change together in memory")
    func cascadeSessionOnly() throws {
        let collections = CollectionsViewModel(store: nil)
        let playlists = PlaylistsViewModel(store: nil, collections: collections)
        collections.playlists = playlists     // the AppModel wiring

        let refA = TrackRef(sourceID: UUID(), relativePath: "Album/A.mp3")!
        let refB = TrackRef(sourceID: UUID(), relativePath: "Album/B.mp3")!

        let created = playlists.createPlaylist(named: "Session Mix")
        #expect(created.outcome == .appliedSessionOnly)
        let playlistID = try #require(created.playlistID)

        // Session-only playlist adds import into the session membership.
        _ = playlists.addRefs([refA, refB], to: playlistID)
        _ = collections.addToMyMusic(refs: [refB])   // already imported → unchanged
        #expect(collections.myMusicRefs == [refA, refB])

        // Confirmed cascade over the whole session state.
        let outcome = collections.removeFromMyMusicEverywhere(refs: [refA])
        #expect(outcome == .appliedSessionOnly)
        #expect(collections.myMusicRefs == [refB],
                "membership removed in memory")
        #expect(playlists.trackRefs(of: playlistID) == [refB],
                "session playlists lost the SAME ref (cascade, in memory)")

        // Removing something not present anywhere stays a no-op.
        let stranger = TrackRef(sourceID: UUID(), relativePath: "X.mp3")!
        #expect(collections.removeFromMyMusicEverywhere(refs: [stranger]) == .unchanged)
    }

    @Test("Session-only, unwired fixture: cascade degrades to the membership-only removal")
    func cascadeSessionOnlyBareFixture() {
        // A bare CollectionsViewModel without any playlist coupling (no UI
        // path does this; defensive test of the optional coupling).
        let collections = CollectionsViewModel(store: nil)
        let refA = TrackRef(sourceID: UUID(), relativePath: "A.mp3")!
        _ = collections.addToMyMusic(refs: [refA])

        #expect(collections.removeFromMyMusicEverywhere(refs: [refA]) == .appliedSessionOnly)
        #expect(collections.myMusicRefs.isEmpty)
    }

    // MARK: - File safety

    @Test("Cascade never touches source audio files (integrity snapshot)")
    func cascadeNeverTouchesAudioFiles() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav"], label: "cas-integrity"
        )
        defer { cleanup(fixture) }

        let alphaID = try #require(fixture.playlists.createPlaylist(named: "Alpha").playlistID)
        let betaID = try #require(fixture.playlists.createPlaylist(named: "Beta").playlistID)
        _ = fixture.playlists.addTracks([try fixture.track(named: "A Song.wav")], to: alphaID)
        _ = fixture.playlists.addTracks(
            [try fixture.track(named: "A Song.wav"),
             try fixture.track(named: "B Song.wav")],
            to: betaID
        )

        let before = try IntegritySnapshot.capture(fixture.root)

        #expect(fixture.collections.removeFromMyMusicEverywhere(
            refs: [try fixture.ref(named: "A Song.wav")]
        ) == .persisted)

        // The removed track's file still exists, byte-for-byte untouched.
        let after = try IntegritySnapshot.capture(fixture.root)
        #expect(after.firstDifference(against: before) == nil,
                "membership changes never modify, move, rename or delete audio files")
        #expect(FileManager.default.fileExists(
            atPath: fixture.root.appendingPathComponent("A Song.wav").path))
    }

    // MARK: - App-graph wiring

    @Test("AppModel wires the cascade: the confirmed removal reaches the playlist layer")
    func appModelCascadeWiring() throws {
        let storeDir = TestLibraryFactory.makeRoot("cas-appmodel")
        defer { try? FileManager.default.removeItem(at: storeDir) }
        let store = try BentoLibraryStore(directory: storeDir)
        _ = store.load()

        let app = AppModel(store: store)
        #expect(app.collections.playlists != nil,
                "the M6.2 cascade coupling is wired by the app graph")

        // Playlist adds import into My Music (M6.1); the confirmed removal
        // cascades back through the SAME shared store document (M6.2).
        let refA = try #require(TrackRef(sourceID: UUID(), relativePath: "Album/A.mp3"))
        let created = app.playlists.createPlaylist(named: "Wired")
        #expect(created.outcome == .persisted)
        let playlistID = try #require(created.playlistID)
        #expect(app.playlists.addRefs([refA], to: playlistID) == .persisted)
        #expect(store.document.myMusic == [refA])

        #expect(app.collections.removeFromMyMusicEverywhere(refs: [refA]) == .persisted)
        #expect(store.document.myMusic.isEmpty)
        #expect(app.playlists.trackRefs(of: playlistID).isEmpty,
                "the same authority document carried BOTH removals")
        #expect(app.playlists.playlistCount == 1,
                "the playlist record itself survives the cascade")
    }
}
