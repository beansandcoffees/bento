import Foundation

/// Repeat behavior for the active playback queue (feat/shuffle-repeat).
///
/// - `off`: end-of-queue behavior is unchanged (product decision D3 —
///   the last track stops playback, no wrap-around).
/// - `all`: after the final track, playback wraps to the first track —
///   on natural completion AND on an explicit Next action. With Shuffle
///   enabled, wrapping generates a fresh shuffled round.
/// - `one`: the current track restarts when it ends NATURALLY only.
///   An explicit Next follows the normal navigation rules and stops at
///   the end when no next track exists.
///
/// The mode is session state of the ONE `PlaybackViewModel`: it survives
/// playback-context switches (Songs, playlist, Music Source) within a
/// session and always starts `off` after an app restart (not persisted).
public enum RepeatMode: Equatable, Sendable {
    case off
    case all
    case one

    /// The next mode in the Off → All → One → Off cycle (Repeat button).
    public var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}
