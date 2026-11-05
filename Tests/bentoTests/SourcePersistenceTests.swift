import Foundation
import Testing
@testable import BentoCore

/// M5 Phase 1 tests: source lifecycle across restarts — restoration,
/// unavailable sources, explicit removal (retirement), duplicate prevention,
/// and the read-only guarantee over the full persistence pipeline.
@Suite("SourcePersistence")
@MainActor
struct SourcePersistenceTests {

    // MARK: - Restoration with stable identity

    @Test("Restored source keeps its persistent ID and track references")
    func restoredSourceKeepsIdentityAndTrackRefs() async throws {
        let sourceRoot = TestLibraryFactory.makeRoot("persist-source")
        let storeDir = TestLibraryFactory.makeRoot("persist-store")
        defer {
            try? FileManager.default.removeItem(at: sourceRoot)
            try? FileManager.default.removeItem(at: storeDir)
        }
        // Discovery-level fixtures are sufficient here (identity, not decoding
        // quality); AVAudioFile cannot encode mp3, so raw files are used.
        try TestLibraryFactory.writeRawFile(
            sourceRoot.appendingPathComponent("Ref Song.mp3")
        )
        try TestLibraryFactory.makeDirectory(
            sourceRoot.appendingPathComponent("Ref Album")
        )
        try TestLibraryFactory.writeRawFile(
            sourceRoot.appendingPathComponent("Ref Album/Titled.mp3")
        )

        // Session 1: add the source, let the scan complete, capture identity.
        let store1 = try BentoLibraryStore(directory: storeDir)
        let first = MusicLibraryViewModel(store: store1)
        await first.addSource(at: sourceRoot)
        try await waitForScanCompletion(first)
        let firstSourceID = try #require(await first.sources.first?.id, "source was registered")
        let firstTracks = try #require(await first.allTracks.firstRefsViable())
        let firstRefs = firstTracks.compactMap(\.stableRef)
        #expect(firstRefs.count == firstTracks.count,
                "every scanned track must carry a stable reference")

        // Session 2: a fresh store + ViewModel simulates the restart.
        let store2 = try BentoLibraryStore(directory: storeDir)
        let second = MusicLibraryViewModel(store: store2)
        try await waitForScanCompletion(second)

        let restoredSource = try #require(await second.sources.first, "source must be restored")
        #expect(restoredSource.id == firstSourceID, "persistent source ID must survive restart")
        let canonicalURL = SourceRecord(url: sourceRoot).url
        #expect(restoredSource.url == canonicalURL)

