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
/// M6.3: the Music Sources section is collapsible via ONE disclosure
/// button (chevron + section title, collapsed on every fresh launch).
/// Its toggle is purely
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
        // feat/playlist-emoji shared dialog: ONE sheet for "New Playlist"
        // AND the "Rename…" context-menu action — name field with a 60×60
        // emoji control to its left (click opens the native macOS Emoji &
        // Symbols picker straight into the emoji draft), Remove Emoji,
        // Cancel/Create|Save. Invalid input keeps the dialog open with an
        // inline error; a successful confirmation writes name AND emoji in
        // ONE mutation and closes the dialog.
        .sheet(isPresented: $naming.isPresented) {
            PlaylistDialogSheet(
                state: naming,
                onConfirm: { confirmNameEntry() },
                onCancel: { naming.isPresented = false }
            )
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

    /// M6.3: the source ROWS are collapsible (disclosure button in the
    /// header: chevron AND section title, collapsed by default). The
    /// toggle ONLY changes this section's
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
        // Shared compact icon button (fix/sidebar-interaction): the SAME
        // rest look, hover/pressed fills, 24 × 24 pt hit area and
        // pointing-hand cursor as the Settings gear. The Add Music Source
        // flow (native folder picker) is untouched. This stays a SIBLING
        // of the section's disclosure button — it must never toggle it.
        M7IconButton(
            systemImage: "plus",
            accessibilityDescription: "Add Music Folder…",
            helpText: "Add Music Folder…",
            action: { viewModel.addSource() }
        )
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
                            emoji: playlist.emoji,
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
        // Shared compact icon button (fix/sidebar-interaction): the SAME
        // rest look, hover/pressed fills, 24 × 24 pt hit area and
        // pointing-hand cursor as the Settings gear. The shared playlist
        // dialog flow (create/rename) is untouched. This stays a SIBLING
        // of the section's disclosure button — it must never toggle it.
        M7IconButton(
            systemImage: "plus",
            accessibilityDescription: "New Playlist…",
            helpText: "New Playlist…",
            action: { naming.beginCreate() }
        )
    }

    // MARK: - Playlist naming / deletion plumbing

    /// Confirms the shared dialog: the VM validates BOTH drafts and
    /// persists name + emoji in ONE mutation. Invalid input keeps the
    /// dialog open with the drafts untouched and shows the matching inline
    /// error — NO write and no in-memory change. All other outcomes close
    /// the dialog (persistence failures surface through the content-area
    /// warning banner).
    private func confirmNameEntry() {
        if let targetID = naming.targetPlaylistID {
            // Rename: the record keeps its identity; only the display
            // fields change. The view selection must not change on a
            // successful rename.
            handleNamingOutcome(
                playlists.renamePlaylist(id: targetID, to: naming.name, emoji: naming.emojiDraft)
            )
        } else {
            // Create: an empty name deliberately creates nothing; persistence
            // failures surface via the warning banner in the content area.
            // On an applied creation the new playlist is selected immediately
            // so its empty content shows up on the right side (product rule).
            let result = playlists.createPlaylist(named: naming.name, emoji: naming.emojiDraft)
            if handleNamingOutcome(result.outcome), let newPlaylistID = result.playlistID {
                navigation.select(.playlist(newPlaylistID))
            }
        }
    }

    /// Maps the VM outcome to the dialog: rejection → inline error + open
    /// dialog (false); acceptance → close (true).
    @discardableResult
    private func handleNamingOutcome(_ outcome: PlaylistsViewModel.MutationOutcome) -> Bool {
        switch outcome {
        case .invalidName:
            naming.nameError = "Please enter a playlist name."
            return false
        case .invalidEmoji:
            naming.emojiError = Self.emojiErrorMessage(for: naming.emojiDraft)
            return false
        default:
            naming.isPresented = false
            return true
        }
    }

    /// Inline error for a rejected emoji draft (mirrors the VM's
    /// single-emoji rule in plain UI wording).
    private static func emojiErrorMessage(for raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count > 1 {
            return "Please use exactly one emoji (flags, skin tones and combined emoji count as one)."
        }
        return "Please use a single emoji."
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

    /// Section heading. M6.3/M7 final + fix/sidebar-interaction: when
    /// `onToggleDisclosure` is given, ONE borderless button renders the
    /// native disclosure chevron (Finder/NSOutlineView style:
    /// `chevron.right` ⇄ `chevron.down`) AND the uppercase section title
    /// as its combined label — clicking the chevron, the title or the gap
    /// between them toggles the section rows EXACTLY ONCE (a single
    /// button, no nested gestures). The trailing control (Plus) remains a
    /// SIBLING outside this button, so it can never trigger the toggle
    /// (no nested tappable ancestor). All three sections (Music Sources,
    /// Music, Playlists) share the same geometry, so chevrons, labels and
    /// leading edges align across the sidebar. The tooltip is derived
    /// from the title; VoiceOver reads the section title as the element
    /// label and the disclosure state (Expanded/Collapsed) as its value.
    private func sectionHeader(
        title: String,
        trailing: AnyView?,
        isDisclosed: Bool? = nil,
        onToggleDisclosure: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 6) {
            if let onToggleDisclosure {
                Button(action: onToggleDisclosure) {
                    HStack(spacing: 6) {
                        Image(systemName: isDisclosed == true
                            ? "chevron.down"
                            : "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 16, height: 16)
                        Text(title.uppercased())
                            // M7: Sidebar "Title" — 12 pt, Medium, Uppercase.
                            .font(M7Type.sidebarSectionTitle)
                            .foregroundStyle(M7Color.textPrimary)
                            .lineLimit(1)
                            // The full section title must NEVER compress:
                            // it claims its ideal width FIRST and the
                            // trailing spacer absorbs what remains (the
                            // sidebar budget is fixed — see below).
                            .layoutPriority(1)
                    }
                    // The FULL combined label is the click target,
                    // including the gap between chevron and title.
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(isDisclosed == true
                    ? "Hide \(title)"
                    : "Show \(title)")
                // VoiceOver: section title + disclosure state on ONE
                // element (the state change is announced on toggle).
                .accessibilityLabel(title)
                .accessibilityValue(isDisclosed == true
                    ? "Expanded"
                    : "Collapsed")
            } else {
                Text(title.uppercased())
                    // M7: Sidebar "Title" — 12 pt, Medium, Uppercase.
                    .font(M7Type.sidebarSectionTitle)
                    .foregroundStyle(M7Color.textPrimary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if let trailing {
                trailing
            }
        }
        // M7 iteration 4: slightly more internal horizontal padding on both
        // sides (section labels and footer share the content's leading
        // edge; source rows add their own 8 pt → 20 pt effective).
        //
        // fix/sidebar-interaction review pass: the TRAILING inset is
        // 10 pt tighter than the leading inset. The 24 × 24 pt Plus hit
        // areas (double the previous glyph-sized targets) pushed the
        // header row past the FIXED 190 pt sidebar budget (ContentView)
        // and truncated "MUSIC SOURCES" — at EVERY window width, because
        // the sidebar column width never changes with the window. With
        // the tighter trailing inset the title (≈ 94 pt at 13 mono
        // characters) + chevron + spacings + the 24 pt Plus target fit on
        // ONE line with clear space before the Plus button; both Plus
        // buttons keep the same inset and stay aligned, and the footer
        // gear uses the SAME 10 pt trailing inset (same horizontal
        // position).
        .padding(.leading, 20)
        .padding(.trailing, 10)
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
        // fix/sidebar-interaction review pass: the TRAILING inset is the
        // same 10 pt the section headers use, so the gear shares the
        // EXACT horizontal position of the Plus buttons' right edges
        // (the version text keeps the leading 20 pt).
        .padding(.leading, 20)
        .padding(.trailing, 10)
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
    /// fix/sidebar-interaction: while hidden it reports
    /// `isInteractive: false`, so the pointing-hand cursor is restored at
    /// the exact moment input stops — a hover-exit event cannot be
    /// delivered while hit testing is disabled.
    private var settingsButton: some View {
        M7IconButton(
            systemImage: "gearshape",
            accessibilityDescription: "Open Settings",
            helpText: "Open Settings",
            action: { settingsPanel.isPresented = true },
            isInteractive: !settingsPanel.isPresented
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
///
/// feat/playlist-emoji: playlist rows may pass `emoji` to REPLACE the
/// SF-symbol in the leading slot with their stored single emoji. The slot
/// geometry is IDENTICAL for both variants (fixed 16 pt frame), so labels
/// stay aligned with the Songs row and the section headers, and the label
/// width (and thus truncation) is unchanged. Without an emoji the row
/// renders exactly as before.
private struct SidebarNavItem: View {
    let label: String
    let systemImage: String
    var emoji: String? = nil
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if let emoji {
                Text(emoji)
                    // 12 pt (proposal): an Apple emoji renders ≈ 14–15 pt
                    // wide at this size, so the full cluster fits the SAME
                    // 16 pt slot the SF symbol uses.
                    .font(M7Type.regular(12))
                    .lineLimit(1)
                    .frame(width: 16)
                    .foregroundStyle(M7Color.textPrimary)
            } else {
                Image(systemName: systemImage)
                    .frame(width: 16)
                    // M7 iteration 2: text AND icon use the normal theme
                    // foreground on selected items (no orange/accent text);
                    // the visible selection comes from the background fill.
                    .foregroundStyle(M7Color.textPrimary)
            }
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
        .accessibilityLabel(emoji.map { "\($0) \(label)" } ?? label)
    }
}

// MARK: - Playlist dialog state (M5 Phase 4, feat/playlist-emoji shared dialog)

/// Drives the SHARED playlist dialog (create + rename, name + emoji).
/// `@State` cannot be used in this toolchain (missing SwiftUIMacros plugin —
/// see the notes on `LibraryNavigationModel`), so the dialog state lives in
/// a small `@StateObject` store beside the sidebar. Both drafts are reset to
/// the CURRENT stored values on every open, so a Cancel can never leak a
/// stale draft into a later session of the dialog.
@MainActor
private final class PlaylistNamingState: ObservableObject {
    @Published var isPresented = false

    /// The current NAME field content; prefilled with the sensible default
    /// ("New Playlist") for creation and with the CURRENT name for rename.
    @Published var name = ""

    /// feat/playlist-emoji: the current EMOJI draft; prefilled with the
    /// stored emoji for rename and empty when none is stored. The emoji
    /// control writes it through the dedicated capture receiver; empty =
    /// no emoji.
    @Published var emojiDraft = ""

    /// feat/playlist-emoji: the DEDICATED, invisible Emoji & Symbols
    /// capture receiver (see `EmojiCaptureController`). The visible emoji
    /// control is a plain accessible Button; the receiver is a hidden
    /// AppKit text field that becomes the palette's insertion target only
    /// while a capture session is armed.
    let emojiCapture = EmojiCaptureController()

    /// True while a picker capture session is armed — from emoji-button
    /// activation until the choice lands, the receiver loses first
    /// responder, or the user taps elsewhere in the dialog. The NAME field
    /// is disabled during the session, so a palette choice can never be
    /// inserted into it (the receiver keeps first responder instead).
    @Published var isCapturing = false

    /// Inline NAME validation error of the last rejected confirmation;
    /// nil hides the message. Never persisted — dialog-session state only.
    @Published var nameError: String?

    /// Inline EMOJI validation error of the last rejected confirmation;
    /// nil hides the message. Never persisted — dialog-session state only.
    @Published var emojiError: String?

    /// nil ⇒ create flow; non-nil ⇒ rename that playlist (UUID preserved).
    @Published var targetPlaylistID: UUID?

    /// Dynamic dialog title depending on the flow.
    var dialogTitle: String { targetPlaylistID == nil ? "New Playlist" : "Rename Playlist" }

    /// Dynamic confirm button label depending on the flow.
    var confirmButtonLabel: String { targetPlaylistID == nil ? "Create" : "Save" }

    func beginCreate() {
        targetPlaylistID = nil
        name = PlaylistsViewModel.defaultNewPlaylistName
        emojiDraft = ""
        nameError = nil
        emojiError = nil
        isCapturing = false
        isPresented = true
    }

    func beginRename(_ playlist: PlaylistRecord) {
        targetPlaylistID = playlist.id
        name = playlist.name          // show the CURRENT name when editing
        emojiDraft = playlist.emoji ?? ""   // show the CURRENT emoji when editing
        nameError = nil
        emojiError = nil
        isCapturing = false
        isPresented = true
    }

    /// feat/playlist-emoji: opens the native macOS Emoji & Symbols picker
    /// for the DEDICATED capture receiver — the SAME path for a first
    /// click, a repeat click and keyboard activation of the emoji button,
    /// and ALWAYS, even when an emoji is already set (a pick REPLACES the
    /// draft). Arming the session disables the name field for the duration,
    /// so the choice is routed to the receiver and can never reach the
    /// name.
    func openEmojiPicker() {
        isCapturing = true
        emojiCapture.openPicker()
    }

    /// Ends the armed capture session (name field enabled again). Called
    /// when a choice landed, the receiver lost first responder, or the
    /// user tapped elsewhere in the dialog.
    func endEmojiCaptureSession() {
        isCapturing = false
    }
}

// MARK: - Shared playlist dialog (feat/playlist-emoji)

/// The ONE dialog for "New Playlist" and "Rename…": the 60×60 emoji control
/// LEFT of the name field, inline validation feedback and the
/// Cancel/Create|Save action row.
///
/// Surface: bentō's adaptive CARD surface (`M7Color.surface`, corner radius
/// 10 like the content/playbar cards), IBM Plex Mono type and the primary
/// text color. The emoji control and both action buttons use the playbar
/// button surface (`M7Color.controlButtonFill`) with the playbar's 6 pt
/// corner radius; "Create"/"Save" is emphasized with a Burnt Vermilion
/// (`M7Color.accent`) BORDER while keeping readable primary text on the
/// button surface — "Cancel" stays neutral. Return confirms, Esc cancels.
///
/// Confirmation is NOT executed inside this view: `onConfirm` routes back
/// to `SidebarView.confirmNameEntry()` (one-decision-owner pattern), so the
/// PlaylistsViewModel outcome decides whether the dialog closes or an
/// inline error appears. Cancel discards BOTH drafts (the state store
/// re-seeds them on every open).
private struct PlaylistDialogSheet: View {
    @ObservedObject var state: PlaylistNamingState
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(state.dialogTitle)
                .font(M7Type.medium(18))
                .foregroundStyle(M7Color.textPrimary)

            HStack(alignment: .top, spacing: 16) {
                emojiControl
                nameColumn
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                DialogTextButton(title: "Cancel", isPrimary: false, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                DialogTextButton(
                    title: state.confirmButtonLabel,
                    isPrimary: true,
                    action: onConfirm
                )
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(width: 420)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(M7Color.surface)
        )
        // Neutral initial focus target (sheet AppKit focus lifecycle): the
        // sheet hosts the content and, on becoming key, AppKit installs the
        // initial key-view first responder — the NAME field — selecting its
        // whole text and drawing the focus ring. The clearer observes the
        // window's did-become-key lifecycle (NO timers, no delayed resets)
        // and clears that ONE automatic field-editor focus right at
        // presentation, so both dialogs open with the prefilled name and
        // the emoji preview IDLE: no selection, no caret, no ring. Click
        // and Tab focus afterwards are untouched (the guard only clears an
        // automatic field-editor focus at open, never during an armed
        // capture session).
        .background(
            SheetInitialFocusClearer(shouldClear: { !state.isCapturing })
        )
        // bentō's capture session ends WITH the sheet: dismissing via
        // Cancel/Create/Save (or the close path) disarms the session — the
        // beginCreate/beginRename re-seeds and controlTextDidEndEditing
        // cover the remaining paths.
        .onDisappear { state.endEmojiCaptureSession() }
        // Escape hatch out of an armed capture session: tapping anywhere
        // else in the dialog (the disabled name field or the empty surface)
        // disarms the session and re-enables the name field. Child buttons
        // (emoji control, Cancel/Create|Save) consume their own taps, so
        // this never fights the emoji button's open-picker action.
        .onTapGesture { state.endEmojiCaptureSession() }
    }

    // MARK: Emoji control (60×60 button, playbar button surface, radius 6)

    /// The emoji control is a REAL accessible BUTTON (no editable text on
    /// the visible surface): 60×60 playbar button surface with the 32 pt
    /// emoji preview — or the DEFAULT playlist icon (`music.note.list`) as
    /// the fallback display when no emoji is set. Its action opens the
    /// native macOS Emoji & Symbols picker for the dedicated invisible
    /// capture receiver, so the preview NEVER shows a caret, selection or
    /// I-beam; the chosen emoji replaces the draft preview immediately.
    /// Activation works by click AND keyboard (Tab + Space/Return), always
    /// — even when an emoji is already set (a pick REPLACES the draft).
    private var emojiControl: some View {
        VStack(alignment: .center, spacing: 12) {
            Button {
                state.openEmojiPicker()
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(M7Color.controlButtonFill)
                    if state.emojiDraft.isEmpty {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(M7Color.controlButtonSymbol)
                    } else {
                        Text(state.emojiDraft)
                            .font(.system(size: 32))
                            .foregroundStyle(M7Color.textPrimary)
                            .lineLimit(1)
                    }
                }
                .frame(width: 60, height: 60)
                .contentShape(Rectangle())
                // Dedicated INVISIBLE Emoji & Symbols capture receiver,
                // anchored INSIDE the button's geometry (1×1 pt, centered,
                // transparent, no focus ring): the compact macOS picker
                // anchors its arrow at the first-responder text field's
                // frame — so the picker appears at the EMOJI BUTTON, not at
                // the name field. The receiver is registered with the
                // state's controller; the button action focuses it before
                // opening the palette.
                .overlay(
                    PlaylistEmojiCaptureField(
                        controller: state.emojiCapture,
                        draft: $state.emojiDraft,
                        error: $state.emojiError,
                        onSessionEnd: { state.endEmojiCaptureSession() }
                    )
                    .frame(width: 1, height: 1)
                    .opacity(0.01)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Playlist emoji")
            .accessibilityValue(state.emojiDraft.isEmpty ? "No emoji set" : state.emojiDraft)
            .accessibilityHint("Opens the macOS emoji picker. The chosen emoji replaces the preview. Empty removes the emoji.")
            .help("Playlist emoji — click to open the emoji picker")

            if !state.emojiDraft.isEmpty {
                // Compact text action UNDER the preview with 12 pt vertical
                // space above (6 pt base rhythm + the required 6 pt extra):
                // restores the default icon preview; the removal is
                // persisted (emoji = nil) when the user confirms the dialog.
                Button {
                    state.emojiDraft = ""
                } label: {
                    Text("Remove Emoji")
                        .font(M7Type.regular(12))
                        .foregroundStyle(M7Color.textPrimary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Remove Emoji")
                .accessibilityLabel("Remove Emoji")
            }
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: Name column

    private var nameColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Name")
                .font(M7Type.regular(14))
                .foregroundStyle(M7Color.textPrimary)

            TextField("Playlist Name", text: $state.name)
                .textFieldStyle(.roundedBorder)
                .font(M7Type.regular(14))
                // Name protection: while a picker capture session is armed
                // the field cannot take first responder, so a palette
                // choice can never be inserted into it. The session ends
                // when the choice lands, the receiver loses first responder
                // or the user taps elsewhere in the dialog.
                .disabled(state.isCapturing)
                .accessibilityLabel("Playlist name")

            if let message = state.nameError {
                Text(message)
                    .font(M7Type.regular(11))
                    .foregroundStyle(Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message = state.emojiError {
                Text(message)
                    .font(M7Type.regular(11))
                    .foregroundStyle(Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Dialog text buttons (feat/playlist-emoji)

/// One shared text-button style for the dialog action row, sized to its
/// label: IBM Plex Mono 14 pt. "Cancel" stays NEUTRAL (playbar button
/// surface `M7Color.controlButtonFill`, primary text color). The PRIMARY
/// action ("Create"/"Save") is a SOLID Burnt Vermilion family fill
/// (`M7Color.primaryActionFill`, the darker scoped shade) with a LIGHT
/// label in both modes — ≈ 5.0:1 contrast at this 14 pt label size (the
/// plain accent would only reach ≈ 3.55:1). The previous permanent accent
/// outline is replaced by the solid fill. Keyboard focus stays the native
/// system focus ring, visually distinct from the filled surfaces.
private struct DialogTextButton: View {
    let title: String
    let isPrimary: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(M7Type.regular(14))
                .foregroundStyle(isPrimary ? Color.white : M7Color.textPrimary)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isPrimary
                              ? M7Color.primaryActionFill
                              : M7Color.controlButtonFill)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Sheet initial focus clearer (feat/playlist-emoji)

/// Neutral initial focus for the shared playlist dialog, using the sheet's
/// AppKit focus lifecycle (NO timers, no delayed resets): a macOS sheet
/// window installs its initial key-view first responder — SwiftUI-hosted
/// sheets pick the first focusable element, the NAME field — selecting its
/// whole text and drawing the system focus ring. This representable
/// observes `NSWindow.didBecomeKeyNotification` for the sheet's window and
/// clears that ONE automatic field-editor focus right at presentation, so
/// both dialogs open with the prefilled name and the emoji preview IDLE
/// (no selection, no caret, no ring).
///
/// Guards that keep normal interaction intact:
/// - Only a FIELD EDITOR (`NSText`) is cleared — a plain first responder
///   is never touched.
/// - `shouldClear` (wired to `!state.isCapturing`) keeps an ARMED emoji
///   capture session untouched.
/// - The attempt runs at window attachment AND once after did-become-key
///   (single runloop hop, not a timer) — whichever lands after SwiftUI's
///   focus installation wins; the `didClear` flag makes it exactly once
///   per presentation (fresh view identity on every sheet open).
/// - Click and Tab focus afterwards are never cleared.
private struct SheetInitialFocusClearer: NSViewRepresentable {
    let shouldClear: () -> Bool

    func makeNSView(context: Context) -> NeutralFocusClearingView {
        let view = NeutralFocusClearingView()
        view.shouldClear = shouldClear
        return view
    }

    func updateNSView(_ nsView: NeutralFocusClearingView, context: Context) {
        nsView.shouldClear = shouldClear
    }
}

@MainActor
private final class NeutralFocusClearingView: NSView {

    var shouldClear: (() -> Bool)?
    private var didClear = false
    private var keyObserver: (any NSObjectProtocol)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        // Attach-time attempt (focus may already be installed) plus the
        // AppKit lifecycle hook: ONE clear when this sheet window becomes
        // key — a single runloop hop after the notification, no timers.
        clearInitialFocusIfNeeded()
        keyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                self?.clearInitialFocusIfNeeded()
            }
        }
    }

    private func clearInitialFocusIfNeeded() {
        guard !didClear, let window else { return }
        // Only the automatic field-editor focus (caret + select-all + ring)
        // is cleared; an armed capture session is never disturbed.
        guard window.firstResponder is NSText, shouldClear?() ?? true else { return }
        window.makeFirstResponder(nil)
        didClear = true
        if let keyObserver {
            NotificationCenter.default.removeObserver(keyObserver)
            self.keyObserver = nil
        }
    }

    deinit {
        if let keyObserver {
            NotificationCenter.default.removeObserver(keyObserver)
        }
    }
}

// MARK: - Emoji picker capture receiver (feat/playlist-emoji)

/// The dedicated, INVISIBLE Emoji & Symbols receiver for the shared dialog.
/// The native palette inserts its selection into the FIRST RESPONDER text
/// client of the key window, so the receiver is a tiny hidden AppKit
/// `NSTextField` (1×1 pt, transparent, no focus ring) that the emoji
/// button's action focuses BEFORE opening the palette — activated ONLY
/// then, never on dialog open. The VISIBLE preview is a plain accessible
/// Button, so it can never show a caret, selection or I-beam cursor.
///
/// Session lifecycle (arm → route → disarm):
/// 1. `PlaylistNamingState.openEmojiPicker()` (click OR keyboard
///    activation of the emoji button, ALWAYS — even when an emoji is
///    already set) arms the session (`isCapturing`), focuses the receiver
///    and opens the palette via `NSApp.orderFrontCharacterPalette` (the
///    public action behind "Edit ▸ Emoji & Symbols").
/// 2. The palette inserts into the receiver's field editor;
///    `controlTextDidChange` takes the LAST complete grapheme cluster of
///    what arrived, runs it through the SAME validation the VM uses and
///    sets the draft (REPLACE semantics — picking twice replaces the
///    preview). Non-emoji input (a pasted letter, a bare digit) is
///    REJECTED: the draft is unchanged and the inline error is surfaced —
///    never silently rewritten.
/// 3. A landed choice DISARMS the session (name field enabled again). The
///    receiver KEEPS first responder, so a subsequent pick is still routed
///    here; clicking the emoji button re-arms (and re-opens/re-fronts the
///    palette). Disarming also happens when the receiver loses first
///    responder or when the user taps elsewhere in the dialog.
///
/// Name protection: while armed, the name field is DISABLED (it cannot
/// take first responder), so a palette choice can never be inserted into
/// it. Residual edge (no macOS API exposes the palette's open state): if
/// the user deliberately clicks the name field AFTER the session disarmed
/// while the palette is still open, macOS inserts there — visible in the
/// name draft, NOT silently stripped or rewritten.
private struct PlaylistEmojiCaptureField: NSViewRepresentable {
    let controller: EmojiCaptureController
    @Binding var draft: String
    @Binding var error: String?
    let onSessionEnd: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = EmojiCaptureNSTextField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none   // invisible receiver: no visible focus artifact
        field.font = .systemFont(ofSize: 12)
        field.textColor = .clear      // nothing visible even if it ever drew
        controller.field = field
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        controller.field = field
        // One-way sync guard: only push SwiftUI state into the receiver
        // when it differs (Remove Emoji, prefill, error restore) — never
        // fight the field editor's own caret.
        if field.stringValue != draft {
            field.stringValue = draft
        }
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PlaylistEmojiCaptureField

        init(_ parent: PlaylistEmojiCaptureField) {
            self.parent = parent
        }

        /// Palette insertion / typing into the receiver.
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            let inserted = field.stringValue

            if let cluster = inserted.last.map(String.init),
               PlaylistsViewModel.normalizedEmoji(for: cluster) != nil {
                parent.draft = cluster
                parent.error = nil
                // The choice landed → end the protected session (name field
                // enabled again); the receiver keeps first responder, so
                // further picks still route here until focus moves.
                parent.onSessionEnd()
            } else if inserted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // The receiver was emptied (backspace / cut) — the explicit
                // "remove" gesture of the emoji control.
                parent.draft = ""
                parent.error = nil
            } else {
                // Rejected non-emoji input: visible inline feedback, draft
                // and receiver text restored — nothing is silently
                // rewritten.
                parent.error = "Please use a single emoji."
            }
            // Normalize the receiver text back to the draft.
            field.stringValue = parent.draft
        }

        /// The receiver lost first responder (the user activated another
        /// focusable control) → the protected session ends.
        func controlTextDidEndEditing(_ notification: Notification) {
            parent.onSessionEnd()
        }
    }
}

/// The capture receiver's field class. Deliberately a plain NSTextField
/// WITHOUT any mouse-down behavior: it is invisible and is never clicked —
/// the emoji BUTTON owns the open-picker action.
@MainActor
final class EmojiCaptureNSTextField: NSTextField {}

/// Owns the dialog's dedicated capture receiver: focuses the hidden field
/// (first responder ⇒ the palette's insertion target AND anchor — the
/// compact macOS picker anchors its arrow at the receiver's frame, which
/// lives INSIDE the 60×60 emoji button geometry), THEN opens the native
/// palette — deferred one runloop hop so the focus change settles first.
/// The receiver is registered by `PlaylistEmojiCaptureField`.
@MainActor
final class EmojiCaptureController {
    fileprivate weak var field: NSTextField?

    func openPicker() {
        guard let field, let window = field.window else { return }
        window.makeFirstResponder(field)
        DispatchQueue.main.async {
            NSApp.orderFrontCharacterPalette(nil)
        }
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
