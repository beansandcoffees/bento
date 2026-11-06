import Foundation
import SwiftUI

/// Orchestrates the M2 scan pipeline for all session sources:
/// user-picked folder → file discovery → metadata → published track list.
///
/// - All published state lives on the main actor; scanning and metadata work
///   run off the main thread (background tasks).
/// - Metadata extraction is capped at `maxConcurrentMetadataReads` concurrent
///   operations to stay gentle with future network-mounted sources.
/// - M5 Phase 1: sources are restored from / persisted to the injected
///   `BentoLibraryStore`. A nil store means session-only behavior exactly as
///   in M4 (existing tests and flows are unaffected).
/// - Removing a source never touches files on disk. Explicit removal retires
///   the `SourceRecord` (identity kept for future collection orphan
///   resolution); temporary unavailability keeps the source fully registered.
@MainActor
public final class MusicLibraryViewModel: ObservableObject {
    /// How many files are read for metadata in parallel.
    let maxConcurrentMetadataReads = 4
    /// Publish incremental track lists at most every N files (UI smoothness).
    private let publishStrideFiles = 16

    @Published public private(set) var sources: [MusicSource] = []
    @Published public private(set) var tracks: [UUID: [Track]] = [:]
    @Published public private(set) var scanStates: [UUID: ScanState] = [:]

    private let metadataReader = TrackMetadataReader()
    private var scanTasks: [UUID: Task<Void, Never>] = [:]

    /// Persistenz-Layer (M5 Phase 1); nil = reines Sitzungsverhalten wie M4.
    /// Tests greifen via @testable zu.
    let store: BentoLibraryStore?

    /// Phase 6: the ONE user-facing boot status of the persistence layer
    /// (nil = healthy boot; see `StartupPersistenceStatus`). Set exactly once
    /// in `init` from the `store.load()` result — the reload never happens
    /// again in this session, so this value never churns.
    @Published public private(set) var startupPersistenceStatus: StartupPersistenceStatus?

    /// M3 hook (D1): invoked whenever a source is removed. The playback layer
    /// uses it to stop or continue playback per the approved product rules.
    public var onSourceRemoved: (@MainActor (UUID) -> Void)?

    /// Session-only ViewModel wie M4 (keine Persistence) — Bestandsverhalten
    /// und alle bestehenden Tests bleiben unverändert.
    public convenience init() {
        self.init(store: nil)
    }

    /// ViewModel mit Persistence-Layer. Bei einem konfigurierten Store wird
    /// das Persistenzdokument geladen (eine Store-Instanz startet grundsätzlich
    /// im Empty-Zustand) und die Quellen sofort mit ihren originalen IDs
    /// wiederhergestellt; zugreifbare starten ihre Pipeline-Scans, nicht
    /// zugreifbare erscheinen mit "unavailable" und bleiben registriert
    /// (kein Auto-Delete). Bei abgelehnten Daten läuft die Session ohne
    /// Persistenz-Schreibzugriffe weiter. Gefundene v1-Dokumente werden beim
    /// Laden deterministisch auf Schema v2 migriert (M6.1); ein blockierter
    /// Upgrade-Versuch wird über den Startup-Status sichtbar gemacht.
    public init(store: BentoLibraryStore?) {
        self.store = store
        if let store {
            _ = store.load()
            restorePersistedSources(from: store)
            updateStartupPersistenceStatus(for: store.loadResult)
        } else {
            // Kein Persistenz-Layer: Session-only (bewusst sichtbar gemacht,
            // damit der User weiß, dass Änderungen nicht gespeichert werden).
            self.startupPersistenceStatus = .sessionOnly
        }
    }

