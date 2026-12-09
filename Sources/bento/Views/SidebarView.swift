import SwiftUI
import BentoCore

/// Left sidebar (M5 Phase 2): vertically stacked navigation sections.
///
/// Section A — Music Sources: registered source rows with status symbol,
/// rescan / cancel / remove actions (via the row menu), multiple sources and
/// vertical scrolling. Clicking a row selects the source; the right-hand
/// track table then shows ONLY that source's tracks.
///
/// Section B — My Music: a single "All My Music" navigation item
/// (M5 Phase 3: real curated collection content lives behind it).
///
/// Section C — Playlists (M5 Phase 4): a functional "＋" control beside the
/// section heading creates a playlist through a native alert text field
/// (trimmed names; empty names are rejected). Every playlist is a selectable
/// navigation item with a native context menu offering Rename… and Delete
/// Playlist… (the latter confirmed by a dialog that explains exactly what is
/// and is NOT affected). The stored playlists render in creation order and
/// the section scrolls with the rest of the sidebar.
///
/// IMPORTANT (interaction contract): this sidebar deliberately uses plain
/// SwiftUI primitives (ScrollView/VStack/Buttons) and NOT `List` — SwiftUI
/// `List` is backed by an `NSTableView` on macOS. The track table's
/// double-click-to-play runs through the native `Table` `primaryAction`, so
/// no window-scoped `NSTableView` lookup exists anymore, but keeping the
/// sidebar table-free preserves the original guarantee that navigation
/// clicks can never reach playback and vice versa (sidebar rows are plain
/// views with `.onTapGesture` → navigation only). The playlist rows below
/// follow the same rule (plain views + native `.contextMenu`, no `List` row).
///
/// Source management logic is untouched — all actions delegate to the
/// existing `MusicLibraryViewModel`.
///
/// M6.3: the Music Sources section is collapsible (native disclosure
/// chevron, collapsed on every fresh launch). Its toggle is purely
/// visible-state: the registered sources, their scans and the ONE
/// navigation selection are never touched, so a selected source keeps its
/// content even while its row is hidden. All My Music and the Playlists
/// section stay visible at all times.
///
/// M6.4: "Remove Source" always asks for explicit confirmation first — the
/// dialog explains the atomic cascade (songs leave All My Music and all
/// playlists) and that original files are never touched.
struct SidebarView: View {
    @ObservedObject var viewModel: MusicLibraryViewModel
    @ObservedObject var navigation: LibraryNavigationModel
    /// M5 Phase 4: playlist records + all playlist CRUD operations.
    @ObservedObject var playlists: PlaylistsViewModel

