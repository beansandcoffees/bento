import SwiftUI
import BentoCore

/// Left sidebar (M5 Phase 2): vertically stacked navigation sections.
///
/// Section A — Music Sources: registered source rows with status symbol,
/// rescan / cancel / remove actions (via the row menu), multiple sources and
/// vertical scrolling. Clicking a row selects the source; the right-hand
/// track table then shows ONLY that source's tracks.
///
/// Section B — My Music: a single "All My Music" navigation item. Membership
/// management is NOT implemented in Phase 2, so no collection content is
/// invented here — the right side shows an explicit empty state.
///
/// Section C — Playlists: header with an honest empty state. Creation,
/// renaming and deletion are OUT OF SCOPE for Phase 2: there is NO add
/// button, and no persisted playlist records exist yet to list.
///
/// IMPORTANT (double-click bridge contract): this sidebar deliberately uses
/// plain SwiftUI primitives (ScrollView/VStack/Buttons) and NOT `List` —
/// SwiftUI `List` is backed by an `NSTableView` on macOS, which would race
/// with `TableViewInteractionBridge`'s window-scoped `NSTableView` lookup
/// for double-click-to-play. With ScrollView primitives the window contains
/// exactly ONE `NSTableView`: the track table. This is the smallest robust
/// guarantee that navigation clicks can never reach playback and vice versa.
///
/// Source management logic is untouched — all actions delegate to the
/// existing `MusicLibraryViewModel`.
struct SidebarView: View {
    @ObservedObject var viewModel: MusicLibraryViewModel
    @ObservedObject var navigation: LibraryNavigationModel

    var body: some View {
        ScrollView(showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                sourcesSection
                myMusicSection()
                playlistsSection
            }
            .padding(.bottom, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Section A: Music Sources

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionHeader(
                title: "Music Sources",
                trailing: AnyView(addSourceButton)
            )

            VStack(alignment: .leading, spacing: 2) {
                ForEach(viewModel.sources) { source in
                    SidebarSourceRow(
                        source: source,
                        scanState: viewModel.scanStates[source.id] ?? .idle,
                        isSelected: navigation.selection == .source(source.id),
                        onRescan: { viewModel.rescan(sourceID: source.id) },
                        onCancelScan: { viewModel.cancelScan(sourceID: source.id) },
                        onRemove: { viewModel.removeSource(id: source.id) }
                    ) {
                        navigation.select(.source(source.id))
                    }
                }
            }
            .padding(.horizontal, 8)
        }
        .padding(.bottom, 8)
    }

    private var addSourceButton: some View {
        Button {
            viewModel.addSource()
        } label: {
            Image(systemName: "plus.circle")
        }
        .buttonStyle(.borderless)
        .help("Add Music Folder…")
        .accessibilityLabel("Add Music Folder…")
    }

    // MARK: - Section B: My Music

    private func myMusicSection() -> some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionHeader(title: "My Music", trailing: nil)

            SidebarNavItem(
                label: "All My Music",
                systemImage: "music.note.list",
                isSelected: navigation.selection == .myMusic
            ) {
                navigation.select(.myMusic)
            }
            .padding(.horizontal, 8)

            Text("Personal collection — coming in a later phase.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
        }
        .padding(.bottom, 8)
    }

    // MARK: - Section C: Playlists

    private var playlistsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionHeader(title: "Playlists", trailing: nil)

            Text("No playlists yet.\nManagement arrives in a later phase.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
        }
    }

    private func sectionHeader(title: String, trailing: AnyView?) -> some View {
        HStack(spacing: 6) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if let trailing {
                trailing
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }
}

// MARK: - Source row
//
// Compact selectable representation of one source: status symbol, name and
// the rescan/cancel/remove menu. Removal drops only the reference — source
// files are never touched. Unavailable sources keep their registered state
// and stay selectable (the right side explains the blocked scan).

struct SidebarSourceRow: View {
    let source: MusicSource
    let scanState: ScanState
    let isSelected: Bool
    let onRescan: () -> Void
    let onCancelScan: () -> Void
    let onRemove: () -> Void
    let onSelect: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            statusSymbol
                .frame(width: 16)
            Text(source.name)
                .font(.body)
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
            .controlSize(.small)
            .fixedSize()
            .menuStyle(.borderlessButton)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(isSelected ? Color.accentColor.opacity(0.25) : .clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            // Navigation ONLY — sidebar clicks must never start playback
            // (there is no NSTableView here that the bridge could attach to).
            onSelect()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(source.name)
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
                .controlSize(.mini)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.caption2)
                .foregroundStyle(.secondary)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption2)
                .foregroundStyle(.secondary)
        case .unavailable:
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.caption2)
                .foregroundStyle(.secondary)
        case .cancelled:
            Image(systemName: "slash.circle")
                .font(.caption2)
                .foregroundStyle(.secondary)
        case .idle:
            Image(systemName: "circle")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Generic navigation item (Section B — extensible later)

/// Single selectable navigation row (plain views — see the NSTableView note
/// on `SidebarView`).
private struct SidebarNavItem: View {
    let label: String
    let systemImage: String
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .frame(width: 16)
                .foregroundStyle(.secondary)
            Text(label)
                .font(.body)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(isSelected ? Color.accentColor.opacity(0.25) : .clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(label)
    }
}