    /// Maps the store's diagnostic load result to ONE user-facing status.
    /// Healthy results (`.fresh`, `.loaded`, successful `.migrated`) stay
    /// `nil` (no noise); rejection, recovery and blocked migrations surface
    /// honestly. The disk itself is NEVER touched here —
    /// this is presentation state only.
    private func updateStartupPersistenceStatus(for result: BentoLibraryStore.LoadResult?) {
        switch result {
        case .recoveredFromBackup:
            startupPersistenceStatus = .recoveredFromBackup
        case .rejected(.unsupportedSchemaVersion(let version)):
            startupPersistenceStatus = .rejectedUnsupportedSchema(version: version)
        case .rejected(.unreadableDocuments):
            startupPersistenceStatus = .rejectedUnreadable
        case .migrationFailed(let failure):
            startupPersistenceStatus = .migrationBlocked(failure)
        default:
            // .fresh / .loaded / successful migration: healthy boot.
            break
        }
    }

    /// App-Einstiegspunkt: Persistence aktiv, bei krankem Dateisystem
    /// degradierbar auf session-only.
    public static func createPersistent() -> MusicLibraryViewModel {
        MusicLibraryViewModel(store: try? BentoLibraryStore.defaultStore())
    }

    /// All tracks across sources for table display (stable, name-sorted).
    public var allTracks: [Track] {
        sources
            .lazy
            .compactMap { self.tracks[$0.id] }
            .flatMap { $0 }
    }

    public var totalTrackCount: Int { allTracks.count }

    /// M5 Phase 3: records of explicitly removed ("retired") sources — kept
    /// so persistent collection references can resolve against them. Read-only
    /// view of the shared store document.
    public var retiredSourceRecords: [SourceRecord] {
        store?.document.retiredSources ?? []
    }

    /// Tracks of ONE source (stable, name-sorted) — the sidebar-filtered
    /// display list and the snapshot the playback queue is built from when a
    /// source is selected (M5 Phase 2). Playback must never mix sources into
    /// one queue, so callers snapshot THIS list, not `allTracks`.
    public func sourceTracks(for sourceID: UUID) -> [Track] {
        tracks[sourceID] ?? []
    }

    // MARK: - User actions

    /// Picker entry point (button). Does nothing when the user cancels.
    public func addSource() {
        guard let url = SourceAccessController.selectMusicFolder() else { return }
        addSource(at: url)
    }

    /// Adds (or rescans) an already-approved folder URL. Separate from the
    /// picker so tests and future sources can use the same path.
    ///
    /// Persistence (M5 Phase 1): a newly added folder gets a persistent
    /// SourceRecord immediately (before the scan completes) so it survives
    /// restarts. Re-adding a folder that was explicitly removed before reuses
    /// its original persistent source ID (the record returns from the
    /// retired list) so future collection references can stay resolvable.
    public func addSource(at url: URL) {
        let standardized = url.standardizedFileURL
        if let existing = sources.first(where: { $0.url == standardized }) {
            rescan(sourceID: existing.id)
            return
        }

        // Persistente ID: Wiederverwendung einer retired Quelle, sonst neu.
        let retiredRecord = store?.document.retiredSources.first {
            $0.url == standardized
        }
        let source = MusicSource(id: retiredRecord?.id ?? UUID(), url: url)
        sources.append(source)
        startScan(for: source)

        store?.mutate { document in
            if !document.sources.contains(where: { $0.url == standardized }) {
                document.sources.append(
                    SourceRecord(id: source.id, url: source.url, bookmark: nil)
                )
            }
            if let record = retiredRecord,
               let index = document.retiredSources.firstIndex(where: { $0.id == record.id }) {
                document.retiredSources.remove(at: index)
            }
        }
    }

    public func rescan(sourceID: UUID) {
        guard let source = sources.first(where: { $0.id == sourceID }) else { return }
        startScan(for: source)
    }

    /// Cancels a running scan. Partially discovered tracks stay visible.
    public func cancelScan(sourceID: UUID) {
        scanTasks[sourceID]?.cancel()
    }

