import Foundation
import Testing
import AVFoundation
@testable import BentoCore

/// M5 Phase 4 tests: playlist lifecycle (create/rename/delete), playlist
/// membership (add/remove, ordering, duplicates), persistence (round trip,
/// read-only safety, backup recovery), resolution/availability of playlist
/// references, playback queue snapshots built from playlists, navigation
/// fallback after deletion, and the file-safety contract (playlist
/// operations never touch source files).
@Suite("PlaylistManagement")
@MainActor
struct PlaylistManagementTests {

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

    /// Bounded wait for a source to reach the unavailable scan state.
    private func waitScanUnavailable(
        of viewModel: MusicLibraryViewModel, sourceID: UUID
    ) async throws {
        for _ in 0 ..< 200 {
            if case .unavailable = viewModel.scanStates[sourceID] {
                return
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        Issue.record("scan of source \(sourceID) never reported unavailable")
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
    }

    /// Real scanned fixture source with a persistence-backed store; scans
    /// complete before the fixture is handed out.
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

        return Fixture(
            root: root,
            storeDirectory: storeDirectory,
            store: store,
            viewModel: viewModel,
            playlists: PlaylistsViewModel(store: store),
            collections: CollectionsViewModel(store: store),
            sourceID: try #require(viewModel.sources.first?.id)
        )
    }

    private func cleanup(_ fixture: Fixture) {
        try? FileManager.default.removeItem(at: fixture.root)
        try? FileManager.default.removeItem(at: fixture.storeDirectory)
    }

    // MARK: - A. Lifecycle

    @Test("Create a playlist: trimmed name, persisted, stable UUID")
    func createPlaylist() async throws {
        let fixture = try await makeLibrary(["A Song.wav"], label: "pl-create")
        defer { cleanup(fixture) }

        let result = fixture.playlists.createPlaylist(named: "  Road Trip  \n")

        #expect(result.outcome == .persisted)
        let record = try #require(result.playlistID.flatMap { fixture.playlists.playlist(withID: $0) })
        #expect(record.name == "Road Trip")       // whitespace trimmed
        let persisted = try #require(fixture.store.document.playlists.first)
        #expect(persisted.id == record.id)        // same UUID in the document
        #expect(persisted.trackRefs.isEmpty)      // starts empty
    }

    @Test("Reject empty and whitespace-only names (create and rename)")
    func rejectEmptyNames() async throws {
        let fixture = try await makeLibrary(["A Song.wav"], label: "pl-empty")
        defer { cleanup(fixture) }

        let empty = fixture.playlists.createPlaylist(named: "   ")
        #expect(empty.outcome == .invalidName)
        #expect(empty.playlistID == nil)
        #expect(fixture.store.document.playlists.isEmpty)

        // Tool-level validation (unit-testable purity).
        #expect(PlaylistsViewModel.normalizedName(for: "") == nil)
        #expect(PlaylistsViewModel.normalizedName(for: " \t\n ") == nil)
        #expect(PlaylistsViewModel.normalizedName(for: " X ") == "X")

        // Renaming with an empty name is rejected and changes nothing.
        let created = fixture.playlists.createPlaylist(named: "Valid")
        let id = try #require(created.playlistID)
        let outcome = fixture.playlists.renamePlaylist(id: id, to: "  ")
        #expect(outcome == .invalidName)
        #expect(fixture.playlists.playlist(withID: id)?.name == "Valid")
    }

    @Test("Rename preserves UUID, membership and order; name updates")
    func renamePreservesIdentityAndContents() async throws {
        let fixture = try await makeLibrary(["A Song.wav", "B Song.wav"], label: "pl-rename")
        defer { cleanup(fixture) }

        let created = fixture.playlists.createPlaylist(named: "Original Name")
        let id = try #require(created.playlistID)
        _ = fixture.playlists.addRefs(
            [try fixture.track(named: "B Song.wav").stableRef!,
             try fixture.track(named: "A Song.wav").stableRef!],
            to: id
        )

        let outcome = fixture.playlists.renamePlaylist(id: id, to: "New Name")
        #expect(outcome == .persisted)

        let record = try #require(fixture.playlists.playlist(withID: id))
        #expect(record.id == id)                  // UUID preserved — not rebuilt
        #expect(record.name == "New Name")
        #expect(record.trackRefs.count == 2)      // all references preserved
        let expected: [TrackRef] = [
            try fixture.track(named: "B Song.wav").stableRef!,
            try fixture.track(named: "A Song.wav").stableRef!
        ]
        #expect(record.trackRefs == expected)     // order preserved
    }

    @Test("Duplicate playlist names are safe: separate records, separate identities")
    func duplicateNamesAllowed() async throws {
        let fixture = try await makeLibrary(["A Song.wav"], label: "pl-dupnames")
        defer { cleanup(fixture) }

        let first = fixture.playlists.createPlaylist(named: "Mixtape")
        let second = fixture.playlists.createPlaylist(named: " Mixtape ")
        #expect(first.outcome == .persisted)
        #expect(second.outcome == .persisted)
        let idA = try #require(first.playlistID)
        let idB = try #require(second.playlistID)
        #expect(idA != idB)                            // UUID identity differs
        #expect(fixture.playlists.playlistCount == 2)  // both remain listed
        #expect(
            fixture.store.document.playlists.map(\.name) == ["Mixtape", "Mixtape"]
        )

        // Membership stays independent even under identical display names.
        _ = fixture.playlists.addTracks([try fixture.track(named: "A Song.wav")], to: idA)
        #expect(fixture.playlists.trackRefs(of: idA).count == 1)
        #expect(fixture.playlists.trackRefs(of: idB).isEmpty)
    }

