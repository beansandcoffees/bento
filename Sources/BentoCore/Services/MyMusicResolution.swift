import Foundation
import CryptoKit

/// Resolution outcome of one persisted My-Music reference (M5 Phase 3).
///
/// The categories deliberately distinguish *why* a reference could not be
/// resolved, because "unavailable" is a different concept from "not part of
/// My Music": an unresolvable reference KEEPS its membership until the user
/// removes it.
public enum MyMusicResolution: Hashable, Sendable {
    /// Resolved to a currently scanned `Track`.
    case available
    /// The source is registered and scanned, but the referenced file no longer
    /// exists under its recorded relative path (moved, renamed, deleted).
    case fileMissing
    /// The source is registered but currently not readable (offline volume,
    /// failed scan) — resolution might succeed again after a rescan.
    case sourceOffline
    /// The source was explicitly removed; its record is retired (identity
    /// kept) and will resolve again if the same folder is re-added.
    case sourceRemoved
    /// Defensive fallback: the reference points at a source that is neither
    /// registered nor retired.
    case unknownSource
}

/// One row of the "All My Music" table: a persisted reference mapped to e
/// either the currently scanned `Track` (available) or a safe placeholder
/// row built from the persisted reference itself (unavailable).
///
/// `identity` rules:
/// - Available rows carry the runtime `Track.id` of the resolved object so
///   selection, the playing indicator and playback queue mapping stay in sync
///   with the source table.
/// - Unavailable rows get a deterministic display id derived from the
///   reference, so repeated sweeps of the resolver do not churn row
///   identity (selection and AppKit row mapping stay stable).
public struct MyMusicRow: TrackDisplayRow, Sendable {
    public let id: UUID
    /// The persisted reference this row represents (the membership identity).
    public let ref: TrackRef
    /// Currently scanned track; nil ⇒ unavailable.
    public let track: Track?
    public let resolution: MyMusicResolution
    /// Display name of the owning source (registered or retired), if known.
    public let sourceName: String?

    public init(id: UUID, ref: TrackRef, track: Track?, resolution: MyMusicResolution, sourceName: String?) {
        self.id = id
        self.ref = ref
        self.track = track
        self.resolution = resolution
        self.sourceName = sourceName
    }

    public var displayTitle: String { track?.displayTitle ?? ref.fallbackFilename }
    public var artist: String? { track?.artist }
    public var album: String? { track?.album }
    public var durationText: String { track?.durationText ?? "—" }
    public var knownDuration: Double? { track?.duration }
    public var stableRef: TrackRef? { ref }
    public var isAvailableForDisplay: Bool { track != nil }
    public var artworkFileURL: URL? { track?.fileURL }

    public var availabilityDescription: String? {
        guard track == nil else { return nil }
        let source = sourceName ?? ""
        switch resolution {
        case .available:
            return nil
        case .fileMissing:
            let owner = source.isEmpty ? "" : " of “\(source)”"
            return "The file could not be found in the latest scan of its source\(owner). It may have been moved, renamed, or deleted from disk."
        case .sourceOffline:
            let owner = source.isEmpty ? "Its source" : "The source “\(source)”"
            return "\(owner) is currently not available. Reconnect the volume or rescan the source."
        case .sourceRemoved:
            let owner = source.isEmpty ? "Its source" : "The source “\(source)”"
            return "\(owner) was removed from bentō. The original files were never touched; the membership stays until you remove it."
        case .unknownSource:
            return "The source of this reference is not registered anymore."
        }
    }
}

// MARK: - Pure resolver

/// Pure, deterministic resolution of persisted My-Music references against
/// the current scan state (no filesystem access, no fuzzy matching).
///
/// Matching rule: a reference resolves ONLY to a scanned track carrying the
/// exact same `stableRef` (`sourceID` + `relativePath`). Anything else stays
/// visible as an unavailable row — membership is never deleted here.
public enum MyMusicResolver {

