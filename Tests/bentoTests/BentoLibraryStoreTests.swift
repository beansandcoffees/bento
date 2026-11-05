import Foundation
import Testing
@testable import BentoCore

/// M5 Phase 1 tests: JSON document persistence and data-safety behavior.
@Suite("BentoLibraryStore")
struct BentoLibraryStoreTests {

    // MARK: - Roundtrip + identity stability

    @Test("Fresh start, save/reload roundtrip, stable source IDs")
    @MainActor
    func roundtripAndStableIDs() throws {
        let directory = TestLibraryFactory.makeRoot("store-roundtrip")
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = try BentoLibraryStore(directory: directory)
        #expect(store.load() == .fresh)
        #expect(store.document == .empty)
        #expect(store.canPersist)

        let nas = SourceRecord(url: URL(fileURLWithPath: "/Volumes/nas-01/Music"))
        let usb = SourceRecord(url: URL(fileURLWithPath: "/Volumes/usb-music/Albums"))
        let playlist = PlaylistRecord(name: "Roadtrip")
        let ref = TrackRef(sourceID: nas.id, relativePath: "01 Song.mp3")!
        let document = LibraryDocument(
            sources: [nas, usb],
            myMusic: [ref],
            playlists: [playlist],
            retiredSources: []
        )

        let outcome = store.mutate { $0 = document }
        #expect(outcome == .saved)

        // Reload with a brand-new store instance (= restart simulation).
        let reloaded = try BentoLibraryStore(directory: directory)
        #expect(reloaded.load() == .loaded)
        #expect(reloaded.document == document)
        #expect(reloaded.document.sources.map(\.id) == [nas.id, usb.id])
        #expect(reloaded.document.retiredSources.isEmpty)
    }

    // MARK: - Atomic write + backup

    @Test("Save produces complete primary and identical backup files")
    @MainActor
    func atomicWriteCreatesPrimaryAndBackup() throws {
        let directory = TestLibraryFactory.makeRoot("store-atomic")
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = try BentoLibraryStore(directory: directory)
        _ = store.mutate { $0.sources.append(SourceRecord(url: URL(fileURLWithPath: "/Music"))) }

        let primary = try Data(contentsOf: store.primaryFileURL)
        let backup = try Data(contentsOf: store.backupFileURL)
        #expect(primary == backup, "backup must hold the last good state")
        #expect(try JSONDecoder().decode(LibraryDocument.self, from: primary).sources.count == 1)
        #expect(primary.count > 0 && primary.first == UInt8(ascii: "{"))
        #expect(primary.last == UInt8(ascii: "}"), "no truncated writes")
    }

    @Test("Backup recovery keeps the corrupted primary untouched")
    @MainActor
    func backupRecoveryWithoutOverwritingPrimary() throws {
        let directory = TestLibraryFactory.makeRoot("store-recovery")
        defer { try? FileManager.default.removeItem(at: directory) }

        // 1. Earn a valid last-known-good state.
        let store = try BentoLibraryStore(directory: directory)
        let record = SourceRecord(url: URL(fileURLWithPath: "/Volumes/nas/Music"))
        let document = LibraryDocument(sources: [record])
        #expect(store.mutate { $0 = document } == .saved)

        // 2. Corrupt ONLY the primary (unparseable garbage instead of JSON).
        let corrupted = Data("bento-corrupt-truncated-{".utf8)
        try corrupted.write(to: store.primaryFileURL)
        let corruptedBytes = try Data(contentsOf: store.primaryFileURL)

        // 3. Recovery reads the backup; the primary is not rewritten.
        let next = try BentoLibraryStore(directory: directory)
        #expect(next.load() == .recoveredFromBackup)
        #expect(next.document == document)
        #expect(next.canPersist)
        #expect(try Data(contentsOf: next.primaryFileURL) == corruptedBytes,
                "recovery must not touch the damaged primary")

