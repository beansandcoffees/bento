import Foundation
import AVFoundation

/// Events the engine reports back to the playback layer. Delivered on the
/// main actor, always in the context of the *current* item (stale callbacks
/// from previous tracks or sessions are filtered by the engine).
public enum PlaybackEngineEvent: Sendable, Equatable {
    /// Periodic playback position update in seconds.
    case progress(elapsed: Double)
    /// The current item reached its natural end.
    case finished
    /// The runtime playback of the current item failed (decode error, media
    /// removed mid-play, stream unsupported). Ordinary buffering and
    /// user-initiated pausing are deliberately *not* failures.
    case failed(message: String)
}

public enum PlaybackEngineError: LocalizedError, Sendable {
    /// The file exists but macOS has no decoder for its content.
    case notPlayable
    /// The asset could not be opened/parsed at all.
    case loadFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notPlayable:
            return "This file’s audio format is not supported by macOS."
        case .loadFailed(let detail):
            return "The track could not be loaded: \(detail)"
        }
    }
}

/// Deliberately small playback seam used by `PlaybackViewModel`. The concrete
/// implementation wraps a single `AVPlayer`; a mock implementation backs the
/// state-machine tests. Kept minimal on purpose — no generic abstractions.
@MainActor
public protocol AudioPlaybackEngine: AnyObject {
    /// Playback volume from 0.0 (silent) to 1.0 (full). Independent of the
    /// system volume, as required by M3.
    var volume: Double { get set }
    /// Elapsed playback position in seconds (0 when nothing is loaded).
    var elapsedSeconds: Double { get }
    /// True while the underlying player is actively producing audio.
    var isPlaying: Bool { get }
    /// Prepares a file for playback and returns its duration in seconds.
    /// Throws when the file is missing, unreadable, or not decodable.
    func prepare(url: URL) async throws -> Double
    func play()
    func pause()
    /// Halts playback and releases the loaded item.
    func stop()
    /// Seeks to a position; the engine clamps out-of-range values defensively.
    func seek(to seconds: Double)
    /// The single event sink for progress ticks, natural end of track, and
    /// playback errors. Owners replace the handler when they take over.
    func setEventHandler(_ handler: (@MainActor (PlaybackEngineEvent) -> Void)?)
}

// MARK: - AVPlayer implementation

/// Concrete `AudioPlaybackEngine` around one `AVPlayer`.
///
/// - Asset preparation is asynchronous (`AVURLAsset.load(.isPlayable)` /
///   `.load(.duration)`), so switching tracks never blocks the main actor.
/// - Observers are attached per item and detached when items are swapped or
///   playback is stopped, so no stale callbacks survive a track switch.
/// - A missing or unplayable file surfaces as a thrown error (never a crash).
/// - The player never writes to the audio files — strictly read-only access.
@MainActor
public final class AVPlayerPlaybackEngine: NSObject, AudioPlaybackEngine {

    /// Progress reporting cadence for the seek slider (quarter-second steps).
    private static let observationInterval: TimeInterval = 0.25

    private let player = AVPlayer()
    private var timeObserverToken: Any?
    private var endObservation: (any NSObjectProtocol)?
    private var statusObservation: NSKeyValueObservation?
    private var eventHandler: (@MainActor (PlaybackEngineEvent) -> Void)?

    // MARK: AudioPlaybackEngine

    public var volume: Double {
        get { Double(player.volume) }
        set { player.volume = Float(min(max(newValue, 0), 1)) }
    }

    public var elapsedSeconds: Double {
        let seconds = player.currentTime().seconds
        return seconds.isFinite && seconds >= 0 ? seconds : 0
    }

    public var isPlaying: Bool { player.rate > 0 && player.currentItem != nil }

    public func prepare(url: URL) async throws -> Double {
        let asset = AVURLAsset(url: url)

        let playable: Bool
        let duration: CMTime
        do {
            playable = try await asset.load(.isPlayable)
            duration = try await asset.load(.duration)
        } catch {
            throw PlaybackEngineError.loadFailed(error.localizedDescription)
        }
        guard playable else { throw PlaybackEngineError.notPlayable }
        guard duration.isValid, duration.isNumeric, !duration.isIndefinite,
              duration.seconds.isFinite, duration.seconds > 0
        else { throw PlaybackEngineError.notPlayable }

        let item = AVPlayerItem(asset: asset)
        // Attach the status observer *before* the item is installed so a
        // very early failure cannot slip through unobserved.
        attachStatusObserver(item)
        player.replaceCurrentItem(with: item)
        return duration.seconds
    }

    public func play() {
        player.play()
    }

    public func pause() {
        player.pause()
    }

    public func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        statusObservation = nil
    }

    public func seek(to seconds: Double) {
        guard let item = player.currentItem else { return }
        var clamped = max(0, seconds)
        let itemDuration = item.duration
        if itemDuration.isValid, itemDuration.isNumeric, !itemDuration.isIndefinite,
           itemDuration.seconds.isFinite, itemDuration.seconds > 0 {
            clamped = min(clamped, itemDuration.seconds)
        }
        player.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    public func setEventHandler(_ handler: (@MainActor (PlaybackEngineEvent) -> Void)?) {
        eventHandler = handler
    }

    // MARK: - Observation wiring

    public override init() {
        super.init()
        addTimeObserver()
        registerEndOfTrackObservation()
    }

    deinit {
        // Cleanup when the engine (and with it the player) goes away, e.g.
        // after a test run. Stored properties are directly reachable here.
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
        }
        if let end = endObservation {
            NotificationCenter.default.removeObserver(end)
        }
        statusObservation = nil
    }

    /// Periodic position ticks, delivered on the main queue.
    private func addTimeObserver() {
        timeObserverToken = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: Self.observationInterval, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self, let handler = self.eventHandler else { return }
                let seconds = time.seconds
                guard seconds.isFinite, seconds >= 0 else { return }
                handler(.progress(elapsed: seconds))
            }
        }
    }

    /// End-of-track notification. The notification's object is checked against
    /// the *current* item, so callbacks from already-replaced tracks (stale
    /// asynchronous callbacks from previous tracks or sessions) are ignored.
    private func registerEndOfTrackObservation() {
        endObservation = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let item = notification.object as? AVPlayerItem else { return }
            let itemID = ObjectIdentifier(item)
            Task { @MainActor in
                guard let self else { return }
                // Stale-event filter: only the item still installed on the
                // player may report its natural end.
                guard let current = self.player.currentItem,
                      ObjectIdentifier(current) == itemID
                else { return }
                self.eventHandler?(.finished)
            }
        }
    }

    /// Runtime failures of the installed item. The underlying KVO observation
    /// lives exactly as long as the item stays installed; swapping or
    /// stopping releases it, so no stale status arrives. The handler re-reads
    /// the *current* item, making the event impossible to attribute to an
    /// old track.
    private func attachStatusObserver(_ item: AVPlayerItem) {
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, let current = self.player.currentItem,
                      current.status == .failed
                else { return }
                let message = current.error?.localizedDescription
                    ?? "The track could not be played."
                self.eventHandler?(.failed(message: message))
            }
        }
    }
}
