import Foundation
import Testing
@testable import BentoCore

/// M6.1 tests: the authoritative-library schema migration (v1 → v2) and its
/// safety guarantees.
///
/// Covered invariants (see `LibraryMigration` + the BentoLibraryStore migration
/// pipeline):
/// - Playlist-only references migrate into My Music in the deterministic
///   playlist-then-track stored order, appended at the end.
/// - Existing My Music ordering, playlist order, playlist UUIDs/names/dates,
///   source identities and TrackRef identities are never rewritten.
/// - Unresolvable references (offline, missing file, retired or unknown
///   source) migrate too — the migration is pure data work.
/// - Already-imported members change nothing; duplicates collapse on the
///   first occurrence (also defensively on every mutation).
/// - A migrated v2 document is never migrated again: intentionally removed
///   tracks must NOT reappear at a later launch, even though their playlist
///   still references them (M6.1 transitional exception).
/// - The one-time pre-migration snapshot is immutable, contains the ORIGINAL
///   v1 bytes (backup bytes on the recovery path) and never silently
///   overwrites an existing invalid or conflicting snapshot.
/// - Every migration failure keeps the on-disk data byte-identical and is
///   reported explicitly; snapshot problems hold the session READ-ONLY while
///   a failed save keeps the migrated state live in memory.
/// - Migration operations never touch any files outside bentō's own store
///   directory (original audio files stay untouched).
@Suite("LibraryMigration")
struct LibraryMigrationTests {

    // MARK: - Fixtures

    private func makeSource(_ path: String) -> SourceRecord {
        SourceRecord(url: URL(fileURLWithPath: path))
    }

    private func ref(_ source: SourceRecord, _ relativePath: String) -> TrackRef {
        TrackRef(sourceID: source.id, relativePath: relativePath)!
    }

    private func makeV1Document(
        sources: [SourceRecord] = [],
        retiredSources: [SourceRecord] = [],
        myMusic: [TrackRef] = [],
        playlists: [PlaylistRecord] = []
    ) -> LibraryDocument {
        LibraryDocument(
            schemaVersion: 1,
            sources: sources,
            myMusic: myMusic,
            playlists: playlists,
            retiredSources: retiredSources
        )
    }

    private func v1JSON(_ document: LibraryDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(document)
    }

    // MARK: - A. Pure migration rules

