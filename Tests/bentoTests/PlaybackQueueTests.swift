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

        #expect(queue.advanceToNext(repeat: .off) == .index(1))
        #expect(queue.currentTrack == tracks[1])

        #expect(queue.advanceToNext(repeat: .off) == .index(2))
        #expect(queue.currentTrack == tracks[2])

        // End of queue: exhausted, index unchanged, no wrap-around.
        #expect(queue.advanceToNext(repeat: .off) == .exhausted)
        #expect(queue.currentIndex == 2)
        #expect(queue.currentTrack == tracks[2])
    }

    @Test("Next without a current track does nothing")
    func nextWithoutCurrent() {
        let (_, tracks) = makeQueue()
        var queue = PlaybackQueue(tracks: tracks)   // no starting index
        #expect(queue.currentIndex == nil)
        #expect(queue.advanceToNext(repeat: .off) == .exhausted)
        #expect(queue.currentIndex == nil)
    }

    // MARK: - Repeat (feat/shuffle-repeat)

    @Test("Repeat All wraps back to the first track on advance")
    func repeatAllWraps() {
        var (queue, tracks) = makeQueue()
        queue.advanceToNext(repeat: .off)
        queue.advanceToNext(repeat: .off)
        #expect(queue.currentIndex == 2)

        // Explicit Next at the last track wraps (Repeat All).
        #expect(queue.advanceToNext(repeat: .all) == .wrapped(0))
        #expect(queue.currentIndex == 0)
        #expect(queue.currentTrack == tracks[0])

        // Navigation continues normally from the wrapped position.
        #expect(queue.advanceToNext(repeat: .all) == .index(1))
    }

    @Test("Repeat One does not repeat on explicit Next (normal navigation)")
    func repeatOneExplicitNext() {
        var (queue, tracks) = makeQueue()
        #expect(queue.advanceToNext(repeat: .one) == .index(1))
        #expect(queue.advanceToNext(repeat: .one) == .index(2))
        // No next track: the round ends without wrap-around.
        #expect(queue.advanceToNext(repeat: .one) == .exhausted)
        #expect(queue.currentIndex == 2)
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
        #expect(queue.advanceToNext(repeat: .off) == .exhausted,
                "no wrap-around after removal")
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

    // MARK: - Shuffle play order (feat/shuffle-repeat)

    /// Deterministic "generator": reverse scan (Fisher–Yates picks the last
    /// eligible index every time).
    private static let pickLast: (Int) -> Int = { bound in max(0, bound - 1) }
    /// Deterministic "generator": always picks index 0 of the range.
    private static let pickFirst: (Int) -> Int = { _ in 0 }

    @Test("shuffledOrder contains every index exactly once, anchor first")
    func shuffledOrderProperties() {
        for anchor in 0 ..< 5 {
            for generator in [Self.pickLast, Self.pickFirst] {
                let order = PlaybackQueue.shuffledOrder(
                    count: 5, anchorIndex: anchor, randomNumber: generator
                )
                #expect(order.count == 5)
                #expect(Set(order) == Set(0 ..< 5), "a permutation of all indices")
                #expect(order.first == anchor, "the current track leads the round")
            }
        }
        #expect(PlaybackQueue.shuffledOrder(count: 3, anchorIndex: 9, randomNumber: Self.pickFirst).isEmpty)
        #expect(PlaybackQueue.shuffledOrder(count: 0, anchorIndex: 0, randomNumber: Self.pickFirst).isEmpty)
    }

    @Test("Installing the play order anchors the current track's position")
    func setPlayOrderAnchors() {
        var (queue, tracks) = makeQueue()
        queue = PlaybackQueue(tracks: tracks, startingIndex: 1)

        // Anchor-first order (what the VM's shuffledOrder generator builds):
        // the current track keeps playing and leads the round.
        queue.setPlayOrder([1, 0, 2])
        #expect(queue.playOrder == [1, 0, 2])
        #expect(queue.orderPosition == 0)
        #expect(queue.currentIndex == 1, "the current track keeps playing")
        #expect(queue.currentTrack == tracks[1])

        // Navigation follows the installed order.
        #expect(queue.advanceToNext(repeat: .off) == .index(0))
        #expect(queue.currentIndex == 0)
        #expect(queue.orderPosition == 1)
        #expect(queue.advanceToNext(repeat: .off) == .index(2))
        #expect(queue.orderPosition == 2)
        // End of the shuffled round: exhausted without Repeat All.
        #expect(queue.advanceToNext(repeat: .off) == .exhausted)
    }

    @Test("Invalid or current-less play orders are rejected")
    func setPlayOrderRejectsInvalid() {
        var (queue, tracks) = makeQueue()
        var anchorless = PlaybackQueue(tracks: tracks)
        anchorless.setPlayOrder([2, 1, 0])
        #expect(anchorless.playOrder == nil, "no current track → no anchoring")

        queue.setPlayOrder([0, 1])
        #expect(queue.playOrder == nil, "wrong element count is rejected")

        queue.setPlayOrder([0, 0, 2])
        #expect(queue.playOrder == nil, "duplicate indices are rejected")

        // Empty queue: harmless no-op (Shuffle may be toggled pre-playback).
        var empty = PlaybackQueue(tracks: [], startingIndex: nil)
        empty.setPlayOrder([])
        #expect(empty.playOrder == nil)
    }

    @Test("Shuffled previous navigates the play order backwards")
    func shuffledPrevious() {
        var (queue, tracks) = makeQueue()
        queue = PlaybackQueue(tracks: tracks, startingIndex: 0)
        queue.setPlayOrder([0, 2, 1])   // order: t0 → t2 → t1
        queue.advanceToNext(repeat: .off)   // current = t2, position 1
        #expect(queue.currentTrack == tracks[2])

        // One step back through the play order: back to t0.
        #expect(queue.previous() == .index(0))
        #expect(queue.currentIndex == 0)
        #expect(queue.orderPosition == 0)

        // Beginning of the round: restart the current track (D2).
        #expect(queue.previous() == .restartCurrentTrack)
        #expect(queue.currentIndex == 0, "the index does not change")

        // Without a current track there is no previous target.
        var anchorless = PlaybackQueue(tracks: tracks)
        #expect(anchorless.previous() == nil)
    }

    @Test("Clearing the play order re-anchors the current track naturally")
    func clearPlayOrderReanchors() {
        var (queue, tracks) = makeQueue()
        queue = PlaybackQueue(tracks: tracks, startingIndex: 1)
        queue.setPlayOrder([1, 0, 2])
        queue.advanceToNext(repeat: .off)   // current = t0, position 1 in order

        queue.clearPlayOrder()
        #expect(queue.playOrder == nil)
        #expect(queue.orderPosition == nil)
        #expect(queue.currentIndex == 0, "t0 keeps playing at its NATURAL index")
        #expect(queue.currentTrack == tracks[0])

        // Navigation resumes the original queue order.
        #expect(queue.advanceToNext(repeat: .off) == .index(1))
        #expect(queue.currentTrack == tracks[1])

        // Clearing without an installed order is a no-op.
        queue.clearPlayOrder()
        #expect(queue.currentIndex == 1)
    }

    @Test("Shuffled wrap with Repeat All returns to the order's first entry")
    func shuffledRepeatAllWraps() {
        var (queue, tracks) = makeQueue()
        queue = PlaybackQueue(tracks: tracks, startingIndex: 1)
        queue.setPlayOrder([1, 0, 2])   // order: t1 → t0 → t2
        queue.advanceToNext(repeat: .all)   // → order[1] = t0
        #expect(queue.currentTrack == tracks[0])
        #expect(queue.orderPosition == 1)

        #expect(queue.advanceToNext(repeat: .all) == .index(2))   // → t2

        // End of the round: Repeat All wraps back to the order start.
        #expect(queue.advanceToNext(repeat: .all) == .wrapped(1))
        #expect(queue.currentIndex == 1)
        #expect(queue.orderPosition == 0)
        #expect(queue.currentTrack == tracks[1])

        // Without Repeat All the shuffled round still ends exhausted.
        #expect(queue.advanceToNext(repeat: .off) == .index(0))
        #expect(queue.advanceToNext(repeat: .off) == .index(2))
        #expect(queue.advanceToNext(repeat: .off) == .exhausted)
    }

    @Test("Track removal keeps the shuffled order consistent")
    func removalRemapsPlayOrder() {
        var (queue, tracks) = makeQueue()
        queue = PlaybackQueue(tracks: tracks, startingIndex: 2)
        queue.setPlayOrder([2, 0, 1])   // order: t2 → t0 → t1
        #expect(queue.orderPosition == 0)

        // Remove source A (t0, t1) — current t2 (source B) keeps playing.
        let removed = queue.removeTracks { $0.sourceID == tracks[0].sourceID }
        #expect(removed == false)
        #expect(queue.tracks == [tracks[2]])
        #expect(queue.playOrder == [0], "the order loses the removed indices")
        #expect(queue.orderPosition == 0)
        #expect(queue.currentIndex == 0)

        // Removing the CURRENT track stops via D1 and clears the order.
        var (queue2, tracks2) = makeQueue()
        queue2 = PlaybackQueue(tracks: tracks2, startingIndex: 2)
        queue2.setPlayOrder([2, 0, 1])
        let removedCurrent = queue2.removeTracks { $0.sourceID == tracks2[2].sourceID }
        #expect(removedCurrent == true)
        #expect(queue2.currentIndex == nil)
        #expect(queue2.currentTrack == nil)
        #expect(queue2.playOrder == [0, 1])
        #expect(queue2.orderPosition == nil, "nothing is current any more")
    }
}
