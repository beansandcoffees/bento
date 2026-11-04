import SwiftUI
import BentoCore

/// Main browsing area for one or more session sources.
/// Placeholder-layout only; the final design will come from Figma.
struct LibraryView: View {
    @ObservedObject var viewModel: MusicLibraryViewModel

    var body: some View {
        VStack(spacing: 0) {
            sourceBar
            Divider()
            trackArea
            Divider()
            FooterBar(viewModel: viewModel)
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
                TrackListView(tracks: viewModel.allTracks)
                    .opacity(tracksVisible(with: state) ? 1 : 0)

                if !tracksVisible(with: state) {
                    trackAreaState(state)
                }
            }
        } else {
            TrackListView(tracks: viewModel.allTracks)
        }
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
struct TrackListView: View {
    let tracks: [Track]

    var body: some View {
        Table(tracks) {
            TableColumn("Title", value: \.displayTitle)
            TableColumn("Artist") { Text($0.artist ?? "—") }
                .width(min: 90, ideal: 150)
            TableColumn("Album") { Text($0.album ?? "—") }
                .width(min: 90, ideal: 150)
            TableColumn("Duration", value: \.durationText)
                .width(ideal: 70)
        }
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

// MARK: - Footer

struct FooterBar: View {
    @ObservedObject var viewModel: MusicLibraryViewModel

    var body: some View {
        HStack(spacing: 8) {
            Text("\(viewModel.totalTrackCount) track\(viewModel.totalTrackCount == 1 ? "" : "s")")
                .foregroundStyle(.secondary)
            Text("•").foregroundStyle(.secondary)
            Text("Session only — sources are not stored between launches.")
                .foregroundStyle(.secondary)
            Spacer()
            Button("Add Music Folder…") { viewModel.addSource() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}