    @Test("Playlist-only refs append to My Music in playlist-then-track order")
    func playlistOnlyRefsAreAppendedInStoredOrder() {
        let source = makeSource("/Volumes/nas/Music")
        let a = ref(source, "A.wav")
        let b = ref(source, "B.wav")
        let c = ref(source, "C.wav")
        let d = ref(source, "D.wav")
        let p1 = PlaylistRecord(name: "First", trackRefs: [a, b, c])
        let p2 = PlaylistRecord(name: "Second", trackRefs: [d, c])
        let v1 = makeV1Document(sources: [source], myMusic: [a], playlists: [p1, p2])

        let migrated = LibraryMigration.migrate(v1)

        #expect(migrated.schemaVersion == LibraryDocument.currentSchemaVersion)
        #expect(migrated.myMusic.map(\.relativePath) == ["A.wav", "B.wav", "C.wav", "D.wav"],
                "existing member stays first; missing refs appended ONCE in playlist order")
        #expect(migrated.playlists == v1.playlists,
                "playlist records must be equal: UUID, name, date and track order")
        #expect(migrated.sources == v1.sources)
        #expect(migrated.retiredSources == v1.retiredSources)
    }

    @Test("Existing My Music ordering is never reordered or rewritten")
    func existingMyMusicOrderPreserved() {
        let source = makeSource("/Volumes/x")
        let c = ref(source, "C.wav")
        let a = ref(source, "A.wav")
        let b = ref(source, "B.wav")
        let d = ref(source, "D.wav")
        let v1 = makeV1Document(
            myMusic: [c, a, b],
            playlists: [PlaylistRecord(name: "Mix", trackRefs: [d])]
        )

        let migrated = LibraryMigration.migrate(v1)

        #expect(migrated.myMusic.map(\.relativePath) == ["C.wav", "A.wav", "B.wav", "D.wav"])
    }

    @Test("Unresolvable references migrate too (offline, retired, unknown)")
    func unresolvableReferencesAreImported() {
        let registered = makeSource("/Volumes/offline")
        let retired = makeSource("/Volumes/retired")
        let offlineRef = ref(registered, "Offline/01.mp3")
        let retiredRef = ref(retired, "Retired/02.mp3")
        let unknownRef = ref(makeSource("/Volumes/never-a-source"), "Unknown/03.mp3")
        let v1 = makeV1Document(
            sources: [registered],
            retiredSources: [retired],
            playlists: [PlaylistRecord(name: "Everything",
                                       trackRefs: [offlineRef, retiredRef, unknownRef])]
        )

        let migrated = LibraryMigration.migrate(v1)

        #expect(migrated.myMusic == [offlineRef, retiredRef, unknownRef],
                "availability is irrelevant: membership is pure persisted data")
        #expect(migrated.playlists[0].trackRefs == [offlineRef, retiredRef, unknownRef])
    }

    @Test("Duplicate memberships collapse to the first occurrence (data-level normalize)")
    func duplicatesAreCollapsedDuringMigration() {
        let source = makeSource("/Volumes/x")
        let a = ref(source, "A.wav")
        let b = ref(source, "B.wav")
        let playlist = PlaylistRecord(name: "Dups", trackRefs: [a, b, b, a])
        let v1 = makeV1Document(myMusic: [a, b, a], playlists: [playlist])

        let migrated = LibraryMigration.migrate(v1)

        #expect(migrated.myMusic == [a, b], "first occurrence wins, order kept")
        #expect(migrated.playlists[0].trackRefs == [a, b])
        #expect(migrated.playlists[0].id == playlist.id)
        #expect(migrated.playlists[0].name == playlist.name)
        #expect(migrated.playlists[0].dateCreated == playlist.dateCreated)
    }

    @Test("Nothing changes when every playlist ref is already a My Music member")
    func allMembersMeanNoOpMigration() {
        let source = makeSource("/Volumes/x")
        let a = ref(source, "A.wav")
        let b = ref(source, "B.wav")
        let v1 = makeV1Document(myMusic: [a, b],
                                playlists: [PlaylistRecord(name: "Complete", trackRefs: [a, b])])

        let migrated = LibraryMigration.migrate(v1)

        #expect(migrated.myMusic == v1.myMusic)
        #expect(migrated.playlists == v1.playlists)
        #expect(migrated.schemaVersion == LibraryDocument.currentSchemaVersion)
    }

    @Test("Migration is idempotent and refuses to run on current documents")
    func migrationIsIdempotentAndGated() {
        let source = makeSource("/Volumes/x")
        let v1 = makeV1Document(
            myMusic: [],
            playlists: [PlaylistRecord(name: "Import",
                                       trackRefs: [ref(source, "Track.mp3")])]
        )
        let migrated = LibraryMigration.migrate(v1)

        #expect(LibraryMigration.migrate(migrated) == migrated)
        #expect(LibraryMigration.needsMigration(migrated) == false)
        #expect(LibraryMigration.needsMigration(v1) == true)
    }

    // MARK: - B. Store pipeline: successful migration on disk

    @Test("v1 primary migrates on disk, snapshot holds the original bytes, reload is stable")
    @MainActor
    func v1PrimaryMigratesWithOriginalBytesSnapshot() throws {
        let directory = TestLibraryFactory.makeRoot("mig-primary")
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = makeSource("/Volumes/nas/Music")
        let a = ref(source, "A.wav")
        let b = ref(source, "Track B.mp3")
        let v1 = makeV1Document(
            sources: [source],
            myMusic: [a],
            playlists: [PlaylistRecord(name: "Road trip", trackRefs: [b, a])]
        )
        let originalBytes = try v1JSON(v1)
        try originalBytes.write(to: directory.appendingPathComponent("library.json"))

        let store = try BentoLibraryStore(directory: directory)
        #expect(store.load() == .migrated(previousSchemaVersion: 1))
        #expect(store.canPersist)
        #expect(store.document.schemaVersion == LibraryDocument.currentSchemaVersion)
        #expect(store.document.playlists == v1.playlists,
                "playlist identity/order is untouched by the migration")

        // The snapshot contains the EXACT original v1 bytes — immutable now.
        let snapshotURL = store.preMigrationSnapshotFileURL
        #expect(FileManager.default.fileExists(atPath: snapshotURL.path))
        #expect(try Data(contentsOf: snapshotURL) == originalBytes)
        let snapshotData = try Data(contentsOf: snapshotURL)
        let snapshotDoc = try JSONDecoder().decode(LibraryDocument.self, from: snapshotData)
        #expect(snapshotDoc.schemaVersion == 1)
        #expect(snapshotDoc.myMusic == [a])

        // Primary AND backup are v2 now.
        #expect(store.document == LibraryMigration.migrate(v1))

        // Restart simulation: a fresh store loads the migrated v2 (no re-run).
        let reloaded = try BentoLibraryStore(directory: directory)
        #expect(reloaded.load() == .loaded)
        #expect(reloaded.document == store.document)
        #expect(try Data(contentsOf: snapshotURL) == originalBytes,
                "the snapshot must never be rewritten by later loads")
    }

    @Test("No re-import of a track intentionally removed from My Music after migration")
    @MainActor
    func intentionallyRemovedTrackIsNeverReimportedAtLaunch() throws {
        let directory = TestLibraryFactory.makeRoot("mig-exactonce")
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = makeSource("/Volumes/nas/Music")
        let a = ref(source, "Keep.wav")
        let b = ref(source, "RemoveMe.wav")
        let v1 = makeV1Document(
            sources: [source],
            myMusic: [],
            playlists: [PlaylistRecord(name: "Mix", trackRefs: [a, b])]
        )
        try v1JSON(v1).write(to: directory.appendingPathComponent("library.json"))

        let store = try BentoLibraryStore(directory: directory)
        #expect(store.load() == .migrated(previousSchemaVersion: 1))
        #expect(store.document.myMusic == [a, b])

        // The user intentionally removes "RemoveMe" from My Music — the
        // playlist keeps it (M6.1 transitional exception, no cascade yet).
        #expect(store.mutate { $0.myMusic.removeAll { $0 == b } } == .saved)
        #expect(store.document.myMusic == [a])

        // The NEXT launch sees v2: no migration re-run — the stale playlist
        // reference must NOT silently re-import the removed track.
        let reloaded = try BentoLibraryStore(directory: directory)
        #expect(reloaded.load() == .loaded)
        #expect(!reloaded.document.myMusic.contains(b),
                "removed membership must never be reintroduced by a stale playlist")
        #expect(reloaded.document.playlists[0].trackRefs.contains(b),
                "the playlist entry survives (cascading removal comes with M6.2)")
    }

    @Test("Recovery from valid v1 backup migrates, snapshotting the BACKUP bytes")
    @MainActor
    func recoveredV1BackupMigratesFromBackupSnapshot() throws {
        let directory = TestLibraryFactory.makeRoot("mig-backup-recovery")
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = makeSource("/Volumes/nas/Music")
        let v1 = makeV1Document(
            sources: [source],
            myMusic: [ref(source, "Old.wav")],
            playlists: [PlaylistRecord(name: "Recovered", trackRefs: [ref(source, "New.wav")])]
        )
        let validBackupBytes = try v1JSON(v1)
        try validBackupBytes.write(to: directory.appendingPathComponent("library.json.bak"))
        try Data("corrupt primary bytes{".utf8)
            .write(to: directory.appendingPathComponent("library.json"))

        let store = try BentoLibraryStore(directory: directory)
        #expect(store.load() == .migrated(previousSchemaVersion: 1))
        #expect(store.canPersist)

        // The snapshot preserved the VALID RECOVERED data — never the corrupt
        // primary bytes.
        #expect(try Data(contentsOf: store.preMigrationSnapshotFileURL) == validBackupBytes)
        #expect(store.document.myMusic ==
                [ref(source, "Old.wav"), ref(source, "New.wav")])

        let reloaded = try BentoLibraryStore(directory: directory)
        #expect(reloaded.load() == .loaded)
        #expect(reloaded.document == store.document)
    }

    // MARK: - C. Write-failure safety

    @Test("Snapshot write failure blocks the migration: original v1 untouched, read-only")
    @MainActor
    func snapshotWriteFailureBlocksMigration() throws {
        let directory = TestLibraryFactory.makeRoot("mig-snapshot-fail")
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }

        let source = makeSource("/Volumes/nas/Music")
        let b = ref(source, "B.wav")
        let v1 = makeV1Document(myMusic: [], playlists: [PlaylistRecord(name: "Mix", trackRefs: [b])])
        let originalBytes = try v1JSON(v1)
        let primaryURL = directory.appendingPathComponent("library.json")
        try originalBytes.write(to: primaryURL)

        // Read+execute only (0o555): reading the primary still works, but
        // CREATING the snapshot file fails.
        try FileManager.default.setAttributes([.posixPermissions: 0o555],
                                              ofItemAtPath: directory.path)

        let store = try BentoLibraryStore(directory: directory)
        let result = store.load()
        guard case .migrationFailed(.snapshotNotAvailable(let reason)) = result else {
            Issue.record("expected .migrationFailed(.snapshotNotAvailable), got \(result)")
            return
        }
        #expect(!reason.isEmpty)
        #expect(!store.canPersist,
                "a migration without secured data must hold the session read-only")
        #expect(store.document == v1,
                "the readable original v1 data must stay live in the model (no data reset)")

        // Nothing on disk changed — and no snapshot exists.
        #expect(try Data(contentsOf: primaryURL) == originalBytes)
        #expect(!FileManager.default.fileExists(
            atPath: store.preMigrationSnapshotFileURL.path))
    }

    @Test("An invalid or conflicting existing snapshot blocks migration instead of overwrite")
    @MainActor
    func conflictingSnapshotBlocksMigration() throws {
        // Two conflicting kinds: garbage bytes, and a snapshot that is a
        // VALID library document but NOT the original v1.
        let impostor = LibraryDocument(playlists: [PlaylistRecord(name: "v2 impostor")])
        let payloads: [Data] = ["not a json document".data(using: .utf8)!,
                                try v1JSON(impostor)]

        for payload in payloads {
            let directory = TestLibraryFactory.makeRoot("mig-conflict")
            defer { try? FileManager.default.removeItem(at: directory) }

            let source = makeSource("/Volumes/nas/Music")
            let v1 = makeV1Document(myMusic: [],
                                    playlists: [PlaylistRecord(name: "Mix",
                                                               trackRefs: [ref(source, "B.wav")])])
            let originalBytes = try v1JSON(v1)
            let primaryURL = directory.appendingPathComponent("library.json")
            try originalBytes.write(to: primaryURL)
            let snapshotURL = directory.appendingPathComponent(
                BentoLibraryStore.preMigrationSnapshotName)
            try payload.write(to: snapshotURL)
            let snapshotBytes = try Data(contentsOf: snapshotURL)

            let store = try BentoLibraryStore(directory: directory)
            let result = store.load()
            guard case .migrationFailed(.snapshotNotAvailable) = result else {
                Issue.record("expected .migrationFailed(.snapshotNotAvailable), got \(result)")
                return
            }
            #expect(!store.canPersist,
                    "conflicting snapshots must never be silently replaced")
            #expect(store.document == v1, "original v1 data stays in the model")
            #expect(try Data(contentsOf: primaryURL) == originalBytes)
            #expect(try Data(contentsOf: snapshotURL) == snapshotBytes,
                    "an existing snapshot is never overwritten — not even when conflicting")
        }
    }

    @Test("A TRUSTED existing v1 snapshot lets the migration proceed without overwrite")
    @MainActor
    func existingValidSnapshotIsTrusted() throws {
        let directory = TestLibraryFactory.makeRoot("mig-trusted-snapshot")
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = makeSource("/Volumes/nas/Music")
        let v1 = makeV1Document(myMusic: [], playlists: [PlaylistRecord(
            name: "Mix", trackRefs: [ref(source, "B.wav")])])
        let originalBytes = try v1JSON(v1)
        try originalBytes.write(to: directory.appendingPathComponent("library.json"))
        try originalBytes.write(to: directory.appendingPathComponent(
            BentoLibraryStore.preMigrationSnapshotName))

        let store = try BentoLibraryStore(directory: directory)
        #expect(store.load() == .migrated(previousSchemaVersion: 1))
        #expect(store.document.schemaVersion == LibraryDocument.currentSchemaVersion)
        #expect(try Data(contentsOf: store.preMigrationSnapshotFileURL) == originalBytes,
                "the valid snapshot was not touched or replaced")
    }

    @Test("Migration save failure: migrated state live in memory, v1 kept on disk, upgrade completes later")
    @MainActor
    func migrationSaveFailureKeepsV1OnDisk() throws {
        let directory = TestLibraryFactory.makeRoot("mig-save-fail")
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: directory.path)
            try? FileManager.default.removeItem(at: directory)
        }

        let source = makeSource("/Volumes/nas/Music")
        let b = ref(source, "B.wav")
        let v1 = makeV1Document(myMusic: [], playlists: [PlaylistRecord(name: "Mix", trackRefs: [b])])
        let originalBytes = try v1JSON(v1)
        let primaryURL = directory.appendingPathComponent("library.json")
        try originalBytes.write(to: primaryURL)

        // Pre-secure the snapshot manually (valid v1), THEN make the
        // directory read+execute only so ONLY the migration save fails.
        try originalBytes.write(to: directory.appendingPathComponent(
            BentoLibraryStore.preMigrationSnapshotName))
        try FileManager.default.setAttributes([.posixPermissions: 0o555],
                                              ofItemAtPath: directory.path)

        let store = try BentoLibraryStore(directory: directory)
        let result = store.load()
        guard case .migrationFailed(.persistenceFailed(let reason)) = result else {
            Issue.record("expected .migrationFailed(.persistenceFailed), got \(result)")
            return
        }
        #expect(!reason.isEmpty)
        #expect(store.canPersist,
                "the migration save failure follows the ordinary explicit-failure semantics")
        #expect(store.document == LibraryMigration.migrate(v1),
                "the fully migrated state stays live in memory")
        #expect(try Data(contentsOf: primaryURL) == originalBytes,
                "disk must never be claimed as migrated when the write failed")

        // The next successful save (or launch) completes the upgrade on disk.
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: directory.path)
        #expect(store.mutate { _ in } == .saved,
                "the migrated v2 document persists with the next successful change")

        let verifier = try BentoLibraryStore(directory: directory)
        #expect(verifier.load() == .loaded)
        #expect(verifier.document == LibraryMigration.migrate(v1))
        #expect(verifier.document.schemaVersion == LibraryDocument.currentSchemaVersion)
    }

    @Test("Future schema versions stay rejected: no migration, no snapshot, no writes")
    @MainActor
    func futureSchemaStaysRejected() throws {
        for version in [3, 42, 99] {
            let directory = TestLibraryFactory.makeRoot("mig-future-\(version)")
            defer { try? FileManager.default.removeItem(at: directory) }

            var future = LibraryDocument(playlists: [PlaylistRecord(name: "Future")])
            future.schemaVersion = version
            let payload = try v1JSON(future)
            let primaryURL = directory.appendingPathComponent("library.json")
            try payload.write(to: primaryURL)

            let store = try BentoLibraryStore(directory: directory)
            #expect(store.load() == .rejected(.unsupportedSchemaVersion(version)))
            #expect(!store.canPersist)
            #expect(store.document == .empty)
            #expect(try Data(contentsOf: primaryURL) == payload,
                    "byte-identical: nothing is ever overwritten here")
            #expect(!FileManager.default.fileExists(
                atPath: store.preMigrationSnapshotFileURL.path),
                "rejected documents must not produce a migration snapshot")
        }
    }

    // MARK: - D. Mutation-level dedupe invariant

    @Test("Duplicate memberships can never persist: mutate normalizes defensively")
    @MainActor
    func mutateNormalizesDuplicates() throws {
        let directory = TestLibraryFactory.makeRoot("mig-normalize")
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = makeSource("/Volumes/x")
        let a = ref(source, "A.wav")
        let b = ref(source, "B.wav")

        let store = try BentoLibraryStore(directory: directory)
        #expect(store.load() == .fresh)
        #expect(store.mutate { doc in
            doc.myMusic = [a, b, a]
            doc.playlists = [PlaylistRecord(name: "Dups", trackRefs: [b, b, a, a])]
        } == .saved)

        #expect(store.document.myMusic == [a, b])
        #expect(store.document.playlists[0].trackRefs == [b, a])

        let reloaded = try BentoLibraryStore(directory: directory)
        #expect(reloaded.load() == .loaded)
        #expect(reloaded.document == store.document)
    }

    // MARK: - E. File safety of the whole migration

    @Test("Migration pipeline never modifies files outside its own store directory")
    @MainActor
    func migrationNeverTouchesSourceFiles() throws {
        // A FLAT source fixture (IntegritySnapshot reads the full tree).
        let sourceRoot = TestLibraryFactory.makeRoot("mig-integrity-source")
        defer { try? FileManager.default.removeItem(at: sourceRoot) }
        try TestLibraryFactory.writeRawFile(sourceRoot.appendingPathComponent("01.mp3"))
        try TestLibraryFactory.writeRawFile(sourceRoot.appendingPathComponent("02.mp3"))

        let directory = TestLibraryFactory.makeRoot("mig-integrity-store")
        defer { try? FileManager.default.removeItem(at: directory) }

        let before = try IntegritySnapshot.capture(sourceRoot)

        let source = makeSource(sourceRoot.path)
        let v1 = makeV1Document(
            sources: [source],
            myMusic: [],
            playlists: [PlaylistRecord(name: "Safety",
                                       trackRefs: [ref(source, "01.mp3"),
                                                   ref(source, "02.mp3")])]
        )
        try v1JSON(v1).write(to: directory.appendingPathComponent("library.json"))

        let store = try BentoLibraryStore(directory: directory)
        #expect(store.load() == .migrated(previousSchemaVersion: 1))
        #expect(store.document.myMusic.count == 2)

        let after = try IntegritySnapshot.capture(sourceRoot)
        #expect(after.firstDifference(against: before) == nil)
    }
}

// MARK: - M6.1: startup-status copy coverage (user-facing migration failures)

@Suite("M6.1BootStatus")
struct MigrationBootStatusTests {

    @Test("Blocked migration (snapshot) copy promises read-only safety and intact data")
    func snapshotFailureCopy() {
        let text = StartupPersistenceStatus.migrationBlocked(.snapshotNotAvailable(
            reason: "disk is full")).explanationText
        #expect(text.contains("read-only"))
        #expect(text.contains("cannot be saved"))
        #expect(text.contains("Nothing was changed or overwritten"))
        #expect(text.contains("disk is full"), "the concrete reason must be surfaced")
    }

    @Test("Failed migration-save copy promises data safety AND a completing upgrade")
    func persistenceFailureCopy() {
        let text = StartupPersistenceStatus.migrationBlocked(.persistenceFailed(
            reason: "write error")).explanationText
        #expect(text.contains("untouched on disk"))
        #expect(text.contains("safety copy"))
        #expect(!text.contains("read-only mode"),
                "this failure mode must NOT claim the session is read-only")
    }
}
