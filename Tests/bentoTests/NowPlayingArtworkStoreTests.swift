import Foundation
import Testing
import CoreGraphics
import AVFoundation
@testable import BentoCore

@Suite("NowPlayingArtworkStore")
@MainActor
struct NowPlayingArtworkStoreTests {

    // MARK: - Loading

    @Test("Loads artwork for the current track")
    func loadsForCurrentTrack() async throws {
        let store = NowPlayingArtworkStore(loader: { _ in
            ImageFixtures.makeSolidImage(width: 4, height: 4, red: 0.2, green: 0.4, blue: 0.8)
        })

        let track = Track(sourceID: UUID(), fileURL: URL(fileURLWithPath: "/tmp/a.mp3"))
        store.update(forTrack: track)

        let loaded = try await PlaybackTestAwait.until {
            store.artwork != nil && !store.isLoading
        }
        #expect(loaded)
        #expect(store.artwork?.width == 4)
        #expect(store.loadCallCount == 1)
    }

    @Test("nil track clears the artwork")
    func nilTrackClears() async throws {
        let store = NowPlayingArtworkStore(loader: { _ in
            ImageFixtures.makeSolidImage(width: 4, height: 4, red: 1, green: 0, blue: 0)
        })

        let track = Track(sourceID: UUID(), fileURL: URL(fileURLWithPath: "/tmp/a.mp3"))
        store.update(forTrack: track)
        try await PlaybackTestAwait.until { store.artwork != nil }

        store.update(forTrack: nil)
        #expect(store.artwork == nil)
        #expect(!store.isLoading)
    }

    // MARK: - Stale-result handling

    @Test("Track change discards the stale result of the previous load")
    func staleResultsAreDiscarded() async throws {
        let slowURL = URL(fileURLWithPath: "/tmp/slow.mp3")
        let fastURL = URL(fileURLWithPath: "/tmp/fast.mp3")

        let store = NowPlayingArtworkStore(loader: { url in
            if url == slowURL {
                // Slow load: its (5 px) result must never become visible.
                try? await Task.sleep(nanoseconds: 350_000_000)
                return ImageFixtures.makeSolidImage(width: 5, height: 5,
                                                    red: 0, green: 1, blue: 0)
            }
            return ImageFixtures.makeSolidImage(width: 4, height: 4,
                                                red: 0, green: 0, blue: 1)
        })

        let slow = Track(sourceID: UUID(), fileURL: slowURL)
        let fast = Track(sourceID: UUID(), fileURL: fastURL)

        store.update(forTrack: slow)
        store.update(forTrack: fast)

        let loaded = try await PlaybackTestAwait.until {
            store.artwork != nil && !store.isLoading
        }
        #expect(loaded)
        #expect(store.artwork?.width == 4,
                "the fast (current) track's result must win")

        // Give the slow load time to finish and assert it stayed inert.
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(store.artwork?.width == 4,
                "stale results for replaced tracks must be discarded")
        #expect(store.loadCallCount == 2)
    }

    // MARK: - Cache

    @Test("Cached artwork prevents a second loader call")
    func cachePreventsReloading() async throws {
        let store = NowPlayingArtworkStore(loader: { _ in
            ImageFixtures.makeSolidImage(width: 4, height: 4, red: 0.5, green: 0.5, blue: 0.5)
        })

        let track = Track(sourceID: UUID(), fileURL: URL(fileURLWithPath: "/tmp/a.mp3"))

        store.update(forTrack: track)
        try await PlaybackTestAwait.until { store.artwork != nil && !store.isLoading }
        #expect(store.loadCallCount == 1)

        // Same track id again → cache hit, no loader call.
        store.update(forTrack: track)
        #expect(store.artwork?.width == 4)
        #expect(store.loadCallCount == 1)

        // Detour via nil (which clears) still hits the cache on return.
        store.update(forTrack: nil)
        #expect(store.artwork == nil)
        store.update(forTrack: track)
        #expect(store.artwork?.width == 4)
        #expect(store.loadCallCount == 1)
    }

    // MARK: - Loader failures

    @Test("A loader returning nil leaves the placeholder state")
    func loaderFailureLeavesPlaceholder() async throws {
        let store = NowPlayingArtworkStore(loader: { _ in nil })

        let track = Track(sourceID: UUID(), fileURL: URL(fileURLWithPath: "/tmp/a.mp3"))
        store.update(forTrack: track)

        let settled = try await PlaybackTestAwait.until { !store.isLoading }
        #expect(settled)
        #expect(store.artwork == nil)
        #expect(store.loadCallCount == 1)
    }
}
