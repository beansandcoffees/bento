import Foundation

/// M5 Phase 4, extended by M6.1: owns ALL playlist management operations for
/// bentō.
///
/// Architecture rules (mirrors `CollectionsViewModel` deliberately):
/// - **One authoritative state**: the `playlists` array inside the shared
///   `BentoLibraryStore` document. This class does NOT duplicate the
///   document — every query reads straight through to `store.document`,
///   and every mutation runs through `store.mutate`, so the change and its
///   atomic save always happen together (no debounce, no second JSON file
///   or database).
/// - **Membership is based on the stable `TrackRef` identity**
///   (`sourceID`, `relativePath`) — never on the per-scan runtime `Track.id`.
///   A playlist therefore keeps its entries across restarts, rescans,
///   temporarily offline sources and explicitly removed (retired) sources.
/// - **M6.1 authoritative-library subset rule**: adding references to a
///   playlist makes them My Music members too, in ONE atomic document
///   mutation (playlist append + My Music append). There is never a
///   persisted state where a playlist entry exists without its My Music
///   membership. The same TrackRef may appear in MANY different playlists
///   simultaneously — they all reference the SAME original audio file.
/// - **Insertion order is preserved**; adding an existing reference does not
///   create duplicates (`.unchanged` outcome). Removal keeps the order of
///   the remaining entries.
/// - **M6.2 cascade closed the M6.1 transitional exception**: removing
///   references from a playlist still affects ONLY that playlist (My Music
///   and other playlists stay untouched), but the reverse direction — a
///   CONFIRMED "Remove from My Music" — now removes the SAME TrackRef from
///   every containing playlist in ONE document mutation
///   (implemented by `CollectionsViewModel.removeFromMyMusicEverywhere`).
///   Playlist entries therefore never outlive their My Music membership
///   anymore. Nothing is ever deleted silently, the startup migration
///   never re-adds intentionally removed tracks, and original audio files
///   are never touched.
/// - **File safety contract**: playlist operations only write reference
///   lists inside bentō's own persistence document. Original audio files are
///   never copied, moved, renamed, retagged, loaded for writing, or deleted.
///   Removing a playlist entry is NOT deleting the audio file.
/// - Store == nil (session-only behavior, e.g. a sick persistence
///   directory): playlists live purely in memory and mutations report
///   `.appliedSessionOnly`.
/// - **No misleading saves**: read-only mode never applies the change at
///   all (store contract); an explicit write failure reports through
///   `persistenceFailureMessage` and is reflected by `.notPersisted`.
///
@MainActor
public final class PlaylistsViewModel: ObservableObject {

    // MARK: - Outcomes

    /// Result of a playlist mutation. No UI path claims a change was saved
    /// unless this reports `.persisted`.
    public enum MutationOutcome: Equatable, Sendable {
        /// Change applied and atomically saved by the store.
        case persisted
        /// Nothing changed (duplicate additions with nothing new / unknown
        /// playlist id / no target refs).
        case unchanged
        /// The requested name is empty or whitespace-only; the operation was
        /// deliberately NOT performed (no save, no in-memory change).
        case invalidName
        /// The change was NOT saved. A human-readable reason is attached; the
        /// UI surfaces it via `persistenceFailureMessage`.
        case notPersisted(reason: String)
        /// Session-only mode (no store): the change is applied in memory but
        /// persists nothing by design.
        case appliedSessionOnly
    }

    /// Result of a playlist creation: reports BOTH the outcome and the new
    /// persistent identity (`nil` only when creation was rejected).
    public struct PlaylistCreationResult: Equatable, Sendable {
        public let playlistID: UUID?
        public let outcome: MutationOutcome

        public init(playlistID: UUID?, outcome: MutationOutcome) {
            self.playlistID = playlistID
            self.outcome = outcome
        }
    }

    // MARK: - State

    /// The one persistence document owner, shared with
    /// `MusicLibraryViewModel` and `CollectionsViewModel`. nil ⇒ session-only
    /// playlists (degraded mode; the app still works for this session).
    private let store: BentoLibraryStore?

