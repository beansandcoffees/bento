import SwiftUI
import BentoCore

/// Right content area (M5 Phase 2) — the native track table as the PRIMARY
/// content, driven by the sidebar selection owned by `LibraryNavigationModel`.
///
/// - A selected source shows ONLY that source's tracks, with its scan /
///   loading / error / unavailable / empty states.
/// - "All My Music" shows an explicit "coming in a later phase" empty state;
///   scanned source tracks are NOT presented as curated collection content.
/// - A Playlist selection shows an honest "not available yet" state (no
///   membership resolution exists in Phase 2).
///
/// Playback is independent of navigation: switching destinations keeps
/// playback running; the playing indicator appears only when the currently
/// playing track is part of the DISPLAYED contents.
///
/// Placeholder layout only; final design will come from Figma.
struct LibraryView: View {
    @ObservedObject var viewModel: MusicLibraryViewModel
    @ObservedObject var playback: PlaybackViewModel
    @ObservedObject var navigation: LibraryNavigationModel

    var body: some View {
        VStack(spacing: 0) {
            contentHeader

            trackArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            // Repair/seed the destination for the freshly mounted content
            // (e.g. restart with restored sources, or the first-add path).
            navigation.reconcile(with: viewModel.sources)
        }
    }

    // MARK: - Content header (identified destination + track count)

