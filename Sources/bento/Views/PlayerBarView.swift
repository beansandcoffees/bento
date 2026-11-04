import SwiftUI
import BentoCore

/// Minimal functional player bar shown at the bottom of the library (M3).
/// Placeholder layout only — the final visual design will come from Figma.
///
/// Contents: current track title/artist, previous/play-pause/next controls,
/// a seek slider with elapsed/total time, and a volume slider that only
/// affects bentō's playback (never the system volume).
///
/// - Scrubbing keeps the slider at the user's dragged position until the
///   drag ends; no periodic updates overwrite it while dragging, and the
///   actual seek is issued exactly once when the drag finishes.
/// - Loading shows a small spinner; failures show a warning plus a message.
/// - Keyboard: Space toggles play/pause (flagged on the play button); text
///   input and other controls take precedence over it natively. ⌘←/⌘→ map to
///   previous/next without interfering with plain arrow-key table navigation.
///
/// Note: `@StateObject`-backed stores are used instead of `@State` because
/// the installed Command Line Tools lack the `SwiftUIMacros` plugin
/// that `@State` requires in the macOS 27 SDK.
struct PlayerBarView: View {
    @ObservedObject var viewModel: PlaybackViewModel
    @StateObject private var scrub = ScrubState()

    var body: some View {
        HStack(spacing: 10) {
            nowPlaying
                .frame(maxWidth: 260, alignment: .leading)
            Spacer(minLength: 8)
            transportControls
            timeText
                .monospacedDigit()
                .fixedSize()
                .foregroundStyle(.secondary)
            seekSlider
                .frame(maxWidth: 260)
            volumeControls
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    // MARK: - Now playing

    /// Title/artist (or error feedback). Shows the last track after stopping
    /// so the bar stays informative and the play button can restart it.
    private var nowPlaying: some View {
        HStack(spacing: 6) {
            if isFailed {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            } else if isLoading {
                ProgressView()
                    .controlSize(.mini)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(titleText)
                    .lineLimit(1)
                    .help(titleText)
                Text(subtitleText)
                    .font(.caption)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                    .help(subtitleText)
            }
        }
    }

    private var titleText: String {
        viewModel.currentTrack?.displayTitle ?? "No track"
    }

    private var subtitleText: String {
        if case .failed(let message) = viewModel.state {
            return message
        }
        if isLoading { return "Loading…" }
        return viewModel.currentTrack?.artist ?? "—"
    }

    private var isLoading: Bool { viewModel.state == .loading }
    private var isFailed: Bool {
        if case .failed = viewModel.state { return true }
        return false
    }

    // MARK: - Transport controls

    private var canNavigate: Bool { viewModel.currentTrack != nil }

    /// Play is possible while a track is loaded or when the bar can restart
    /// the last track after a stop. Disabled during loading and failures.
    private var canTogglePlay: Bool {
        switch viewModel.state {
        case .playing, .paused:
            return true
        case .stopped:
            return true     // restart current track via play
        case .loading, .failed:
            return false
        }
    }

    private var transportControls: some View {
        HStack(spacing: 8) {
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
        .frame(width: 110)
    }

    private var volumePlayIcon: String {
        viewModel.state == .playing ? "pause.fill" : "play.fill"
    }

    private var playAccessibilityLabel: String {
        viewModel.state == .playing ? "Pause" : "Play"
    }

    // MARK: - Time + seek slider

    private var timeText: some View {
        Text("\(viewModel.elapsedText) / \(viewModel.durationText)")
            .font(.caption)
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

    // MARK: - Volume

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
            .frame(width: 80)
            .accessibilityLabel("Volume")
        }
    }
}

/// Interaction state of the seek slider (drag position), wrapped in a tiny
/// observable object so it does not fight the periodic playback updates.
/// Replaces `@State`, which cannot compile with the current toolchain.
@MainActor
final class ScrubState: ObservableObject {
    @Published var isActive = false
    @Published var position: Double = 0
}

