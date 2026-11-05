import SwiftUI
import BentoCore

/// Main browsing area (M4): two-column layout inside the single main window.
///
/// Left column (≈30 % of the window width, clamped to 240–380 pt):
/// - Music sources (upper section, own scroll view).
/// - Now Playing with ALL playback controls (lower section). The former
///   bottom `PlayerBarView` was retired as a visible component; its control
///   logic moved into `NowPlayingView`.
///
/// Right column (≈70 %, all remaining space):
/// - The native track table as the PRIMARY content: it expands dynamically
///   with the window and reaches the right content edge with no additional
///   right sidebar and no artificial width cap.
///
/// No draggable split divider in M4; the proportion is derived from the
/// window width on every layout pass.
///
/// Placeholder-layout only; the final design will come from Figma.
struct LibraryView: View {
    @ObservedObject var viewModel: MusicLibraryViewModel
    @ObservedObject var playback: PlaybackViewModel

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                // Left column: sources (top) + Now Playing incl. controls
                // (bottom). `fixedSize` pins Now Playing to its content
                // height so the source list keeps the flexible remainder
                // (and scrolls there when tight).
                VStack(spacing: 0) {
                    SourceSectionView(viewModel: viewModel)
                    Divider()
                    NowPlayingView(viewModel: playback)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: Self.leftColumnWidth(for: geometry.size.width))

                Divider()

                // Right column: the track table fills all remaining space.
                trackArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// ≈30 % of the window width, clamped to 240–380 pt so the table keeps
    /// most of the horizontal space at every supported window size.
    static func leftColumnWidth(for totalWidth: CGFloat) -> CGFloat {
        guard totalWidth.isFinite, totalWidth > 0 else { return 260 }
        return min(max(totalWidth * 0.30, 240), 380)
    }

    // MARK: - Track area switch

    /// M5 Phase 1: restored sources make multi-source configurations the
    /// norm (e.g. an offline NAS restored as the FIRST source while local
    /// sources have tracks). The M4 rule "look only at sources.first" would
    /// then hide all visible content behind one source's blocked state.
    /// Contained adjustment of the existing display rule:
    /// - an active scan always drives progress/visibility (as before),
    /// - with visible content the table itself is shown (as before),
    /// - with NOTHING visible the first explanatory state is shown.
    /// For a single source this is behaviorally identical to M4.
    private var displayState: ScanState? {
        let states = viewModel.sources.compactMap { viewModel.scanStates[$0.id] }

        if let scanning = states.first(where: {
            if case .scanning = $0 { return true }
            return false
        }) {
            return scanning
        }

        if !viewModel.allTracks.isEmpty { return nil }

        return states.first
    }

    @ViewBuilder
    private var trackArea: some View {
        ZStack {
            TrackListView(
                tracks: viewModel.allTracks,
                onPlay: playTrack,
                playingTrackID: playback.currentTrack?.id,
                playbackState: playback.state
            )
            .opacity((displayState.map { tracksVisible(with: $0) } ?? true) ? 1 : 0)

            if let state = displayState, !tracksVisible(with: state) {
                trackAreaState(state)
            }
        }
    }

    /// Starts playback with a snapshot of the currently discovered track list,
    /// beginning at the given track (double-click playback path).
    private func playTrack(_ track: Track) {
        let snapshot = viewModel.allTracks
        guard let index = snapshot.firstIndex(where: { $0.id == track.id }) else { return }
        playback.startPlayback(tracks: snapshot, startIndex: index)
    }

    /// While scanning or blocked, hide the (empty) table in favor of status views;
    /// show it again as soon as there is anything to display.
    private func tracksVisible(with state: ScanState) -> Bool {
        switch state {
        case .scanning:
            return !viewModel.allTracks.isEmpty
        case .failed, .unavailable:
            return false
        case .completed(let tracks, _), .cancelled(let tracks):
            return tracks > 0
        case .idle:
            return !viewModel.allTracks.isEmpty
        }
    }

