import SwiftUI
import BentoCore

/// Left-column Now Playing section (M4) — the ONE player interface of the
/// app. The former bottom `PlayerBarView` was retired as a visible component
/// and its control logic relocated here (transport, scrubbing, volume).
///
/// - Operates on the shared `PlaybackViewModel`: single playback state, no
///   second engine, no second queue.
/// - Preserves the M3 keyboard shortcuts: Space toggles play/pause,
///   ⌘←/⌘→ select previous/next.
/// - Scrubbing keeps the slider at the user's dragged position until the
///   drag ends; the actual seek is issued exactly once when the drag
///   finishes (relocated 1:1 from the player bar).
/// - Loading shows a spinner; failures show a warning icon plus a message.
/// - Artwork loads on demand for the current track only (via
///   `NowPlayingArtworkStore`); a generic placeholder covers the empty and
///   no-artwork cases.
///
/// Note: `@StateObject`-backed stores are used instead of `@State` because
/// the installed Command Line Tools lack the `SwiftUIMacros` plugin that
/// `@State` requires in the macOS 27 SDK.
struct NowPlayingView: View {
    @ObservedObject var viewModel: PlaybackViewModel
    @StateObject private var artworkStore: NowPlayingArtworkStore
    @StateObject private var scrub = ScrubState()

    /// Compact, fixed artwork size; must never dominate the window (M4).
    private let artworkSide: CGFloat = 132

    init(viewModel: PlaybackViewModel) {
        self.viewModel = viewModel
        _artworkStore = StateObject(wrappedValue: NowPlayingArtworkStore())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            artworkView
            metadata
            Divider()
            transportControls
            timeText
            seekSlider
            volumeControls
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .onAppear {
            artworkStore.update(forTrack: viewModel.currentTrack)
        }
        .onChange(of: viewModel.currentTrack) { _, track in
            artworkStore.update(forTrack: track)
        }
    }

    // MARK: - Header / status

    private var header: some View {
        HStack(spacing: 6) {
            Text("Now Playing")
                .font(.headline)
            if isFailed {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .help(failureMessage ?? "")
            } else if viewModel.state == .loading {
                ProgressView()
                    .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Artwork

    private var artworkView: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image = artworkStore.artwork {
                Image(image, scale: 1, orientation: .up,
                      label: Text("Album artwork"))
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 34))
                    .foregroundStyle(.secondary)
            }
            if artworkStore.isLoading && artworkStore.artwork == nil {
                ProgressView()
            }
        }
        .frame(width: artworkSide, height: artworkSide)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - Metadata

    private var isFailed: Bool {
        if case .failed = viewModel.state { return true }
        return false
    }

    private var failureMessage: String? {
        if case .failed(let message) = viewModel.state { return message }
        return nil
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let track = viewModel.currentTrack {
                Text(track.displayTitle)
                    .font(.title3.weight(.medium))
                    .lineLimit(2)
                    .help(track.displayTitle)
                if let artist = track.artist {
                    Text(artist)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(artist)
                }
                if let album = track.album {
                    Text(album)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(album)
                }
            } else {
                // Initial empty state: no track has been played yet.
                Text("Nothing Playing")
                    .font(.title3.weight(.medium))
                Text("Double-click a track to play.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if case .failed(let message) = viewModel.state {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    // MARK: - Transport controls (relocated from PlayerBarView)

    private var canNavigate: Bool { viewModel.currentTrack != nil }

    /// Play is possible while a track is loaded/paused, or when the queue
    /// still points at something that can be (re)started after a stop.
    /// Disabled during loading and failures.
    private var canTogglePlay: Bool {
        switch viewModel.state {
        case .playing, .paused:
            return true
        case .stopped:
            return viewModel.queue.currentIndex != nil
        case .loading, .failed:
            return false
        }
    }

    private var transportControls: some View {
        HStack(spacing: 14) {
            Button {
                viewModel.skipToPrevious()
            } label: {
                Image(systemName: "backward.fill")
            }
            .disabled(!canNavigate)
            .keyboardShortcut(.leftArrow, modifiers: .command)
            .accessibilityLabel("Previous track")

            Button {
                viewModel.togglePlayPause()
            } label: {
                Image(systemName: volumePlayIcon)
                    .font(.system(size: 18))
            }
            .disabled(!canTogglePlay)
            .keyboardShortcut(" ", modifiers: [])
            .accessibilityLabel(playAccessibilityLabel)

            Button {
                viewModel.skipToNext()
            } label: {
                Image(systemName: "forward.fill")
            }
            .disabled(!canNavigate)
            .keyboardShortcut(.rightArrow, modifiers: .command)
            .accessibilityLabel("Next track")
        }
        .frame(maxWidth: .infinity)
    }

    private var volumePlayIcon: String {
        viewModel.state == .playing ? "pause.fill" : "play.fill"
    }

    private var playAccessibilityLabel: String {
        viewModel.state == .playing ? "Pause" : "Play"
    }

    // MARK: - Time + seek slider (relocated from PlayerBarView)

    private var timeText: some View {
        Text("\(viewModel.elapsedText) / \(viewModel.durationText)")
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
    }

    private var canSeek: Bool {
        viewModel.duration != nil
            && (viewModel.state == .playing || viewModel.state == .paused)
    }

    private var seekSpan: Double {
        max(0.001, viewModel.duration ?? 0)
    }

    /// While scrubbing the slider shows the dragged value; periodic playback
    /// updates are suppressed until the drag ends, then a single seek fires.
    private var seekSliderBinding: Binding<Double> {
        Binding(
            get: {
                scrub.isActive
                    ? scrub.position
                    : min(max(viewModel.elapsed, 0), seekSpan)
            },
            set: { scrub.isActive = true; scrub.position = $0 }
        )
    }

    private var seekSlider: some View {
        Slider(
            value: seekSliderBinding,
            in: 0 ... seekSpan,
            onEditingChanged: { editing in
                if editing {
                    scrub.isActive = true
                } else {
                    viewModel.seek(to: scrub.position)
                    scrub.isActive = false
                }
            }
        )
        .disabled(!canSeek)
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(viewModel.elapsedText) of \(viewModel.durationText)")
    }

    // MARK: - Volume (relocated from PlayerBarView)

    private var volumeControls: some View {
        HStack(spacing: 6) {
            Image(systemName: "speaker.wave.2.fill")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Slider(
                value: Binding(
                    get: { viewModel.volume },
                    set: { viewModel.setVolume($0) }
                ),
                in: 0 ... 1
            )
            .accessibilityLabel("Volume")
        }
    }
}

/// Interaction state of the seek slider (drag position), wrapped in a tiny
/// observable object so it does not fight the periodic playback updates.
/// Relocated from PlayerBarView (M4); replaces `@State`, which cannot
/// compile with the current toolchain.
@MainActor
final class ScrubState: ObservableObject {
    @Published var isActive = false
    @Published var position: Double = 0
}
