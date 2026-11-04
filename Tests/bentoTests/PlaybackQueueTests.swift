import Foundation
import Testing
@testable import BentoCore

@Suite("PlaybackQueue")
struct PlaybackQueueTests {

    // MARK: - Fixture

    /// Three tracks in fixed order; source A owns t0/t1, source B owns t2.
    private func makeQueue() -> (PlaybackQueue, [Track]) {
        let sourceA = UUID()
        let sourceB = UUID()
        let t0 = Track(sourceID: sourceA, fileURL: URL(fileURLWithPath: "/tmp/A1.mp3"))
        let t1 = Track(sourceID: sourceA, fileURL: URL(fileURLWithPath: "/tmp/A2.mp3"))
        let t2 = Track(sourceID: sourceB, fileURL: URL(fileURLWithPath: "/tmp/B1.mp3"))
        return (PlaybackQueue(tracks: [t0, t1, t2], startingIndex: 0), [t0, t1, t2])
    }

    // MARK: - Construction & ordering

    @Test("Snapshot preserves ordering and clamps the start index")
    func orderingAndClamping() {
        let (_, tracks) = makeQueue()

        let negative = PlaybackQueue(tracks: tracks, startingIndex: -5)
        #expect(negative.currentIndex == 0)

        let beyond = PlaybackQueue(tracks: tracks, startingIndex: 99)
        #expect(beyond.currentIndex == tracks.count - 1)

        let middle = PlaybackQueue(tracks: tracks, startingIndex: 1)
        #expect(middle.currentTrack == tracks[1])

        let empty = PlaybackQueue(tracks: [], startingIndex: 0)
        #expect(empty.isEmpty)
        #expect(empty.currentIndex == nil)
        #expect(empty.currentTrack == nil)
    }

    // MARK: - Next navigation & boundaries

    @Test("Next navigates forward and stops at the end without wrapping (D3)")
    func nextBoundaries() {
        var (queue, tracks) = makeQueue()

        #expect(queue.advanceToNext() == 1)
        #expect(queue.currentTrack == tracks[1])

        #expect(queue.advanceToNext() == 2)
        #expect(queue.currentTrack == tracks[2])

        // End of queue: nil, index unchanged, no wrap-around.
        #expect(queue.advanceToNext() == nil)
        #expect(queue.currentIndex == 2)
        #expect(queue.currentTrack == tracks[2])
    }

    @Test("Next without a current track does nothing")
    func nextWithoutCurrent() {
        let (_, tracks) = makeQueue()
        var queue = PlaybackQueue(tracks: tracks)   // no starting index
        #expect(queue.currentIndex == nil)
        #expect(queue.advanceToNext() == nil)
        #expect(queue.currentIndex == nil)
    }

    // MARK: - Previous navigation (D2)

    @Test("Previous navigates back and restarts the first track")
    func previousBoundaries() {
        var (queue, tracks) = makeQueue()
        queue = PlaybackQueue(tracks: tracks, startingIndex: 2)

        #expect(queue.previous() == .index(1))
        #expect(queue.currentTrack == tracks[1])

        #expect(queue.previous() == .index(0))
        #expect(queue.currentTrack == tracks[0])

        // At the beginning of the queue: restart the first track (D2).
        // The index does not change.
        #expect(queue.previous() == .restartCurrentTrack)
        #expect(queue.currentIndex == 0)
        #expect(queue.currentTrack == tracks[0])

        // Without a current track there is no previous target.
        var empty = PlaybackQueue(tracks: tracks)
        #expect(empty.previous() == nil)
        #expect(empty.currentIndex == nil)
    }

    // MARK: - Source removal (D1)

    @Test("Removing the current source keeps playback position logic intact")
    func removeCurrentSource() {
        var (queue, tracks) = makeQueue()
        // Play the last track (source B), then remove source B.
        queue = PlaybackQueue(tracks: tracks, startingIndex: 2)

        let removed = queue.removeTracks { $0.sourceID == tracks[2].sourceID }
        #expect(removed == true, "the current track is affected and playback must stop")
        #expect(queue.tracks == [tracks[0], tracks[1]])
        #expect(queue.currentIndex == nil)
        #expect(queue.currentTrack == nil)
    }

    @Test("Removing an unrelated source keeps the current track playing and remaps the index")
    func removeOtherSource() {
        var (queue, tracks) = makeQueue()
        // Track order [A1, A2, B1]: play B1, then remove source A.
        queue = PlaybackQueue(tracks: tracks, startingIndex: 2)

        let removed = queue.removeTracks { $0.sourceID == tracks[0].sourceID }
        #expect(removed == false, "the current track is not affected")
        #expect(queue.tracks == [tracks[2]])
        #expect(queue.currentIndex == 0, "index remapped to the remaining list")
        #expect(queue.currentTrack == tracks[2])

        // Navigation still ends the queue correctly afterwards.
        #expect(queue.advanceToNext() == nil, "no wrap-around after removal")
    }

    @Test("Removing from an empty queue and a non-matching predicate are no-ops")
    func removeNoOps() {
        var queue = PlaybackQueue(tracks: [], startingIndex: nil)
        #expect(queue.removeTracks { _ in true } == false)

        var (queue2, tracks) = makeQueue()
        #expect(queue2.removeTracks { _ in false } == false)
        #expect(queue2.tracks == tracks)
        #expect(queue2.currentIndex == 0)
    }
}
