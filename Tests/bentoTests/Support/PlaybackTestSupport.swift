import Foundation
import Testing
import AVFoundation
@testable import BentoCore

// MARK: - Mock engine (state-machine tests drive the full orchestration)

/// Records every call and lets tests script per-URL preparation outcomes
/// (valid duration, `notPlayable`, arbitrary failure) plus delays, which
/// backs the stale-operation invalidation tests.
@MainActor
final class MockPlaybackEngine: AudioPlaybackEngine {

    // Configurable behaviour
    var prepareOutcomes: [URL: Result<Double, Error>] = [:]
    var defaultPrepareOutcome: Result<Double, Error> = .success(60)
    /// Optional artificial prepare latency per URL (stale-op tests).
    var prepareDelay: [URL: TimeInterval] = [:]

    // Recorded interactions
    private(set) var preparedURLs: [URL] = []
    private(set) var playCount = 0
    private(set) var pauseCount = 0
    private(set) var stopCount = 0
    private(set) var seekTargets: [Double] = []

    // Observable state
    var volume: Double = 1.0
    var elapsedSeconds: Double = 0
    var isPlaying = false

    private var handler: (@MainActor (PlaybackEngineEvent) -> Void)?

    /// Test helper: simulates the engine delivering an event. `.finished`
    /// mirrors the REAL AVPlayer behavior: playing to the item's natural
    /// end stops the player itself (rate → 0, `isPlaying == false`) while
    /// the item stays installed. Without this, mock-driven tests cannot
    /// observe a "seek to 0:00 without resumed playback" (the Repeat One
    /// bug class); the real engine resumes only on an explicit `play()`.
    func emit(_ event: PlaybackEngineEvent) {
        if case .finished = event {
            isPlaying = false
        }
        handler?(event)
    }

    func prepare(url: URL) async throws -> Double {
        preparedURLs.append(url)
        if let delay = prepareDelay[url], delay > 0 {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        let outcome = prepareOutcomes[url] ?? defaultPrepareOutcome
        switch outcome {
        case .success(let duration):
            return duration
        case .failure(let error):
            throw error
        }
    }

    func play() { playCount += 1; isPlaying = true }
    func pause() { pauseCount += 1; isPlaying = false }
    func stop() { stopCount += 1; isPlaying = false }
    func seek(to seconds: Double) { seekTargets.append(seconds) }
    func setEventHandler(_ handler: (@MainActor (PlaybackEngineEvent) -> Void)?) {
        self.handler = handler
    }
}

// MARK: - Event recorder (real-engine tests)

@MainActor
final class PlaybackEventRecorder {
    private(set) var events: [PlaybackEngineEvent] = []

    var count: Int { events.count }
    func containsProgress() -> Bool {
        events.contains { if case .progress = $0 { return true }; return false }
    }
    func containsFinished() -> Bool { events.contains(.finished) }
    var hasFailure: Bool {
        events.contains { if case .failed = $0 { return true }; return false }
    }
    func record(_ event: PlaybackEngineEvent) { events.append(event) }
}

// MARK: - Polling helper (bounded waits for asynchronous playback state)

@MainActor
enum PlaybackTestAwait {

    /// Waits until `condition` becomes true or the timeout elapses. The test
    /// main actor is parked between polls, so playback tasks keep running.
    static func until(
        timeout: TimeInterval = 5,
        interval: TimeInterval = 0.05,
        _ condition: @escaping @MainActor () -> Bool
    ) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        }
        return condition()
    }
}

// MARK: - Shared fixture helpers

enum PlaybackFixture {

    /// Builds Track values directly over fixture files (bypassing the M2 scan
    /// pipeline, which is covered by its own suites).
    static func track(_ url: URL) -> Track {
        Track(sourceID: UUID(), fileURL: url, title: url.deletingPathExtension().lastPathComponent)
    }

    /// A raw junk file (exists, is readable, but is not decodable audio).
    @discardableResult
    static func writeJunkFile(_ url: URL, bytes: Int = 64) throws -> URL {
        try Data(repeating: 0x41, count: bytes).write(to: url)
        return url
    }
}