    @ViewBuilder
    private var contentHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(headerTitle)
                .font(.headline)
                .lineLimit(1)
                .help(headerTitle)
            if let count = headerTrackCount {
                Text("\(count) track\(count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private var headerTitle: String {
        switch navigation.selection {
        case .source(let id):
            return viewModel.sources.first { $0.id == id }?.name ?? "Music Source"
        case .myMusic:
            return "All My Music"
        case .playlist:
            return "Playlist"
        case nil:
            return "bentō"
        }
    }

    /// Track count only for real displayable content (a selected source);
    /// collection/playlist contexts have no membership in Phase 2.
    private var headerTrackCount: Int? {
        if case .source(let id) = navigation.selection {
            return viewModel.sourceTracks(for: id).count
        }
        return nil
    }

    // MARK: - Track area

    private var displayedTracks: [Track] {
        if case .source(let id) = navigation.selection {
            return viewModel.sourceTracks(for: id)
        }
        return []
    }

    /// Scan state of the SELECTED source only (`nil` when the selection is
    /// blocked/nonexistent and no scan story is relevant). A rescan or status
    /// change of OTHER sources must never influence the displayed contents.
    private var displayState: ScanState? {
        guard case .source(let id) = navigation.selection else { return nil }
        return viewModel.scanStates[id]
    }

    @ViewBuilder
    private var trackArea: some View {
        switch navigation.selection {
        case .source(let id):
            selectionTrackArea(sourceID: id)
        case .myMusic:
            ContentUnavailableView {
                Label("All My Music", systemImage: "music.note.list")
            } description: {
                Text("Your personal collection will appear here in a later phase. Browse your registered sources for now.")
            }
        case .playlist:
            ContentUnavailableView {
                Label("Not Available Yet", systemImage: "list.bullet.rectangle")
            } description: {
                Text("Playlists arrive in a later phase of this release. Your sources' tracks remain untouched.")
            }
        case nil:
            // Only reachable before the first reconcile; seeded on start.
            ContentUnavailableView {
                Label("bentō", systemImage: "music.note")
            } description: {
                Text("Add a music folder to get started.")
            }
        }
    }

    @ViewBuilder
    private func selectionTrackArea(sourceID: UUID) -> some View {
        ZStack {
            TrackListView(
                tracks: displayedTracks,
                onPlay: playTrack,
                playingTrackID: playback.currentTrack?.id,
                playbackState: playback.state
            )
            .opacity((displayState.map { tracksVisible(with: $0) } ?? false) ? 1 : 0)

            if let state = displayState, !tracksVisible(with: state) {
                trackAreaState(state)
            }
            if displayState == nil {
                // Stale defensive case: the selection points at a source the
                // model no longer lists. Never show foreign tracks here.
                ContentUnavailableView {
                    Label("Music Source", systemImage: "externaldrive")
                } description: {
                    Text("This source is no longer registered.")
                }
            }
        }
        .id(sourceID) // fresh view identity per source keeps row state clean
    }

    /// Starts playback with a snapshot of the SELECTED source's track list
    /// only, beginning at the given track (double-click playback path).
    /// The queue must never span multiple sources (M5 Phase 2 rule).
    private func playTrack(_ track: Track) {
        guard case .source(let sourceID) = navigation.selection,
              viewModel.sources.contains(where: { $0.id == sourceID })
        else { return }

        let snapshot = viewModel.sourceTracks(for: sourceID)
        guard let index = snapshot.firstIndex(where: { $0.id == track.id }) else { return }
        playback.startPlayback(tracks: snapshot, startIndex: index)
    }

    /// While scanning or blocked, hide the (empty) table in favor of status
    /// views; show it again as soon as there is anything to display.
    private func tracksVisible(with state: ScanState) -> Bool {
        switch state {
        case .scanning:
            return !displayedTracks.isEmpty
        case .failed, .unavailable:
            return false
        case .completed(let tracks, _), .cancelled(let tracks):
            return tracks > 0
        case .idle:
            return !displayedTracks.isEmpty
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

        case .completed(_, _) where displayedTracks.isEmpty:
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

/// Native table of the currently displayed tracks. Missing values show an
/// em dash. Double-click on a row plays that row.
///
/// Implementation note: the double-click path runs through the
/// `TableViewInteractionBridge` AppKit bridge below, because the `Table`
/// carries its mouse handling natively: SwiftUI gesture modifiers never
/// receive its double-click events.
///
/// M4: a subtle first column marks the *playing* track — a speaker icon
/// while playing, a pause icon while paused, a spinner while loading, and
/// nothing once stopped or failed (no misleading active-playback hint).
/// M5 Phase 2: this is scoped naturally by the sidebar — the indicator is
/// compared against the DISPLAYED track list, so it only appears while the
/// currently playing track belongs to the visible contents.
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
/// (M4 fix; scoped in M5 Phase 2 against the sidebar).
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
/// M5 Phase 2 scoping contract:
/// - The lookup runs ONLY inside the bridge host's OWN window
///   (`host.window`, with a key/visible fallback while detached). The old
///   M4 rule "first visible NSApp window" could theoretically race another
///   window; ownership is now tied to the track table's window.
/// - The main window contains exactly ONE `NSTableView` by construction:
///   `SidebarView` deliberately avoids `List`/`Table` (both are backed by
///   `NSTableView` on macOS) and uses ScrollView/VStack primitives instead.
///   If the sidebar ever switched to `List`, this DFS could pick the
///   sidebar's internal table — the guard keeps that from being a
///   playback/navigation hazard only as long as the sidebar stays
///   table-free (documented tradeoff, smallest robust solution).
/// - `detach()` clears ownership on dismantle; a stale `attachedTable` that
///   is no longer in the window hierarchy is released on the next attach
///   pass, so SwiftUI view recreation cannot double-own a table.
struct TableViewInteractionBridge: NSViewRepresentable {
    let tracks: [Track]
    let onPlayRequest: (Track) -> Void

    func makeNSView(context: Context) -> NSView {
        context.coordinator.sync(tracks: tracks, handler: onPlayRequest)
        let host = BridgeHostView { [weak coordinator = context.coordinator] hostView in
            coordinator?.attachToTrackTable(from: hostView)
        }
        return host
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // Keep the coordinator's snapshot and handler in step with the
        // current view state (also after rescans AND after sidebar-driven
        // track list changes — this keeps row→track mapping correct when
        // the selected source changes).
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
        private let onSettle: (BridgeHostView) -> Void

        init(onSettle: @escaping (BridgeHostView) -> Void) {
            self.onSettle = onSettle
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("unsupported") }

        override func layout() {
            super.layout()
            onSettle(self)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onSettle(self)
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
    /// `target`/`doubleAction` to the track table's `NSTableView` and reads
    /// `clickedRow` — the row AppKit itself resolved under the REAL mouse
    /// click, immune to held-off hosting/scroll coordinate details.
    ///
    /// Behaviour contract:
    /// - `clickedRow` is the row AppKit hit-resolved under the cursor; the
    ///   selection binding is not consulted (stale selection can never pick
    ///   the wrong track). `-1` (clicked outside rows) is ignored.
    /// - The row snapshot (`tracks`) and handler are kept in step with the
    ///   current view state via `updateNSView`, so a double-click during a
    ///   rescan or right after a sidebar source switch maps through the
    ///   coordinator's current (source-filtered) list.
    /// - Double-clicks outside the valid row range are ignored.
    /// - Starting playback on an already-playing row is permitted: a new
    ///   explicit request is a fresh queue snapshot (documented M3 rule), and
    ///   `PlaybackViewModel` invalidates pending stale operations itself.
    /// - Keyboard interactions are deliberately **not** handled here: the
    ///   experimental Return-to-play shortcut was removed from M3 (macOS
    ///   system beep; native keyboard revisit is a future milestone).
    /// - No global event monitors are used; the sidebar's own interactions
    ///   are never intercepted.
    @MainActor
    final class Coordinator: NSObject {
        private var tracks: [Track] = []
        private var handler: ((Track) -> Void)?
        private weak var attachedTable: NSTableView?

        func sync(tracks: [Track], handler: @escaping (Track) -> Void) {
            self.tracks = tracks
            self.handler = handler
        }

        /// Finds the track table of the host's own window (idempotent) and
        /// installs the native double-click action. Called from the host
        /// view's layout/window transitions, so late mount changes are
        /// covered.
        func attachToTrackTable(from host: NSView) {
            let window: NSWindow? = host.window
                ?? NSApp.keyWindow
                ?? NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil })
            guard let content = window?.contentView else { return }

            // Release ownership of a table that left this window's hierarchy
            // (SwiftUI may rebuild the Table view after a source change).
            if let attached = attachedTable, !attached.isDescendant(of: content) {
                detach()
            }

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
