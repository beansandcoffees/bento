import Foundation

/// Temporary session playback queue built from a snapshot of discovered
/// tracks (M3). Pure logic — deliberately free of AVFoundation so navigation,
/// error skipping and source-removal behavior are unit-testable in isolation.
///
/// The queue is a *snapshot*: a new explicit playback request replaces it.
/// Plain library interactions (switching sources, rescanning) never touch the
/// queue; rescans therefore do not interrupt the running track (M3 scope).
/// Live synchronization with evolving scan results is a future feature and
/// is not implemented here.
///
/// Termination guarantee: navigation only ever moves `currentIndex` forward
/// (no wrap-around) while Repeat is off, so automatic error-skipping
/// eventually reaches the end — combined with the failure counter in
/// `PlaybackViewModel` this rules out infinite skip loops. Repeat All can
/// wrap, but the failure counter still counts every failed attempt, so an
/// all-unplayable queue always stops after one failed attempt per track.
public struct PlaybackQueue: Sendable, Equatable {

    public private(set) var tracks: [Track]
    /// Index of the current track, or nil when nothing is active.
    public private(set) var currentIndex: Int?

    /// Shuffle play order (feat/shuffle-repeat): position → queue index.
    /// `nil` = natural order (queue order IS the play order). The snapshot
    /// `tracks` array is never reordered — the visible table keeps its
    /// order; only navigation consults `playOrder`.
    public private(set) var playOrder: [Int]?
    /// Position of the current track within `playOrder` (only meaningful
    /// when `playOrder != nil`).
    public private(set) var orderPosition: Int?

    /// A queue without tracks and without a current position.
    public static let empty = PlaybackQueue(tracks: [], startingIndex: nil)

    /// Builds a queue from a track snapshot. The starting index is clamped;
    /// an empty track list (or a nil starting index) yields no current track.
    public init(tracks: [Track], startingIndex: Int? = nil) {
        self.tracks = tracks
        if !tracks.isEmpty, let start = startingIndex {
            self.currentIndex = min(max(0, start), tracks.count - 1)
        } else {
            self.currentIndex = nil
        }
    }

    // MARK: - Queries

    public var isEmpty: Bool { tracks.isEmpty }
    public var count: Int { tracks.count }

    public var currentTrack: Track? {
        guard let index = currentIndex, tracks.indices.contains(index) else { return nil }
        return tracks[index]
    }

    // MARK: - Shuffle play order (feat/shuffle-repeat)

    /// Installs a shuffled play order and anchors it at the current track:
    /// the track at `currentIndex` keeps playing and becomes the FIRST
    /// entry of the new order (all other indices are permuted behind it).
    /// A no-op when the order is invalid or nothing is current (Shuffle
    /// may be toggled before playback starts; a later `startPlayback`
    /// anchors the order then).
    public mutating func setPlayOrder(_ order: [Int]) {
        guard order.count == tracks.count,
              Set(order) == Set(tracks.indices),
              let current = currentIndex,
              let position = order.firstIndex(of: current)
        else { return }
        playOrder = order
        orderPosition = position
    }

    /// Drops the shuffled order and RE-ANCHORS the current track at its
    /// position in the original queue order, so navigation resumes from
    /// there. The current track keeps playing (nothing is reloaded here).
    public mutating func clearPlayOrder() {
        guard playOrder != nil else { return }
        playOrder = nil
        orderPosition = nil
        if let current = currentTrack,
           let naturalIndex = tracks.firstIndex(where: { $0.id == current.id }) {
            currentIndex = naturalIndex
        }
    }

    /// Builds a shuffled play order for `count` tracks with the track at
    /// `anchorIndex` first. Fisher–Yates driven by `randomNumber`, which
    /// receives an exclusive upper bound (0..<bound) and returns 0..<bound;
    /// deterministic test seams pass a scripted generator.
    public static func shuffledOrder(
        count: Int,
        anchorIndex: Int,
        randomNumber: (Int) -> Int
    ) -> [Int] {
        guard count > 0, (0 ..< count).contains(anchorIndex) else {
            return []
        }
        var order = Array(0 ..< count)
        // Anchor first, shuffle the REMAINING positions behind it so the
        // current track keeps playing (position 0).
        order.swapAt(0, anchorIndex)
        for position in stride(from: count - 1, to: 0, by: -1) {
            order.swapAt(position, 1 + randomNumber(position))
        }
        return order
    }