    /// Resolves `refs` (in their stored, insertion order) into display rows.
    ///
    /// - Parameters:
    ///   - refs: persisted membership, already in the user's insertion order.
    ///   - tracksBySource: currently scanned tracks per source id.
    ///   - registeredSources: sources on the active registered list.
    ///   - retiredSources: records of explicitly removed sources (kept for
    ///     orphan resolution).
    ///   - scanStates: per-source scan lifecycle states for honest fallbacks.
    public static func resolve(
        refs: [TrackRef],
        tracksBySource: [UUID: [Track]],
        registeredSources: [MusicSource],
        retiredSources: [SourceRecord],
        scanStates: [UUID: ScanState]
    ) -> [MyMusicRow] {
        refs.map { ref in
            let sourceName = displayName(
                for: ref.sourceID,
                registeredSources: registeredSources,
                retiredSources: retiredSources
            )

            if let track = tracksBySource[ref.sourceID]?.first(where: { $0.stableRef == ref }) {
                return MyMusicRow(
                    id: track.id, ref: ref, track: track,
                    resolution: .available, sourceName: sourceName
                )
            }

            let resolution: MyMusicResolution
            if registeredSources.contains(where: { $0.id == ref.sourceID }) {
                switch scanStates[ref.sourceID] {
                case .unavailable, .failed:
                    resolution = .sourceOffline
                default:
                    resolution = .fileMissing
                }
            } else if retiredSources.contains(where: { $0.id == ref.sourceID }) {
                resolution = .sourceRemoved
            } else {
                resolution = .unknownSource
            }

            return MyMusicRow(
                id: placeholderID(for: ref), ref: ref, track: nil,
                resolution: resolution, sourceName: sourceName
            )
        }
    }

    /// Deterministic row identity for unavailable rows (collected from the
    /// persisted reference, not from runtime state).
    static func placeholderID(for ref: TrackRef) -> UUID {
        let input = Data("\(ref.sourceID.uuidString)/\(ref.relativePath)".utf8)
        let digest = Array(SHA256.hash(data: input).prefix(16))
        // Shape the digest as a valid v4-shaped UUID (internal identity only).
        var bytes = digest
        bytes[6] = (digest[6] & 0x0F) | 0x40
        bytes[8] = (digest[8] & 0x3F) | 0x80
        return UUID(uuid:
            (bytes[0], bytes[1], bytes[2], bytes[3],
             bytes[4], bytes[5], bytes[6], bytes[7],
             bytes[8], bytes[9], bytes[10], bytes[11],
             bytes[12], bytes[13], bytes[14], bytes[15])
        )
    }

    /// Source display name for fallback texts, from the registered list first,
    /// then the retired list (removed sources keep usable identity records).
    static func displayName(
        for sourceID: UUID,
        registeredSources: [MusicSource],
        retiredSources: [SourceRecord]
    ) -> String? {
        if let source = registeredSources.first(where: { $0.id == sourceID }) {
            return source.name
        }
        if let retired = retiredSources.first(where: { $0.id == sourceID }) {
            return retired.url.lastPathComponent
        }
        return nil
    }
}

// MARK: - TrackRef display fallback

extension TrackRef {
    /// Safe display fallback built only from persisted reference data (used
    /// when the current metadata cannot be read because the file is missing).
    var fallbackFilename: String {
        let filename = (relativePath as NSString).lastPathComponent
        let base = (filename as NSString).deletingPathExtension
        return base.isEmpty ? filename : base
    }
}

// MARK: - Context menu planning (pure, unit-testable)

