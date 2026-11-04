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
/// (no wrap-around), so automatic error-skipping eventually reaches the end —
/// combined with the failure counter in `PlaybackViewModel` this rules out
/// infinite skip loops.
public struct PlaybackQueue: Sendable, Equatable {

    public private(set) var tracks: [Track]
    /// Index of the current track, or nil when nothing is active.
    public private(set) var currentIndex: Int?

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

    // MARK: - Navigation

    /// Advances to the next track and returns the new index, or nil when the
    /// queue is exhausted. On exhaustion the index stays unchanged; the
    /// playback layer stops (product decision D3: no looping, no wrap-around).
    @discardableResult
    public mutating func advanceToNext() -> Int? {
        guard !tracks.isEmpty, let current = currentIndex,
              current + 1 < tracks.count
        else { return nil }
        currentIndex = current + 1
        return currentIndex
    }

    /// Target of the "previous" action (product decision D2) *when* the
    /// elapsed time is at or below the restart threshold:
    /// - one step back through the queue, or
    /// - `.restartCurrentTrack` at the beginning of the queue (the first
    ///   track restarts; the index does not change).
    /// Returns nil when no track is loaded.
    public enum PreviousTarget: Equatable {
        case restartCurrentTrack
        case index(Int)
    }

    public mutating func previous() -> PreviousTarget? {
        guard !tracks.isEmpty, let current = currentIndex else { return nil }
        guard current > 0 else { return .restartCurrentTrack }
        let target = current - 1
        currentIndex = target
        return .index(target)
    }

    // MARK: - Source removal (product decision D1)

    /// Removes all tracks matching `predicate` from the queue, keeping the
    /// remaining order intact and remapping `currentIndex`.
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
        return currentWasRemoved
    }
}
