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
