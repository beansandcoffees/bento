import Foundation
import SwiftUI

/// Orchestrates playback state, the temporary queue snapshot and the playback
/// engine (M3). Presentation-facing state lives on the main actor; the engine
/// does the asynchronous AVFoundation work.
///
/// Orchestration rules implemented here:
/// - A new explicit playback request (`startPlayback`) replaces the queue
///   snapshot and invalidates all pending operations of the previous request
///   (session token + extended task cancellation).
/// - Navigation never wraps; at the end of the queue playback stops (D3).
/// - "Previous" restarts the current track when more than 3 seconds elapsed,
///   otherwise navigates back; at the queue start the first track restarts (D2).
/// - Missing, unreadable or unplayable files trigger automatic forward
///   skipping; a failure counter stops the whole session once every track in
///   the queue has failed, ruling out infinite skip loops.
/// - Removing a source stops playback only when it contained the currently
///   playing track; otherwise the queue just loses the affected tracks (D1).
/// - The original audio files are never written — the engine reads only.
@MainActor
public final class PlaybackViewModel: ObservableObject {

    // MARK: - Published state (presentation facing)

    @Published public private(set) var state: PlaybackState = .stopped
    @Published public private(set) var currentTrack: Track?
    @Published public private(set) var elapsed: Double = 0
    @Published public private(set) var duration: Double?
    @Published public private(set) var volume: Double = 1.0

    /// The temporary queue snapshot; changes only on explicit playback
    /// requests and source removals, so it is deliberately not published.
    public private(set) var queue: PlaybackQueue = .empty

    /// Consecutive load/runtime failures without an intervening successful
    /// playback start. Internal (made visible to tests via @testable).
    var consecutiveUnplayableCount = 0

    // MARK: - Private plumbing

    private let engine: AudioPlaybackEngine
    private var prepareTask: Task<Void, Never>?
    /// Generation token per playback attempt; every deferred callback checks
    /// it, so operations from replaced requests become no-ops.
    private var sessionID = UUID()

    /// Restart threshold for the previous action (product decision D2).
    static let restartThreshold: TimeInterval = 3.0

    public init(engine: AudioPlaybackEngine) {
        self.engine = engine
        engine.setEventHandler { [weak self] event in
            self?.handleEngineEvent(event)
        }
    }

    public convenience init() {
        self.init(engine: AVPlayerPlaybackEngine())
    }

    // MARK: - Public API

    /// Starts playback with a snapshot of the discovered tracks, beginning at
    /// `startIndex`. A new request always wins: pending operations of an
    /// older request are invalidated.
    public func startPlayback(tracks: [Track], startIndex: Int) {
        guard !tracks.isEmpty else { return }
        queue = PlaybackQueue(tracks: tracks, startingIndex: startIndex)
        consecutiveUnplayableCount = 0
        playCurrentTrack()
    }

    /// Play when stopped/paused, pause when playing. After an explicit stop,
    /// pressing play restarts the last track (it stays queued).
    public func togglePlayPause() {
        switch state {
        case .playing:
            engine.pause()
            state = .paused
        case .paused:
            engine.play()
            state = .playing
        case .stopped:
            if queue.currentIndex != nil {
                playCurrentTrack()
            }
        case .loading, .failed:
            break
        }
    }

    /// Stops playback. The queue snapshot and the last track stay available
    /// so play can restart afterwards.
    public func stop() {
        engine.stop()
        invalidatePendingOperations()
        elapsed = 0
        state = .stopped
    }

    /// Next track; at the end of the queue this stops playback (D3).
    public func skipToNext() {
        guard queue.currentIndex != nil, currentTrack != nil else { return }
        guard queue.advanceToNext() != nil else {
            stop()
            return
        }
        consecutiveUnplayableCount = 0
        playCurrentTrack()
    }

    /// Previous track (D2): restart the current track when more than 3
    /// seconds have elapsed; otherwise navigate back — or restart the first
    /// track when already at the beginning of the queue.
    public func skipToPrevious() {
        guard queue.currentIndex != nil, currentTrack != nil else { return }
        if elapsed > Self.restartThreshold {
            restartCurrentTrack()
            return
        }
        consecutiveUnplayableCount = 0
        switch queue.previous() {
        case .restartCurrentTrack:
            restartCurrentTrack()
        case .index:
            playCurrentTrack()
        case nil:
            break
        }
    }

    /// Seeks to `seconds`; the position is clamped to the loaded duration.
    /// Seeks are ignored while nothing playable is loaded (unknown duration).
    public func seek(to seconds: Double) {
        guard state == .playing || state == .paused else { return }
        guard let duration, duration > 0 else { return }
        let clamped = min(max(seconds, 0), duration)
        engine.seek(to: clamped)
        elapsed = clamped
    }

    /// Playback volume, clamped to 0…1. Independent of the system volume.
    public func setVolume(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        volume = clamped
        engine.volume = clamped
    }