    /// M6.1: the shared collection owner (optional coupling for the app's
    /// model graph). Used ONLY for (a) session-only My Music imports and
    /// (b) refreshing collection observers after an auto-import; all
    /// store-mode membership writing happens inside THIS class's own single
    /// document mutation, never through the collections layer.
    private weak var collections: CollectionsViewModel?

    /// Only used when `store == nil`. Kept in insertion order.
    private var sessionPlaylists: [PlaylistRecord] = []

    /// Observer signal for playlist changes (the array itself lives in the
    /// store document and is deliberately not mirrored).
    @Published public private(set) var playlistsVersion = 0

    /// Human-readable explanation of the last failed persistence attempt,
    /// displayed as an inline warning until dismissed or superseded.
    @Published public private(set) var persistenceFailureMessage: String?

    /// Called after a playlist deletion was APPLIED in memory (persisted,
    /// or an explicit save failure where the removal is already live for
    /// this session). NOT called in read-only mode or for unknown ids.
    /// The navigation layer uses it to replace a selected playlist view.
    public var onPlaylistDeleted: (@MainActor (UUID) -> Void)?

    /// Read-only safe mode explanation (store contract: nothing written,
    /// on-disk data preserved untouched).
    static let readOnlyFailureMessage =
        "bentō could not save this change: the library data is unreadable or comes from a newer app version. The data on disk stays untouched."

    // MARK: - Init

    /// Store must be the SAME instance the `MusicLibraryViewModel` and the
    /// `CollectionsViewModel` use, and must already be loaded (the library
    /// ViewModel loads in its own init). A nil store means session-only
    /// behavior (degraded persistence).
    ///
    /// The optional `collections` coupling (M6.1) wires the authoritative
    /// My Music import: in the app graph both VMs share the SAME store and
    /// the playlist layer performs membership imports through its own
    /// document mutations. Session-only playlists need the coupling to feed
    /// the in-memory collection membership.
    public init(store: BentoLibraryStore?, collections: CollectionsViewModel? = nil) {
        self.store = store
        self.collections = collections
    }

    // MARK: - Default naming

    /// Sensible default for the creation dialog.
    public static let defaultNewPlaylistName = "New Playlist"

