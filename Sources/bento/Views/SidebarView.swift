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
///
/// Settings (feat/sidebar-appearance-settings): a gear button in the
/// branding footer (right side of the version row) opens the temporary
/// Settings panel, which REPLACES the visible navigation while open. The
/// navigation is only opacity-hidden (kept mounted), so its scroll
/// position and selection survive open/close; the footer (wordmark +
/// version) stays in place in both modes.
struct SidebarView: View {
    @ObservedObject var viewModel: MusicLibraryViewModel
    @ObservedObject var navigation: LibraryNavigationModel
    /// M5 Phase 4: playlist records + all playlist CRUD operations.
    @ObservedObject var playlists: PlaylistsViewModel
    /// Appearance preference (feat/sidebar-appearance-settings): the
    /// Settings panel's Theme radio group binds to it.
    @ObservedObject var appearance: AppearanceSettingsModel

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

    /// M7 final: session-scoped disclosure states of the Music and
    /// Playlists sections (EXPANDED at launch — same pattern as the Music
    /// Sources disclosure, which keeps its own collapsed-launch rule).
    /// Toggling only changes row visibility: navigation selection, the open
    /// view and playback are never touched.
    @StateObject private var musicDisclosure = SidebarSectionDisclosureState(startsExpanded: true)
    @StateObject private var playlistsDisclosure = SidebarSectionDisclosureState(startsExpanded: true)

    /// Settings panel presentation (feat/sidebar-appearance-settings):
    /// session-scoped, NOT persisted — every launch starts on the
    /// navigation. Opening/closing only flips this flag.
    @StateObject private var settingsPanel = SettingsPanelState()

    /// M7: selects the wordmark variant (Light/Dark SVG) for the branding
    /// footer.
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // M7 iteration 2/3: the branding footer is pinned to the BOTTOM
        // LEADING of the sidebar — leading edge aligned with the sidebar
        // content (same 16 pt inset as the section headers), bottom edge
        // aligned with the player card's bottom edge (same 12 pt inset).
        // Build 2 evidence: the ZStack's default center alignment had
        // centered the footer horizontally. Long sidebar content scrolls
        // ABOVE the footer: the footer carries an opaque window-background
        // fill and the scroll content keeps bottom clearance.
        ZStack(alignment: .bottomLeading) {
            ScrollView(showsIndicators: true) {
                VStack(alignment: .leading, spacing: 0) {
                    sourcesSection
                    musicSection
                    playlistsSection
                }
                // Clearance so the last section stays reachable above the
                // pinned footer.
                .padding(.bottom, 72)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Settings open: the navigation is hidden but KEPT MOUNTED so
            // its scroll position and selection survive the open/close
            // round trip. Hit testing is disabled while hidden (only the
            // panel is interactive) and it is removed from the
            // accessibility tree (VoiceOver sees only the panel).
            .opacity(settingsPanel.isPresented ? 0 : 1)
            .allowsHitTesting(!settingsPanel.isPresented)
            .accessibilityHidden(settingsPanel.isPresented)

            if settingsPanel.isPresented {
                // The panel carries its own opaque window-background fill
                // and fully covers the navigation beneath it. It spans the
                // same column above the pinned footer.
                SettingsPanelView(
                    appearance: appearance,
                    onClose: { settingsPanel.isPresented = false }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            brandingFooter
                .background(M7Color.windowBackground)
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
                VStack(alignment: .leading, spacing: 12) {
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
                .padding(.horizontal, 12)
            }
        }
        .padding(.bottom, 16)
    }

    private var addSourceButton: some View {
        Button {
            viewModel.addSource()
        } label: {
            Image(systemName: "plus")
                // M7 iteration 3: plain plus without a circle; medium weight
                // keeps it visible next to the uppercase section title.
                .font(.body.weight(.medium))
                .foregroundStyle(M7Color.textPrimary)
        }
        .buttonStyle(.borderless)
        .help("Add Music Folder…")
        .accessibilityLabel("Add Music Folder…")
    }

    // MARK: - Section B: Music (M7 iteration 4 rename, M7 final collapsible)
    //
    // Visible label only: the section header reads "Music", the entry
    // "Songs", and the content title "Songs". The underlying navigation
    // identity (`.myMusic`) and all stored data (the built-in curated
    // collection + membership) are unchanged; membership menu labels
    // ("Add to/Remove from My Music") keep the identity name.
    //
    // M7 final: the section is collapsible like Music Sources (session-
    // scoped disclosure, EXPANDED at launch). Collapsing only hides the
    // rows — the navigation selection, the open view and playback are
    // untouched. The Songs entry uses the native `list.bullet` symbol.
    private var musicSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionHeader(
                title: "Music",
                trailing: nil,
                isDisclosed: musicDisclosure.isExpanded,
                onToggleDisclosure: { musicDisclosure.toggle() }
            )

            if musicDisclosure.isExpanded {
                SidebarNavItem(
                    label: "Songs",
                    systemImage: "list.bullet",
                    isSelected: navigation.selection == .myMusic
                ) {
                    navigation.select(.myMusic)
                }
                .padding(.horizontal, 12)
            }
        }
        .padding(.bottom, 16)
    }

