import Foundation

/// M5 Phase 3: owns all "My Music" membership operations for bentō.
///
/// Architecture rules:
/// - **One authoritative membership state**: the `myMusic` array inside the
///   shared `BentoLibraryStore` document. This class does NOT duplicate that
///   document — `myMusicRefs` reads straight through to
///   `store.document.myMusic`, and every mutation runs through
///   `store.mutate`, so the change and its atomic save always happen
///   together (no debounce, no second JSON file or database).
/// - **Membership is based on the stable `TrackRef` identity**
///   (`sourceID`, `relativePath`) — never on the per-scan runtime `Track.id`.
/// - **Insertion order is preserved**; re-adding an existing member does not
///   create duplicates (`.unchanged` outcome).
/// - **File safety contract**: adding/removing membership only writes the
///   reference list inside bentō's own persistence document. Original audio
///   files are never copied, moved, renamed, retagged, loaded for writing, or
///   deleted.
/// - Store == nil (session-only mode, as in M4/callback tests): membership
///   lives purely in memory and mutations report `.appliedSessionOnly`.
/// - **M6.2 confirmed cascade**: the user-facing "Remove from My Music"
///   action (ALWAYS behind a confirmation dialog) removes membership AND
///   every containing playlist's entries in ONE shared-document mutation
///   (`removeFromMyMusicEverywhere`). The membership-only removal stays
///   an internal/existing-API primitive without a menu path.
/// - **No misleading saves**: read-only mode never applies the change at all
///   (store contract); an explicit write failure reports through
///   `persistenceFailureMessage` and is reflected by `.notPersisted`.
@MainActor
public final class CollectionsViewModel: ObservableObject {

    // MARK: - Outcomes

    /// Result of a membership mutation. No UI path claims a change was saved
    /// unless this reports `.persisted`.
    public enum MutationOutcome: Equatable, Sendable {
        /// Change applied and atomically saved by the store.
        case persisted
        /// Nothing changed (all targets were already members / no member
        /// among the targets / empty request).
        case unchanged
        /// The change was NOT saved. A human-readable reason is attached; the
        /// UI surfaces it via `persistenceFailureMessage`.
        case notPersisted(reason: String)
        /// Session-only mode (no store): the change is applied in memory but
        /// persists nothing by design.
        case appliedSessionOnly
    }

    // MARK: - State

    /// The one persistence document owner, shared with `MusicLibraryViewModel`.
    /// nil ⇒ session-only membership (M4-style behavior).
    private let store: BentoLibraryStore?

    /// Only used when `store == nil`. Kept in insertion order.
    private var sessionMembership: [TrackRef] = []

    /// Observer signal for membership changes (the array itself lives in the
    /// store document and is deliberately not mirrored).
    @Published public private(set) var membershipVersion = 0

    /// Human-readable explanation of the last failed persistence attempt,
    /// displayed as an inline warning until dismissed or superseded.
    @Published public private(set) var persistenceFailureMessage: String?

    /// Read-only safe mode explanation (store contract: nothing written,
    /// on-disk data preserved untouched).
    static let readOnlyFailureMessage =
        "bentō could not save this change: the library data is unreadable or comes from a newer app version. The data on disk stays untouched."

    // MARK: - Init

    /// Store must be the SAME instance the `MusicLibraryViewModel` uses, and
    /// must already be loaded (the library ViewModel loads in its own init —
    /// both are created back-to-back in `ContentView`).
    public init(store: BentoLibraryStore?) {
        self.store = store
    }

    // MARK: - M6.2: playlist-layer coupling (cascading removal)

    /// M6.2: the shared playlist owner — `AppModel` wires this to the SAME
    /// `PlaylistsViewModel` that shares this VM's store. Used ONLY for (a)
    /// refreshing the playlist observers after a confirmed cascading removal
    /// applied playlist changes INSIDE this VM's own store mutation and (b)
    /// session-only removals across the session playlists. Weak by design —
    /// no reference cycle. Optional: bare fixtures (neither wearing the
    /// coupling) degrade the cascade to the membership-only removal.
    public weak var playlists: PlaylistsViewModel?

