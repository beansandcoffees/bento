import Foundation
import CoreGraphics

/// Bounded in-memory artwork cache for TRACK LIST ROW thumbnails.
///
/// Deliberately independent of `NowPlayingArtworkStore` (the playbar's
/// single-slot store): the table must serve MANY visible rows at once, so
/// this cache is keyed by the row's track id, stores SMALL bounded
/// thumbnails (not the playbar's 512 px decode) and also remembers "no
/// artwork" outcomes so a returning cell does not re-decode the same file.
///
/// Contract:
/// - Decode reuse: loads run through `TrackArtworkLoader`, which decodes off
///   the main thread via ImageIO with a bounded thumbnail size — large
///   embedded covers are never decoded at full resolution.
/// - Deduplication: concurrent requests for the same track id share ONE
///   in-flight decode task.
/// - Concurrency limit: at most `defaultMaxConcurrentLoads` decodes run at
///   once, so fast scrolling never saturates the utility queue.
/// - Bounded memory: image results live in an NSCache (evicts under memory
///   pressure); "missing" results live in a second NSCache as sentinels —
///   both are bounded, never a growing Set.
/// - Cancellation: a cell cancelling its request NEVER cancels or poisons
///   the shared decode. The decode runs to completion and its result is
///   cached normally (image OR missing — the decode itself finished, so a
///   nil outcome is a real "no artwork", not a cancelled request). Whether
///   a late result may still be DISPLAYED is the caller's staleness guard
///   (see `TrackCoverCell`), never this cache's concern.
@MainActor
public final class TrackArtworkCache: ObservableObject {

    /// Thumbnail edge bound in pixels: 36 pt cells need 108 px @3x Retina;
    /// 120 px keeps a little headroom without decoding full-resolution art.
    public static let defaultThumbnailPixelSize = 120

    /// Concurrent decode cap during fast scrolling.
    public static let defaultMaxConcurrentLoads = 4

    /// How often the loader actually ran (observable in tests via @testable).
    public private(set) var loadCallCount = 0

    private let loader: @Sendable (URL) async -> CGImage?
    private let images = NSCache<NSUUID, CGImage>()
    private let missing = NSCache<NSUUID, NSNull>()
    private var inFlight: [UUID: Task<CGImage?, Never>] = [:]
    private let gate: DecodeGate

    public init(
        cacheLimit: Int = 256,
        thumbnailPixelSize: Int = TrackArtworkCache.defaultThumbnailPixelSize,
        loader: (@Sendable (URL) async -> CGImage?)? = nil
    ) {
        images.countLimit = max(cacheLimit, 1)
        // ~16 MB of small thumbnails; the per-image cost below makes this
        // budget meaningful (a 120 px RGBA thumbnail is ~58 KB).
        images.totalCostLimit = 16 * 1024 * 1024
        if let loader {
            self.loader = loader
        } else {
            let real = TrackArtworkLoader(maxThumbnailPixelSize: thumbnailPixelSize)
            self.loader = { await real.readArtwork(from: $0) }
        }
        self.gate = DecodeGate(limit: max(Self.defaultMaxConcurrentLoads, 1))
    }

    /// Synchronous snapshot for immediate rendering; a cache hit lets the
    /// cell draw its artwork in the FIRST pass (no placeholder flicker).
    public func cachedImage(for id: UUID) -> CGImage? {
        images.object(forKey: id as NSUUID)
    }

    /// True when a previous decode RAN TO COMPLETION and found no artwork.
    public func isKnownMissing(_ id: UUID) -> Bool {
        missing.object(forKey: id as NSUUID) != nil
    }

    /// Loads (or joins) the thumbnail decode for one track. Safe to call
    /// concurrently for the same id; identical requests share one task and
    /// the loader runs exactly once (`loadCallCount`).
    public func artwork(for id: UUID, fileURL: URL) async -> CGImage? {
        if let cached = images.object(forKey: id as NSUUID) { return cached }
        if missing.object(forKey: id as NSUUID) != nil { return nil }
        if let running = inFlight[id] { return await running.value }

        loadCallCount += 1
        let loader = loader
        let gate = gate
        let task = Task { () -> CGImage? in
            await gate.enter()
            // The loader decodes off the main thread; the gate only bounds
            // how many decodes run at the same time.
            let image = await loader(fileURL)
            await gate.exit()
            return image
        }
        inFlight[id] = task

        let image = await task.value
        // Idempotent for callers that joined the same in-flight task.
        inFlight[id] = nil
        if let image {
            images.setObject(image, forKey: id as NSUUID, cost: Self.cost(of: image))
        } else {
            missing.setObject(NSNull(), forKey: id as NSUUID)
        }
        return image
    }

    /// NSCache cost of one thumbnail (RGBA estimate), so `totalCostLimit`
    /// budgets actual memory instead of object count only.
    private static func cost(of image: CGImage) -> Int {
        max(image.width * image.height * 4, 1)
    }
}

/// Hand-off semaphore bounding concurrent decodes. `exit` resumes the oldest
/// waiter WITHOUT decrementing (the slot is handed over directly), so the
/// running count only ever changes via enter/exit pairs.
private actor DecodeGate {
    private let limit: Int
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = max(limit, 1)
    }

    func enter() async {
        if running < limit {
            running += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func exit() {
        if let next = waiters.first {
            waiters.removeFirst()
            next.resume()
        } else {
            running -= 1
        }
    }
}
