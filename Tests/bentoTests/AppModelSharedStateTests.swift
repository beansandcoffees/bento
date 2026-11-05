import Foundation
import Testing
@testable import BentoCore
@testable import bento

/// M5 Phase 6 regression tests for the app-scoped shared state container
/// (`AppModel`). The real crash/loss scenario of Phase 6 was per-window model
/// forking, so these tests pin down the container's OWNERSHIP and WIRING
/// behavior: one store, one membership document, one playback session, and
/// the removal/deletion routes working through the container.
@Suite("AppModelSharedState")
@MainActor
struct AppModelSharedStateTests {

    // MARK: - Single-store ownership

    @Test("All container layers write to ONE persistence document")
    func singleStoreSingleDocument() throws {
        let storeDir = TestLibraryFactory.makeRoot("appmodel-single-store")
        defer { try? FileManager.default.removeItem(at: storeDir) }
        let store = try BentoLibraryStore(directory: storeDir)
        _ = store.load()

        let app = AppModel(store: store)
        #expect(app.library.store === store,
                "the library layer must consume the shared store instance")

        // The two membership owners must both redirect into the SAME document
        // (no second writer, no second JSON file): a My Music change and a
        // playlist creation both land in the one store document.
        let ref = try #require(TrackRef(sourceID: UUID(), relativePath: "Album/01.mp3"))
        #expect(app.collections.addToMyMusic(refs: [ref]) == .persisted)
        #expect(app.playlists.createPlaylist(named: "Shared Doc").outcome == .persisted)

