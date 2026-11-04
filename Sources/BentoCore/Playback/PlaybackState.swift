import Foundation

/// High-level playback lifecycle exposed to the player bar (M3).
///
/// - `stopped`: nothing is loaded (initial state, after an explicit stop,
///   or at the end of the queue per product decision D3). The last played
///   track stays visible so the play button can restart it.
/// - `loading`: an asset is being prepared; the UI shows a transient state.
/// - `failed`: the current playback attempt failed. While more tracks remain,
///   auto-skip continues from here (this state then flashes briefly); the
///   state persists when playback gives up (anti-loop protection).
public enum PlaybackState: Equatable, Sendable {
    case stopped
    case loading
    case playing
    case paused
    case failed(message: String)
}