    // MARK: - Navigation

    /// Result of a next-track navigation attempt.
    public enum AdvanceOutcome: Equatable, Sendable {
        /// Moved to the given queue index (shuffled or natural order).
        case index(Int)
        /// Repeat All wrapped back to the start of the round (given queue
        /// index). The playback layer generates a fresh shuffled round here
        /// when Shuffle is enabled.
        case wrapped(Int)
        /// No next track exists (end of the round; the playback layer
        /// stops per D3 unless Repeat One restarts on natural completion).
        case exhausted
    }

    /// Advances to the next track and returns the outcome.
    ///
    /// - With a shuffled order: follows the play order; at its end only
    ///   Repeat All wraps (back to the order's first entry).
    /// - Without: follows the queue order; at its end only Repeat All
    ///   wraps to index 0.
    /// - Repeat One does NOT repeat here: an explicit Next follows the
    ///   normal navigation rules and the round ends without wrap-around;
    ///   natural completion with Repeat One is handled by the playback
    ///   layer (restart of the current track, no navigation at all).
    @discardableResult
    public mutating func advanceToNext(repeat mode: RepeatMode) -> AdvanceOutcome {
        guard !tracks.isEmpty, currentIndex != nil else { return .exhausted }
        if let order = playOrder, let position = orderPosition {
            guard position + 1 < order.count else {
                guard mode == .all, let start = order.first,
                      tracks.indices.contains(start)
                else { return .exhausted }
                orderPosition = 0
                currentIndex = start
                return .wrapped(start)
            }
            let next = order[position + 1]
            orderPosition = position + 1
            currentIndex = next
            return .index(next)
        }
        guard let current = currentIndex, current + 1 < tracks.count else {
            guard mode == .all, let first = tracks.indices.first else {
                return .exhausted
            }
            currentIndex = first
            return .wrapped(first)
        }
        currentIndex = current + 1
        return .index(currentIndex!)
    }

    /// Target of the "previous" action (product decision D2) *when* the
    /// elapsed time is at or below the restart threshold:
    /// - one step back through the play order (shuffled order when
    ///   installed, otherwise the queue order), or
    /// - `.restartCurrentTrack` at the beginning of the round (the first
    ///   track restarts; the index does not change).
    /// Returns nil when no track is loaded.
    public enum PreviousTarget: Equatable {
        case restartCurrentTrack
        case index(Int)
    }

    public mutating func previous() -> PreviousTarget? {
        guard !tracks.isEmpty, let current = currentIndex else { return nil }
        if let order = playOrder, let position = orderPosition {
            guard position > 0 else { return .restartCurrentTrack }
            let target = order[position - 1]
            orderPosition = position - 1
            currentIndex = target
            return .index(target)
        }
        guard current > 0 else { return .restartCurrentTrack }
        let target = current - 1
        currentIndex = target
        return .index(target)
    }

    // MARK: - Source removal (product decision D1)

    /// Removes all tracks matching `predicate` from the queue, keeping the
    /// remaining order intact and remapping `currentIndex`. An installed
    /// shuffle play order is remapped the same way, so the shuffled order
    /// stays consistent (the current track keeps its relative position).
    ///
    /// Returns true when the *current* track itself was removed (the playback
    /// layer must then stop playing, D1). Files on disk are never touched —
    /// this only drops the queued reference.
    @discardableResult
    public mutating func removeTracks(where predicate: (Track) -> Bool) -> Bool {
        if isEmpty { return false }
        var kept: [Track] = []
        var shiftedIndex: [Int: Int] = [:]   // old queue index → new queue index
        for (oldIndex, track) in tracks.enumerated() where !predicate(track) {
            shiftedIndex[oldIndex] = kept.count
            kept.append(track)
        }
        let currentWasRemoved = currentIndex.map { shiftedIndex[$0] == nil } ?? false
        tracks = kept
        currentIndex = currentIndex.flatMap { shiftedIndex[$0] }
        if var order = playOrder {
            order = order.compactMap { shiftedIndex[$0] }
            playOrder = order
            orderPosition = currentIndex.flatMap { order.firstIndex(of: $0) }
        }
        return currentWasRemoved
    }
}