    /// Removes the source from bentō — the EXPLICIT, user-confirmed removal
    /// path (M6.4). NEVER touches files on disk.
    ///
    /// Product semantics (M5 Phase 1, extended by M6.4): explicit removal
    /// 1. unregisters the source from the active list and its scan
    ///    configuration,
    /// 2. retires its `SourceRecord` in the SAME store mutation (identity +
    ///    root URL kept: legacy detached references stay resolvable and the
    ///    persistent ID can be restored deterministically on re-add),
    /// 3. removes EVERY My Music membership and playlist entry of that
    ///    source in THAT SAME mutation — after the confirmed removal no
    ///    reference pointing at this sourceID survives, so re-adding the
    ///    folder later can never resurrect intentionally deleted memberships
    ///    (adding tracks is always an explicit user action).
    /// Temporary unavailability (drive offline, failed scan) never reaches
    /// this path and never cascades anything.
    ///
    /// The membership-layer synchronization (collection observers, honest
    /// persistence reporting, session-only membership and session playlists)
    /// runs through `onSourceRemovalCascade`; the ONE store mutation is owned
    /// HERE (single-writer contract). Read-only mode applies nothing in the
    /// store; a save failure keeps the applied in-memory state visible and
    /// says it was not saved.
    public var onSourceRemovalCascade: (@MainActor (UUID, BentoLibraryStore.SaveResult?) -> Void)?

    public func removeSource(id: UUID) {
        scanTasks[id]?.cancel()
        scanTasks[id] = nil
        sources.removeAll { $0.id == id }
        tracks[id] = nil
        scanStates[id] = nil

        // M6.4: THE one atomic mutation — unregister + retire + membership
        // cascade go together, so no persisted state can ever show a removed
        // source whose memberships still exist.
        let outcome: BentoLibraryStore.SaveResult? = store?.mutate { document in
            if let index = document.sources.firstIndex(where: { $0.id == id }) {
                document.retiredSources.append(document.sources.remove(at: index))
            }
            document.myMusic.removeAll { $0.sourceID == id }
            for index in document.playlists.indices {
                document.playlists[index].trackRefs.removeAll { $0.sourceID == id }
            }
        }
        // Membership layers first, then playback/navigation (unchanged D1
        // semantics): both read through to the authoritative state.
        onSourceRemovalCascade?(id, outcome)
        onSourceRemoved?(id)
    }

    // MARK: - Persistent source restoration (M5 Phase 1)

    /// Restores persisted sources at startup with their ORIGINAL source IDs.
    ///
    /// - Accessible sources reuse the existing scan pipeline immediately.
    /// - Missing/unreadable ones are registered with an `unavailable` scan
    ///   state and REMAIN persisted — no silent deletion; a later rescue
    ///   (e.g. remounted NAS) is simply Rescan (existing menu).
    /// - Duplicate URLs/IDs inside the stored document are skipped
    ///   defensively; the document itself is NOT rewritten at restore time
    ///   (restore never writes).
    private func restorePersistedSources(from store: BentoLibraryStore) {
        var seenIDs = Set<UUID>()
        var seenURLs = Set<String>()

        for record in store.document.sources {
            guard seenIDs.insert(record.id).inserted else { continue }
            guard seenURLs.insert(record.url.path).inserted else { continue }

            let source = MusicSource(id: record.id, url: record.url)
            sources.append(source)

            switch SourceAccessController.accessibility(of: source.url) {
            case .accessible:
                startScan(for: source)
            case .missing:
                scanStates[source.id] = .unavailable(
                    message: "The folder “\(source.name)” is no longer available."
                )
            case .noPermission:
                scanStates[source.id] = .unavailable(
                    message: "bentō does not have permission to read “\(source.name)”."
                )
            }
        }
    }

    // MARK: - Scan pipeline

    private func startScan(for source: MusicSource) {
        scanTasks[source.id]?.cancel()
        tracks[source.id] = []
        scanStates[source.id] = .scanning(discovered: 0)

        let sourceID = source.id
        let folder = source.url
        let reader = metadataReader

        scanTasks[sourceID] = Task {
            await runScan(sourceID: sourceID, folder: folder, reader: reader)
        }
    }