    // MARK: - Queries (read-through, no duplication)

    /// The persisted membership in the user's insertion order. Reads directly
    /// from the store document — there is no second authoritative copy.
    public var myMusicRefs: [TrackRef] {
        store?.document.myMusic ?? sessionMembership
    }

    public var myMusicCount: Int { myMusicRefs.count }

    /// Membership check by stable reference (never by runtime `Track.id`).
    public func isMember(_ ref: TrackRef) -> Bool {
        myMusicRefs.contains(ref)
    }

    /// Membership check for a scanned track via its `stableRef`.
    public func isMember(_ track: Track) -> Bool {
        track.stableRef.map(isMember) ?? false
    }

    /// Convenience resolution for the "All My Music" table: maps the current
    /// membership (insertion order) against the library's scan state.
    public func myMusicRows(using library: MusicLibraryViewModel) -> [MyMusicRow] {
        MyMusicResolver.resolve(
            refs: myMusicRefs,
            tracksBySource: library.tracks,
            registeredSources: library.sources,
            retiredSources: library.retiredSourceRecords,
            scanStates: library.scanStates
        )
    }

    // MARK: - Mutations

    /// Adds tracks (by stable refs, preserving the given order). Duplicates —
    /// within the batch or against existing membership — are skipped.
    @discardableResult
    public func addToMyMusic(_ tracks: [Track]) -> MutationOutcome {
        addToMyMusic(refs: tracks.compactMap(\.stableRef))
    }

    /// See `addToMyMusic(_ tracks:)`; nil-`stableRef` entries are harmless.
    @discardableResult
    public func addToMyMusic(refs: [TrackRef]) -> MutationOutcome {
        perform(.add(refs))
    }

    /// Removes tracks (by stable refs) from the collection.
    @discardableResult
    public func removeFromMyMusic(_ tracks: [Track]) -> MutationOutcome {
        removeFromMyMusic(refs: tracks.compactMap(\.stableRef))
    }

    /// Removes references (works for available AND unavailable members).
    /// Refs that are not members are simply ignored; only bentō's stored
    /// references change — original audio files are never touched.
    @discardableResult
    public func removeFromMyMusic(refs: [TrackRef]) -> MutationOutcome {
        perform(.remove(refs))
    }

    // MARK: - M6.4: explicit source-removal cascade sync

    /// Synchronizes the membership layer with an EXPLICIT, confirmed source
    /// removal whose document mutation was performed by the source layer
    /// (`MusicLibraryViewModel.removeSource` — single-writer contract). The
    /// removal mutation already deleted every My Music ref and playlist
    /// entry of that source ON DISK's working copy; this method:
    ///
    /// - Store mode, successful save: refreshes the membership and playlist
    ///   observers so every view re-renders the authoritative state, clears
    ///   stale persistence warnings, and reports success.
    /// - Store mode, save failure: the store's working copy already carries
    ///   the removal (visible in this session); observers refresh and the
    ///   message says honestly that the change was NOT saved to disk.
    /// - Store mode, read-only safe mode: the store applied NOTHING (no
    ///   session removal of membership possible — the removal path reported
    ///   `.skippedReadOnly`); the existing warning is surfaced, no observer
    ///   churn.
    /// - Session-only mode (`persistedOutcome == nil`): the membership AND
    ///   the session playlists are actually cleaned in memory.
    ///
    /// Returns whether membership actually changed (never claims a saved
    /// change unless one really happened).
    @discardableResult
    public func applySourceRemovalCascade(
        of removedSourceID: UUID,
        persistedOutcome: BentoLibraryStore.SaveResult?
    ) -> Bool {
        guard store != nil else {
            // Session-only mode: clean the in-memory membership and the
            // session playlists of that source (nothing to persist).
            let before = sessionMembership.count
            sessionMembership.removeAll { $0.sourceID == removedSourceID }
            let changed = sessionMembership.count != before
            if changed { membershipVersion += 1 }
            _ = playlists?.removeSessionReferences(fromSource: removedSourceID)
            return changed
        }

        switch persistedOutcome {
        case .saved, .savedWithoutBackup:
            membershipVersion += 1
            persistenceFailureMessage = nil
            playlists?.noteExternalPlaylistMembershipChange()
            return true

        case .skippedReadOnly:
            // Store contract: nothing applied in memory, nothing on disk.
            persistenceFailureMessage = Self.readOnlyFailureMessage
            return false

        case .failed(let reason):
            // The store's working copy already carries the whole cascade,
            // so the session state is live — but we say honestly that it
            // was not saved to disk and may come back after a restart.
            membershipVersion += 1
            playlists?.noteExternalPlaylistMembershipChange()
            persistenceFailureMessage =
                "Your collection changed, but saving failed (\(reason)). The change may be lost when bentō quits."
            return true

        case nil:
            // Defensive: a store-mode removal always hands an outcome over;
            // nothing to claim or refresh here.
            return false
        }
    }