/// Pure decision about which My-Music context menu items are offered for a
/// given set of target rows (M5 Phase 3, reshaped by M6.2). The platform
/// delivers the target set (clicked row / click-row-inside-selection /
/// empty area — verified on this OS version with an in-process synthetic-
/// event probe); this planner then decides item visibility per the product
/// rules:
///
/// - no targets ⇒ no items at all (header / empty area clicks can never
///   modify membership)
/// - ONE target ⇒ membership decides: non-member "Add to My Music" or
///   member "Remove from My Music" — never both, never a redundant add
///   for something already in My Music
/// - MULTIPLE targets (M6.2) ⇒ ONLY the batch import, offered when at
///   least one selected track is genuinely new, labeled with the accurate
///   count after duplicate-TrackRef removal, membership exclusion and
///   identity-less-row exclusion. Batch "Remove from My Music" and
///   cascading removals through the context menu are NOT offered; playlist
///   batch actions are likewise out (the view gates them on single targets).
public struct MyMusicMenuPlan: Equatable, Sendable {
    /// true ⇒ the Add action is offered; the label is in `addLabel`.
    public let offersAdd: Bool
    /// Menu label of the Add action (nil ⇒ not offered). Single targets keep
    /// the plain "Add to My Music"; multi-selections report the accurate
    /// new-songs count ("Add 3 New Songs to My Music").
    public let addLabel: String?
    public let offersRemove: Bool
    /// M6.2: number of genuinely NEW TrackRefs among the targets (deduped,
    /// members and identity-less rows excluded) — the displayed import count.
    public let newSongsCount: Int

    public init(offersAdd: Bool, addLabel: String? = nil,
                offersRemove: Bool, newSongsCount: Int = 0) {
        self.offersAdd = offersAdd
        self.addLabel = addLabel
        self.offersRemove = offersRemove
        self.newSongsCount = newSongsCount
    }
}

public enum MyMusicMenuPlanner {
    /// `refs[i]` is the stable ref of target row *i* (nil ⇒ identity-less
    /// row) and `memberFlags[i]` describes whether that row is currently a
    /// My Music member; both arrays describe the SAME rows in the same
    /// order. Empty input (empty area / header) yields no items.
    public static func plan(
        refs: [TrackRef?],
        memberFlags: [Bool],
        allowsAdding: Bool,
        allowsRemoving: Bool
    ) -> MyMusicMenuPlan {
        guard refs.count == memberFlags.count, !memberFlags.isEmpty else {
            return MyMusicMenuPlan(offersAdd: false, offersRemove: false)
        }

        // Genuinely new import set: dedupe across the batch, skip members
        // AND identity-less rows (they cannot be imported by ref at all).
        var seen = Set<TrackRef>()
        var newCount = 0
        for (index, flag) in memberFlags.enumerated() where !flag {
            if let ref = refs[index], seen.insert(ref).inserted {
                newCount += 1
            }
        }

        let hasMember = memberFlags.contains(true)
        let hasNonMember = memberFlags.contains(false)

        if memberFlags.count == 1 {
            let offersAdd = allowsAdding && hasNonMember
            return MyMusicMenuPlan(
                offersAdd: offersAdd,
                addLabel: offersAdd ? "Add to My Music" : nil,
                offersRemove: allowsRemoving && hasMember,
                newSongsCount: newCount
            )
        }

        // M6.2 multi-selection rules: the counted batch import only.
        // No batch remove, no cascading removal, no playlist batch actions.
        let offersAdd = allowsAdding && newCount > 0
        let label: String? = offersAdd
            ? "Add \(newCount) New Song\(newCount == 1 ? "" : "s") to My Music"
            : nil
        return MyMusicMenuPlan(
            offersAdd: offersAdd,
            addLabel: label,
            offersRemove: false,
            newSongsCount: newCount
        )
    }
}

// MARK: - Playlist destination filtering (pure, M6.2)

/// Pure computation of the eligible "Add to Playlist" destinations for a
/// delivered target set (M6.2 context menu).
///
/// Filtering rule: a playlist appears ONLY when it does not already contain
/// ANY of the target TrackRefs. Membership is matched by stable TrackRef
/// identity — two playlists can share a track, and that track must then not
/// be offered for either. The currently viewed playlist is never its own
/// destination (`excluding`). An empty ref set (nothing selected or
/// identity-less targets only) yields NO destinations — the "Add to
/// Playlist" submenu is omitted entirely rather than offering noise.
public enum PlaylistDestinationFilter {
    public static func eligible(
        for refs: [TrackRef],
        in playlists: [PlaylistRecord],
        excluding excludedID: UUID?
    ) -> [PlaylistRecord] {
        guard !refs.isEmpty else { return [] }
        let targetRefs = Set(refs)
        return playlists.filter { record in
            record.id != excludedID
                && !record.trackRefs.contains(where: targetRefs.contains)
        }
    }
}
