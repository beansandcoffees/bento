import Foundation
import Testing
@testable import BentoCore
@testable import bento

/// M6.4: the confirmed (destructive) EXPLICIT source removal — one atomic
/// store mutation unregisters the source, removes every My Music ref and
/// every playlist entry belonging to that source, and never touches original
/// audio files. Offline sources are the OPPOSITE case: they must never reach
/// the cascade. Re-registering a removed folder restores the source identity
/// but must NEVER resurrect the intentionally deleted memberships.
/// All assertions run through the FULL app model graph (AppModel wiring),
/// temporary directories only — never the user's real library.
@Suite("SourceRemovalCascade")
@MainActor
struct SourceRemovalCascadeTests {

    // MARK: - Helpers

    /// Bounded wait for one source to reach the completed scan state.
    private func waitScanCompleted(
        of library: MusicLibraryViewModel, sourceID: UUID?
    ) async throws {
        guard let sourceID else {
            Issue.record("no source was registered")
            return
        }
        for _ in 0 ..< 200 {
            if case .completed = library.scanStates[sourceID] {
                return
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        Issue.record("scan of source \(sourceID) did not complete within the allotted time")
    }

    /// Bounded wait for one source to reach the unavailable scan state.
    private func waitScanUnavailable(
        of library: MusicLibraryViewModel, sourceID: UUID
    ) async throws {
        for _ in 0 ..< 200 {
            if case .unavailable = library.scanStates[sourceID] {
                return
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        Issue.record("source \(sourceID) never reported unavailable")
    }

    private func source(named name: String, tracks: [String])
        -> (root: URL, clean: () -> Void)
    {
        let root = TestLibraryFactory.makeRoot(name)
        for track in tracks {
            try? TestLibraryFactory.writeSilentAudioFile(
                root.appendingPathComponent(track), seconds: 0.3
            )
        }
        return (root, { try? FileManager.default.removeItem(at: root) })
    }

    // MARK: - Confirmed removal (one atomic mutation)

    @Test("Confirmed removal unregisters ONLY the selected source and its titles cascade out of My Music and ALL playlists")
    func confirmedRemovalIsSourceScopedAndAtomic() async throws {
        let s1 = source(named: "removal-a", tracks: ["A1 Song.wav", "A2 Song.wav"])
        let s2 = source(named: "removal-b", tracks: ["B1 Song.wav"])
        let storeDir = TestLibraryFactory.makeRoot("removal-a-store")
        defer {
            s1.clean(); s2.clean()
            try? FileManager.default.removeItem(at: storeDir)
        }

        let store = try BentoLibraryStore(directory: storeDir)
        let app = AppModel(store: store)
        await app.library.addSource(at: s1.root)
        await app.library.addSource(at: s2.root)
        try #require(app.library.sources.count == 2)
        try await waitScanCompleted(
            of: app.library, sourceID: app.library.sources.first?.id
        )
        try await waitScanCompleted(
            of: app.library, sourceID: app.library.sources.last?.id
        )
        let s1ID = try #require(app.library.sources.first?.id)
        let s2ID = try #require(app.library.sources.last?.id)

        let alphaID = try #require(app.playlists.createPlaylist(named: "Alpha").playlistID)
        let betaID = try #require(app.playlists.createPlaylist(named: "Beta").playlistID)
        _ = app.playlists.addTracks(
            app.library.sourceTracks(for: s1ID), to: alphaID
        )
        _ = app.playlists.addTracks(
            app.library.sourceTracks(for: s2ID), to: betaID
        )
        // A membership-only ghost of the SURVIVING source stays untouched.
        let ghost = try #require(TrackRef(sourceID: s2ID, relativePath: "Ghost Song.wav"))
        _ = app.collections.addToMyMusic(refs: [ghost])

        #expect(app.collections.myMusicCount == 4)   // A1, A2, B1, ghost

        // THE confirmed removal (cascade sync wired by AppModel).
        await app.library.removeSource(id: s1ID)

        // Only the selected source left the registry (identity retired).
        #expect(app.library.sources.map(\.id) == [s2ID])
        #expect(store.document.sources.map(\.id) == [s2ID])
        #expect(store.document.retiredSources.map(\.id) == [s1ID])

        // The source's titles are gone from My Music; B1 and the ghost stay.
        #expect(store.document.myMusic ==
                [try fixtureRef(s2ID, "B1 Song.wav"), ghost])
        #expect(app.collections.myMusicCount == 2)

        // The source's entries left EVERY playlist — records survive
        // (empty), unrelated entries and ordering are untouched.
        #expect(app.playlists.playlistCount == 2)
        let alpha = try #require(app.playlists.playlist(withID: alphaID))
        #expect(alpha.trackRefs.isEmpty)
        let beta = try #require(app.playlists.playlist(withID: betaID))
        #expect(beta.trackRefs == [try fixtureRef(s2ID, "B1 Song.wav")])
        #expect(store.document.playlists.map(\.id) == [alphaID, betaID])
        #expect(app.playlists.persistenceFailureMessage == nil,
                "a successful removal claims no failure")
    }

    @Test("Persistence and restart: the confirmed removal state survives a fresh store load")
    func removalSurvivesRestart() async throws {
        let s1 = source(named: "removal-restart", tracks: ["A Song.wav"])
        let storeDir = TestLibraryFactory.makeRoot("removal-restart-store")
        defer {
            s1.clean()
            try? FileManager.default.removeItem(at: storeDir)
        }

        let store = try BentoLibraryStore(directory: storeDir)
        let app = AppModel(store: store)
        await app.library.addSource(at: s1.root)
        try await waitScanCompleted(of: app.library, sourceID: app.library.sources.first?.id)
        let sourceID = try #require(app.library.sources.first?.id)
        let playlistID = try #require(app.playlists.createPlaylist(named: "Rides On").playlistID)
        _ = app.playlists.addTracks(app.library.sourceTracks(for: sourceID), to: playlistID)
        try #require(app.collections.myMusicCount == 1)

        await app.library.removeSource(id: sourceID)

        // Fresh store + fresh app graph over the SAME directory: restart.
        let reloaded = try BentoLibraryStore(directory: storeDir)
        #expect(reloaded.load() == .loaded)
        #expect(reloaded.document.sources.isEmpty)
        #expect(reloaded.document.retiredSources.count == 1)
        #expect(reloaded.document.myMusic.isEmpty,
                "no membership survives the confirmed removal")
        #expect(reloaded.document.playlists.first?.trackRefs.isEmpty == true,
                "the playlist cascade persisted equally")
        #expect(reloaded.document.playlists.first?.name == "Rides On",
                "the playlist record itself survives")
    }

    @Test("Re-adding the same folder restores identity but NEVER memberships")
    func readdDoesNotResurrectMemberships() async throws {
        let s1 = source(named: "removal-readd", tracks: ["A Song.wav"])
        let storeDir = TestLibraryFactory.makeRoot("removal-readd-store")
        defer {
            s1.clean()
            try? FileManager.default.removeItem(at: storeDir)
        }

        let store = try BentoLibraryStore(directory: storeDir)
        let engine = MockPlaybackEngine()
        let app = AppModel(store: store, engine: engine)
        await app.library.addSource(at: s1.root)
        try await waitScanCompleted(of: app.library, sourceID: app.library.sources.first?.id)
        let sourceID = try #require(app.library.sources.first?.id)
        let playlistID = try #require(app.playlists.createPlaylist(named: "Mix").playlistID)
        _ = app.playlists.addTracks(app.library.sourceTracks(for: sourceID), to: playlistID)

        await app.library.removeSource(id: sourceID)
        try #require(store.document.retiredSources.count == 1)

        // Later re-add of the SAME folder (revive of the retired record).
        await app.library.addSource(at: s1.root)
        try await waitScanCompleted(of: app.library, sourceID: sourceID)

        #expect(app.library.sources.first?.id == sourceID,
                "re-add restores the original persistent source ID")
        #expect(app.library.retiredSourceRecords.isEmpty,
                "the record left retirement")

        // Browsing and playing the source tracks works WITHOUT any import.
        let restoredTracks = app.library.sourceTracks(for: sourceID)
        #expect(restoredTracks.count == 1)
        app.playback.startPlayback(tracks: restoredTracks, startIndex: 0)
        try await PlaybackTestAwait.until(
            { app.playback.state == .playing }
        )

        #expect(app.collections.myMusicRefs.isEmpty,
                "All My Music must NOT be automatically repopulated")
        #expect(app.playlists.trackRefs(of: playlistID).isEmpty,
                "existing playlists must NOT be automatically repopulated")
        #expect(app.playlists.playlistCount == 1)
    }

    // MARK: - Offline sources are the OPPOSITE case

    @Test("Offline/failed scans never trigger a cascade: registration and memberships are preserved")
    func offlineSourceIsFullyPreserved() async throws {
        let s1 = source(named: "removal-offline", tracks: ["A Song.wav"])
        let storeDir = TestLibraryFactory.makeRoot("removal-offline-store")
        defer {
            try? FileManager.default.removeItem(at: storeDir)
            try? FileManager.default.removeItem(at: s1.root)
        }

        let store = try BentoLibraryStore(directory: storeDir)
        let app = AppModel(store: store)
        await app.library.addSource(at: s1.root)
        try await waitScanCompleted(of: app.library, sourceID: app.library.sources.first?.id)
        let sourceID = try #require(app.library.sources.first?.id)
        let ref = try fixtureRef(sourceID, "A Song.wav")
        let playlistID = try #require(app.playlists.createPlaylist(named: "Mix").playlistID)
        _ = app.playlists.addRefs([ref], to: playlistID)
        app.navigation.select(.myMusic)
        let selectionBefore = app.navigation.selection

        // The volume goes offline: the whole folder disappears. This is NOT
        // an explicit removal — NO confirmation dialog path, NO cascade.
        try FileManager.default.removeItem(at: s1.root)
        app.library.rescan(sourceID: sourceID)
        try await waitScanUnavailable(of: app.library, sourceID: sourceID)

        #expect(app.library.sources.map(\.id) == [sourceID],
                "the source stays registered")
        #expect(store.document.sources.map(\.id) == [sourceID],
                "nothing was retired")
        #expect(store.document.retiredSources.isEmpty)
        #expect(app.collections.myMusicRefs == [ref],
                "My Music membership survives the offline period")
        #expect(app.playlists.trackRefs(of: playlistID) == [ref],
                "playlist membership survives the offline period")
        #expect(app.navigation.selection == selectionBefore,
                "no destructive rerouting happens for offline sources")
        #expect(app.collections.persistenceFailureMessage == nil)

        // The volume returns: the SAME ref resolves again, memberships intact.
        try TestLibraryFactory.makeDirectory(s1.root)
        try TestLibraryFactory.writeSilentAudioFile(
            s1.root.appendingPathComponent("A Song.wav"), seconds: 0.3
        )
        app.library.rescan(sourceID: sourceID)
        try await waitScanCompleted(of: app.library, sourceID: sourceID)
        #expect(app.collections.myMusicRefs == [ref])
        let rows = app.playlists.rows(for: playlistID, using: app.library)
        #expect(rows.first?.resolution == .available)
    }

    @Test("Removal of one source preserves LEGACY detached references of unrelated sources")
    func removalPreservesLegacyDetachedReferences() async throws {
        let s1 = source(named: "removal-legacy", tracks: ["A Song.wav"])
        let storeDir = TestLibraryFactory.makeRoot("removal-legacy-store")
        defer {
            s1.clean()
            try? FileManager.default.removeItem(at: storeDir)
        }

        let store = try BentoLibraryStore(directory: storeDir)
        let app = AppModel(store: store)
        await app.library.addSource(at: s1.root)
        try await waitScanCompleted(of: app.library, sourceID: app.library.sources.first?.id)
        let s1ID = try #require(app.library.sources.first?.id)

        // Simulate a LEGACY document state: a retired source whose ref is
        // still a member and a playlist entry (pre-M6.4 detach behavior).
        let legacyRecord = SourceRecord(url: URL(fileURLWithPath: "/Volumes/nas/Music"))
        let legacyRef = try #require(
            TrackRef(sourceID: legacyRecord.id, relativePath: "Old Song.mp3")
        )
        store.mutate { document in
            if !document.retiredSources.contains(where: { $0.id == legacyRecord.id }) {
                document.retiredSources.append(legacyRecord)
            }
        }
        let playlistID = try #require(app.playlists.createPlaylist(named: "Legacy").playlistID)
        _ = app.playlists.addRefs([legacyRef], to: playlistID)
        _ = app.playlists.addTracks(
            app.library.sourceTracks(for: s1ID), to: playlistID
        )

        await app.library.removeSource(id: s1ID)

        // The legacy ref survives BOTH membership and playlist (it belongs
        // to an unrelated, retired source — never touched by this removal).
        #expect(store.document.myMusic.contains(legacyRef))
        #expect(app.playlists.trackRefs(of: playlistID) == [legacyRef])
        // And it still resolves through the retired record.
        let rows = app.playlists.rows(for: playlistID, using: app.library)
        #expect(rows.count == 1)
        #expect(rows.first?.resolution == .sourceRemoved)
        #expect(rows.first?.ref.sourceID == legacyRecord.id)
    }

    // MARK: - Store contracts

    @Test("Read-only safe mode refuses the removal-shaped mutation; disk stays byte-identical")
    func readOnlyStoreRefusesRemovalCascade() async throws {
        let storeDirectory = TestLibraryFactory.makeRoot("removal-readonly")
        defer { try? FileManager.default.removeItem(at: storeDirectory) }

        // Readable v1 document WITH a source, membership and playlist entries;
        // a damaged snapshot BLOCKS the migration (read-only safe mode).
        let sourceID = "22222222-2222-2222-2222-222222222222"
        let v1: [UInt8] = Array(
            #"{"schemaVersion":1,"sources":[{"id":"\#(sourceID)","url":"file:///tmp/Music","bookmark":null}],"myMusic":[{"sourceID":"\#(sourceID)","relativePath":"Album/Track.mp3"}],"playlists":[{"dateCreated":0,"id":"11111111-1111-1111-1111-111111111111","name":"Imported","trackRefs":[{"sourceID":"\#(sourceID)","relativePath":"Album/Track.mp3"}]}],"retiredSources":[]}"#.utf8
        )
        let url = storeDirectory.appendingPathComponent("library.json")
        try Data(v1).write(to: url)
        try Data("not a document".utf8).write(
            to: storeDirectory.appendingPathComponent("library.json.pre-migration-v1")
        )
        let bytesBefore = try Data(contentsOf: url)

        let store = try BentoLibraryStore(directory: storeDirectory)
        guard case .migrationFailed(.snapshotNotAvailable) = store.load() else {
            Issue.record("expected a blocked migration")
            return
        }
        #expect(!store.canPersist)
        let documentBefore = store.document

        // The M6.4 removal-shaped mutation (exactly the shape
        // MusicLibraryViewModel.removeSource applies) is refused completely.
        let id = try #require(UUID(uuidString: sourceID))
        let outcome = store.mutate { document in
            if let index = document.sources.firstIndex(where: { $0.id == id }) {
                document.retiredSources.append(document.sources.remove(at: index))
            }
            document.myMusic.removeAll { $0.sourceID == id }
            for index in document.playlists.indices {
                document.playlists[index].trackRefs.removeAll { $0.sourceID == id }
            }
        }
        #expect(outcome == .skippedReadOnly)
        #expect(store.document == documentBefore,
                "nothing was applied in memory")
        #expect(store.document.myMusic.count == 1,
                "the readable original data must NOT disappear silently")
        #expect(try Data(contentsOf: url) == bytesBefore,
                "the v1 document stays byte-identical on disk")
    }

    @Test("Save failure: the cascade is live in memory, disk stays at the pre-removal state, failure is honest")
    func saveFailureKeepsMemoryCoherentAndDiskIntact() async throws {
        let s1 = source(named: "removal-savefail", tracks: ["A Song.wav"])
        let storeDir = TestLibraryFactory.makeRoot("removal-savefail-store")
        defer {
            s1.clean()
            try? FileManager.default.removeItem(at: storeDir)
        }

        let store = try BentoLibraryStore(directory: storeDir)
        let app = AppModel(store: store)
        await app.library.addSource(at: s1.root)
        try await waitScanCompleted(of: app.library, sourceID: app.library.sources.first?.id)
        let sourceID = try #require(app.library.sources.first?.id)
        let playlistID = try #require(app.playlists.createPlaylist(named: "Alpha").playlistID)
        _ = app.playlists.addTracks(app.library.sourceTracks(for: sourceID), to: playlistID)
        let baseline = try Data(contentsOf: store.primaryFileURL)

        // Make the persistence directory unwritable for the removal.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o444], ofItemAtPath: storeDir.path
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: storeDir.path
            )
        }

        await app.library.removeSource(id: sourceID)

        // In-memory: the ONE mutation carried the whole cascade.
        #expect(app.library.sources.isEmpty)
        #expect(store.document.retiredSources.count == 1)
        #expect(store.document.myMusic.isEmpty)
        #expect(app.playlists.trackRefs(of: playlistID).isEmpty)

        // Honest failure report — nothing claimed a successful save.
        #expect(app.collections.persistenceFailureMessage != nil,
                "the change is reported as NOT saved")

        // On disk: NOTHING was written — the pre-removal state survives.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: storeDir.path
        )
        #expect(try Data(contentsOf: store.primaryFileURL) == baseline,
                "no partial write reached disk")

        // The next successful save materializes the combined state.
        #expect(store.save() == .saved)
        let verifier = try BentoLibraryStore(directory: storeDir)
        #expect(verifier.load() == .loaded)
        #expect(verifier.document.sources.isEmpty)
        #expect(verifier.document.myMusic.isEmpty)
        #expect(verifier.document.playlists.first?.trackRefs.isEmpty == true,
                "the playlist record itself survives (empty)")
    }

    // MARK: - Session-only mode

    @Test("Session-only confirmed removal cleans the session membership and playlists in memory")
    func sessionOnlyRemovalCleansInMemoryState() async throws {
        let s1 = source(named: "removal-session", tracks: ["A Song.wav"])
        defer { s1.clean() }

        let app = AppModel(store: nil)      // session-only persistence
        #expect(app.library.startupPersistenceStatus == .sessionOnly)
        await app.library.addSource(at: s1.root)
        try await waitScanCompleted(of: app.library, sourceID: app.library.sources.first?.id)
        let sourceID = try #require(app.library.sources.first?.id)
        let track = try #require(app.library.sourceTracks(for: sourceID).first)
        _ = app.collections.addToMyMusic([track])
        let playlistID = try #require(app.playlists.createPlaylist(named: "Session Mix").playlistID)
        _ = app.playlists.addTracks([track], to: playlistID)
        try #require(app.collections.myMusicCount == 1)

        // The AppModel wiring applies the session cascade on removal.
        await app.library.removeSource(id: sourceID)

        #expect(app.library.sources.isEmpty)
        #expect(app.collections.myMusicRefs.isEmpty,
                "session membership removed in memory")
        #expect(app.playlists.trackRefs(of: playlistID).isEmpty,
                "session playlist entries removed in memory")
        #expect(app.playlists.playlistCount == 1,
                "the session playlist record survives (empty)")
        #expect(app.navigation.selection == .myMusic,
                "zero sources fall back to All My Music")
    }

    // MARK: - Zero-source state

    @Test("After removing the only source, navigation, All My Music and playlist records stay accessible")
    func zeroSourceStateKeepsCollectionsAccessible() async throws {
        let s1 = source(named: "removal-zero", tracks: ["A Song.wav"])
        let storeDir = TestLibraryFactory.makeRoot("removal-zero-store")
        defer {
            s1.clean()
            try? FileManager.default.removeItem(at: storeDir)
        }

        let store = try BentoLibraryStore(directory: storeDir)
        let app = AppModel(store: store)
        await app.library.addSource(at: s1.root)
        try await waitScanCompleted(of: app.library, sourceID: app.library.sources.first?.id)
        let sourceID = try #require(app.library.sources.first?.id)
        let playlistID = try #require(app.playlists.createPlaylist(named: "People").playlistID)
        _ = app.playlists.addTracks(app.library.sourceTracks(for: sourceID), to: playlistID)

        await app.library.removeSource(id: sourceID)

        #expect(app.library.sources.isEmpty)
        #expect(app.navigation.selection == .myMusic,
                "zero sources: All My Music remains the navigable destination")
        #expect(app.collections.myMusicCount == 0)
        #expect(app.playlists.playlistCount == 1,
                "playlists stay visible and selectable records")
        #expect(app.playlists.playlist(withID: playlistID)?.name == "People")
        #expect(store.document.sources.isEmpty)
    }

    // MARK: - File safety

    @Test("The confirmed removal never modifies, moves or deletes source audio files")
    func removalNeverTouchesAudioFiles() async throws {
        let s1 = source(named: "removal-files", tracks: ["A Song.wav", "B Song.wav"])
        let storeDir = TestLibraryFactory.makeRoot("removal-files-store")
        defer {
            s1.clean()
            try? FileManager.default.removeItem(at: storeDir)
        }

        let store = try BentoLibraryStore(directory: storeDir)
        let app = AppModel(store: store)
        await app.library.addSource(at: s1.root)
        try await waitScanCompleted(of: app.library, sourceID: app.library.sources.first?.id)
        let sourceID = try #require(app.library.sources.first?.id)

        let before = try IntegritySnapshot.capture(s1.root)
        await app.library.removeSource(id: sourceID)

        let after = try IntegritySnapshot.capture(s1.root)
        #expect(after.firstDifference(against: before) == nil,
                "removal and cascade never modify, move, rename or delete audio files")
    }

    // MARK: - Plumbing

    private func fixtureRef(_ sourceID: UUID, _ path: String) throws -> TrackRef {
        try #require(TrackRef(sourceID: sourceID, relativePath: path))
    }
}