    // MARK: - Section C: Playlists (M5 Phase 4)

    private var playlistsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionHeader(
                title: "Playlists",
                trailing: AnyView(addPlaylistButton),
                isDisclosed: playlistsDisclosure.isExpanded,
                onToggleDisclosure: { playlistsDisclosure.toggle() }
            )

            if playlistsDisclosure.isExpanded {
                // Row alignment: this container carries the SAME 12 pt inset
                // as the Music Sources rows — the SidebarNavItem rows already
                // add their internal 8 pt, so icons sit at 20 pt and labels
                // at 42 pt, aligned with the Songs row and the section
                // header titles. No additional per-row padding here (that
                // extra inset misaligned the playlist rows until M7 fix).
                VStack(alignment: .leading, spacing: 12) {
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
                    }
                }
                .padding(.horizontal, 12)
            }
        }
        .padding(.bottom, 16)
    }

    private var addPlaylistButton: some View {
        Button {
            naming.beginCreate()
        } label: {
            Image(systemName: "plus")
                // M7 iteration 3: plain plus without a circle.
                .font(.body.weight(.medium))
                .foregroundStyle(M7Color.textPrimary)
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

    /// Section heading. M6.3/M7 final: when `onToggleDisclosure` is given,
    /// a native disclosure chevron (Finder/NSOutlineView style:
    /// `chevron.right` ⇄ `chevron.down`) is rendered BEFORE the title and
    /// toggles the section rows — the click target is ONLY the chevron
    /// button, never the whole header row (the trailing control must not be
    /// nested in a tappable ancestor). All three sections (Music Sources,
    /// Music, Playlists) share the same geometry, so chevrons, labels and
    /// leading edges align across the sidebar. Help and accessibility
    /// labels are derived from the title.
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
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(isDisclosed == true
                    ? "Hide \(title)"
                    : "Show \(title)")
                .accessibilityLabel(isDisclosed == true
                    ? "Collapse \(title)"
                    : "Expand \(title)")
            }
            Text(title.uppercased())
                // M7: Sidebar "Title" — 12 pt, Medium, Uppercase.
                .font(M7Type.sidebarSectionTitle)
                .foregroundStyle(M7Color.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if let trailing {
                trailing
            }
        }
        // M7 iteration 4: slightly more internal horizontal padding on both
        // sides (section labels and footer share the content's leading
        // edge; source rows add their own 8 pt → 20 pt effective).
        .padding(.horizontal, 20)
        .padding(.top, 10)
        // M7: documented "Gap between Areas title and Entries" — 16 px.
        .padding(.bottom, 16)
    }
}

// MARK: - Branding footer (M7 Build 1)

