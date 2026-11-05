import Foundation

/// M6.1: pure, deterministic schema migration for the persisted library
/// document ("authoritative library").
///
/// Product hierarchy: Music Sources → All My Music (authoritative curated
/// collection) → Playlists (organize references to tracks that BELONG to
/// All My Music). M5 documents may violate that rule: a playlist could hold
/// references the user never imported into My Music. The v1 → v2 migration
/// repairs those documents ONCE so the invariant holds for every v2 document:
///
/// **Playlist membership must be a subset of All My Music membership.**
///
/// Migration rules (all verified by `LibraryMigrationTests`):
/// - For every playlist, in stored playlist order, its TrackRefs are
///   inspected in stored track order; references missing from My Music are
///   appended at the END of My Music, exactly once.
/// - The EXISTING My Music ordering is never reordered or rewritten.
/// - Every playlist keeps its UUID, name, creation date and stored track
///   order; only duplicated references (if any) are collapsed, always
///   keeping the first occurrence. Membership is never REWRITTEN unless a
///   real duplicate requires it.
/// - ALL references survive — including currently unresolvable ones
///   (file missing, source offline, source retired/unknown): the migration
///   is pure data work over persisted TrackRef identity, contains NO
///   filesystem access and does not depend on any source being reachable.
/// - Stable TrackRef identity (`sourceID` + `relativePath`) is never
///   recomputed or transformed — references are moved, never rebuilt.
/// - Original audio files are never copied, moved, renamed, retagged or
///   deleted; only bentō's own JSON document changes.
///
/// Exactly-once semantics: the schema version of a successfully migrated
/// document IS the marker — `migrate` refuses to run again on a document
/// that already carries `currentSchemaVersion` (or any non-upgradable
/// version) and returns it unchanged. A track the user later intentionally
/// removes from My Music therefore can never be silently reintroduced from
/// a stale playlist at some subsequent launch.
public enum LibraryMigration {

    /// True when the document is a valid older version this migrator can
    /// upgrade to `LibraryDocument.currentSchemaVersion`. The guard makes
    /// the migration an exact once-per-document operation.
    public static func needsMigration(_ document: LibraryDocument) -> Bool {
        document.schemaVersion >= 1
            && document.schemaVersion < LibraryDocument.currentSchemaVersion
    }

    /// Upgrades a valid older-version document to the current schema
    /// (currently v1 → invariants of v2). Documents already at the current
    /// version are returned UNCHANGED — never migrated again.
    public static func migrate(_ document: LibraryDocument) -> LibraryDocument {
        guard needsMigration(document) else { return document }

        var upgraded = document

        // 1. Collect playlist-only references once, in the deterministic
        //    playlist-then-track stored order, appended to the END of
        //    My Music. Existing members are skipped (no duplicates).
        var members = Set(upgraded.myMusic)
        var appended: [TrackRef] = []
        for playlist in upgraded.playlists {
            for ref in playlist.trackRefs where !members.contains(ref) {
                members.insert(ref)
                appended.append(ref)
            }
        }
        upgraded.myMusic.append(contentsOf: appended)

        // 2. Defensive normalization without changing schema semantics:
        //    duplicate memberships collapse to the first occurrence, stored
        //    order of all remaining entries is kept untouched.
        upgraded = normalized(upgraded)

        // 3. The version bump is the "exactly once" marker for the store.
        upgraded.schemaVersion = LibraryDocument.currentSchemaVersion
        return upgraded
    }

    /// Invariant normalization of an ALREADY-CURRENT document: duplicate
    /// memberships are collapsed to the first occurrence (stored order kept).
    /// This can only ever REMOVE redundant entries — it never reorders and
    /// never moves membership across arrays. Used defensively on every store
    /// mutation so duplicate memberships can never become persisted state.
    public static func normalized(_ document: LibraryDocument) -> LibraryDocument {
        var normalized = document

        var seenMusic = Set<TrackRef>()
        normalized.myMusic.removeAll { !seenMusic.insert($0).inserted }

        for index in normalized.playlists.indices {
            var seenRefs = Set<TrackRef>()
            normalized.playlists[index].trackRefs.removeAll { !seenRefs.insert($0).inserted }
        }

        return normalized
    }
}