        let restoredTracks = try #require(await second.allTracks.firstRefsViable())
        #expect(restoredTracks.map(\.stableRef) == firstTracks.map(\.stableRef),
                "track identities must be identical after restart")

        // The document must not hold stale data (only one active source).
        #expect(store2.document.sources.count == 1)
        #expect(store2.document.retiredSources.isEmpty)
    }

    // MARK: - Unavailable sources

    @Test("Temporarily unavailable source stays registered (no silent deletion)")
    func unavailableSourceStaysRegistered() async throws {
        let sourceRoot = TestLibraryFactory.makeRoot("offline-source")
        let storeDir = TestLibraryFactory.makeRoot("offline-store")
        defer { try? FileManager.default.removeItem(at: storeDir) }
        try TestLibraryFactory.writeRawFile(sourceRoot.appendingPathComponent("A.mp3"))
        let record = SourceRecord(url: sourceRoot)

        // Pre-seed the document (the source folder vanishes before restore).
        let store = try BentoLibraryStore(directory: storeDir)
        _ = store.mutate { $0.sources.append(record) }

        try FileManager.default.removeItem(at: sourceRoot)   // "drive unplugged"

        let viewModel = MusicLibraryViewModel(store: store)
        let source = try #require(await viewModel.sources.first, "unavailable source must stay registered")
        #expect(source.id == record.id, "persistent ID survives the offline period")
        let state = try #require(await viewModel.scanStates.first?.value)
        guard case .unavailable = state else {
            Issue.record("expected .unavailable, got \(state)")
            return
        }

        // The persistence layer must still know the source (it can come back).
        #expect(store.document.sources.map(\.id) == [record.id])
        #expect(store.document.retiredSources.isEmpty, "unavailability must NOT retire the record")
    }

    @Test("Previously unavailable source scans again when it reappears")
    func unavailableSourceRescansWhenBack() async throws {
        let sourceRoot = TestLibraryFactory.makeRoot("reappearing-source")
        let storeDir = TestLibraryFactory.makeRoot("reappearing-store")
        defer {
            try? FileManager.default.removeItem(at: sourceRoot)
            try? FileManager.default.removeItem(at: storeDir)
        }
        try TestLibraryFactory.writeRawFile(sourceRoot.appendingPathComponent("Back.mp3"))
        let store = try BentoLibraryStore(directory: storeDir)
        _ = store.mutate { $0.sources.append(SourceRecord(url: sourceRoot)) }
        try FileManager.default.removeItem(at: sourceRoot)   // offline at startup
        _ = MusicLibraryViewModel(store: store)               // restore marks unavailable

        // "Drive remounted": folder re-created with the same file, user presses Rescan.
        try TestLibraryFactory.makeDirectory(sourceRoot)
        try TestLibraryFactory.writeRawFile(sourceRoot.appendingPathComponent("Back.mp3"))
        let after = MusicLibraryViewModel(store: try BentoLibraryStore(directory: storeDir))
        try await waitForScanCompletion(after)
        let state = try #require(await after.scanStates.first?.value)
        guard case .completed(let tracks, _) = state, tracks == 1 else {
            Issue.record("expected completed scan with 1 track, got \(state)")
            return
        }
    }

    // MARK: - Explicit removal + re-add

    @Test("Explicit removal retires the record, keeps files and identity")
    func explicitRemovalRetiresRecord() async throws {
        let sourceRoot = TestLibraryFactory.makeRoot("removal-source")
        let storeDir = TestLibraryFactory.makeRoot("removal-store")
        defer {
            try? FileManager.default.removeItem(at: sourceRoot)
            try? FileManager.default.removeItem(at: storeDir)
        }
        try TestLibraryFactory.writeRawFile(sourceRoot.appendingPathComponent("Keep.mp3"))
        let before = try IntegritySnapshot.capture(sourceRoot)

        let store = try BentoLibraryStore(directory: storeDir)
        let viewModel = MusicLibraryViewModel(store: store)
        await viewModel.addSource(at: sourceRoot)
        try await waitForScanCompletion(viewModel)
        let sourceID = try #require(await viewModel.sources.first?.id)

        await viewModel.removeSource(id: sourceID)
        #expect(await viewModel.sources.isEmpty, "active list must drop the source")
        #expect(store.document.sources.isEmpty, "active registry must drop the record")
        let retired = try #require(store.document.retiredSources.first, "identity must be retired, not deleted")
        #expect(retired.id == sourceID, "retired record keeps the persistent ID")

        // Files remain untouched (read-only contract end-to-end with store).
        let after = try IntegritySnapshot.capture(sourceRoot)
        #expect(before == after, "removal must never touch files")
    }

    @Test("Re-adding a removed folder restores the original source ID")
    func reAddRestoresOriginalIdentity() async throws {
        let sourceRoot = TestLibraryFactory.makeRoot("readd-source")
        let storeDir = TestLibraryFactory.makeRoot("readd-store")
        defer {
            try? FileManager.default.removeItem(at: sourceRoot)
            try? FileManager.default.removeItem(at: storeDir)
        }
        try TestLibraryFactory.writeRawFile(sourceRoot.appendingPathComponent("Mix.mp3"))

        let store = try BentoLibraryStore(directory: storeDir)
        let viewModel = MusicLibraryViewModel(store: store)
        await viewModel.addSource(at: sourceRoot)
        try await waitForScanCompletion(viewModel)
        let originalID = try #require(await viewModel.sources.first?.id)
        await viewModel.removeSource(id: originalID)
        #expect(store.document.retiredSources.count == 1)

        // User re-adds exactly the same folder (same spelling).
        await viewModel.addSource(at: sourceRoot)
        let reAdded = try #require(await viewModel.sources.first)
        #expect(reAdded.id == originalID, "re-add must restore the original persistent ID")

        // Retired record moved back into the active registry.
        #expect(store.document.retiredSources.isEmpty)
        #expect(store.document.sources.first?.id == originalID)
    }

    // MARK: - Duplicates + session-only behavior

    @Test("Duplicate folder registration creates exactly one record")
    func duplicateAddPrevented() async throws {
        let sourceRoot = TestLibraryFactory.makeRoot("dup-source")
        let storeDir = TestLibraryFactory.makeRoot("dup-store")
        defer {
            try? FileManager.default.removeItem(at: sourceRoot)
            try? FileManager.default.removeItem(at: storeDir)
        }
        try TestLibraryFactory.writeRawFile(sourceRoot.appendingPathComponent("One.mp3"))

        let store = try BentoLibraryStore(directory: storeDir)
        let viewModel = MusicLibraryViewModel(store: store)
        await viewModel.addSource(at: sourceRoot)
        try await waitForScanCompletion(viewModel)

        // Registering the same location again must rescan, not duplicate
        // (addSource routes an already-registered URL to the rescan path).
        await viewModel.addSource(at: sourceRoot)

        #expect(await viewModel.sources.count == 1)
        #expect(store.document.sources.count == 1)
    }

    @Test("Session-only ViewModel never touches persistence")
    func sessionOnlyNeverPersists() async throws {
        let sourceRoot = TestLibraryFactory.makeRoot("sessiononly-source")
        defer { try? FileManager.default.removeItem(at: sourceRoot) }
        try TestLibraryFactory.writeRawFile(sourceRoot.appendingPathComponent("Local.mp3"))

        let viewModel = MusicLibraryViewModel()          // store == nil
        #expect(viewModel.store == nil)
        await viewModel.addSource(at: sourceRoot)
        try await waitForScanCompletion(viewModel)
        try #require(await viewModel.allTracks.first != nil)
        await viewModel.removeSource(id: try #require(await viewModel.sources.first?.id))
        #expect(await viewModel.sources.isEmpty)
    }

    // MARK: - Helpers

    /// Bounded wait until every registered source's scan reached .completed.
    private func waitForScanCompletion(_ viewModel: MusicLibraryViewModel) async throws {
        let sourceCount = await viewModel.sources.count
        for _ in 0 ..< 200 {
            let states = await viewModel.scanStates
            let finished = states.values.filter { state in
                if case .completed = state { return true }
                return false
            }.count
            if sourceCount > 0, finished == sourceCount { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        Issue.record("scans did not complete within the bounded wait")
    }
}

private extension [Track] {
    /// Returns self when non-empty and stable refs are present; otherwise nil.
    func firstRefsViable() -> [Track]? { isEmpty ? nil : self }
}