    /// Normalizes a user-entered playlist name: trims leading/trailing
    /// whitespace (including newlines) and rejects empty results.
    public static func normalizedName(for raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Queries (read-through, no duplication)

    /// All persisted playlists, in the document's stored order (creation
    /// order). Reads directly from the store document.
    public var playlists: [PlaylistRecord] {
        store?.document.playlists ?? sessionPlaylists
    }

    public var playlistCount: Int { playlists.count }

    public func playlist(withID id: UUID) -> PlaylistRecord? {
        playlists.first { $0.id == id }
    }

    /// The stored references of one playlist in their SAVED order
    /// (unavailable entries included — they stay visible).
    public func trackRefs(of playlistID: UUID) -> [TrackRef] {
        playlist(withID: playlistID)?.trackRefs ?? []
    }

    /// Resolution of one playlist's stored references into display rows,
    /// reusing the Phase 3 `MyMusicResolver` logic verbatim (same rules as
    /// All My Music: exact `(sourceID, relativePath)` match, no fuzzy
    /// matching, unavailable references remain visible, no auto-deletion).
    public func rows(for playlistID: UUID, using library: MusicLibraryViewModel) -> [MyMusicRow] {
        guard let record = playlist(withID: playlistID) else { return [] }
        return MyMusicResolver.resolve(
            refs: record.trackRefs,
            tracksBySource: library.tracks,
            registeredSources: library.sources,
            retiredSources: library.retiredSourceRecords,
            scanStates: library.scanStates
        )
    }

    // MARK: - Lifecycle (create / rename / delete)

    /// Creates a new playlist and persists it immediately. The name is
    /// normalized (trimmed); empty or whitespace-only names are rejected
    /// with `.invalidName` and no record is created. Multiple playlists may
    /// share a display name — identity is the UUID.
    @discardableResult
    public func createPlaylist(named rawName: String) -> PlaylistCreationResult {
        guard let name = Self.normalizedName(for: rawName) else {
            return PlaylistCreationResult(playlistID: nil, outcome: .invalidName)
        }
        let record = PlaylistRecord(name: name)
        let result = persist(record)
        // The identity is only reported when the record ACTUALLY exists in
        // the working state (persisted / session-only / failed save where
        // the store already carries the change). Read-only mode guarantees
        // nothing was applied, so no id is reported.
        return PlaylistCreationResult(
            playlistID: result.applied ? record.id : nil,
            outcome: result.outcome
        )
    }

    /// Renames an existing playlist. The UUID, all track references and
    /// their order are preserved; only the display name changes.
    @discardableResult
    public func renamePlaylist(id: UUID, to rawName: String) -> MutationOutcome {
        guard var record = playlist(withID: id) else { return .unchanged }
        guard let name = Self.normalizedName(for: rawName) else { return .invalidName }
        guard name != record.name else { return .unchanged }
        record.name = name
        return persist(record, actionDescription: "The playlist was renamed").outcome
    }

    /// Deletes a playlist record. ONLY bentō's stored reference list is
    /// removed — the referenced audio files, My Music membership and all
    /// other playlists are never touched. Removing a playlist is NOT
    /// removing music.
    @discardableResult
    public func deletePlaylist(id: UUID) -> MutationOutcome {
        guard playlist(withID: id) != nil else { return .unchanged }

        guard let store else {
            sessionPlaylists.removeAll { $0.id == id }
            playlistsVersion += 1
            onPlaylistDeleted?(id)
            return .appliedSessionOnly
        }

        let outcome = store.mutate { document in
            document.playlists.removeAll { $0.id == id }
        }
        switch outcome {
        case .saved, .savedWithoutBackup:
            playlistsVersion += 1
            persistenceFailureMessage = nil
            onPlaylistDeleted?(id)
            return .persisted

        case .skippedReadOnly:
            persistenceFailureMessage = Self.readOnlyFailureMessage
            return .notPersisted(reason: "persistence is in read-only safe mode")

        case .failed(let reason):
            // The store's working copy already carries the removal, so the
            // navigation fallback must still happen — but we say honestly
            // that it was not saved to disk.
            playlistsVersion += 1
            persistenceFailureMessage =
                "The playlist was deleted in this session, but saving failed (\(reason)). It may reappear after you quit bentō."
            onPlaylistDeleted?(id)
            return .notPersisted(reason: reason)
        }
    }

    // MARK: - Membership (add / remove entries)

    /// Adds tracks (by stable refs) to a playlist, preserving the GIVEN
    /// order (the caller passes rows in displayed table order). Duplicate
    /// refs — within the batch or already in the playlist — are skipped;
    /// unaffected when the playlist already contains everything.
    ///
    /// M6.1: the playlist addition atomically imports missing references
    /// into My Music (see `addRefs(_:to:)`).
    @discardableResult
    public func addTracks(_ tracks: [Track], to playlistID: UUID) -> MutationOutcome {
        addRefs(tracks.compactMap(\.stableRef), to: playlistID)
    }

    /// Adds references to ONE playlist AND — authoritative-library rule
    /// (M6.1) — atomically to My Music: a playlist can only ever organize
    /// tracks that belong to All My Music.
    ///
    /// Semantics (implemented in ONE `store.mutate`):
    /// 1. Identify refs not already in the TARGET playlist (duplicates inside
    ///    the batch are also collapsed), preserving the requested order.
    /// 2. Append exactly those refs to the playlist (at the end).
    /// 3. Append any of them that are not yet My Music members to My Music
    ///    (at the end, requested order). Already-imported refs change
    ///    nothing there — no duplicate, no rewrite.
    /// 4. Persist BOTH membership changes through ONE document mutation:
    ///    the playlist entry and its My Music membership are never observable
    ///    separately on disk. Membership in OTHER playlists is untouched.
    ///
    /// Nothing new at all (every ref already a playlist member) reports
    /// `.unchanged` and does not write. Session-only mode applies both
    /// changes together in-memory. Original audio files are never touched.
    @discardableResult
    public func addRefs(_ refs: [TrackRef], to playlistID: UUID) -> MutationOutcome {
        guard let record = playlist(withID: playlistID) else { return .unchanged }

        // 1. Playlist additions: requested order, dedupe in-batch + target.
        var seenPlaylist = Set(record.trackRefs)
        var playlistAdditions: [TrackRef] = []
        for ref in refs where seenPlaylist.insert(ref).inserted {
            playlistAdditions.append(ref)
        }
        guard !playlistAdditions.isEmpty else { return .unchanged }

        // 2. My Music import set (only genuinely missing members), computed
        //    from the CURRENT membership before the mutation.
        let currentMembership = myMusicRefs
        var seenMusic = Set(currentMembership)
        var importAdditions: [TrackRef] = []
        for ref in playlistAdditions where seenMusic.insert(ref).inserted {
            importAdditions.append(ref)
        }

        var updated = record
        updated.trackRefs.append(contentsOf: playlistAdditions)

        guard let store else {
            // Session-only mode: both collection changes in one memory step.
            if let index = sessionPlaylists.firstIndex(where: { $0.id == playlistID }) {
                sessionPlaylists[index] = updated
            } else {
                sessionPlaylists.append(updated)
            }
            if !importAdditions.isEmpty {
                collections?.notePlaylistImported(importAdditions)
            }
            playlistsVersion += 1
            return .appliedSessionOnly
        }

        // 3. ONE mutation carries playlist membership AND My Music import —
        //    there is never a persisted intermediate state between them.
        let outcome = store.mutate { document in
            if let index = document.playlists.firstIndex(where: { $0.id == playlistID }) {
                document.playlists[index] = updated
            } else {
                document.playlists.append(updated)
            }
            var imported = Set(document.myMusic)
            for ref in playlistAdditions where imported.insert(ref).inserted {
                document.myMusic.append(ref)
            }
        }
        switch outcome {
        case .saved, .savedWithoutBackup:
            playlistsVersion += 1
            persistenceFailureMessage = nil
            collections?.notePlaylistImported(importAdditions)
            return .persisted

        case .skippedReadOnly:
            // Store contract: nothing applied in memory, nothing on disk.
            persistenceFailureMessage = Self.readOnlyFailureMessage
            return .notPersisted(reason: "persistence is in read-only safe mode")

        case .failed(let reason):
            // The store's working copy already carries BOTH changes (the
            // document mutation happens before the save attempt), so the
            // session state is live — but we say honestly that it was not
            // saved to disk and may be lost on quit.
            playlistsVersion += 1
            persistenceFailureMessage =
                "The playlist changed, but saving failed (\(reason)). The change may be lost when bentō quits."
            collections?.notePlaylistImported(importAdditions)
            return .notPersisted(reason: reason)
        }
    }

    /// The authoritative My Music membership the import checks against:
    /// store mode reads the shared document; session-only mode reads the
    /// coupled collection owner. With neither of the two (bare test
    /// fixtures), there is no membership representation to honor — imports
    /// stay empty.
    private var myMusicRefs: [TrackRef] {
        if let store { return store.document.myMusic }
        return collections?.myMusicRefs ?? []
    }

    /// Removes references from ONE playlist. Affects ONLY that playlist:
    /// My Music membership and other playlists are untouched, and the
    /// original audio file is never removed or modified. Refs that are not
    /// members are simply ignored; the order of the remaining entries is
    /// preserved.
    @discardableResult
    public func removeTracks(_ tracks: [Track], from playlistID: UUID) -> MutationOutcome {
        removeRefs(tracks.compactMap(\.stableRef), from: playlistID)
    }

    /// See `removeTracks(_:from:)`; works for available AND unavailable
    /// playlist entries (membership is by ref).
    @discardableResult
    public func removeRefs(_ refs: [TrackRef], from playlistID: UUID) -> MutationOutcome {
        guard var record = playlist(withID: playlistID) else { return .unchanged }

        let removed = Set(refs)
        guard !removed.isEmpty,
              record.trackRefs.contains(where: { removed.contains($0) })
        else { return .unchanged }
        record.trackRefs = record.trackRefs.filter { !removed.contains($0) }
        return persist(record).outcome
    }

    /// Clears the surfaced persistence warning after the user acknowledged it.
    public func clearPersistenceFailure() {
        persistenceFailureMessage = nil
    }

    // MARK: - M6.2: cascading-removal support (collections-layer hooks)

    /// M6.2: observer refresh AFTER the collections layer removed playlist
    /// entries through its OWN store mutation (confirmed cascading removal).
    /// The document mutation happened elsewhere (single-writer contract);
    /// only the observation counter advances so playlist views re-render the
    /// authoritative state. No persistence, no session state to mirror.
    func noteExternalPlaylistMembershipChange() {
        playlistsVersion += 1
    }

    /// M6.2 session-only support for the confirmed cascade: removes refs
    /// from ALL session playlists in memory (store-mode cascades apply the
    /// playlist changes inside the collections layer's own document
    /// mutation instead). Returns whether anything changed; the observer
    /// counter advances only when it did.
    func removeRefsFromSessionPlaylists(_ refs: [TrackRef]) -> Bool {
        let removed = Set(refs)
        var changed = false
        for index in sessionPlaylists.indices {
            let current = sessionPlaylists[index].trackRefs
            let remaining = current.filter { !removed.contains($0) }
            if remaining.count != current.count {
                sessionPlaylists[index].trackRefs = remaining
                changed = true
            }
        }
        if changed { playlistsVersion += 1 }
        return changed
    }

    /// M6.4 session-only support for the EXPLICIT, confirmed source removal
    /// cascade: removes every session-playlist entry whose reference belongs
    /// to the removed source, in memory. The records themselves (including
    /// now-empty ones) survive. Returns whether anything changed; the
    /// observer counter advances only when it did.
    func removeSessionReferences(fromSource sourceID: UUID) -> Bool {
        var changed = false
        for index in sessionPlaylists.indices {
            let current = sessionPlaylists[index].trackRefs
            let remaining = current.filter { $0.sourceID != sourceID }
            if remaining.count != current.count {
                sessionPlaylists[index].trackRefs = remaining
                changed = true
            }
        }
        if changed { playlistsVersion += 1 }
        return changed
    }

    // MARK: - Plumbing

    /// Applies one playlist record change and persists it immediately.
    /// Session-only mode falls back to in-memory replacement. Returns whether
    /// the record is LIVE in the working state (true also for an explicit
    /// save failure, which the store has already applied in memory) — and
    /// the outcome the UI must surface.
    @discardableResult
    private func persist(_ record: PlaylistRecord,
                         actionDescription: String = "The playlist changed")
        -> (applied: Bool, outcome: MutationOutcome) {
        guard let store else {
            if let index = sessionPlaylists.firstIndex(where: { $0.id == record.id }) {
                sessionPlaylists[index] = record
            } else {
                sessionPlaylists.append(record)
            }
            playlistsVersion += 1
            return (true, .appliedSessionOnly)
        }

        let outcome = store.mutate { document in
            if let index = document.playlists.firstIndex(where: { $0.id == record.id }) {
                document.playlists[index] = record
            } else {
                document.playlists.append(record)
            }
        }
        switch outcome {
        case .saved, .savedWithoutBackup:
            playlistsVersion += 1
            persistenceFailureMessage = nil
            return (true, .persisted)

        case .skippedReadOnly:
            // Store contract: nothing applied in memory, nothing on disk.
            persistenceFailureMessage = Self.readOnlyFailureMessage
            return (false, .notPersisted(reason: "persistence is in read-only safe mode"))

        case .failed(let reason):
            // The store's working copy already carries the change, so the
            // session state is live — but we say honestly that it was not
            // saved to disk and may be lost on quit.
            playlistsVersion += 1
            persistenceFailureMessage =
                "\(actionDescription), but saving failed (\(reason)). The change may be lost when bentō quits."
            return (true, .notPersisted(reason: reason))
        }
    }
}