    /// Naming dialog state (create OR rename; `@State` is unavailable in
    /// this toolchain — see the notes on `LibraryNavigationModel`).
    @StateObject private var naming = PlaylistNamingState()
    /// Pending deletion shown in the confirmation dialog.
    @StateObject private var deletion = PlaylistDeletionState()
    /// M6.4: source awaiting the destructive removal confirmation.
    @StateObject private var sourceRemoval = SourceRemovalState()
    /// M6.3: session-scoped disclosure state of the Music Sources section
    /// (COLLAPSED on every fresh launch; see `SourcesDisclosureState`).
    @StateObject private var sourcesDisclosure = SourcesDisclosureState()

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
        // Native naming sheet-as-alert: small, macOS-idiomatic text input for
        // creating and renaming playlists (Enter confirms, Esc cancels).
        .alert(naming.dialogTitle, isPresented: $naming.isPresented) {
            TextField("Playlist Name", text: $naming.name)
                .accessibilityLabel("Playlist name")
            Button("Cancel", role: .cancel) {}
            Button(naming.confirmButtonLabel) { confirmNameEntry() }
        } message: {
            Text(naming.dialogMessage)
        }
        // Native delete confirmation (M5 Phase 4 wording contract: says
        // exactly what is removed from bentō and what is NOT affected).
        .confirmationDialog(
            deletionDialog.title,
            isPresented: Binding(
                get: { deletion.pendingPlaylist != nil },
                set: { if !$0 { deletion.pendingPlaylist = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Playlist", role: .destructive) { confirmDeletion() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deletionDialog.message)
        }
        // M6.4 native removal confirmation: "Remove Source" is a
        // consequential, destructive action — it unregisters the source AND
        // (atomically) removes the source's songs from All My Music and all
        // playlists. The dialog is the ONLY path to `removeSource`.
        .confirmationDialog(
            sourceRemovalDialog.title,
            isPresented: Binding(
                get: { sourceRemoval.pendingSource != nil },
                set: { if !$0 { sourceRemoval.pendingSource = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove Source", role: .destructive) { confirmSourceRemoval() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(sourceRemovalDialog.message)
        }
    }

    // MARK: - Section A: Music Sources

    /// M6.3: the source ROWS are collapsible (disclosure chevron in the
    /// header, collapsed by default). The toggle ONLY changes this section's
    /// visibility — the authoritative navigation selection lives in
    /// `LibraryNavigationModel` and is untouched, so a selected source keeps
    /// its content view (and identity highlight after re-expanding) even
    /// while the rows are hidden. The ＋ button stays in the header so
    /// source registration remains discoverable while collapsed.
    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionHeader(
                title: "Music Sources",
                trailing: AnyView(addSourceButton),
                isDisclosed: sourcesDisclosure.isExpanded,
                onToggleDisclosure: { sourcesDisclosure.toggle() }
            )

            if sourcesDisclosure.isExpanded {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(viewModel.sources) { source in
                        SidebarSourceRow(
                            source: source,
                            scanState: viewModel.scanStates[source.id] ?? .idle,
                            isSelected: navigation.selection == .source(source.id),
                            onRescan: { viewModel.rescan(sourceID: source.id) },
                            onCancelScan: { viewModel.cancelScan(sourceID: source.id) },
                            onRemove: { sourceRemoval.pendingSource = source }
                        ) {
                            navigation.select(.source(source.id))
                        }
                    }
                }
                .padding(.horizontal, 8)
            }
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
        }
        .padding(.bottom, 8)
    }

    // MARK: - Section C: Playlists (M5 Phase 4)

    private var playlistsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionHeader(
                title: "Playlists",
                trailing: AnyView(addPlaylistButton)
            )

            VStack(alignment: .leading, spacing: 2) {
                if playlists.playlistCount == 0 {
                    Text("No playlists yet.\nClick ＋ to create one.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                }
                ForEach(playlists.playlists) { playlist in
                    SidebarNavItem(
                        label: playlist.name,
                        systemImage: "music.note.list",
                        isSelected: navigation.selection == .playlist(playlist.id)
                    ) {
                        navigation.select(.playlist(playlist.id))
                    }
                    .contextMenu {
                        Button("Rename…") { naming.beginRename(playlist) }
                        Button("Delete Playlist…", role: .destructive) {
                            deletion.pendingPlaylist = playlist
                        }
                    }
                    .padding(.horizontal, 8)
                }
            }
        }
        .padding(.bottom, 8)
    }

    private var addPlaylistButton: some View {
        Button {
            naming.beginCreate()
        } label: {
            Image(systemName: "plus.circle")
        }
        .buttonStyle(.borderless)
        .help("New Playlist…")
        .accessibilityLabel("New Playlist…")
    }

    // MARK: - Playlist naming / deletion plumbing

    private func confirmNameEntry() {
        if let targetID = naming.targetPlaylistID {
            // Rename: empty/whitespace-only input is rejected by the VM
            // (`.invalidName` — the record keeps its current name). The view
            // selection must not change on a successful rename.
            _ = playlists.renamePlaylist(id: targetID, to: naming.name)
        } else {
            // Create: an empty name deliberately creates nothing; persistence
            // failures surface via the warning banner in the content area.
            // On an applied creation the new playlist is selected immediately
            // so its empty content shows up on the right side (product rule).
            let result = playlists.createPlaylist(named: naming.name)
            if let newPlaylistID = result.playlistID {
                navigation.select(.playlist(newPlaylistID))
            }
        }
    }

    private func confirmDeletion() {
        guard let playlist = deletion.pendingPlaylist else { return }
        // Deletes ONLY bentō's stored reference list; audio files, My Music
        // and other playlists are never touched. Sidebar rerouting runs
        // through `PlaylistsViewModel.onPlaylistDeleted`.
        _ = playlists.deletePlaylist(id: playlist.id)
    }

    private var deletionDialog: (title: String, message: String) {
        let name = deletion.pendingPlaylist?.name ?? ""
        return (
            title: "Delete “\(name)”?",
            message: "The playlist will be removed from bentō. The original audio files will NOT be deleted, and My Music and other playlists are not affected."
        )
    }

    // MARK: - M6.4 source removal confirmation

    /// Confirmed removal: the ONE atomic store mutation (unregister + retire
    /// + membership cascade) runs through the library ViewModel; observer
    /// synchronization and playback/navigation routing fire from there.
    private func confirmSourceRemoval() {
        guard let source = sourceRemoval.pendingSource else { return }
        sourceRemoval.pendingSource = nil
        viewModel.removeSource(id: source.id)
    }

    private var sourceRemovalDialog: (title: String, message: String) {
        let name = sourceRemoval.pendingSource?.name ?? "source"
        return (
            title: "Remove “\(name)”?",
            message: "Removing this source will also remove its songs from All My Music and all playlists.\n\nYour original music files will not be deleted or modified."
        )
    }

    /// Section heading. M6.3: when `onToggleDisclosure` is given, a native
    /// disclosure chevron (Finder/NSOutlineView style: `chevron.right` ⇄
    /// `chevron.down`) is rendered BEFORE the title and toggles the section
    /// rows — the click target is ONLY the chevron button, never the whole
    /// header row (the trailing control must not be nested in a tappable
    /// ancestor). Sections without a disclosure (My Music, Playlists) are
    /// rendered unchanged.
    private func sectionHeader(
        title: String,
        trailing: AnyView?,
        isDisclosed: Bool? = nil,
        onToggleDisclosure: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 6) {
            if let onToggleDisclosure {
                Button(action: onToggleDisclosure) {
                    Image(systemName: isDisclosed == true
                        ? "chevron.down"
                        : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(isDisclosed == true
                    ? "Hide Music Sources"
                    : "Show Music Sources")
                .accessibilityLabel(isDisclosed == true
                    ? "Collapse Music Sources"
                    : "Expand Music Sources")
                .padding(.leading, 4)
            }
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

// MARK: - Music Sources disclosure state (M6.3)

/// Session-scoped collapse state of the "Music Sources" sidebar section.
/// COLLAPSED (`isExpanded == false`) on EVERY fresh launch — the M6.3
/// product rule: All My Music is the navigation center; sources stay
/// registered/scanable and are only hidden from the sidebar. Deliberately
/// NOT persisted (no new setting) and NOT derived from other state: a pure
/// minimal launch-time `false` seed. Toggling must never touch source
/// registration, scans or the navigation selection (it lives entirely in
/// this store beside the view).
///
/// Toolchain note: an ObservableObject store instead of `@State` — the
/// installed Command Line Tools lack the `SwiftUIMacros` plugin (same
/// pattern as the sidebar dialog states above).
internal final class SourcesDisclosureState: ObservableObject {
    @Published var isExpanded = false

    /// Expands ⇄ collapses the source rows. Collapsing hides ONLY the rows:
    /// a selected source keeps its content view, playback and registration.
    @MainActor
    func toggle() {
        isExpanded.toggle()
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

// MARK: - Playlist naming state (M5 Phase 4)

/// Drives the native naming alert (create + rename flow). `@State` cannot be
/// used in this toolchain (missing SwiftUIMacros plugin — see the notes on
/// `LibraryNavigationModel`), so the dialog state lives in a small
/// `@StateObject` store beside the sidebar.
@MainActor
private final class PlaylistNamingState: ObservableObject {
    @Published var isPresented = false

    /// The current text field content; prefilled with the sensible default
    /// ("New Playlist") for creation and with the CURRENT name for rename.
    @Published var name = ""

    /// nil ⇒ create flow; non-nil ⇒ rename that playlist (UUID preserved).
    @Published var targetPlaylistID: UUID?

    /// Dynamic dialog title depending on the flow.
    var dialogTitle: String { targetPlaylistID == nil ? "New Playlist" : "Rename Playlist" }

    /// Dynamic confirm button label depending on the flow.
    var confirmButtonLabel: String { targetPlaylistID == nil ? "Create" : "Save" }

    var dialogMessage: String {
        "Playlists store references to your music; the audio files themselves are never touched."
    }

    func beginCreate() {
        targetPlaylistID = nil
        name = PlaylistsViewModel.defaultNewPlaylistName
        isPresented = true
    }

    func beginRename(_ playlist: PlaylistRecord) {
        targetPlaylistID = playlist.id
        name = playlist.name          // show the CURRENT name when editing
        isPresented = true
    }
}

// MARK: - Playlist deletion state (M5 Phase 4)

/// Holds the playlist awaiting its confirmation dialog. Deleting ALWAYS goes
/// through this dialog — the destructive action never fires directly from
/// the context menu.
@MainActor
private final class PlaylistDeletionState: ObservableObject {
    @Published var pendingPlaylist: PlaylistRecord?
}

// MARK: - Source removal state (M6.4)

/// Holds the source awaiting its destructive removal confirmation (M6.4).
/// "Remove Source" ALWAYS goes through this dialog — the destructive action
/// never fires directly from the row menu, and Cancel changes nothing at all
/// (no registration, membership, playlist, playback or persistence touch).
@MainActor
final class SourceRemovalState: ObservableObject {
    @Published var pendingSource: MusicSource?
}