/// Wordmark + version pinned to the bottom of the sidebar. The wordmark
/// uses the SUPPLIED vector SVGs (one per appearance, fills baked into the
/// files), rendered natively by AppKit's SVG engine at the documented
/// starting width of 62 pt (aspect ratio preserved). The version is
/// displayed SEPARATELY below the wordmark and is read from the app
/// bundle's `CFBundleShortVersionString` with a "v" prefix.
private extension SidebarView {
    var brandingFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let wordmark = M7Theme.wordmarkImage(dark: colorScheme == .dark) {
                Image(nsImage: wordmark)
                    .resizable()
                    .scaledToFit()
                    // M7 final: 72 pt wide (aspect ratio preserved).
                    .frame(width: M7Layout.wordmarkWidth)
                    .accessibilityLabel("bentō")
            }
            // Version row (feat/sidebar-appearance-settings): the gear
            // button shares this row on the TRAILING edge — same row, same
            // visual line as the version note.
            HStack(spacing: 8) {
                Text(M7Theme.displayVersion)
                    .font(M7Type.versionNote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Version \(M7Theme.displayVersion)")
                Spacer(minLength: 0)
                settingsButton
            }
        }
        // M7 iteration 4: internal horizontal padding matches the section
        // labels (content leading edge); the bottom inset uses the SHARED
        // bottom layout reference — identical to the player card's bottom
        // inset, so the footer bottom tracks the player card bottom (NOT
        // the library panel's height) and stays put while resizing.
        .padding(.horizontal, 20)
        .padding(.bottom, M7Layout.windowBottomInset)
    }

    /// Gear button (feat/sidebar-appearance-settings): opens the temporary
    /// Settings panel — the shared compact `M7IconButton` (same style and
    /// hit area as the panel's close button).
    ///
    /// While Settings is open the gear is HIDDEN but its frame is
    /// reserved (opacity, not conditional removal): the version row keeps
    /// its exact geometry, so closing the panel shows the gear again with
    /// NO footer layout shift. Hidden also for hit testing and the
    /// accessibility tree (VoiceOver sees only the open panel).
    private var settingsButton: some View {
        M7IconButton(
            systemImage: "gearshape",
            accessibilityDescription: "Open Settings",
            helpText: "Open Settings",
            action: { settingsPanel.isPresented = true }
        )
        .opacity(settingsPanel.isPresented ? 0 : 1)
        .allowsHitTesting(!settingsPanel.isPresented)
        .accessibilityHidden(settingsPanel.isPresented)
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
            leadingSymbol
                .frame(width: 16)
            Text(source.name)
                .font(M7Type.sidebarEntry)
                .foregroundStyle(M7Color.textPrimary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(source.url.path)
            statusBadge
                .frame(width: 12)
            Menu {
                Button("Rescan", action: onRescan)
                if isScanning {
                    Button("Cancel Scan", action: onCancelScan)
                        .disabled(!isScanning)
                    Divider()
                }
                Button("Remove Source", role: .destructive, action: onRemove)
            } label: {
                Image(systemName: "ellipsis")
                    // M7 iteration 3: ONE plain ellipsis per source — the
                    // duplicate popup chevron is hidden; the menu itself
                    // (Rescan / Cancel Scan / Remove Source) is unchanged.
                    .foregroundStyle(M7Color.textPrimary)
            }
            .controlSize(.small)
            .fixedSize()
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 5)
                // M7 selection fill: visible, accent-based (NOT the
                // documented Hover colors).
                .fill(isSelected ? M7Color.selectionFill : .clear)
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

    // MARK: - Source row icons (M7 final)

    /// Leading slot of every source row: the outline `folder` symbol —
    /// folder-based sources are ALWAYS folders, including mounted network
    /// folders (a NAS share mounted in the file system is a folder). A
    /// dedicated server/rack symbol is RESERVED for a future explicit
    /// server source type; no new source type is introduced in this pass.
    /// While scanning, the transient spinner occupies the slot (meaningful
    /// indicator); the routine scan-success state stays invisible.
    /// Icons use the normal theme foreground color, including on selected
    /// rows.
    private var leadingSymbol: some View {
        Group {
            if isScanning {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Image(systemName: "folder")
                    .foregroundStyle(M7Color.textPrimary)
            }
        }
        .frame(width: 16)
    }

    /// Reserved trailing slot for the MEANINGFUL status indicators (scan
    /// failed / source offline / scan cancelled) so the ellipsis menu keeps
    /// the same position across healthy and problem rows. Scanning shows
    /// its spinner in the leading slot; routine success stays invisible.
    @ViewBuilder
    private var statusBadge: some View {
        switch scanState {
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .help("Scan failed")
        case .unavailable:
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .help(rowUnavailableHint)
        case .cancelled:
            Image(systemName: "slash.circle")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .help("Scan cancelled")
        default:
            Color.clear
        }
    }

    /// Short offline hint for the status badge tooltip (full path tooltip
    /// stays on the name).
    private var rowUnavailableHint: String {
        switch scanState {
        case .unavailable(let message):
            return message.isEmpty ? "Source not available" : message
        default:
            return "Source not available"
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

// MARK: - Sidebar section disclosure states (M7 final)

/// Session-scoped disclosure state of a collapsible sidebar section (M7
/// final: Music and Playlists join Music Sources). Same pattern as the
/// source-section store: an ObservableObject beside the view instead of
/// `@State` (toolchain note: no `SwiftUIMacros` plugin). Toggling ONLY
/// changes row visibility — navigation selection, the open view and
/// playback are never touched, and a selected row keeps its highlight
/// after re-expanding.
@MainActor
final class SidebarSectionDisclosureState: ObservableObject {
    @Published var isExpanded: Bool

    init(startsExpanded: Bool) {
        isExpanded = startsExpanded
    }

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
                // M7 iteration 2: text AND icon use the normal theme
                // foreground on selected items (no orange/accent text);
                // the visible selection comes from the background fill.
                .foregroundStyle(M7Color.textPrimary)
            Text(label)
                .font(M7Type.sidebarEntry)
                .foregroundStyle(M7Color.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 5)
                // M7 selection fill: visible, accent-based (NOT the
                // documented Hover colors); shared with the table rows.
                .fill(isSelected ? M7Color.selectionFill : .clear)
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