    private func runScan(sourceID: UUID, folder: URL, reader: TrackMetadataReader) async {
        // 1. Re-verify access (volume could have been unmounted meanwhile).
        switch SourceAccessController.accessibility(of: folder) {
        case .missing:
            scanStates[sourceID] = .unavailable(message:
                "The folder “\(folder.lastPathComponent)” is no longer available."
            )
            return
        case .noPermission:
            scanStates[sourceID] = .unavailable(message:
                "bentō does not have permission to read “\(folder.lastPathComponent)”."
            )
            return
        case .accessible:
            break
        }

        // 2. Discovery pass.
        let outcome: ScanOutcome
        do {
            outcome = try await SourceScanner.scan(folder: folder) { discovered in
                Task { @MainActor in
                    // Ignore unordered late callbacks (an older count arriving later).
                    if case .scanning(let current) = self.scanStates[sourceID] ?? .idle,
                       discovered < current { return }
                    self.scanStates[sourceID] = .scanning(discovered: discovered)
                }
            }
        } catch is CancellationError {
            // Source-scoped count: the tracks currently visible for THIS
            // source (discovery cancellations can only report 0 — startScan
            // cleared the list and nothing was published yet). Using the
            // library-wide total here would leak OTHER sources' counts into
            // this source's per-source scan state.
            scanStates[sourceID] = .cancelled(tracks: tracks[sourceID]?.count ?? 0)
            return
        } catch let error as ScannerError {
            scanStates[sourceID] = .failed(message: error.localizedDescription)
            return
        } catch {
            scanStates[sourceID] = .failed(message: error.localizedDescription)
            return
        }

        // 3. Metadata pass, concurrency-limited, incrementally published.
        var result: [Track] = []
        var publishedSinceLastPublish = 0

        for chunk in strideChunks(outcome.audioFiles, size: maxConcurrentMetadataReads) {
            if Task.isCancelled {
                scanStates[sourceID] = .cancelled(tracks: result.count)
                return
            }

            let chunkTracks = await withTaskGroup(
                of: Track.self,
                returning: [Track].self
            ) { group -> [Track] in
                for fileURL in chunk {
                    group.addTask {
                        let metadata = await reader.read(from: fileURL)
                        return Track(sourceID: sourceID,
                                     fileURL: fileURL,
                                     title: metadata.title,
                                     artist: metadata.artist,
                                     album: metadata.album,
                                     duration: metadata.duration,
                                     sourceRoot: folder)
                    }
                }
                var collected: [Track] = []
                for await track in group { collected.append(track) }
                return collected
            }

            result.append(contentsOf: chunkTracks)
            publishedSinceLastPublish += chunkTracks.count

            if publishedSinceLastPublish >= publishStrideFiles {
                publishTracks(sourceID: sourceID, tracks: result)
                publishedSinceLastPublish = 0
            }
        }

        publishTracks(sourceID: sourceID, tracks: result)

        if Task.isCancelled {
            scanStates[sourceID] = .cancelled(tracks: result.count)
            return
        }

        scanStates[sourceID] = .completed(
            tracks: result.count,
            skipped: outcome.unreadableCount
        )
    }

    private func publishTracks(sourceID: UUID, tracks newTracks: [Track]) {
        tracks[sourceID] = newTracks.sorted {
            $0.fileURL.lastPathComponent.localizedStandardCompare($1.fileURL.lastPathComponent) == .orderedAscending
        }
    }

    private func strideChunks(_ array: [URL], size: Int) -> [[URL]] {
        guard !array.isEmpty, size > 0 else { return [] }
        return stride(from: 0, to: array.count, by: size).map {
            Array(array[$0 ..< Swift.min($0 + size, array.count)])
        }
    }
}
