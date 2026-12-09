import SwiftUI
import BentoCore

/// Compact, full-width player bar (M5 Phase 2) — the ONE player interface
/// of the app, spanning the bottom of the main window. It replaces the M4
/// left-column `NowPlayingView` as a visible component (which was deleted);
/// its control logic is carried over unchanged.
///
/// Layout (M7 iteration 2):
///   Headings row (outside card): "Current Song" … "Music Controls"
///   Card: [Artwork] [Title / Artist] [Elapsed | Seek | Duration]
///         [Last] [Pause/Play] [Next]  [Volume icon | slider]
/// with the button labels (Last / Pause or Play / Next) below the 30x30
/// transport buttons.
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
    /// Stable card height — M7 Build 1: documented "Playbar 932x84 px"
    /// (height as the starting value in logical points; the width resizes
    /// with the window). Must not change with track text lengths.
    private static let barHeight: CGFloat = 84
    /// M7 iteration 3: enlarged transport button faces 36x36 pt.
    private static let controlButtonSide: CGFloat = 36
    /// Fixed width of the "Music Controls" group (3 × 36 buttons + 2 × 10
    /// gaps + 16 spacing + 16 icon + 6 + 72 slider = 238 pt), shared by the
    /// heading alignment and the card cluster.
    private static let controlsAreaWidth: CGFloat = 238

    init(viewModel: PlaybackViewModel) {
        self.viewModel = viewModel
        _artworkStore = StateObject(wrappedValue: NowPlayingArtworkStore())
    }

    var body: some View {
        // M7 iteration 2: the two documented area titles ("Current Song" /
        // "Music Controls") sit ABOVE and OUTSIDE the player card, each
        // leading-aligned with its controls group (shared fixed cluster
        // width). The card contains the controls only. Buttons carry their
        // labels BELOW (Last / Pause or Play / Next); Play/Pause follows the
        // live playback state. Shuffle/Repeat remain intentionally absent.
        VStack(alignment: .leading, spacing: 5) {
            areaHeadings
            playerCard
        }
        .onAppear {
            artworkStore.update(forTrack: viewModel.currentTrack)
        }
        .onChange(of: viewModel.currentTrack) { _, track in
            artworkStore.update(forTrack: track)
        }
    }

    // MARK: - Documented area titles (M7)

    private func areaTitle(_ text: String) -> some View {
        Text(text)
            .font(M7Type.playbarAreaTitle)
            .foregroundStyle(M7Color.textPrimary)
    }

    /// Heading row above the card: "Current Song" at the card's left edge,
    /// "Music Controls" leading-aligned above its cluster.
    private var areaHeadings: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            areaTitle("Current Song")
            Spacer(minLength: 12)
            areaTitle("Music Controls")
                .frame(width: Self.controlsAreaWidth, alignment: .leading)
        }
        .padding(.horizontal, 14)
    }

    /// The player card: artwork + metadata + seek on the left, transport +
    /// volume on the right. All groups are VERTICALLY CENTERED in the card
    /// (M7 iteration 3); the transport buttons and their labels form one
    /// centered group. The card surface is attached AFTER the layout so it
    /// always covers the fully expanded card.
    private var playerCard: some View {
        HStack(alignment: .center, spacing: 12) {
            currentSongCluster
            Spacer(minLength: 12)
            musicControlsCluster
                .frame(width: Self.controlsAreaWidth, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .frame(height: Self.barHeight, alignment: .center)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(M7Color.surface)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Documented areas (M7)

    /// "Current Song" controls group: artwork, metadata, seek.
    private var currentSongCluster: some View {
        HStack(alignment: .center, spacing: 12) {
            artworkView
            metadata
            seekCluster
        }
    }

    /// "Music Controls" controls group: transport + volume. The fixed
    /// width is shared with the heading alignment above.
    private var musicControlsCluster: some View {
        HStack(alignment: .center, spacing: 16) {
            transportControls
            volumeControls
        }
    }

    // MARK: - Artwork (FigCraft "Album Cover Empty")

    private var artworkView: some View {
        ZStack {
            Rectangle().fill(M7Color.albumCoverFill)
            if let image = artworkStore.artwork {
                Image(image, scale: 1, orientation: .up,
                      label: Text("Album artwork"))
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 16))
                    .foregroundStyle(M7Color.albumCoverSymbol)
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
                        // M7: Playbar "Song" — 12 pt, Regular.
                        .font(M7Type.song)
                        .foregroundStyle(M7Color.textPrimary)
                        .lineLimit(1)
                        .help(track.displayTitle)
                } else {
                    Text("Nothing Playing")
                        .font(M7Type.song)
                        .foregroundStyle(M7Color.textPrimary)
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
                .font(M7Type.song)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(artist)
        } else if viewModel.currentTrack == nil {
            Text("Double-click a track to play.")
                .font(M7Type.song)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    // MARK: - Transport controls (M7: labeled 30x30 buttons)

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
        HStack(alignment: .center, spacing: 10) {
            labeledControlButton(
                icon: "backward.fill",
                label: "Last",
                iconSize: 14
            ) {
                viewModel.skipToPrevious()
            }
            .disabled(!canNavigate)
            .keyboardShortcut(.leftArrow, modifiers: .command)
            .accessibilityLabel("Previous track")

            labeledControlButton(
                icon: playIcon,
                label: playLabel,
                iconSize: 18
            ) {
                viewModel.togglePlayPause()
            }
            .disabled(!canTogglePlay)
            .keyboardShortcut(" ", modifiers: [])
            .accessibilityLabel(playAccessibilityLabel)

            labeledControlButton(
                icon: "forward.fill",
                label: "Next",
                iconSize: 14
            ) {
                viewModel.skipToNext()
            }
            .disabled(!canNavigate)
            .keyboardShortcut(.rightArrow, modifiers: .command)
            .accessibilityLabel("Next track")
        }
        .layoutPriority(2)
    }

    /// One documented playbar control: a 36×36 filled icon button with its
    /// label rendered BELOW (12 pt Medium), button + label forming one
    /// vertically centered group. The icon follows native SF Symbols;
    /// Play/Pause follows the live state via `playIcon`.
    private func labeledControlButton(
        icon: String,
        label: String,
        iconSize: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 3) {
            Button(action: action) {
                Image(systemName: icon)
                    .font(.system(size: iconSize, weight: .semibold))
                    .frame(
                        width: Self.controlButtonSide,
                        height: Self.controlButtonSide
                    )
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(M7Color.controlButtonFill)
                    )
                    .foregroundStyle(M7Color.controlButtonSymbol)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Text(label)
                .font(M7Type.playbarButtonLabel)
                .foregroundStyle(M7Color.textPrimary)
        }
    }

    private var playIcon: String {
        viewModel.state == .playing ? "pause.fill" : "play.fill"
    }

    /// Button label under the Play/Pause control follows the live state.
    private var playLabel: String {
        viewModel.state == .playing ? "Pause" : "Play"
    }

    private var playAccessibilityLabel: String {
        viewModel.state == .playing ? "Pause" : "Play"
    }

    // MARK: - Time + seek slider

    private var timeText: some View {
        Text(viewModel.elapsedText)
            .font(M7Type.song)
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
            // M7 iteration 3: Burnt Vermilion applied LOCALLY to the active
            // seek track (no global tint — sidebar menus stay neutral).
            .tint(M7Color.accent)
            .layoutPriority(0)
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(viewModel.elapsedText) of \(viewModel.durationText)")
            Text(viewModel.durationText)
                .font(M7Type.song)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .layoutPriority(1)
        }
        // M7 final: the seek track is the FIRST flexible content to shrink —
        // the floor is 100 pt so the player's minimum width fits the 860 pt
        // window minimum with slack (previous 180 pt floor forced the total
        // content minimum above the window minimum and caused the symmetric
        // overflow/clipping seen in the narrow screenshots).
        .frame(minWidth: 100)
    }

    // MARK: - Volume

    private var volumeControls: some View {
        HStack(spacing: 6) {
            Image(systemName: "speaker.wave.2.fill")
                // Fixed width keeps the "Music Controls" cluster width exact
                // (shared with the heading alignment above).
                .frame(width: 16)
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
            // M7 iteration 3: Burnt Vermilion applied LOCALLY to the volume
            // track (no global tint — sidebar menus stay neutral).
            .tint(M7Color.accent)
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
