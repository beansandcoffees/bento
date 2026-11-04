import SwiftUI
import BentoCore

/// Upper-left source section (M4): a compact vertical list of the session's
/// music sources plus the add-folder action and the total track count.
///
/// All actions delegate to the existing `MusicLibraryViewModel` — no new
/// source-management logic is introduced here. The list scrolls
/// independently of the Now Playing section underneath; the track count
/// stays pinned under the list.
struct SourceSectionView: View {
    @ObservedObject var viewModel: MusicLibraryViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 2)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(viewModel.sources) { source in
                        SourceChipView(
                            source: source,
                            scanState: viewModel.scanStates[source.id] ?? .idle,
                            onRescan: { viewModel.rescan(sourceID: source.id) },
                            onCancelScan: { viewModel.cancelScan(sourceID: source.id) },
                            onRemove: { viewModel.removeSource(id: source.id) }
                        )
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }

            Text("\(viewModel.totalTrackCount) track\(viewModel.totalTrackCount == 1 ? "" : "s")")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text("Music Sources")
                .font(.headline)
            Spacer(minLength: 0)
            Button {
                viewModel.addSource()
            } label: {
                Image(systemName: "plus.circle")
            }
            .help("Add Music Folder…")
            .accessibilityLabel("Add Music Folder…")
        }
    }
}

// MARK: - Source chip

/// Compact source representation: name, status, rescan/cancel/remove actions.
/// Removal drops only the reference — source files are never touched.
/// Relocated from LibraryView in M4 to fill the narrower left column as a
/// full-width row (the flexible name field keeps the menu on the right edge).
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
                .frame(maxWidth: .infinity, alignment: .leading)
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
