import Foundation
import CoreGraphics

/// Stores the artwork of the *current* track only (M4).
///
/// - Loads on demand through the injected loader (defaults to
///   `TrackArtworkLoader`); artwork is never extracted during library scans.
/// - Follows the same stale-operation pattern as `PlaybackViewModel`: every
///   track change invalidates the pending load by comparing a session id, and
///   the running task is cancelled — late results for replaced tracks become
///   no-ops, so stale artwork can never be displayed.
/// - Keeps a small bounded in-memory cache keyed by `Track.id` so switching
///   back and forth between tracks (previous/restart, re-click) does not
///   re-decode the same artwork.
@MainActor
public final class NowPlayingArtworkStore: ObservableObject {

    /// Downscaled artwork of the current track; nil while none is available
    /// (the placeholder display is the view's job).
    @Published public private(set) var artwork: CGImage?
    /// True while a load for the current track is in flight.
    @Published public private(set) var isLoading = false

    /// Observable in tests via @testable: how often the loader ran.
    public private(set) var loadCallCount = 0

    private let loader: @Sendable (URL) async -> CGImage?
    private let cache = NSCache<NSUUID, CGImage>()
    private var loadTask: Task<Void, Never>?
    private var currentTrackID: UUID?

    public init(cacheLimit: Int = 32, loader: (@Sendable (URL) async -> CGImage?)? = nil) {
        cache.countLimit = max(cacheLimit, 1)
        if let loader {
            self.loader = loader
        } else {
            let real = TrackArtworkLoader()
            self.loader = { await real.readArtwork(from: $0) }
        }
    }

    deinit {
        loadTask?.cancel()
    }

    /// Called whenever the "current track" changes (nil = nothing playing).
    /// Safe to call repeatedly; identical ids hit the cache path.
    public func update(forTrack track: Track?) {
        loadTask?.cancel()

        guard let track else {
            currentTrackID = nil
            isLoading = false
            artwork = nil
            return
        }

        currentTrackID = track.id

        if let cached = cache.object(forKey: track.id as NSUUID) {
            artwork = cached
            isLoading = false
            return
        }

        artwork = nil
        isLoading = true
        let session = track.id
        let fileURL = track.fileURL
        let loader = loader
        loadCallCount += 1
        loadTask = Task { [weak self] in
            let image = await loader(fileURL)
            guard let self, !Task.isCancelled, self.currentTrackID == session else { return }
            if let image {
                self.cache.setObject(image, forKey: session as NSUUID)
            }
            self.isLoading = false
            self.artwork = image
        }
    }
}