    /// D1 hook: called after a source was removed from the library.
    /// - The removed source contained the playing track → stop playback.
    /// - Any other source → only its tracks leave the queue; playback continues.
    public func sourceWasRemoved(_ sourceID: UUID) {
        var affected: Track?
        if let current = currentTrack, current.sourceID == sourceID {
            affected = current
        }
        queue.removeTracks { $0.sourceID == sourceID }
        guard affected != nil else { return }
        engine.stop()
        invalidatePendingOperations()
        currentTrack = nil
        elapsed = 0
        duration = nil
        state = .stopped
    }

    // MARK: - Display helpers

    static func formatTime(_ seconds: Double) -> String {
        let total = seconds.isFinite && seconds > 0 ? Int(seconds.rounded()) : 0
        let second = total % 60
        let minute = (total / 60) % 60
        let hour = total / 3600
        return hour > 0
            ? String(format: "%d:%02d:%02d", hour, minute, second)
            : String(format: "%d:%02d", minute, second)
    }

    public var elapsedText: String { Self.formatTime(elapsed) }

    public var durationText: String {
        duration.map(Self.formatTime) ?? "—"
    }

    // MARK: - Playback attempt pipeline

    /// Plays the track the queue currently points at. Bumps the session so
    /// every pending callback from the previous attempt becomes a no-op.
    private func playCurrentTrack() {
        guard let index = queue.currentIndex, queue.tracks.indices.contains(index) else { return }
        engine.stop()
        invalidatePendingOperations()

        let track = queue.tracks[index]
        currentTrack = track
        elapsed = 0
        duration = nil
        state = .loading

        let session = sessionID
        prepareTask = Task { [weak self] in
            await self?.loadAndPlay(track: track, session: session)
        }
    }

    private func loadAndPlay(track: Track, session: UUID) async {
        // Cheap pre-check so obviously gone files fail fast with a clear
        // message instead of an opaque asset error.
        if let message = Self.preflightFailureMessage(for: track.fileURL) {
            handleTrackFailure(message: message, session: session)
            return
        }

        let preparedDuration: Double
        do {
            preparedDuration = try await engine.prepare(url: track.fileURL)
        } catch {
            guard session == sessionID else { return }
            handleTrackFailure(message: (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription, session: session)
            return
        }

        guard session == sessionID else { return }
        guard preparedDuration.isFinite, preparedDuration > 0 else {
            handleTrackFailure(message: PlaybackEngineError.notPlayable.localizedDescription,
                               session: session)
            return
        }

        duration = preparedDuration
        engine.play()
        state = .playing
        consecutiveUnplayableCount = 0
    }

    /// One track failed to load or to play. Advances automatically; stops the
    /// session when every track of the queue has failed (anti-loop).
    private func handleTrackFailure(message: String, session: UUID) {
        guard session == sessionID else { return }
        state = .failed(message: message)
        consecutiveUnplayableCount += 1
        if consecutiveUnplayableCount >= max(1, queue.count) {
            // Anti-loop protection: every track had its chance.
            engine.stop()
            invalidatePendingOperations()
            return
        }
        if queue.advanceToNext() != nil {
            playCurrentTrack()
        } else {
            // Last track failed: stop and leave the error visible.
            engine.stop()
            invalidatePendingOperations()
        }
    }

    private func handleEngineEvent(_ event: PlaybackEngineEvent) {
        switch event {
        case .progress(let seconds):
            guard state == .playing || state == .paused else { return }
            elapsed = max(0, seconds)
        case .finished:
            handleNaturalEnd()
        case .failed(let message):
            guard currentTrack != nil, state != .stopped else { return }
            handleTrackFailure(message: message, session: sessionID)
        }
    }

    /// The current track reached its natural end: advance (auto-skip is not
    /// involved — the track *played*), or stop at the end of the queue (D3).
    private func handleNaturalEnd() {
        guard currentTrack != nil, state != .stopped else { return }
        if queue.advanceToNext() != nil {
            playCurrentTrack()
        } else {
            engine.stop()
            invalidatePendingOperations()
            if let duration { elapsed = duration }
            state = .stopped
        }
    }

    /// Restarts the current track without re-preparing the asset (D2).
    /// From `.stopped` (nothing loaded anymore) it re-plays the track instead.
    private func restartCurrentTrack() {
        if state == .stopped {
            playCurrentTrack()
            return
        }
        engine.seek(to: 0)
        elapsed = 0
        if state == .paused {
            engine.play()
            state = .playing
        }
    }

    /// Cancels the pending prepare task and invalidates the current session,
    /// so any already-running asynchronous work becomes a no-op.
    private func invalidatePendingOperations() {
        prepareTask?.cancel()
        prepareTask = nil
        sessionID = UUID()
    }

    /// nil = the file can be attempted; otherwise a human-readable failure
    /// description. Purely read-only (existence + readability check).
    private static func preflightFailureMessage(for url: URL) -> String? {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else { return "The audio file is no longer available." }
        guard fm.isReadableFile(atPath: url.path) else {
            return "bentō does not have permission to read this file."
        }
        return nil
    }
}