        #expect(store.document.myMusic == [ref])
        #expect(store.document.playlists.count == 1)
        #expect(store.document.retiredSources.isEmpty)
    }

    // MARK: - Boot status surfacing

    @Test("Failed store initialization yields the session-only boot status")
    func sessionOnlyBootsWithoutPersistence() {
        let app = AppModel(store: nil)
        #expect(app.library.store == nil)
        #expect(app.library.startupPersistenceStatus == .sessionOnly)
        #expect(app.library.sources.isEmpty, "session-only must not pretend sources exist")
        #expect(app.playlists.playlistCount == 0)
    }

    @Test("Unreadable library + backup surface the rejected read-only status")
    func rejectedLoadSurfacesReadOnlyStatus() throws {
        let storeDir = TestLibraryFactory.makeRoot("appmodel-rejected")
        defer { try? FileManager.default.removeItem(at: storeDir) }
        try Data("<library/>".utf8).write(to: storeDir.appendingPathComponent("library.json"))
        try Data("also garbage".utf8).write(to: storeDir.appendingPathComponent("library.json.bak"))

        let store = try BentoLibraryStore(directory: storeDir)
        let app = AppModel(store: store)

        #expect(app.library.startupPersistenceStatus == .rejectedUnreadable)
        #expect(store.canPersist == false, "read-only safe mode must stay enabled")
        #expect(store.document == .empty, "sample data must NOT be silently replaced with the empty document")

        // The damaged bytes are untouched after the boot (store contract).
        #expect(try Data(contentsOf: store.primaryFileURL) == Data("<library/>".utf8))
    }

    @Test("A valid backup with a missing primary reports recoveredFromBackup")
    func recoveredBackupSurfacesRecoveryStatus() throws {
        let storeDir = TestLibraryFactory.makeRoot("appmodel-recovered")
        defer { try? FileManager.default.removeItem(at: storeDir) }
        let document = LibraryDocument(playlists: [PlaylistRecord(name: "Recovered")])
        try JSONEncoder().encode(document)
            .write(to: storeDir.appendingPathComponent("library.json.bak"))

        let store = try BentoLibraryStore(directory: storeDir)
        let app = AppModel(store: store)

        #expect(app.library.startupPersistenceStatus == .recoveredFromBackup)
        #expect(store.canPersist, "recovery must allow the next change to resave")

        // The recovered content stays in the document even after a NEW write,
        // and the store accepts writes again (both claims of the advisory copy).
        let created = app.playlists.createPlaylist(named: "Next")
        #expect(created.outcome == .persisted, "recovered store must be writable again")
        #expect(created.playlistID != nil)
        #expect(store.document.playlists.contains { $0.name == "Recovered" },
                "recovered membership content must survive the new save")
    }

    @Test("A M5/v1 library migrates at boot and surfaces NO error status")
    func migratedV1LibraryBootsSilently() throws {
        let storeDir = TestLibraryFactory.makeRoot("appmodel-migrated")
        defer { try? FileManager.default.removeItem(at: storeDir) }

        // PlaylistRecord needs its dateCreated for decodability; time 0 is
        // the default DateDecodingStrategy (.deferredToDate) epoch value.
        let v1: [UInt8] = Array(#"{"schemaVersion":1,"sources":[],"myMusic":[],"playlists":[{"dateCreated":0,"id":"11111111-1111-1111-1111-111111111111","name":"Imported","trackRefs":[{"sourceID":"22222222-2222-2222-2222-222222222222","relativePath":"Album/Track.mp3"}]}],"retiredSources":[]}"#.utf8)
        try Data(v1).write(to: storeDir.appendingPathComponent("library.json"))

        let store = try BentoLibraryStore(directory: storeDir)
        let app = AppModel(store: store)

        // A successful migration is a healthy boot — no startup advisory.
        #expect(app.library.startupPersistenceStatus == nil)
        #expect(store.canPersist)
        #expect(store.document.schemaVersion == LibraryDocument.currentSchemaVersion)
        #expect(store.document.myMusic.count == 1,
                "the playlist-only M5 reference now belongs to My Music")
        #expect(app.collections.myMusicRefs.count == 1)
        #expect(store.document.playlists[0].name == "Imported",
                "playlist identity survives the migration through the app model")
    }

    // MARK: - Removal routing through the container

    @Test("Removing a shared source stops playback and reroutes navigation")
    func sourceRemovalRouting() async throws {
        let sourceRoot = TestLibraryFactory.makeRoot("appmodel-routing-source")
        let storeDir = TestLibraryFactory.makeRoot("appmodel-routing-store")
        defer {
            try? FileManager.default.removeItem(at: sourceRoot)
            try? FileManager.default.removeItem(at: storeDir)
        }
        try TestLibraryFactory.writeRawFile(sourceRoot.appendingPathComponent("Wire.mp3"))

        let store = try BentoLibraryStore(directory: storeDir)
        _ = store.load()
        let engine = MockPlaybackEngine()
        let app = AppModel(store: store, engine: engine)

        await app.library.addSource(at: sourceRoot)
        try await waitForScanCompletion(app.library)
        let sourceID = try #require(app.library.sources.first?.id)
        let tracks = app.library.sourceTracks(for: sourceID)
        #expect(!tracks.isEmpty, "scan must produce the fixture track")

        // One shared playback session over the container's engine.
        app.playback.startPlayback(tracks: tracks, startIndex: 0)
        #expect(try await PlaybackTestAwait.until({ app.playback.state == .playing }),
                "playback must actually start over the shared engine")

        // D1 hook wired INSIDE the container: removal stops everything because
        // the playing track belonged to the removed source.
        app.navigation.select(.myMusic)   // pretend the user is browsing elsewhere
        await app.library.removeSource(id: sourceID)

        #expect(engine.stopCount >= 1)
        #expect(app.playback.state == .stopped)
        #expect(app.playback.currentTrack == nil)
        #expect(app.navigation.selection == .myMusic,
                "navigation must route away, not onto the removed source")

        // The membership document retires the source (unchanged contract).
        #expect(store.document.sources.isEmpty)
        #expect(store.document.retiredSources.count == 1)
    }

    // MARK: - Membership visibility across the shared models

    @Test("Membership added via collections resolves through the SAME library state")
    func membershipVisibleAcrossModels() async throws {
        let sourceRoot = TestLibraryFactory.makeRoot("appmodel-membership-source")
        let storeDir = TestLibraryFactory.makeRoot("appmodel-membership-store")
        defer {
            try? FileManager.default.removeItem(at: sourceRoot)
            try? FileManager.default.removeItem(at: storeDir)
        }
        try TestLibraryFactory.writeRawFile(sourceRoot.appendingPathComponent("Visible.mp3"))

        let store = try BentoLibraryStore(directory: storeDir)
        _ = store.load()
        let app = AppModel(store: store)

        await app.library.addSource(at: sourceRoot)
        try await waitForScanCompletion(app.library)
        let sourceID = try #require(app.library.sources.first?.id)
        let track = try #require(app.library.sourceTracks(for: sourceID).first,
                                 "scan must produce the fixture track")
        #expect(track.stableRef != nil)

        // Added through the collections layer…
        #expect(app.collections.addToMyMusic([track]) == .persisted)

        // …must resolve as available through the SAME library state, with the
        // runtime identity kept in sync for playing-indicator/queue matching.
        let rows = app.collections.myMusicRows(using: app.library)
        #expect(rows.count == 1)
        #expect(rows.first?.resolution == .available)
        #expect(rows.first?.id == track.id)

        // Playlists resolve through the same shared state identically.
        let created = app.playlists.createPlaylist(named: "Visibility")
        #expect(created.playlistID != nil)
        _ = app.playlists.addTracks([track], to: try #require(created.playlistID))
        let playlistRows = app.playlists.rows(for: try #require(created.playlistID),
                                              using: app.library)
        #expect(playlistRows.count == 1)
        #expect(playlistRows.first?.track == track)
    }

    // MARK: - Helpers

    /// Bounded wait until every registered source's scan reached .completed.
    private func waitForScanCompletion(_ viewModel: MusicLibraryViewModel) async throws {
        let sourceCount = viewModel.sources.count
        for _ in 0 ..< 200 {
            if sourceCount > 0,
               viewModel.scanStates.values.filter({ state in
                   if case .completed = state { return true }
                   return false
               }).count == sourceCount {
                return
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        Issue.record("scans did not complete within the bounded wait")
    }
}