    // MARK: - M6.2: confirmed cascading removal

    /// M6.2 confirmed removal: takes references out of My Music AND out of
    /// every playlist that contains them — in ONE `store.mutate` operation.
    /// The UI must ALWAYS run this behind its confirmation dialog (the
    /// dialog explains the playlist cascade); the plain membership-only
    /// `removeFromMyMusic` has no context-menu path anymore.
    ///
    /// Store mode semantics:
    /// - ONE document mutation carries the removal on BOTH sides of the
    ///   authoritative-library relationship; there is never an observable
    ///   persisted state where playlist entries outlive their My Music
    ///   membership (the M6.1 transitional exception is closed here).
    /// - Playlist IDs, names, creation dates and relative entry order are
    ///   preserved; non-related playlists and tracks are untouched.
    /// - Unrelated references (including currently unavailable members) stay
    ///   exactly where they are. Nothing beside the given refs is removed.
    /// - Original audio files are never touched; the source registration is
    ///   also untouched (membership ≠ source management).
    ///
    /// Session-only mode: membership and all session playlists change
    /// together in memory (`.appliedSessionOnly`). Read-only safe mode
    /// applies NOTHING (store contract) and reports `.notPersisted` with the
    /// read-only explanation; an explicit save failure keeps the applied
    /// in-memory state visible AND says honestly that it was not saved.
    @discardableResult
    public func removeFromMyMusicEverywhere(refs: [TrackRef]) -> MutationOutcome {
        let removed = Set(refs)
        guard !removed.isEmpty else { return .unchanged }

        guard let store else {
            // Session-only mode: the membership and all session playlists
            // change together in one memory step (nothing to persist).
            let membership = perform(.remove(refs))
            let playlistChanged = playlists?.removeRefsFromSessionPlaylists(refs) ?? false
            switch (membership, playlistChanged) {
            case (.unchanged, false):
                return .unchanged
            default:
                return .appliedSessionOnly
            }
        }

        // No-op guard BEFORE the mutation: no target ref is a member
        // anywhere (neither in My Music nor in any playlist) — nothing to
        // change, no write, no observer churn.
        let musicHolds = store.document.myMusic.contains { removed.contains($0) }
        let playlistsHold = store.document.playlists.contains { record in
            record.trackRefs.contains { removed.contains($0) }
        }
        guard musicHolds || playlistsHold else { return .unchanged }

        // THE one mutation: My Music membership and every containing
        // playlist's entries are removed together — partial persistence of
        // only one side of the relationship is impossible by construction.
        let outcome = store.mutate { document in
            document.myMusic.removeAll { removed.contains($0) }
            for index in document.playlists.indices {
                document.playlists[index].trackRefs.removeAll { removed.contains($0) }
            }
        }
        switch outcome {
        case .saved, .savedWithoutBackup:
            membershipVersion += 1
            persistenceFailureMessage = nil
            // The document playlist records changed inside THIS mutation —
            // the playlist layer needs the observer refresh only.
            playlists?.noteExternalPlaylistMembershipChange()
            return .persisted

        case .skippedReadOnly:
            // Store contract: nothing applied in memory, nothing on disk.
            persistenceFailureMessage = Self.readOnlyFailureMessage
            return .notPersisted(reason: "persistence is in read-only safe mode")

        case .failed(let reason):
            // The store's working copy already carries BOTH removals, so
            // the session state is live — but we say honestly that it was
            // not saved to disk and may be lost on quit.
            membershipVersion += 1
            playlists?.noteExternalPlaylistMembershipChange()
            persistenceFailureMessage =
                "Your collection changed, but saving failed (\(reason)). The change may be lost when bentō quits."
            return .notPersisted(reason: reason)
        }
    }