    @Test("Delete removes only that playlist; files, My Music and other playlists untouched")
    func deletePlaylist() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav"], label: "pl-delete"
        )
        defer { cleanup(fixture) }

        let keepID = try #require(fixture.playlists.createPlaylist(named: "Keep").playlistID)
        let goneID = try #require(fixture.playlists.createPlaylist(named: "Gone").playlistID)

        // My Music membership exists and must never be affected.
        _ = fixture.collections.addToMyMusic([try fixture.track(named: "A Song.wav")])
        _ = fixture.playlists.addTracks([try fixture.track(named: "A Song.wav")], to: goneID)

        let outcome = fixture.playlists.deletePlaylist(id: goneID)
        #expect(outcome == .persisted)
        #expect(fixture.playlists.playlist(withID: goneID) == nil)
        #expect(fixture.playlists.playlists.map(\.id) == [keepID])

        // Membership untouched anywhere else.
        #expect(fixture.playlists.trackRefs(of: keepID).isEmpty)
        #expect(fixture.collections.myMusicRefs ==
                [try fixture.track(named: "A Song.wav").stableRef!])
        #expect(fixture.store.document.myMusic.count == 1)
    }

    @Test("Deleting an unknown playlist id reports .unchanged (no save, no crash)")
    func deleteUnknownPlaylist() async throws {
        let fixture = try await makeLibrary(["A Song.wav"], label: "pl-delunknown")
        defer { cleanup(fixture) }

        #expect(fixture.playlists.deletePlaylist(id: UUID()) == .unchanged)
        #expect(fixture.store.document.playlists.isEmpty)
    }

    // MARK: - B. Membership

    @Test("Add tracks in displayed-table order; batch order is saved, not alphabetical")
    func addPreservesTableOrder() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav", "C Song.wav"], label: "pl-addorder"
        )
        defer { cleanup(fixture) }

        let id = try #require(fixture.playlists.createPlaylist(named: "Mix").playlistID)

        // Deliberately non-alphabetical batch: C, A, B (as selected in a table).
        _ = fixture.playlists.addTracks(
            [try fixture.track(named: "C Song.wav"),
             try fixture.track(named: "A Song.wav"),
             try fixture.track(named: "B Song.wav")],
            to: id
        )
        let stored = try #require(fixture.store.document.playlists.first { $0.id == id })
        let storedPaths = stored.trackRefs.map { $0.relativePath }
        #expect(storedPaths == ["C Song.wav", "A Song.wav", "B Song.wav"])

        // Resolution keeps the playlist's stored order in the display rows.
        let rows = fixture.playlists.rows(for: id, using: fixture.viewModel)
        #expect(rows.count == 3)
        #expect(rows.allSatisfy { $0.isAvailableForDisplay })
        #expect(rows.map(\.displayTitle) == ["C Song", "A Song", "B Song"])
    }

    @Test("Duplicate protection: re-adding changes nothing (appends only new refs)")
    func duplicateRefsPrevented() async throws {
        let fixture = try await makeLibrary(["A Song.wav", "B Song.wav"], label: "pl-duprefs")
        defer { cleanup(fixture) }

        let id = try #require(fixture.playlists.createPlaylist(named: "Mix").playlistID)
        _ = fixture.playlists.addTracks([try fixture.track(named: "B Song.wav")], to: id)

        let before = fixture.playlists.trackRefs(of: id)

        // Same ref again in an otherwise new batch — exact duplicate.
        let exactOutcome = fixture.playlists.addTracks(
            [try fixture.track(named: "B Song.wav")], to: id
        )
        #expect(exactOutcome == .unchanged)

        // Mixed batch: only the NEW ref is appended behind existing entries.
        _ = fixture.playlists.addTracks(
            [try fixture.track(named: "B Song.wav"),
             try fixture.track(named: "A Song.wav")],
            to: id
        )
        let after = fixture.playlists.trackRefs(of: id)
        #expect(after == before + [try fixture.track(named: "A Song.wav").stableRef!])
        #expect(after.count == 2)  // no duplicate was created
    }

    @Test("Remove refs from one playlist keeps remaining order and ONLY affects that playlist")
    func removePreservesOrderAndIsolation() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav", "C Song.wav"], label: "pl-remove"
        )
        defer { cleanup(fixture) }

        let idA = try #require(fixture.playlists.createPlaylist(named: "Alpha").playlistID)
        let idB = try #require(fixture.playlists.createPlaylist(named: "Beta").playlistID)

        let refs: [TrackRef] = [
            try fixture.track(named: "A Song.wav").stableRef!,
            try fixture.track(named: "B Song.wav").stableRef!,
            try fixture.track(named: "C Song.wav").stableRef!
        ]
        _ = fixture.playlists.addRefs(refs, to: idA)
        _ = fixture.playlists.addRefs(refs, to: idB)
        _ = fixture.collections.addToMyMusic([try fixture.track(named: "A Song.wav")])
        _ = fixture.collections.addToMyMusic([try fixture.track(named: "B Song.wav")])

        // M6.1: the playlist adds already imported A, B and C into My Music.
        #expect(fixture.collections.myMusicCount == 3)

        // Remove the middle entry from ONLY playlist Alpha.
        let outcome = fixture.playlists.removeRefs(
            [try fixture.track(named: "B Song.wav").stableRef!], from: idA
        )
        #expect(outcome == .persisted)

        let alpha = try #require(fixture.store.document.playlists.first { $0.id == idA })
        #expect(alpha.trackRefs == [refs[0], refs[2]])   // order of the rest kept

        // Beta and My Music are completely untouched — and no file was removed.
        #expect(fixture.playlists.trackRefs(of: idB) == refs)
        #expect(fixture.collections.myMusicCount == 3,
                "removing a playlist entry never cascades into My Music (M6.1)")
        #expect(fixture.store.document.myMusic == refs)
        #expect(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("B Song.wav").path))

        // Removing a ref that is not a member changes nothing.
        #expect(
            fixture.playlists.removeRefs(
                [TrackRef(sourceID: fixture.sourceID, relativePath: "Ghost/Unknown.wav")!],
                from: idA
            ) == .unchanged
        )
    }

    @Test("M6.1 subset rule: playlist add makes the track a My Music member atomically")
    func playlistAddImportsIntoMyMusic() async throws {
        let fixture = try await makeLibrary(["A Song.wav", "B Song.wav"], label: "pl-subset")
        defer { cleanup(fixture) }

        let id = try #require(fixture.playlists.createPlaylist(named: "Solo").playlistID)

        // Adding a SOURCE track to a playlist imports it into My Music
        // atomically (the playlist organizes tracks belonging to My Music).
        let outcome = fixture.playlists.addTracks(
            [try fixture.track(named: "A Song.wav")], to: id
        )
        #expect(outcome == .persisted)
        let refA = try fixture.track(named: "A Song.wav").stableRef!
        #expect(fixture.playlists.trackRefs(of: id) == [refA])
        #expect(fixture.collections.myMusicRefs == [refA])
        #expect(fixture.store.document.myMusic == [refA])

        // Reverse direction (unchanged rule): adding to My Music never adds
        // the track to playlists.
        _ = fixture.collections.addToMyMusic([try fixture.track(named: "B Song.wav")])
        #expect(fixture.playlists.trackRefs(of: id) == [refA])
        #expect(fixture.store.document.myMusic ==
                [refA, try fixture.track(named: "B Song.wav").stableRef!])
    }

    @Test("A track already in My Music only changes the playlist membership")
    func playlistAddIsNoOpForExistingMembers() async throws {
        let fixture = try await makeLibrary(["A Song.wav"], label: "pl-subset-member")
        defer { cleanup(fixture) }

        let id = try #require(fixture.playlists.createPlaylist(named: "Member").playlistID)
        _ = fixture.collections.addToMyMusic([try fixture.track(named: "A Song.wav")])
        let myMusicBefore = fixture.store.document.myMusic

        #expect(fixture.playlists.addTracks(
            [try fixture.track(named: "A Song.wav")], to: id) == .persisted)
        #expect(fixture.playlists.trackRefs(of: id).count == 1)
        #expect(fixture.store.document.myMusic == myMusicBefore,
                "already-imported membership: no duplicate, no My Music rewrite")
    }

    @Test("Re-adding an already-contained ref is a no-op: no duplicate, no write")
    func duplicatePlaylistAddAvoidsWrites() async throws {
        let fixture = try await makeLibrary(["A Song.wav"], label: "pl-subset-dup")
        defer { cleanup(fixture) }

        let id = try #require(fixture.playlists.createPlaylist(named: "Dup").playlistID)
        _ = fixture.playlists.addTracks([try fixture.track(named: "A Song.wav")], to: id)
        let documentBefore = fixture.store.document

        let outcome = fixture.playlists.addTracks(
            [try fixture.track(named: "A Song.wav")], to: id
        )
        #expect(outcome == .unchanged)
        #expect(fixture.store.document == documentBefore)
    }

    @Test("Batch add: playlist and My Music import both follow the REQUESTED order")
    func batchImportOrderMatchesPlaylistOrder() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav", "C Song.wav"], label: "pl-subset-batch"
        )
        defer { cleanup(fixture) }

        let id = try #require(fixture.playlists.createPlaylist(named: "Batch").playlistID)
        _ = fixture.playlists.addTracks(
            [try fixture.track(named: "C Song.wav"),
             try fixture.track(named: "A Song.wav"),
             try fixture.track(named: "B Song.wav")],
            to: id
        )
        let expected: [TrackRef] = [
            try fixture.track(named: "C Song.wav").stableRef!,
            try fixture.track(named: "A Song.wav").stableRef!,
            try fixture.track(named: "B Song.wav").stableRef!
        ]
        #expect(fixture.playlists.trackRefs(of: id) == expected)
        #expect(fixture.store.document.myMusic == expected,
                "the import keeps the same order as the playlist additions")

        // A mixed batch only imports the genuinely NEW refs (after existing
        // members), in requested order.
        _ = fixture.playlists.addTracks(
            [try fixture.track(named: "A Song.wav"),
             try fixture.track(named: "B Song.wav")],
            to: id
        )
        #expect(fixture.store.document.myMusic == expected, "nothing new")
    }

    @Test("The same TrackRef can live in MULTIPLE playlists; My Music holds it once")
    func sameTrackInMultiplePlaylists() async throws {
        let fixture = try await makeLibrary(["A Song.wav", "B Song.wav"], label: "pl-multi")
        defer { cleanup(fixture) }

        let idA = try #require(fixture.playlists.createPlaylist(named: "Alpha").playlistID)
        let idB = try #require(fixture.playlists.createPlaylist(named: "Beta").playlistID)
        let refA = try fixture.track(named: "A Song.wav").stableRef!

        _ = fixture.playlists.addTracks([try fixture.track(named: "A Song.wav")], to: idA)
        _ = fixture.playlists.addTracks([try fixture.track(named: "A Song.wav")], to: idB)
        _ = fixture.playlists.addTracks([try fixture.track(named: "B Song.wav")], to: idB)

        #expect(fixture.playlists.trackRefs(of: idA) == [refA])
        #expect(fixture.playlists.trackRefs(of: idB) ==
                [refA, try fixture.track(named: "B Song.wav").stableRef!])
        #expect(fixture.store.document.myMusic.count == 2,
                "one stable TrackRef, one My Music membership, two playlists")
    }

    @Test("M6.2 confirmed cascade: removing from My Music removes the playlist entries")
    func removeFromMyMusicCascadesIntoPlaylists() async throws {
        let fixture = try await makeLibrary(["A Song.wav"], label: "pl-cascade")
        defer { cleanup(fixture) }

        let id = try #require(fixture.playlists.createPlaylist(named: "Cascade").playlistID)
        _ = fixture.playlists.addTracks([try fixture.track(named: "A Song.wav")], to: id)

        // The CONFIRMED removal removes the membership AND every containing
        // playlist's entry in one step (M6.2 cascade).
        #expect(fixture.collections.removeFromMyMusicEverywhere(
            refs: [try fixture.track(named: "A Song.wav").stableRef!]
        ) == .persisted)
        let refA = try fixture.track(named: "A Song.wav").stableRef!
        #expect(fixture.collections.myMusicRefs.isEmpty)
        #expect(fixture.playlists.trackRefs(of: id).isEmpty,
                "M6.2: confirmed removal cascades into the containing playlist")
        #expect(FileManager.default.fileExists(
            atPath: fixture.root.appendingPathComponent("A Song.wav").path))

        // And the removed membership is never re-imported at a later launch:
        let reloaded = try BentoLibraryStore(directory: fixture.storeDirectory)
        #expect(reloaded.load() == .loaded)
        #expect(reloaded.document.myMusic.isEmpty,
                "a removed track must not reimport removed membership")
        #expect(reloaded.document.playlists.first?.trackRefs.isEmpty == true)
    }

    @Test("Read-only store: playlist auto-import is refused and on-disk data stays untouched")
    func readOnlyStorePreventsPlaylistAutoImport() async throws {
        let storeDirectory = TestLibraryFactory.makeRoot("pl-subset-readonly")
        defer { try? FileManager.default.removeItem(at: storeDirectory) }

        // A future schema version puts the store into read-only safe mode.
        var future = LibraryDocument(playlists: [PlaylistRecord(name: "Existing")])
        future.schemaVersion = 99
        let payload = try JSONEncoder().encode(future)
        let url = storeDirectory.appendingPathComponent("library.json")
        try payload.write(to: url)
        let bytesBefore = try Data(contentsOf: url)

        let store = try BentoLibraryStore(directory: storeDirectory)
        _ = store.load()
        #expect(!store.canPersist)

        let playlists = PlaylistsViewModel(store: store)
        let ref = TrackRef(sourceID: UUID(), relativePath: "x.wav")!
        let outcome = playlists.addRefs([ref], to: try #require(future.playlists.first?.id))
        #expect(outcome == .unchanged,
                "read-only mode shows the EMPTY working document (store contract)")
        #expect(store.document.myMusic.isEmpty)
        #expect(try Data(contentsOf: url) == bytesBefore,
                "the future-schema document stays byte-identical")
    }

    @Test("Session-only mode: the atomic import feeds the in-memory My Music membership")
    func sessionOnlyImportFeedsCollectionMembership() async throws {
        let collections = CollectionsViewModel(store: nil)
        let playlists = PlaylistsViewModel(store: nil, collections: collections)

        let created = playlists.createPlaylist(named: "Session Mix")
        #expect(created.outcome == .appliedSessionOnly)
        let id = try #require(created.playlistID)
        let ref = TrackRef(sourceID: UUID(), relativePath: "Album/01.mp3")!

        #expect(playlists.addRefs([ref], to: id) == .appliedSessionOnly)
        #expect(playlists.trackRefs(of: id) == [ref])
        #expect(collections.myMusicRefs == [ref],
                "session playlists import into the session collection")

        // Duplicates stay impossible without persistence, too.
        #expect(playlists.addRefs([ref], to: id) == .unchanged)
        #expect(collections.myMusicRefs == [ref])
    }

    @Test("file-safety contract: playlist operations never touch source files (integrity snapshot)")
    func playlistOpsNeverTouchFiles() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav"], label: "pl-integrity"
        )
        defer { cleanup(fixture) }

        let before = try IntegritySnapshot.capture(fixture.root)
        let id = try #require(
            fixture.playlists.createPlaylist(named: "Safety Check").playlistID
        )
        _ = fixture.playlists.addTracks(
            [try fixture.track(named: "A Song.wav"), try fixture.track(named: "B Song.wav")],
            to: id
        )
        _ = fixture.playlists.renamePlaylist(id: id, to: "Renamed")
        _ = fixture.playlists.removeTracks([try fixture.track(named: "A Song.wav")], from: id)
        _ = fixture.playlists.deletePlaylist(id: id)

        let after = try IntegritySnapshot.capture(fixture.root)
        #expect(after.firstDifference(against: before) == nil)
    }

    // MARK: - C. Persistence

    @Test("Save and reload: IDs, names, membership and order survive a store restart")
    func persistenceRoundTrip() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav"], label: "pl-roundtrip"
        )
        defer { cleanup(fixture) }

        let idA = try #require(fixture.playlists.createPlaylist(named: "First").playlistID)
        let idB = try #require(fixture.playlists.createPlaylist(named: "Second").playlistID)
        _ = fixture.playlists.addTracks(
            [try fixture.track(named: "B Song.wav"), try fixture.track(named: "A Song.wav")],
            to: idA
        )
        _ = fixture.playlists.removeTracks([try fixture.track(named: "B Song.wav")], from: idA)
        _ = fixture.playlists.renamePlaylist(id: idB, to: "Second – renamed")

        let documentBefore = fixture.store.document

        // Fresh store over the SAME directory — the restart scenario.
        let reloaded = try BentoLibraryStore(directory: fixture.storeDirectory)
        #expect(reloaded.load() == .loaded)
        let playlists = PlaylistsViewModel(store: reloaded)

        #expect(playlists.playlistCount == 2)
        let first = try #require(playlists.playlist(withID: idA))
        #expect(first.name == "First")
        #expect(first.trackRefs == [try fixture.track(named: "A Song.wav").stableRef!])
        let second = try #require(playlists.playlist(withID: idB))
        #expect(second.name == "Second – renamed")
        #expect(second.trackRefs.isEmpty)
        #expect(reloaded.document == documentBefore)

        // Membership removal keeps everything else resolvable after restart.
        let rows = playlists.rows(for: idA, using: fixture.viewModel)
        #expect(rows.map(\.displayTitle) == ["A Song"])
    }

    @Test("Read-only store: playlist creation is refused, on-disk document stays untouched")
    func readOnlyModeNeverApplies() async throws {
        let storeDirectory = TestLibraryFactory.makeRoot("pl-readonly-store")
        defer { try? FileManager.default.removeItem(at: storeDirectory) }

        // A future schema version puts the store into read-only safe mode.
        let futureJSON = #"{"schemaVersion":99,"sources":[],"myMusic":[],"playlists":[],"retiredSources":[]}"#
        let url = storeDirectory.appendingPathComponent("library.json")
        try futureJSON.data(using: .utf8)!.write(to: url)
        let bytesBefore = try Data(contentsOf: url)

        let store = try BentoLibraryStore(directory: storeDirectory)
        _ = store.load()
        #expect(!store.canPersist)

        let playlists = PlaylistsViewModel(store: store)
        let outcome = playlists.createPlaylist(named: "Should Not Create")
        #expect(outcome.outcome == .notPersisted(reason: "persistence is in read-only safe mode"))
        #expect(outcome.playlistID == nil)
        #expect(playlists.playlists.isEmpty)
        #expect(playlists.persistenceFailureMessage ==
                PlaylistsViewModel.readOnlyFailureMessage)

        // Disk bytes identical — never silently overwritten.
        #expect(try Data(contentsOf: url) == bytesBefore)

        // Membership mutations fail equally in read-only mode... but an
        // unknown playlist id never even reaches the store (.unchanged).
        let ref = TrackRef(sourceID: UUID(), relativePath: "x.wav")!
        #expect(playlists.addRefs([ref], to: UUID()) == .unchanged)
        #expect(store.document.playlists.isEmpty)
    }

    @Test("Backup recovery: playlists survive a corrupted primary file")
    func backupRecoveryKeepsPlaylists() async throws {
        let fixture = try await makeLibrary(["A Song.wav"], label: "pl-recovery")
        defer { cleanup(fixture) }

        let id = try #require(fixture.playlists.createPlaylist(named: "Survivor").playlistID)
        _ = fixture.playlists.addTracks([try fixture.track(named: "A Song.wav")], to: id)
        let expected = try #require(fixture.store.document.playlists.first)

        // Corrupt ONLY the primary file (backup stays valid from the save).
        try Data("garbage".utf8).write(to: fixture.store.primaryFileURL)

        let reloaded = try BentoLibraryStore(directory: fixture.storeDirectory)
        #expect(reloaded.load() == .recoveredFromBackup)
        let playlists = PlaylistsViewModel(store: reloaded)
        #expect(playlists.playlist(withID: id) == expected)
    }

    // MARK: - D. Resolution / availability

    @Test("Missing file: entry stays a visible member, resolves as .fileMissing, cannot play")
    func missingFileStaysVisible() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav"], label: "pl-missing"
        )
        defer { cleanup(fixture) }

        let id = try #require(fixture.playlists.createPlaylist(named: "Mix").playlistID)
        _ = fixture.playlists.addTracks(
            [try fixture.track(named: "A Song.wav"), try fixture.track(named: "B Song.wav")],
            to: id
        )

        // The user deletes the file OUTSIDE of bentō; rescan hides it from
        // the source, but the playlist membership must survive.
        try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("B Song.wav"))
        fixture.viewModel.rescan(sourceID: fixture.sourceID)
        try await waitScanCompleted(of: fixture.viewModel, sourceID: fixture.sourceID)

        let rows = fixture.playlists.rows(for: id, using: fixture.viewModel)
        #expect(rows.count == 2)                       // still visible
        let missing = try #require(rows.last)
        #expect(!missing.isAvailableForDisplay)
        #expect(missing.resolution == .fileMissing)
        #expect(missing.track == nil)                  // never auto-removed
        #expect(fixture.playlists.trackRefs(of: id).count == 2)

        // The playable snapshot excludes it (no file access attempted).
        #expect(rows.compactMap(\.track).count == 1)
    }

    @Test("Offline source: playlist membership survives; re-adding the folder restores resolution")
    func offlineSourceKeepsMembership() async throws {
        let fixture = try await makeLibrary(["A Song.wav"], label: "pl-offline")
        defer { cleanup(fixture) }

        let id = try #require(fixture.playlists.createPlaylist(named: "Mix").playlistID)
        let ref = try fixture.track(named: "A Song.wav").stableRef!
        _ = fixture.playlists.addTracks([try fixture.track(named: "A Song.wav")], to: id)

        // Simulate the volume going offline: the whole folder disappears.
        try FileManager.default.removeItem(at: fixture.root)
        fixture.viewModel.rescan(sourceID: fixture.sourceID)
        try await waitScanUnavailable(of: fixture.viewModel, sourceID: fixture.sourceID)

        let unavailableRows = fixture.playlists.rows(for: id, using: fixture.viewModel)
        #expect(unavailableRows.first?.resolution == .sourceOffline)
        #expect(fixture.playlists.trackRefs(of: id) == [ref])   // membership kept

        // Restore the folder (mount equivalent) and rescan.
        try TestLibraryFactory.makeDirectory(fixture.root)
        try TestLibraryFactory.writeSilentAudioFile(
            fixture.root.appendingPathComponent("A Song.wav"), seconds: 0.3
        )
        fixture.viewModel.rescan(sourceID: fixture.sourceID)
        try await waitScanCompleted(of: fixture.viewModel, sourceID: fixture.sourceID)

        let rows = fixture.playlists.rows(for: id, using: fixture.viewModel)
        #expect(rows.count == 1)
        #expect(rows.first?.resolution == .available)
        #expect(rows.first?.isAvailableForDisplay == true)
    }

    @Test("Re-adding a removed source restores identity but NEVER memberships (M6.4 cascade)")
    func removedSourceReaddDoesNotResurrectMemberships() async throws {
        let fixture = try await makeLibrary(["A Song.wav"], label: "pl-removed")
        defer { cleanup(fixture) }

        let id = try #require(fixture.playlists.createPlaylist(named: "Mix").playlistID)
        _ = fixture.playlists.addTracks([try fixture.track(named: "A Song.wav")], to: id)
        let offlineRef = try #require(
            fixture.playlists.rows(for: id, using: fixture.viewModel).first?.ref
        )

        // Confirmed removal (M6.4): ONE atomic mutation unregisters the
        // source (retired record kept) AND removes the playlist entry AND
        // the My Music membership.
        fixture.viewModel.removeSource(id: fixture.sourceID)
        #expect(fixture.playlists.playlistCount == 1,
                "the playlist record itself survives (possibly empty)")
        #expect(fixture.playlists.trackRefs(of: id).isEmpty,
                "the source's playlist entries were removed by the cascade")
        #expect(fixture.collections.myMusicRefs.isEmpty,
                "the source's My Music membership was removed by the cascade")
        #expect(fixture.viewModel.sources.isEmpty)
        #expect(fixture.viewModel.retiredSourceRecords.count == 1)

        // Re-adding the same folder reuses the stable source identity —
        // and must NEVER resurrect the intentionally deleted memberships.
        await fixture.viewModel.addSource(at: fixture.root)
        try await waitScanCompleted(of: fixture.viewModel, sourceID: fixture.sourceID)

        #expect(fixture.viewModel.sources.first?.id == fixture.sourceID,
                "re-add restores the original persistent ID")
        #expect(!fixture.viewModel.sourceTracks(for: fixture.sourceID).isEmpty,
                "the source's files are discoverable and browsable again")
        #expect(fixture.playlists.trackRefs(of: id).isEmpty,
                "no automatic playlist repopulation")
        #expect(fixture.collections.myMusicRefs.isEmpty,
                "no automatic My Music repopulation")
        #expect(fixture.playlists.rows(for: id, using: fixture.viewModel).isEmpty)
    }

    // MARK: - E. Playback

    @Test("Queue snapshot: stored playlist order, correct start index, unavailable excluded")
    func playlistQueueSnapshot() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav", "C Song.wav"], label: "pl-playback"
        )
        defer { cleanup(fixture) }

        let id = try #require(fixture.playlists.createPlaylist(named: "Mix").playlistID)
        _ = fixture.playlists.addTracks(
            [try fixture.track(named: "C Song.wav"),
             try fixture.track(named: "A Song.wav"),
             try fixture.track(named: "B Song.wav")],
            to: id
        )

        // B's file disappears → the queue must skip it, order otherwise kept.
        try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("B Song.wav"))
        fixture.viewModel.rescan(sourceID: fixture.sourceID)
        try await waitScanCompleted(of: fixture.viewModel, sourceID: fixture.sourceID)

        let rows = fixture.playlists.rows(for: id, using: fixture.viewModel)
        let playable = rows.compactMap(\.track)
        #expect(playable.count == 2)
        #expect(playable.map(\.displayTitle) == ["C Song", "A Song"])

        // Double-click on "A Song" (second entry in the PLAYABLE snapshot).
        let clicked = try #require(playable.first { $0.displayTitle == "A Song" })
        let clickedIndex = try #require(playable.firstIndex { $0.id == clicked.id })
        #expect(clickedIndex == 1)

        let playback = PlaybackViewModel(engine: MockPlaybackEngine())
        playback.startPlayback(tracks: playable, startIndex: clickedIndex)

        #expect(playback.queue.tracks.map(\.displayTitle) == ["C Song", "A Song"])
        #expect(playback.queue.currentTrack?.displayTitle == "A Song")
        #expect(playback.queue.currentIndex == clickedIndex)
    }

    @Test("Source playback unchanged: queue snapshot from a source stays single-source")
    func sourceQueueUnchanged() async throws {
        let fixture = try await makeLibrary(
            ["A Song.wav", "B Song.wav"], label: "pl-srcqueue"
        )
        defer { cleanup(fixture) }

        let snapshot = fixture.viewModel.sourceTracks(for: fixture.sourceID)
        #expect(snapshot.map(\.displayTitle) == ["A Song", "B Song"])

        let playback = PlaybackViewModel(engine: MockPlaybackEngine())
        playback.startPlayback(tracks: snapshot, startIndex: 1)
        #expect(playback.queue.tracks.count == 2)
        #expect(playback.queue.currentTrack?.displayTitle == "B Song")

        // Switching destinations must not touch the running queue snapshot
        // (the VM has no API to do so; only explicit startPlayback replaces it).
        let before = playback.queue
        _ = fixture.playlists.createPlaylist(named: "Somewhere Else")
        #expect(playback.queue == before)
    }

    // MARK: - F. Navigation fallback

    @Test("Sidebar navigation: deleting the SELECTED playlist falls back to All My Music")
    func navigationFallbackAfterDeletion() {
        let navigation = LibraryNavigationModel()
        let deletedID = UUID()
        navigation.select(.playlist(deletedID))
        navigation.handlePlaylistDeletion(deletedID)
        #expect(navigation.selection == .myMusic)

        // A selected playlist can also be deleted while something else is
        // selected — that view must stay untouched.
        navigation.select(.myMusic)
        navigation.handlePlaylistDeletion(UUID())
        #expect(navigation.selection == .myMusic)

        let otherPlaylist = UUID()
        navigation.select(.playlist(otherPlaylist))
        navigation.handlePlaylistDeletion(deletedID)
        #expect(navigation.selection == .playlist(otherPlaylist))
    }
}
