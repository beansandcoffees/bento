import SwiftUI
import BentoCore

/// Compact, full-width player bar (M5 Phase 2) — the ONE player interface
/// of the app, spanning the bottom of the main window. It replaces the M4
/// left-column `NowPlayingView` as a visible component (which was deleted);
/// its control logic is carried over unchanged.
///
/// Layout:
///   [Artwork] [Title / Artist] [Prev / Play-Pause / Next]
///   [Elapsed] [Seek] [Duration] [Volume]
///
/// - Operates on the shared `PlaybackViewModel`: single playback state, one
///   audio engine, no second queue.
/// - Preserves the M3 keyboard shortcuts: Space toggles play/pause,
///   ⌘←/⌘→ select previous/next (view-attached shortcuts, no event monitors).
/// - Scrubbing keeps the slider at the user's dragged position until the
///   drag ends; the actual seek is issued exactly once when the drag
///   finishes (`ScrubState`, relocated 1:1 from the former player bar).
/// - Loading shows a spinner; failures show a warning icon plus the message
///   in the secondary line (tooltips carry the full text).
/// - Artwork loads on demand for the current track only (via
///   `NowPlayingArtworkStore`); a generic placeholder covers the empty and
///   no-artwork cases. The no-track-selected state degrades to a
///   "Nothing Playing" hint with the transport rules applied.
/// - Fixed, compact height for a stable layout at every supported window
///   size (860 × 480 minimum); the seek slider expands with the available
///   horizontal space.
///
/// Note: `@StateObject`-backed stores are used instead of `@State`. The
/// pattern is kept unchanged in the Technical Cleanup; the historical note
/// about Command Line Tools lacking the `SwiftUIMacros` plugin is obsolete.
struct PlayerBarView: View {
    @ObservedObject var viewModel: PlaybackViewModel
    @StateObject private var artworkStore: NowPlayingArtworkStore
    @StateObject private var scrub = ScrubState()

    /// Compact embedded artwork (M5 Phase 2 spec: ≈40–48 pt).
    private let artworkSide: CGFloat = 44
    /// Stable bar height — must not change with track text lengths.
    private static let barHeight: CGFloat = 58

    init(viewModel: PlaybackViewModel) {
        self.viewModel = viewModel
        _artworkStore = StateObject(wrappedValue: NowPlayingArtworkStore())
    }

    var body: some View {
        HStack(spacing: 12) {
            artworkView
            metadata
            transportControls
            seekCluster
            volumeControls
        }
        .padding(.horizontal, 14)
        .frame(height: Self.barHeight)
        .onAppear {
            artworkStore.update(forTrack: viewModel.currentTrack)
        }
        .onChange(of: viewModel.currentTrack) { _, track in
            artworkStore.update(forTrack: track)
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
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
            }
            if artworkStore.isLoading && artworkStore.artwork == nil {
                ProgressView()
                    .controlSize(.mini)
            }
        }
        .frame(width: artworkSide, height: artworkSide)
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }

    // MARK: - Metadata (title / artist, plus loading & failure feedback)

    private var isFailed: Bool {
        if case .failed = viewModel.state { return true }
        return false
    }

    private var failureMessage: String? {
        if case .failed(let message) = viewModel.state { return message }
        return nil
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                if let track = viewModel.currentTrack {
                    Text(track.displayTitle)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .help(track.displayTitle)
                } else {
                    Text("Nothing Playing")
                        .font(.subheadline.weight(.medium))
                }
                if case .loading = viewModel.state {
                    ProgressView()
                        .controlSize(.mini)
                        .fixedSize()
                }
            }
            secondaryLine
        }
        .frame(maxWidth: 260, alignment: .leading)
    }

    /// Secondary line: artist name, or the failure message/notification.
    @ViewBuilder
    private var secondaryLine: some View {
        if isFailed {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle")
                    .imageScale(.small)
                    .foregroundStyle(.orange)
                    .help(failureMessage ?? "Playback failed")
                Text(failureMessage ?? "Playback failed")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(failureMessage ?? "")
            }
        } else if let artist = viewModel.currentTrack?.artist {
            Text(artist)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(artist)
        } else if viewModel.currentTrack == nil {
            Text("Double-click a track to play.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    // MARK: - Transport controls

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

    /// Horizontal layout preference: metadata keeps a good share while the
    /// seek slider still expands; transport controls stay always reachable
    /// at the 860 pt minimum window width.
    private var transportControls: some View {
        HStack(spacing: 12) {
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
                Image(systemName: playIcon)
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
        .layoutPriority(2)
    }

    private var playIcon: String {
        viewModel.state == .playing ? "pause.fill" : "play.fill"
    }

    private var playAccessibilityLabel: String {
        viewModel.state == .playing ? "Pause" : "Play"
    }

    // MARK: - Time + seek slider

    private var timeText: some View {
        Text(viewModel.elapsedText)
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .layoutPriority(1)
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

    /// It expands naturally with the available horizontal space.
    private var seekCluster: some View {
        HStack(spacing: 6) {
            timeText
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
            .layoutPriority(0)
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(viewModel.elapsedText) of \(viewModel.durationText)")
            Text(viewModel.durationText)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .layoutPriority(1)
        }
        .frame(minWidth: 180)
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
            .frame(width: 72)
            .accessibilityLabel("Volume")
        }
        .fixedSize()
    }
}

/// Interaction state of the seek slider (drag position), wrapped in a tiny
/// observable object so it does not fight the periodic playback updates.
/// Carried over unchanged from the M4 Now Playing implementation.
@MainActor
final class ScrubState: ObservableObject {
    @Published var isActive = false
    @Published var position: Double = 0
}