    // MARK: - M6.1: Playlist-layer import hooks

    /// M6.1 Authoritative-library integration: the playlist layer turns
    /// playlist references into My Music members — either WITHIN its own
    /// single store mutation (store mode, write-through into the document)
    /// or into the in-memory membership (session-only mode). So the
    /// collection observers and the session membership stay correct, the
    /// playlist layer reports the import via this method AFTER the change
    /// was applied (never after `.skippedReadOnly`).
    ///
    /// Store mode: nothing more is written here (the document lives in the
    /// shared store); only the observer counter reflects the import.
    /// Session-only mode: the references are appended to the in-memory
    /// membership (duplicate-free, requested order preserved).
    public func notePlaylistImported(_ refs: [TrackRef]) {
        guard !refs.isEmpty else { return }
        if store != nil {
            membershipVersion += 1
            return
        }
        var seen = Set(sessionMembership)
        var addedAny = false
        for ref in refs where seen.insert(ref).inserted {
            sessionMembership.append(ref)
            addedAny = true
        }
        if addedAny {
            membershipVersion += 1
        }
    }

    /// Clears the surfaced persistence warning after the user acknowledged it.
    public func clearPersistenceFailure() {
        persistenceFailureMessage = nil
    }

    // MARK: - Plumbing

    enum MembershipChange {
        case add([TrackRef])
        case remove([TrackRef])
    }

    @discardableResult
    private func perform(_ change: MembershipChange) -> MutationOutcome {
        let current = myMusicRefs
        var target = current

        switch change {
        case .add(let additions):
            // Preserve insertion order (first occurrence wins), no duplicates.
            var seen = Set(current)
            var ordered: [TrackRef] = []
            for ref in additions where seen.insert(ref).inserted {
                ordered.append(ref)
            }
            guard !ordered.isEmpty else { return .unchanged }
            target.append(contentsOf: ordered)

        case .remove(let refs):
            let removed = Set(refs)
            guard !removed.isEmpty,
                  current.contains(where: { removed.contains($0) })
            else { return .unchanged }
            target = current.filter { !removed.contains($0) }
        }

        // Session-only mode: no persistence configured (M4-style behavior).
        guard let store else {
            sessionMembership = target
            membershipVersion += 1
            return .appliedSessionOnly
        }

        let outcome = store.mutate { $0.myMusic = target }
        switch outcome {
        case .saved, .savedWithoutBackup:
            membershipVersion += 1
            persistenceFailureMessage = nil
            return .persisted

        case .skippedReadOnly:
            // Store contract: nothing applied in memory, nothing on disk.
            persistenceFailureMessage = Self.readOnlyFailureMessage
            return .notPersisted(reason: "persistence is in read-only safe mode")

        case .failed(let reason):
            // The store's working copy already carries the change, but the
            // write failed. Keep the in-session membership visible AND say
            // honestly that it was not saved to disk.
            membershipVersion += 1
            persistenceFailureMessage =
                "Your collection changed, but saving failed (\(reason)). The change may be lost when bentō quits."
            return .notPersisted(reason: reason)
        }
    }
}