    @ViewBuilder
    private func trackAreaState(_ state: ScanState) -> some View {
        switch state {
        case .scanning(let discovered):
            VStack(spacing: 10) {
                ProgressView()
                Text("Scanning… \(discovered) audio file\(discovered == 1 ? "" : "s") found")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .failed(let message):
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                Text("Scan Failed").font(.title3.weight(.medium))
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .unavailable(let message):
            VStack(spacing: 10) {
                Image(systemName: "externaldrive.badge.exclamationmark")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                Text("Source Not Available").font(.title3.weight(.medium))
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .completed(_, _) where viewModel.allTracks.isEmpty:
            VStack(spacing: 10) {
                Image(systemName: "music.note.list")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                Text("No Audio Files Found").font(.title3.weight(.medium))
                Text("This folder contains no supported audio files (mp3, m4a, aac, wav, aif/aiff, flac, caf).")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        default:
            Color.clear
        }
    }
}

// MARK: - Track table

/// Native table of discovered tracks. Missing values show an em dash.
/// Double-click on a row plays that row (M3).
///
/// Implementation note: the double-click path runs through the
/// `TableViewInteractionBridge` AppKit bridge below, because the `Table`
/// carries its mouse handling natively: SwiftUI gesture modifiers never
/// receive its double-click events. Keyboard support beyond native arrow
/// navigation is out of scope for M3.
///
/// M4: a subtle first column marks the *playing* track — a speaker icon
/// while playing, a pause icon while paused, a spinner while loading, and
/// nothing once stopped or failed (no misleading active-playback hint).
/// This is independent of the row *selection*: clicking another row never
/// moves the indicator, and automatic queue advancement updates it.
///
/// Note: selection is stored via a small `@StateObject` holder instead of
/// `@State` because the installed Command Line Tools lack the
/// `SwiftUIMacros` plugin that `@State` requires in the macOS 27 SDK.
struct TrackListView: View {
    let tracks: [Track]
    /// Playback trigger for the double-click path.
    let onPlay: (Track) -> Void
    /// ID of the currently playing/paused/loading track (nil = none);
    /// display-only derivative of the shared playback state (M4).
    let playingTrackID: Track.ID?
    /// Shared playback state; selects the indicator's icon.
    let playbackState: PlaybackState

    @StateObject private var selection = TableRowSelection()

    var body: some View {
        Table(tracks, selection: Binding(
            get: { selection.id },
            set: { selection.id = $0 }
        )) {
            TableColumn("") { track in
                playingIndicator(for: track)
            }
            .width(26)
            TableColumn("Title", value: \.displayTitle)
            TableColumn("Artist") { Text($0.artist ?? "—") }
                .width(min: 90, ideal: 150)
            TableColumn("Album") { Text($0.album ?? "—") }
                .width(min: 90, ideal: 150)
            TableColumn("Duration", value: \.durationText)
                .width(ideal: 70)
        }
        .background(
            TableViewInteractionBridge(tracks: tracks) { track in
                onPlay(track)
            }
        )
        .overlay {
            if tracks.isEmpty {
                ContentUnavailableView(
                    "Ready",
                    systemImage: "music.note",
                    description: Text("Scanning has not produced any tracks yet.")
                )
            }
        }
    }

    /// Native, unobtrusive indicator; only the playing track shows anything.
    @ViewBuilder
    private func playingIndicator(for track: Track) -> some View {
        if track.id == playingTrackID {
            switch playbackState {
            case .playing:
                Image(systemName: "speaker.wave.2.fill")
                    .help("Playing")
            case .paused:
                Image(systemName: "pause.fill")
                    .foregroundStyle(.secondary)
                    .help("Paused")
            case .loading:
                ProgressView()
                    .controlSize(.mini)
            case .stopped, .failed:
                // No misleading active-playback hint once stopped or failed.
                Color.clear
            }
        } else {
            Color.clear
        }
    }
}

/// Table row selection holder (see the view's toolchain note above).
@MainActor
final class TableRowSelection: ObservableObject {
    @Published var id: Track.ID?
}

// MARK: - Double-click bridge (AppKit)

/// Double-click bridge onto the native SwiftUI `Table`'s `NSTableView`
/// (M4 fix; revised from the M3 event-monitor approach).
///
/// Why this exists: SwiftUI gesture modifiers (`TapGesture`, `.onTapGesture`,
/// `.simultaneousGesture`) do not reliably receive events from a
/// `Table`'s underlying `NSTableView` on macOS, so a custom trigger is
/// required for double-click-to-play behaviour. The bridge therefore
/// configures the table's native `target`/`doubleAction` pair — the row is
/// then resolved by AppKit itself (`clickedRow`), which is robust across the
/// two-column layout, scrolled viewports and the hosting view's coordinate
/// details.
///
/// See the full behaviour contract on `TableViewInteractionBridge`.
struct TableViewInteractionBridge: NSViewRepresentable {
    let tracks: [Track]
    let onPlayRequest: (Track) -> Void

    func makeNSView(context: Context) -> NSView {
        context.coordinator.sync(tracks: tracks, handler: onPlayRequest)
        let host = BridgeHostView { [weak coordinator = context.coordinator] in
            coordinator?.attachToTrackTable()
        }
        return host
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // Keep the coordinator's snapshot and handler in step with the
        // current view state (also after rescans).
        context.coordinator.sync(tracks: tracks, handler: onPlayRequest)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Plain background host whose only job is to re-run the (idempotent)
    /// attach pass when the layout or window settles — the enclosing
    /// `NSTableView` may exist/not yet be wired at mount time.
    final class BridgeHostView: NSView {
        private let onSettle: () -> Void

        init(onSettle: @escaping () -> Void) {
            self.onSettle = onSettle
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("unsupported") }

        override func layout() {
            super.layout()
            onSettle()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onSettle()
        }
    }

    /// Native double-click bridge (M4 fix).
    ///
    /// Why this exists: SwiftUI gesture modifiers (`TapGesture`,
    /// `.onTapGesture`, `.simultaneousGesture`) do not reliably receive events
    /// from a `Table`'s underlying `NSTableView` on macOS, so a custom trigger
    /// is required for double-click-to-play.
    ///
    /// History: M3 solved this with a *local event monitor* that hit-tested
    /// the `NSTableView` under the cursor from `event.locationInWindow`. M4's
    /// two-column layout exposed that approach as **unreliable**: inside the
    /// SwiftUI hosting hierarchy (flipped view coordinates, lazy row
    /// virtualization, scroll offsets), the manual `convert(_:from:)/hitTest`
    /// point math missed the table for every row scrolled beyond the initial
    /// viewport — diagnosed with an in-app synthetic double-click probe
    /// (24 rows/real files: rows 0–15 OK, rows 16–23 silently dropped with
    /// `hitTest → nil`).
    ///
    /// The fix stops doing point math entirely: the bridge attaches
    /// `target`/`doubleAction` to the app's single `NSTableView` and reads
    /// `clickedRow` — the row AppKit itself resolved under the REAL mouse
    /// click, immune to held-off hosting/scroll coordinate details.
    ///
    /// Behaviour contract:
    /// - `clickedRow` is the row AppKit hit-resolved under the cursor; the
    ///   selection binding is not consulted (stale selection can never pick
    ///   the wrong track). `-1` (clicked outside rows) is ignored.
    /// - The row snapshot (`tracks`) and handler are kept in step with the
    ///   current view state via `updateNSView`, so a double-click during a
    ///   rescan maps through the coordinator's current list.
    /// - Double-clicks outside the valid row range are ignored. The app has
    ///   exactly one `NSTableView` (the track table); the attach pass is
    ///   scoped to `window.contentView` and idempotent.
    /// - Starting playback on an already-playing row is permitted: a new
    ///   explicit request is a fresh queue snapshot (documented M3 rule), and
    ///   `PlaybackViewModel` invalidates pending stale operations itself.
    /// - Keyboard interactions are deliberately **not** handled here: the
    ///   experimental Return-to-play shortcut was removed from M3 (macOS
    ///   system beep; native keyboard revisit is a future milestone).
    @MainActor
    final class Coordinator: NSObject {
        private var tracks: [Track] = []
        private var handler: ((Track) -> Void)?
        private weak var attachedTable: NSTableView?

        func sync(tracks: [Track], handler: @escaping (Track) -> Void) {
            self.tracks = tracks
            self.handler = handler
        }

        /// Finds the track table for this window (idempotent) and installs
        /// the native double-click action. Called from the host view's
        /// layout/window transitions, so late mount changes are covered.
        func attachToTrackTable() {
            guard let content = NSApp.windows.first(where: {
                $0.isVisible && $0.contentView != nil
            })?.contentView
            else { return }

            if let table = Coordinator.findTableView(in: content), table !== attachedTable {
                attachedTable = table
                table.target = self
                table.doubleAction = #selector(tableDoubleClicked(_:))
            }
        }

        /// Removes ownership when SwiftUI dismantles the view, so a rebuild
        /// cannot call into a torn-down coordinator.
        func detach() {
            attachedTable?.target = nil
            attachedTable?.doubleAction = nil
            attachedTable = nil
        }

        /// `clickedRow` is resolved by AppKit under the REAL mouse click.
        @objc func tableDoubleClicked(_ sender: NSTableView) {
            let row = sender.clickedRow
            guard row >= 0, row < tracks.count else { return }

            let track = tracks[row]
            handler?(track)
        }

        private static func findTableView(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            for subview in view.subviews {
                if let table = findTableView(in: subview) { return table }
            }
            return nil
        }
    }
}
