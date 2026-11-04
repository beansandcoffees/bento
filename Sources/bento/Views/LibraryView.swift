import SwiftUI
import BentoCore

/// Main browsing area for one or more session sources.
/// Placeholder-layout only; the final design will come from Figma.
/// Since M3 the bottom row is the compact player bar: playback controls,
/// track count and source actions are preserved from the former footer.
struct LibraryView: View {
    @ObservedObject var viewModel: MusicLibraryViewModel
    @ObservedObject var playback: PlaybackViewModel

    var body: some View {
        VStack(spacing: 0) {
            sourceBar
            Divider()
            trackArea
            Divider()
            PlayerBarView(viewModel: playback)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Source chips

    private var sourceBar: some View {
        HStack(spacing: 10) {
            ForEach(viewModel.sources) { source in
                SourceChipView(
                    source: source,
                    scanState: viewModel.scanStates[source.id] ?? .idle,
                    onRescan: { viewModel.rescan(sourceID: source.id) },
                    onCancelScan: { viewModel.cancelScan(sourceID: source.id) },
                    onRemove: { viewModel.removeSource(id: source.id) }
                )
            }
            Spacer(minLength: 0)
            Text("\(viewModel.totalTrackCount) track\(viewModel.totalTrackCount == 1 ? "" : "s")")
                .foregroundStyle(.secondary)
            Button { viewModel.addSource() } label: {
                Label("Add Music Folder…", systemImage: "plus.circle")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Track area switch

    @ViewBuilder
    private var trackArea: some View {
        if let primarySource = viewModel.sources.first,
           let state = viewModel.scanStates[primarySource.id] {
            ZStack {
                TrackListView(tracks: viewModel.allTracks, onPlay: playTrack)
                    .opacity(tracksVisible(with: state) ? 1 : 0)

                if !tracksVisible(with: state) {
                    trackAreaState(state)
                }
            }
        } else {
            TrackListView(tracks: viewModel.allTracks, onPlay: playTrack)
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

// MARK: - Source chip

/// Compact source representation: name, status, rescan/cancel/remove actions.
/// Removal drops only the reference — source files are never touched.
struct SourceChipView: View {
    let source: MusicSource
    let scanState: ScanState
    let onRescan: () -> Void
    let onCancelScan: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            statusSymbol
            Text(source.name)
                .lineLimit(1)
                .help(source.url.path)
            Menu {
                Button("Rescan", action: onRescan)
                if isScanning {
                    Button("Cancel Scan", action: onCancelScan)
                        .disabled(!isScanning)
                    Divider()
                }
                Button("Remove Source", role: .destructive, action: onRemove)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .fixedSize()
            .menuStyle(.borderlessButton)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.quaternary, in: .capsule)
    }

    private var isScanning: Bool {
        if case .scanning = scanState { return true }
        return false
    }

    @ViewBuilder
    private var statusSymbol: some View {
        switch scanState {
        case .scanning:
            ProgressView()
                .controlSize(.small)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.secondary)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.secondary)
        case .unavailable:
            Image(systemName: "externaldrive.badge.exclamationmark")
                .foregroundStyle(.secondary)
        case .cancelled:
            Image(systemName: "slash.circle")
                .foregroundStyle(.secondary)
        case .idle:
            Image(systemName: "circle")
                .foregroundStyle(.secondary)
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
/// Note: selection is stored via a small `@StateObject` holder instead of
/// `@State` because the installed Command Line Tools lack the
/// `SwiftUIMacros` plugin that `@State` requires in the macOS 27 SDK.
struct TrackListView: View {
    let tracks: [Track]
    /// Playback trigger for the double-click path.
    let onPlay: (Track) -> Void

    @StateObject private var selection = TableRowSelection()

    var body: some View {
        Table(tracks, selection: Binding(
            get: { selection.id },
            set: { selection.id = $0 }
        )) {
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
}

/// Table row selection holder (see the view's toolchain note above).
@MainActor
final class TableRowSelection: ObservableObject {
    @Published var id: Track.ID?
}

// MARK: - Double-click bridge (AppKit)

/// Minimal AppKit bridge for reliable double-click detection on the native
/// SwiftUI `Table` (M3).
///
/// Why this exists: SwiftUI gesture modifiers (`TapGesture`, `.onTapGesture`,
/// `.simultaneousGesture`) do not reliably receive events from a `Table`'s
/// underlying `NSTableView` on macOS — the double click was silently dropped,
/// so playback never received its start signal. This bridge watches native
/// double-clicks with a *local event monitor*, hit-tests the stock
/// `NSTableView` under the cursor and maps the clicked row back onto the
/// track list.
///
/// Behaviour contract:
/// - Events are **never consumed** (`return event`), so single-click
///   selection, native arrow-key navigation and every other control remain
///   untouched.
/// - The `NSTableView` itself is never reconfigured (no `target`/`action`/
///   `doubleAction` overrides, no delegate changes).
/// - The clicked *row* is the source of truth for which track plays — the
///   selection binding is deliberately not consulted there, so a stale or
///   purely visual selection can never resolve the wrong track.
/// - Double-clicks outside a valid row are ignored. The app currently has
///   exactly one `NSTableView` (the track table).
/// - Starting playback on an already-playing row is permitted: a new explicit
///   request is a fresh queue snapshot (documented M3 rule), and
///   `PlaybackViewModel` invalidates pending stale operations itself.
/// - Keyboard interactions are deliberately **not** handled here: the
///   experimental Return-to-play shortcut was removed from M3, because a
///   SwiftUI key equivalent never reaches this view while the native table
///   owns focus, and Return handling through the monitor route kept
///   producing the macOS system beep. Native keyboard revisit is a future
///   milestone.
struct TableViewInteractionBridge: NSViewRepresentable {
    let tracks: [Track]
    let onPlayRequest: (Track) -> Void

    func makeNSView(context: Context) -> NSView {
        context.coordinator.sync(tracks: tracks, handler: onPlayRequest)
        context.coordinator.install()
        return NSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // Keep the coordinator's snapshot and handler in step with the
        // current view state (also after rescans).
        context.coordinator.sync(tracks: tracks, handler: onPlayRequest)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        private var monitor: Any?
        private var tracks: [Track] = []
        private var handler: ((Track) -> Void)?

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: .leftMouseUp
            ) { [weak self] event in
                self?.handleDoubleClick(event)
                return event        // mouse events are never consumed
            }
        }

        func sync(tracks: [Track], handler: @escaping (Track) -> Void) {
            self.tracks = tracks
            self.handler = handler
        }

        func teardown() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
        }

        // MARK: Double-click (row under the cursor is the source of truth)

        private func handleDoubleClick(_ event: NSEvent) {
            guard event.clickCount == 2,
                  let content = event.window?.contentView
            else { return }

            // The monitor callback runs on the main thread (AppKit event
            // dispatch); the isolation assumption below is therefore sound.
            let point = content.convert(event.locationInWindow, from: nil)
            guard let table = Self.tableViewUnder(point, in: content) else { return }
            let row = table.row(at: table.convert(event.locationInWindow, from: nil))
            guard row >= 0, row < tracks.count else { return }

            let track = tracks[row]
            MainActor.assumeIsolated {
                handler?(track)
            }
        }

        private static func tableViewInResponderChain(of view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            var node: NSView? = view
            while let current = node {
                if let table = current as? NSTableView { return table }
                node = current.superview
            }
            return nil
        }

        /// Finds the `NSTableView` under a window-space point: the hit-test
        /// view itself, then its superview chain, then (for nesting shapes
        /// SwiftUI may introduce) a bounded recursive descent.
        private static func tableViewUnder(
            _ point: NSPoint, in content: NSView
        ) -> NSTableView? {
            guard let hit = content.hitTest(point) else { return nil }
            if let table = tableViewInResponderChain(of: hit) { return table }
            return recursiveTableViewSearch(in: hit)
        }

        private static func recursiveTableViewSearch(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            for subview in view.subviews {
                if let table = recursiveTableViewSearch(in: subview) { return table }
            }
            return nil
        }
    }
}


// MARK: - Footer

// The former FooterBar was replaced by PlayerBarView in M3; the track count
// and the "Add Music Folder…" action moved into the source bar above.