        // 4. The next user-initiated change restores a valid primary.
        let addedRef = try #require(TrackRef(sourceID: record.id, relativePath: "x.mp3"))
        #expect(next.mutate { $0.myMusic.append(addedRef) } == .saved)
        let verifier = try BentoLibraryStore(directory: directory)
        #expect(verifier.load() == .loaded)
        #expect(verifier.document.myMusic.count == 1)
        #expect(verifier.document.sources == [record])
    }

    @Test("Missing primary with valid backup recovers")
    @MainActor
    func missingPrimaryRecoversFromBackup() throws {
        let directory = TestLibraryFactory.makeRoot("store-missing-primary")
        defer { try? FileManager.default.removeItem(at: directory) }

        let document = LibraryDocument(sources: [SourceRecord(url: URL(fileURLWithPath: "/M"))])
        try JSONEncoder().encode(document).write(to: directory.appendingPathComponent("library.json.bak"))

        let store = try BentoLibraryStore(directory: directory)
        #expect(store.load() == .recoveredFromBackup)
        #expect(store.document == document)
        #expect(store.canPersist)
    }

    // MARK: - Unsupported schema / corruption (never silently overwritten)

    @Test("Unsupported schema version keeps data and disables persistence")
    @MainActor
    func unsupportedSchemaVersionKeepsData() throws {
        let directory = TestLibraryFactory.makeRoot("store-unsupported")
        defer { try? FileManager.default.removeItem(at: directory) }

        let future = """
        {"schemaVersion": 42, "sources": [], "myMusic": [], "playlists": [], "retiredSources": []}
        """
        let url = directory.appendingPathComponent("library.json")
        try Data(future.utf8).write(to: url)
        let original = try Data(contentsOf: url)

        let store = try BentoLibraryStore(directory: directory)
        #expect(store.load() == .rejected(.unsupportedSchemaVersion(42)))
        #expect(store.document == .empty)
        #expect(!store.canPersist, "future schema must never be overwritten")
        #expect(store.save() == .skippedReadOnly)
        #expect(store.mutate { _ in } == .skippedReadOnly)
        #expect(try Data(contentsOf: url) == original, "file must remain byte-identical")
    }

    @Test("Corrupted primary AND backup are never overwritten")
    @MainActor
    func corruptedDocumentsNeverSilentlyOverwritten() throws {
        let directory = TestLibraryFactory.makeRoot("store-corrupted-both")
        defer { try? FileManager.default.removeItem(at: directory) }

        try Data("<library/>".utf8).write(to: directory.appendingPathComponent("library.json"))
        try Data("not json either".utf8).write(to: directory.appendingPathComponent("library.json.bak"))
        let primaryBytes = try Data(contentsOf: directory.appendingPathComponent("library.json"))
        let backupBytes = try Data(contentsOf: directory.appendingPathComponent("library.json.bak"))

        let store = try BentoLibraryStore(directory: directory)
        #expect(store.load() == .rejected(.unreadableDocuments))
        #expect(!store.canPersist)
        #expect(store.save() == .skippedReadOnly)
        #expect(try Data(contentsOf: directory.appendingPathComponent("library.json")) == primaryBytes)
        #expect(try Data(contentsOf: directory.appendingPathComponent("library.json.bak")) == backupBytes)
    }

    @Test("Stored TrackRef with escaping path counts as damaged data")
    @MainActor
    func escapingTrackRefTreatedAsDamaged() throws {
        let directory = TestLibraryFactory.makeRoot("store-escaping-ref")
        defer { try? FileManager.default.removeItem(at: directory) }

        let payload = """
        {"schemaVersion": 1, "sources": [],
         "myMusic": [{"relativePath": "../escape.mp3", "sourceID": "0D524208-C0FC-4404-8B11-25C04CE7135B"}],
         "playlists": [], "retiredSources": []}
        """
        try Data(payload.utf8).write(to: directory.appendingPathComponent("library.json"))

        let store = try BentoLibraryStore(directory: directory)
        #expect(store.load() == .rejected(.unreadableDocuments),
                "escaping refs must not load as valid data")
        #expect(!store.canPersist)
    }

    // MARK: - Write failure handling

    @Test("Unwritable directory yields an explicit failure result")
    @MainActor
    func writeFailureIsExplicit() throws {
        let directory = TestLibraryFactory.makeRoot("store-write-failure")
        defer {
            // Restore permissions first, otherwise removal fails.
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: directory.path
            )
            try? FileManager.default.removeItem(at: directory)
        }

        let store = try BentoLibraryStore(directory: directory)
        #expect(store.mutate { _ in } == .saved)   // establish valid start

        // Make the directory read-only for the current user.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o444], ofItemAtPath: directory.path
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: directory.path
            )
        }

        let outcome = store.mutate {
            $0.sources.append(SourceRecord(url: URL(fileURLWithPath: "/X")))
        }
        guard case .failed(let reason) = outcome else {
            Issue.record("expected an explicit .failed outcome in read-only directory, got \(outcome)")
            return
        }
        #expect(!reason.isEmpty)
    }
}
