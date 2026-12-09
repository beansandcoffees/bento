import Combine
import Foundation

/// Display-only projection of the playback session for the track table's
/// playback indicator (M7 polish).
///
/// `LibraryView` previously observed the WHOLE `PlaybackViewModel`. While a
/// track plays, the engine delivers progress ticks every 0.25 s and each
/// tick publishes `elapsed` — so the table's SwiftUI hierarchy was
/// re-evaluated four times per second during playback, although NOTHING the
/// table renders depends on the playback position. That re-render churn is
/// the confirmed structural trigger behind playback-dependent table
/// flicker/ghosting while scrolling.
///
/// This projection publishes ONLY when the indicator-relevant pair
/// (playback state, current track identity) actually changes; position,
/// duration and volume updates are invisible to it. The player bar keeps
/// observing the full view model, so live seek and progress display are
/// unaffected.
@MainActor
public final class PlaybackDisplayModel: ObservableObject {

    /// Shared playback state; selects the indicator's icon.
    @Published public private(set) var state: PlaybackState = .stopped
    /// Identity of the currently playing/paused/loading track (nil = none).
    @Published public private(set) var currentTrackID: UUID?

    private var cancellables: Set<AnyCancellable> = []

    /// Subscribes to the source view model's state and current-track
    /// streams and republishes them deduplicated by display identity.
    public init(source: PlaybackViewModel) {
        self.state = source.state
        self.currentTrackID = source.currentTrack?.id
        Publishers.CombineLatest(source.$state, source.$currentTrack)
            .map { (state: $0, trackID: $1?.id) }
            .removeDuplicates {
                $0.state == $1.state && $0.trackID == $1.trackID
            }
            .sink { [weak self] projection in
                self?.state = projection.state
                self?.currentTrackID = projection.trackID
            }
            .store(in: &cancellables)
    }
}
