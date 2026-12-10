import SwiftUI
import BentoCore

/// Right content area (M5 Phase 2, extended in M5 Phase 3 + 4 + M6.2) — the
/// native track table as the PRIMARY content, driven by the sidebar selection
/// owned by `LibraryNavigationModel`.
///
/// - A selected source shows ONLY that source's tracks, with its scan /
///   loading / error / unavailable / empty states. A small checkmark column
///   marks tracks that are part of My Music (Phase 3).
/// - "All My Music" (Phase 3) shows exactly the user's curated collection in
///   stored insertion order. Unavailable references stay visible with a safe
///   fallback display and are excluded from playback. Scanned source tracks
///   are deliberately NOT treated as curated content.
/// - A selected playlist (Phase 4) shows its stored tracks in SAVED order,
///   resolved against the current scan state with the SAME Phase 3
///   resolution logic (unavailable entries stay visible, never play, and
///   never leave the playlist automatically).
///
/// M6.2: "Remove from My Music" is a consequential action — it runs ONLY
/// behind this view's native confirmation dialog, which explains the
/// playlist cascade, and then applies the CONFIRMED CASCADE removal (My
/// Music + every containing playlist, one atomic store mutation) through
/// `CollectionsViewModel.removeFromMyMusicEverywhere`.
///
/// Playback is independent of navigation: switching destinations keeps
/// playback running; the playing indicator appears only when the currently
/// playing track is part of the DISPLAYED contents.
///
/// Persistent-membership failures (read-only safe mode, write errors) surface
/// as an inline warning banner below the header (collections AND playlists).
///
/// Placeholder layout only; final design will come from Figma.
struct LibraryView: View {
    @ObservedObject var viewModel: MusicLibraryViewModel
    /// Playback actions only — NOT observed here. Observation runs through
    /// `playbackDisplay`, so the table never re-renders on 0.25 s progress
    /// ticks (playback-dependent table flicker fix, M7 polish).
    let playback: PlaybackViewModel
    /// Indicator-relevant playback projection (state + current track id).
    @ObservedObject var playbackDisplay: PlaybackDisplayModel
    @ObservedObject var navigation: LibraryNavigationModel
    /// Phase 3: shared collection state (same store as `viewModel`).
    @ObservedObject var collections: CollectionsViewModel
    /// Phase 4: shared playlist state (same store as `viewModel`).
    @ObservedObject var playlists: PlaylistsViewModel

    /// M6.2 pending "Remove from My Music" confirmation (`@State` cannot be
    /// used in this toolchain — same `@StateObject` pattern as the sidebar
    /// dialogs and the table selection).
    @StateObject private var myMusicRemoval = MyMusicRemovalState()

    var body: some View {
        VStack(spacing: 0) {
            contentHeader

            persistenceFailureBanner

            trackArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            // Repair/seed the destination for the freshly mounted content
            // (e.g. restart with restored sources, or the first-add path).
            navigation.reconcile(with: viewModel.sources)
        }
        // M6.2 confirmed "Remove from My Music": the destructive cascade is
        // never reachable without this dialog (planner offers the item only
        // for ONE member target; the dialog explains exactly what is removed
        // from bentō and what is NOT affected).
        .confirmationDialog(
            "Remove “\(myMusicRemoval.pending?.title ?? "")” from My Music?",
            isPresented: Binding(
                get: { myMusicRemoval.pending != nil },
                set: { if !$0 { myMusicRemoval.pending = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove from My Music", role: .destructive) {
                confirmMyMusicRemoval()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(myMusicRemovalMessage)
        }
    }

    // MARK: - Content header (identified destination + track list statistics)

    @ViewBuilder
    private var contentHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            // feat/playlist-emoji (revised): the playlist's optional emoji
            // directly BEFORE the title with a 16 pt gap, 52 pt (Plex Mono
            // Medium, same family as the title). VERTICALLY CENTERED
            // against the title while the title itself keeps the shared
            // firstTextBaseline with the statistics: the alignment guide
            // puts the emoji's vertical midpoint ≈ 21 pt ABOVE the baseline
            // — the title's vertical center (Plex Mono 60 pt cap height
            // ≈ 42 pt, half = 21 pt). Start value, fine-tune visually.
            // Rendered ONLY when an emoji is stored — without one nothing
            // renders, so the title keeps its exact current leading
            // position. The emoji is `fixedSize` (it never compresses), so
            // a long title still truncates FIRST — the statistics' trailing
            // anchor, the single flexible spacer and the ViewThatFits
            // spacing fallback stay untouched.
            if let emoji = headerEmoji {
                Text(emoji)
                    .font(M7Type.medium(52))
                    .foregroundStyle(M7Color.textPrimary)
                    .fixedSize()
                    .alignmentGuide(.firstTextBaseline) { d in
                        d.height / 2 + 21
                    }
                    .help(headerTitle)
            }
            Text(headerTitle)
                // M7: Playlist Header "Title" — 60 pt, Medium. The 60 pt
                // render height corresponds to the documented 78 px header
                // height (line height of the Plex Mono title).
                .font(M7Type.headerTitle)
                .foregroundStyle(M7Color.textPrimary)
                .lineLimit(1)
                .help(headerTitle)
            if let stats = headerStats {
                // feat/playlist-header refinement: ONE flexible spacer, NO
                // trailing spacer — the group is anchored to the trailing
                // content inset (32 pt total from the content area's right
                // edge, final design value) and grows leftward.
                // `ViewThatFits` picks the 28 pt group spacing when it fits,
                // else the compact 12 pt fallback; both variants report
                // their ideal width (fixedSize), so the truncating title
                // always gives way FIRST and all four values stay on ONE
                // readable line even at the 960 pt window minimum beside
                // very long names (the title tooltip preserves the full
                // name).
                Spacer(minLength: 12)
                ViewThatFits(in: .horizontal) {
                    headerStatsGroup(stats, groupSpacing: 28)
                    headerStatsGroup(stats, groupSpacing: 12)
                }
            }
        }
        .padding(.leading, 24)
        // Final design insets around the ENTIRE title-and-statistics row:
        // leading 24 pt (unchanged), trailing 40 pt total from the right
        // edge of the content area, and 28 pt vertical padding top and
        // bottom (was 12 pt per side) — ONE shared geometry for Songs,
        // Music Source and playlist headers at every window width.
        .padding(.trailing, 40)
        .padding(.top, 28)
        .padding(.bottom, 28)
    }

    /// One statistics group at the given group spacing (28 pt normal and
    /// wide widths, 12 pt compact fallback — the pair `ViewThatFits`
    /// chooses from). IBM Plex Mono Regular 14 pt in the SAME adaptive
    /// primary color as the song title cells, for text and icons alike;
    /// no separators between the groups.
    private func headerStatsGroup(
        _ stats: TrackListHeaderStats,
        groupSpacing: CGFloat
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: groupSpacing) {
            headerStat("clock", stats.durationText)
            headerStat("music.note", stats.songLabel)
            headerStat("figure.dance", stats.artistLabel)
            headerStat("music.note.square.stack", stats.albumLabel)
        }
        .fixedSize()
    }

    /// One icon-and-value statistic: 5 pt between icon and value.
    private func headerStat(_ symbolName: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: symbolName)
                .font(M7Type.regular(14))
                .foregroundStyle(M7Color.textPrimary)
            Text(value)
                .font(M7Type.regular(14))
                .foregroundStyle(M7Color.textPrimary)
                .lineLimit(1)
        }
        .fixedSize()
    }

    private var headerTitle: String {
        switch navigation.selection {
        case .source(let id):
            return viewModel.sources.first { $0.id == id }?.name ?? "Music Source"
        case .myMusic:
            // M7 iteration 4: visible title "Songs" (navigation identity
            // `.myMusic` and the stored collection are unchanged).
            return "Songs"
        case .playlist(let id):
            return playlists.playlist(withID: id)?.name ?? "Playlist"
        case nil:
            return "bentō"
        }
    }

    /// feat/playlist-emoji: the OPTIONAL playlist emoji of the open
    /// playlist — shown before the header title. Read-through to the store
    /// document like `headerTitle`, so it follows save/reload and renames
    /// without extra state. Non-playlist destinations never show an emoji.
    private var headerEmoji: String? {
        switch navigation.selection {
        case .playlist(let id):
            return playlists.playlist(withID: id)?.emoji
        default:
            return nil
        }
    }

    /// feat/playlist-header refinement: ONE shared statistics projection for
    /// all three table contexts. Every header summarizes the rows ITS OWN
    /// table renders — no second scan, no duplicated state:
    /// - `.source` → the source's scanned `[Track]`s (`viewModel`),
    /// - `.myMusic` → the resolved collection rows (`collections`, offline
    ///   entries included),
    /// - `.playlist` → the playlist's resolved rows (`playlists`).
    /// Recomputed on every render: the observed `viewModel`, `collections`
    /// and `playlists` models drive the updates, so the header follows
    /// entry and metadata changes without extra state. `nil` only when
    /// there is nothing to summarize (no selection, or a stale selection
    /// whose playlist no longer exists — the defensive empty state covers
    /// that case).
    private var headerStats: TrackListHeaderStats? {
        switch navigation.selection {
        case .source(let id):
            return TrackListHeaderStats(rows: viewModel.sourceTracks(for: id))
        case .myMusic:
            return TrackListHeaderStats(rows: collections.myMusicRows(using: viewModel))
        case .playlist(let id):
            guard playlists.playlist(withID: id) != nil else { return nil }
            return TrackListHeaderStats(rows: playlists.rows(for: id, using: viewModel))
        case nil:
            return nil
        }
    }

    /// Most recent persistence failure surfaced as an inline warning — the
    /// UI never claims a membership change was saved when it was not.
    /// Playlist operations report through the same banner mechanism.
    @ViewBuilder
    private var persistenceFailureBanner: some View {
        if let message = persistenceFailureMessage {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                Spacer(minLength: 8)
                Button("Dismiss") {
                    clearPersistenceFailure()
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
        }
    }

    private var persistenceFailureMessage: String? {
        playlists.persistenceFailureMessage ?? collections.persistenceFailureMessage
    }

    private func clearPersistenceFailure() {
        playlists.clearPersistenceFailure()
        collections.clearPersistenceFailure()
    }

    // MARK: - Track area

    /// Membership set of the CURRENT collection (read-through of the store
    /// document), consumed by the table's checkmark column and context menu.
    private var myMembershipSet: Set<TrackRef> {
        Set(collections.myMusicRefs)
    }

    @ViewBuilder
    private var trackArea: some View {
        switch navigation.selection {
        case .source(let id):
            sourceTrackArea(sourceID: id)
        case .myMusic:
            myMusicTrackArea
        case .playlist(let id):
            playlistTrackArea(playlistID: id)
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
    private func sourceTrackArea(sourceID: UUID) -> some View {
        let sourceTracks = viewModel.sourceTracks(for: sourceID)

        ZStack {
            TrackListView(
                rows: sourceTracks,
                onPlay: playSourceTrack,
                playingTrackID: playbackDisplay.currentTrackID,
                playbackState: playbackDisplay.state,
                memberRefs: myMembershipSet,
                showsMembershipIndicator: true,
                collectionActions: TrackCollectionActions<Track>(
                    onAdd: { rows in
                        collections.addToMyMusic(rows)
                    },
                    onRemove: { rows in
                        // M6.2: removal NEVER fires directly — the confirmed
                        // cascade runs behind the dialog below the content.
                        requestMyMusicRemovalConfirmation(for: rows)
                    }
                ),
                playlistActions: PlaylistTrackMenuActions<Track>(
                    addDestinations: { targets in
                        playlistDestinations(for: targets, excluding: nil)
                    },
                    onAdd: { targetID, rows in
                        playlists.addTracks(rows, to: targetID)
                    },
                    onRemoveFromCurrent: nil
                )
            )
            .opacity((displayState.map { tracksVisible(with: $0, rowCount: sourceTracks.count) } ?? false) ? 1 : 0)

            if let state = displayState, !tracksVisible(with: state, rowCount: sourceTracks.count) {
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

    /// All My Music (Phase 3): ONLY curated tracks, in stored insertion
    /// order. Unavailable references remain visible (safe fallback display).
    @ViewBuilder
    private var myMusicTrackArea: some View {
        if collections.myMusicCount == 0 {
            ContentUnavailableView {
                Label("Songs", systemImage: "music.note.list")
            } description: {
                Text(viewModel.sources.isEmpty
                    ? "Add a music source to get started."
                    : "Your collection is empty. Browse a music source, then right-click one or more tracks and choose “Add to My Music”.")
            }
        } else {
            TrackListView(
                rows: collections.myMusicRows(using: viewModel),
                onPlay: playMyMusicRow,
                playingTrackID: playbackDisplay.currentTrackID,
                playbackState: playbackDisplay.state,
                memberRefs: myMembershipSet,
                showsMembershipIndicator: false,
                collectionActions: TrackCollectionActions<MyMusicRow>(
                    onAdd: nil,
                    onRemove: { rows in
                        // Also removes unavailable (membership-only) entries —
                        // M6.2 as the CONFIRMED cascade (membership + playlists).
                        requestMyMusicRemovalConfirmation(for: rows)
                    }
                ),
                playlistActions: PlaylistTrackMenuActions<MyMusicRow>(
                    addDestinations: { targets in
                        playlistDestinations(for: targets, excluding: nil)
                    },
                    onAdd: { targetID, rows in
                        playlists.addRefs(rows.map(\.ref), to: targetID)
                    },
                    onRemoveFromCurrent: nil
                )
            )
            .id("myMusic") // stable table identity independent of sources
        }
    }

    /// Playlist content (Phase 4): the stored tracks in SAVED order, resolved
    /// with the same Phase 3 logic as All My Music. Unavailable entries stay
    /// visible with a safe fallback (never play, never auto-deleted).
    @ViewBuilder
    private func playlistTrackArea(playlistID: UUID) -> some View {
        if let playlist = playlists.playlist(withID: playlistID) {
            ZStack {
                if playlist.trackRefs.isEmpty {
                    ContentUnavailableView {
                        Label("Empty Playlist", systemImage: "music.note.list")
                    } description: {
                        Text(viewModel.sources.isEmpty
                            ? "Add a music source to get started."
                            : "This playlist has no tracks yet. Right-click one or more tracks anywhere in bentō and choose Add to Playlist › “\(playlist.name)”.")
                    }
                } else {
                    TrackListView(
                        rows: playlists.rows(for: playlistID, using: viewModel),
                        onPlay: playPlaylistRow,
                        playingTrackID: playbackDisplay.currentTrackID,
                        playbackState: playbackDisplay.state,
                        memberRefs: myMembershipSet,
                        showsMembershipIndicator: false,
                        collectionActions: TrackCollectionActions<MyMusicRow>(
                            onAdd: nil,
                            // MUST NOT exist here: removing a My Music
                            // membership is not offered from within a
                            // playlist view.
                            onRemove: nil
                        ),
                        playlistActions: PlaylistTrackMenuActions<MyMusicRow>(
                            addDestinations: { targets in
                                playlistDestinations(for: targets, excluding: playlistID)
                            },
                            onAdd: { targetID, rows in
                                playlists.addRefs(rows.map(\.ref), to: targetID)
                            },
                            onRemoveFromCurrent: { rows in
                                // Affects ONLY this playlist; original audio
                                // files and memberships stay untouched.
                                playlists.removeRefs(rows.map(\.ref), from: playlistID)
                            }
                        )
                    )
                }
            }
            .id(playlistID) // fresh view identity per playlist keeps row state clean
        } else {
            // Defensive stale case: the selection points at a playlist that
            // no longer exists (normal flow reroutes via onPlaylistDeleted).
            ContentUnavailableView {
                Label("Playlist", systemImage: "music.note.list")
            } description: {
                Text("This playlist no longer exists.")
            }
        }
    }

    /// All playlists offered in the track context menu's "Add to Playlist"
    /// submenu for the DELIVERED target rows (M6.2): filtered by TrackRef
    /// identity — a playlist appears only when NONE of the target refs is
    /// already a member — and the playlist currently being viewed is never
    /// its own destination. An empty result hides the submenu entirely.
    private func playlistDestinations(
        for rows: [some TrackDisplayRow],
        excluding excludedID: UUID?
    ) -> [PlaylistRecord] {
        PlaylistDestinationFilter.eligible(
            for: rows.compactMap { $0.stableRef },
            in: playlists.playlists,
            excluding: excludedID
        )
    }

    // MARK: - M6.2 confirmed "Remove from My Music"

    /// Opens the confirmation dialog for the removal of ONE member track.
    /// The planner only offers the item for a single member target; the
    /// guard keeps the wiring honest anyway (multi-target removals are
    /// never wired at the menu level).
    private func requestMyMusicRemovalConfirmation(
        for rows: [some TrackDisplayRow]
    ) {
        guard rows.count == 1, let row = rows.first, let ref = row.stableRef else {
            return
        }
        myMusicRemoval.pending = PendingMyMusicRemoval(
            ref: ref,
            title: row.displayTitle,
            containingPlaylistCount: playlists.playlists.filter {
                $0.trackRefs.contains(ref)
            }.count
        )
    }

    /// Dialog message: what is removed from bentō (membership + every
    /// containing playlist) and what is NOT affected (original audio file).
    private var myMusicRemovalMessage: String {
        guard let pending = myMusicRemoval.pending else { return "" }
        var message = "The song will be removed from All My Music."
        if pending.containingPlaylistCount > 0 {
            message += " It will also be removed from "
                + "\(pending.containingPlaylistCount) playlist\(pending.containingPlaylistCount == 1 ? "" : "s") that contain it."
        }
        message += " The original audio file will NOT be deleted or modified."
        return message
    }

    /// Confirms the removal: the ONE atomic cascade mutation
    /// (My Music + every containing playlist). Cancellation leaves all
    /// memberships unchanged — this path only runs from the dialog's
    /// destructive button.
    private func confirmMyMusicRemoval() {
        guard let ref = myMusicRemoval.pending?.ref else { return }
        myMusicRemoval.pending = nil
        collections.removeFromMyMusicEverywhere(refs: [ref])
    }

    /// Starts playback with a snapshot of the SELECTED source's track list
    /// only, beginning at the given track (double-click playback path).
    /// The queue must never span multiple sources (M5 Phase 2 rule).
    private func playSourceTrack(_ track: Track) {
        guard case .source(let sourceID) = navigation.selection,
              viewModel.sources.contains(where: { $0.id == sourceID })
        else { return }

        let snapshot = viewModel.sourceTracks(for: sourceID)
        guard let index = snapshot.firstIndex(where: { $0.id == track.id }) else { return }
        playback.startPlayback(tracks: snapshot, startIndex: index)
    }

    /// Playback from All My Music (Phase 3): queue built from the AVAILABLE
    /// rows only, in stored insertion order, starting at the clicked track.
    /// Unavailable rows can never start playback.
    private func playMyMusicRow(_ row: MyMusicRow) {
        guard row.isAvailableForDisplay, let track = row.track else { return }
        let playable = collections.myMusicRows(using: viewModel).compactMap(\.track)
        guard let index = playable.firstIndex(where: { $0.id == track.id }) else { return }
        playback.startPlayback(tracks: playable, startIndex: index)
    }

    /// Playback from a playlist (Phase 4): the queue snapshot contains ONLY
    /// the available entries, in STORED playlist order, starting at the
    /// clicked track with the correct (snapshot-wide) index. Unavailable
    /// entries are excluded from the queue; the shared playback engine and
    /// its auto-advancement are used unchanged.
    private func playPlaylistRow(_ row: MyMusicRow) {
        guard case .playlist(let playlistID) = navigation.selection,
              row.isAvailableForDisplay,
              let track = row.track
        else { return }
        let playable = playlists.rows(for: playlistID, using: viewModel).compactMap(\.track)
        guard let index = playable.firstIndex(where: { $0.id == track.id }) else { return }
        playback.startPlayback(tracks: playable, startIndex: index)
    }

    /// Scan state of the SELECTED source only (`nil` when the selection is
    /// blocked/nonexistent and no scan story is relevant). A rescan or status
    /// change of OTHER sources must never influence the displayed contents.
    private var displayState: ScanState? {
        guard case .source(let id) = navigation.selection else { return nil }
        return viewModel.scanStates[id]
    }

    /// While scanning or blocked, hide the (empty) table in favor of status
    /// views; show it again as soon as there is anything to display.
    private func tracksVisible(with state: ScanState, rowCount: Int) -> Bool {
        switch state {
        case .scanning:
            return rowCount > 0
        case .failed, .unavailable:
            return false
        case .completed(let tracks, _), .cancelled(let tracks):
            return tracks > 0
        case .idle:
            return rowCount > 0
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

        case .completed(let tracks, _) where tracks == 0:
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

/// Native table of the currently displayed rows (M5 Phase 2 table, generic in
/// M5 Phase 3). Missing values show an em dash. Double-click on a row plays
/// that row; secondary click offers My Music actions (Phase 3) and playlist
/// actions — an "Add to Playlist ›" submenu (M6.2: only playlists NOT already
/// holding the selected track) plus, inside a playlist, a "Remove from
/// Playlist" action (Phase 4), all through the native
/// `.contextMenu(forSelectionType:menu:)` modifier.
///
/// M6.2 menus: ONE target gets membership-decided items ("Add to My Music"
/// for non-members, "Remove from My Music" for members — the removal always
/// goes through the controller's confirmation dialog); MULTIPLE targets get
/// ONLY the counted batch import ("Add N New Songs to My Music") — no batch
/// remove, no playlist batch actions, no cascading removal.
///
/// Implementation notes:
/// - The double-click path uses the NATIVE `primaryAction` parameter of the
///   SAME `.contextMenu(forSelectionType:menu:)` modifier as the context
///   menu (macOS 13+; Apple's designated double-click API for `Table`).
///   The former `TableViewInteractionBridge` AppKit bridge (M4) set
///   `target`/`doubleAction` on the table's underlying `NSTableView`, but
///   SwiftUI never dispatched that action on this OS — verified at runtime
///   (the attach found the table reliably, `doubleAction` never fired), so
///   the bridge was removed. Single targets play the clicked row; a
///   delivered whole-selection target set plays its first displayed row
///   (the clicked row is not recoverable from the delivered set).
/// - The context menu path uses SwiftUI's NATIVE item-based
///   `.contextMenu(forSelectionType:menu:)` on the `Table` (M5 Phase 3 fix).
///   The previous custom AppKit-`NSMenu` bridge was removed: a manually
///   installed `NSTableView.menu` proved unreliable inside SwiftUI `Table`
///   (secondary clicks did not dispatch it), while the native modifier —
///   verified empirically on this OS via an in-process synthetic-event
///   probe — is presented for trackpad secondary clicks AND conventional
///   right clicks, and delivers exactly the product targeting rule:
///   right-click on an UNSELECTED row ⇒ that row only, right-click on a
///   row INSIDE a multi-selection ⇒ the whole selection, clicks on header/
///   empty area ⇒ no targets (no menu items, no membership changes).
/// - Selection is a `Set<Row.ID>` (multi-select with Shift/Command-click is
///   native `Table` behavior; single clicks work unchanged).
/// - M4/Phase 2: the first narrow column marks the *playing* track. Phase 3:
///   a second narrow column shows membership (checkmark) in source contexts
///   or availability (warning) in All My Music. The two states never share
///   an icon, and both stay separate from row selection highlighting.
///
/// Note: selection is stored via a small `@StateObject` holder instead of
/// `@State`. The pattern is kept unchanged in the Technical Cleanup; the
/// historical note about Command Line Tools lacking the `SwiftUIMacros`
/// plugin is obsolete.
struct TrackListView<Row: TrackDisplayRow>: View {
    let rows: [Row]
    /// Playback trigger for the double-click path.
    let onPlay: (Row) -> Void
    /// ID of the currently playing/paused/loading row (nil = none); a
    /// display-only derivative of the shared playback state (M4). Rows that
    /// are currently unavailable can never collide with it.
    let playingTrackID: UUID?
    /// Shared playback state; selects the indicator's icon.
    let playbackState: PlaybackState
    /// Current My-Music membership (by stable ref), for the checkmark column
    /// and the context menu. Read-through of the shared collection state.
    let memberRefs: Set<TrackRef>
    /// true ⇒ a membership checkmark is shown in source contexts; All My
    /// Music shows availability warnings instead (no redundant clutter).
    let showsMembershipIndicator: Bool
    /// Collection context-menu actions; nil closures omit the menu item.
    let collectionActions: TrackCollectionActions<Row>
    /// Phase 4 playlist context-menu actions: the "Add to Playlist" submenu
    /// (listing the given playlists) and — only inside a playlist view — the
    /// "Remove from Playlist" action. Also consumed by the SAME native
    /// `.contextMenu(forSelectionType:menu:)` modifier as the My Music items.
    let playlistActions: PlaylistTrackMenuActions<Row>

    init(
        rows: [Row],
        onPlay: @escaping (Row) -> Void,
        playingTrackID: UUID?,
        playbackState: PlaybackState,
        memberRefs: Set<TrackRef>,
        showsMembershipIndicator: Bool,
        collectionActions: TrackCollectionActions<Row>,
        playlistActions: PlaylistTrackMenuActions<Row>
    ) {
        self.rows = rows
        self.onPlay = onPlay
        self.playingTrackID = playingTrackID
        self.playbackState = playbackState
        self.memberRefs = memberRefs
        self.showsMembershipIndicator = showsMembershipIndicator
        self.collectionActions = collectionActions
        self.playlistActions = playlistActions
    }

    @StateObject private var selection = TableRowSelection()
    /// Row-thumbnail cache for the cover column (M8). Independent of the
    /// playbar's `NowPlayingArtworkStore`: keyed per track id, small bounded
    /// thumbnails, deduplicated and concurrency-limited for fast scrolling.
    @StateObject private var artworkCache = TrackArtworkCache()

    /// 1-based list position by display row id, derived from the CURRENTLY
    /// displayed order (the `rows` array is the order: Songs/My Music keep
    /// stored insertion order, playlists the saved order, sources are
    /// filename-sorted at publish time). This is a list position, NOT the
    /// track number from audio metadata. First duplicate id wins (ids are
    /// unique in all three contexts; the guard keeps the map total anyway).
    private var positionsByID: [UUID: Int] {
        var result: [UUID: Int] = [:]
        result.reserveCapacity(rows.count)
        for (index, row) in rows.enumerated() where result[row.id] == nil {
            result[row.id] = index + 1
        }
        return result
    }

    var body: some View {
        // M7 iterations 2/3: the native table blends into the themed
        // library panel — no default scroll background, no alternating
        // bands/fillers, NO native grid or selection paint (both replaced
        // by stable SwiftUI-drawn rules and the shared Vermilion selection
        // fill), generous 42 pt row height. Styling only; selection,
        // context menus and playback behavior untouched.
        // M8 pass: two new list columns (# position, cover artwork) lead
        // the table ahead of the existing indicator pair.
        let positions = positionsByID
        return Table(rows, selection: Binding(
            get: { selection.id },
            set: { selection.id = $0 }
        )) {
            TableColumn("#") { row in
                surfacedCell(row, alignment: .center) {
                    Text("\(positions[row.id, default: 0])")
                        .font(M7Type.song)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        // Refinement pass: the numbers sit slightly right of
                        // the column center; the “#” header is drawn on the
                        // SAME shifted axis by M7TableHeaderView, so header
                        // and number centers stay aligned for every digit
                        // count. Drawing shift only, layout unchanged.
                        .offset(x: M7Layout.trackNumberShift)
                }
            }
            // Compact 34 pt start; grows to at most 44 pt for 5-digit list
            // positions and stops there, so the flexible text columns keep
            // every surplus point (Title priority).
            .width(
                min: M7Layout.trackNumberColumnMin,
                ideal: M7Layout.trackNumberColumnMin,
                max: M7Layout.trackNumberColumnMax
            )
            TableColumn("") { row in
                surfacedCell(row, alignment: .center) {
                    playingIndicator(for: row)
                        // M7 polish: the indicator sits noticeably right of
                        // the column center. The offset applies to the WHOLE
                        // indicator (playing, paused and loading share this
                        // one horizontal center), inside the fixed-width
                        // leading column (sized for the widest glyph).
                        .offset(x: M7Layout.trackIndicatorOffset)
                }
            }
            .width(34)
            TableColumn("") { row in
                surfacedCell(row, alignment: .center) {
                    statusIndicator(for: row)
                }
            }
            .width(16)
            TableColumn("") { row in
                surfacedCell(row, alignment: .center) {
                    TrackCoverCell(
                        rowID: row.id,
                        stableRef: row.stableRef,
                        fileURL: row.artworkFileURL,
                        cache: artworkCache
                    )
                }
            }
            .width(M7Layout.trackCoverColumnWidth)
            TableColumn("Title") { row in
                surfacedCell(row) {
                    Text(row.displayTitle)
                        .font(M7Type.song)
                        .foregroundStyle(row.isAvailableForDisplay
                            ? M7Color.textPrimary
                            : Color.secondary)
                        .lineLimit(1)
                        // Alignment refinement: the Title header stays at its
                        // historical minX + 4; the cell text is padded onto
                        // that SAME axis (padding, not offset, so the
                        // truncation boundary moves with the text and long
                        // titles always truncate INSIDE their cell). Also
                        // widens the visible cover→title gap.
                        .padding(.leading, M7Layout.trackTitleTextInset)
                }
            }
            // M7 final: explicit column minimums — the flexible columns
            // truncate (lineLimit(1)) and compress to these floors first, so
            // the table's minimum width stays far below the window minimum
            // (960 pt as of feat/shuffle-repeat) and the cells can never
            // push the window content into overflow (evidence: artist text
            // colliding into the album column at narrow widths).
            // M8 pass: the two fixed lead columns (# + cover, 34 + 38 pt)
            // add 72 pt of fixed width; Artist/Album give up their surplus
            // first (ideal 150 → 140) so Title and Duration keep their
            // priority at the window minimum.
            .width(min: 70, ideal: 220)
            TableColumn("Artist") { row in
                surfacedCell(row) {
                    Text(row.artist ?? "—")
                        .font(M7Type.song)
                        .foregroundStyle(M7Color.textPrimary)
                        .lineLimit(1)
                }
            }
            .width(min: 70, ideal: 140)
            TableColumn("Album") { row in
                surfacedCell(row) {
                    Text(row.album ?? "—")
                        .font(M7Type.song)
                        .foregroundStyle(M7Color.textPrimary)
                        .lineLimit(1)
                }
            }
            .width(min: 70, ideal: 140)
            TableColumn("Duration") { row in
                surfacedCell(row) {
                    Text(row.durationText)
                        .font(M7Type.song)
                        .foregroundStyle(M7Color.textPrimary)
                }
            }
            .width(min: 44, ideal: 70)
        }
        // Native item-based context menu (M5 Phase 3 fix). Hilfsmechanismen
        // wie ein manuell gesetztes `NSTableView.menu` sind bei SwiftUI
        // `Table` unzuverlässig; der SwiftUI-native Modifier funktioniert
        // für Trackpad-Secondary-Click und Maus-Rechtsklick gleichermaßen
        // und liefert die Zielzeilen gemäß der Produktregel (empirisch an
        // dieser OS-Version mit synthetischen In-Process-Events verifiziert):
        // ungewählte Zeile ⇒ nur diese Zeile; Zeile innerhalb der Mehrfach-
        // Selektion ⇒ ganze Selektion; Klick auf leeren Bereich/header ⇒
        // leeres Set (keine Menüpunkte, keine Membership-Änderung).
        //
        // Doppelklick-zum-Abspielen läuft über denselben Modifier, und zwar
        // über den nativen `primaryAction`-Parameter (macOS 13+; das von
        // Apple dafür vorgesehene API). Vorgänger war eine AppKit-Bridge, die
        // `target`/`doubleAction` auf dem internen `NSTableView` setzte —
        // auf dieser OS-Version wird dieser Action-Aufruf von SwiftUI nie
        // dispatcht (bei Commit 55fa179 zur Laufzeit verifiziert: Attach
        // findet die Tabelle zuverlässig, `doubleAction` feuert nie). Die
        // Bridge wurde deshalb entfernt; Selektion, Kontextmenü und
        // Wiedergabeverhalten bleiben unverändert.
        .contextMenu(forSelectionType: Row.ID.self, menu: { selectedIDs in
            collectionMenuItems(for: selectedIDs)
        }, primaryAction: { selectedIDs in
            playDoubleClickedRow(selectedIDs)
        })
        // Blend the native table surface into the themed panel
        // (background/bands/selection paint/row-height styling). The row
        // selection fill is painted on the row-view layer by the styler.
        .scrollContentBackground(.hidden)
        .background(M7TableSurfaceStyler())
        .overlay {
            if rows.isEmpty {
                ContentUnavailableView(
                    "Ready",
                    systemImage: "music.note",
                    description: Text("Scanning has not produced any tracks yet.")
                )
            }
        }
    }

    // MARK: - Row surface (M7 iterations 3/4)

    /// Uniform surface for ONE table cell: fills the full cell area and
    /// forces the row pitch, so the rows render at the documented density.
    ///
    /// M7 iteration 4 (screenshot evidence): SwiftUI `Table` derives the
    /// ACTUAL row height from the cell content and overrides the configured
    /// AppKit `rowHeight` — after the vertical cell padding was removed the
    /// rows rendered compressed (≈ 17 pt). The cell surface therefore
    /// carries the authoritative `minHeight: M7Layout.tableRowPitch`,
    /// making the rendered row height AND its spacing at least the 42 pt
    /// target pitch.
    ///
    /// - Selection: the visible Vermilion fill is painted on the ROW VIEW
    ///   layer by the surface styler (full rendered row height, exactly the
    ///   same row boundaries as the row rules). The selection STATE stays
    ///   native — click, multi-select (⌘/⇧), keyboard navigation and
    ///   context menus keep working through the native selection binding.
    ///   The cell itself stays transparent, so the row layer fill shows
    ///   through unchanged.
    /// - Rule: painted on the ROW VIEW's layer by the styler (full table
    ///   width, at the exact row boundary, omitted beneath the last track).
    ///   Per-cell rules would stop short of the right edge whenever the
    ///   last column does not stretch to the table width (observed after
    ///   view switches), so they are not drawn here. The native row
    ///   separator (a shorter, inset line slightly above the real row
    ///   boundary) is switched off at its source here.
    private func surfacedCell<Content: View>(
        _ row: Row,
        alignment: HorizontalAlignment = .leading,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .frame(
                maxWidth: .infinity,
                minHeight: M7Layout.tableRowPitch,
                alignment: Alignment(horizontal: alignment, vertical: .center)
            )
            // The native row separator is switched off at the source; the
            // visible rule comes from the row-layer hairline (see above).
            .listRowSeparator(.hidden)
    }

    /// Double-click-to-play via the native Table `primaryAction`. SwiftUI
    /// delivers the SAME targeting set as the context menu: the clicked row,
    /// the WHOLE selection when the clicked row is inside it, or an empty
    /// set for clicks on the header/empty area. A single target plays that
    /// row (the dominant case — identical to the old `clickedRow` path).
    /// A multi-target delivery plays the FIRST displayed row of the delivered
    /// set, because the individually clicked row is not recoverable from the
    /// delivered set; an empty delivery does nothing.
    private func playDoubleClickedRow(_ selectedIDs: Set<Row.ID>) {
        guard let row = rows.first(where: { selectedIDs.contains($0.id) }) else { return }
        onPlay(row)
    }

    /// Context menu actions for the selected row ids (menu targeting follows
    /// the platform-delivered set — see the modifier note above). Two action
    /// groups share ONE native menu builder:
    /// 1. My Music membership (Phase 3, planner-driven, targeting rules
    ///    unchanged),
    /// 2. Playlist membership (Phase 4): "Add to Playlist ›" submenu and,
    ///    inside a playlist view, "Remove from Playlist".
    @ViewBuilder
    private func collectionMenuItems(for selectedIDs: Set<UUID>) -> some View {
        let targets = rows.filter { selectedIDs.contains($0.id) }
        let refs = targets.map { row in
            row.stableRef
        }
        let memberFlags = targets.map { row -> Bool in
            row.stableRef.map { memberRefs.contains($0) } ?? false
        }
        // M6.2 planner: single targets keep the membership rule; multiple
        // targets get ONLY the counted batch import (no batch remove, no
        // playlist batch actions, no cascading removal).
        let plan = MyMusicMenuPlanner.plan(
            refs: refs,
            memberFlags: memberFlags,
            allowsAdding: collectionActions.onAdd != nil,
            allowsRemoving: collectionActions.onRemove != nil
        )
        // Playlist destinations are computed for the ACTUAL target refs per
        // invocation (M6.2); multi-selections never get playlist actions.
        let destinations: [PlaylistRecord] = targets.count == 1
            ? playlistActions.addDestinations(targets)
            : []
        let offersMyMusic = plan.offersAdd || plan.offersRemove
        let offersPlaylist = targets.count == 1 && (
            (playlistActions.onAdd != nil && !destinations.isEmpty)
                || playlistActions.onRemoveFromCurrent != nil
        )

        if plan.offersAdd {
            Button(plan.addLabel ?? "Add to My Music") {
                collectionActions.onAdd?(targets)
            }
        }
        if plan.offersRemove {
            Button("Remove from My Music") {
                collectionActions.onRemove?(targets)
            }
        }
        if offersMyMusic && offersPlaylist {
            Divider()
        }
        if offersPlaylist {
            playlistMenuButtons(for: targets, destinations: destinations)
        }
    }

    /// Playlist group (Phase 4, M6.2 destination filtering). The submenu
    /// lists ONLY the playlists that do not already hold the target's
    /// TrackRef — computed for the delivered single target; the empty list
    /// (the track is in every playlist) hides the submenu entirely.
    /// "Remove from Playlist" is only wired inside a playlist view.
    @ViewBuilder
    private func playlistMenuButtons(for targets: [Row], destinations: [PlaylistRecord]) -> some View {
        if playlistActions.onAdd != nil, !destinations.isEmpty {
            Menu {
                ForEach(destinations) { playlist in
                    Button(playlist.name) {
                        playlistActions.onAdd?(playlist.id, targets)
                    }
                }
            } label: {
                Text("Add to Playlist")
            }
        }
        if let onRemove = playlistActions.onRemoveFromCurrent {
            Button("Remove from Playlist", role: .destructive) {
                onRemove(targets)
            }
        }
    }

    /// Native, unobtrusive indicator; only the playing track shows anything.
    @ViewBuilder
    private func playingIndicator(for row: Row) -> some View {
        if row.id == playingTrackID {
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

    /// Second narrow column: My Music membership (source contexts) or
    /// availability warning (All My Music) — never both at once.
    @ViewBuilder
    private func statusIndicator(for row: Row) -> some View {
        if !row.isAvailableForDisplay {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .help(row.availabilityDescription ?? "Not available")
        } else if showsMembershipIndicator,
                  let ref = row.stableRef,
                  memberRefs.contains(ref) {
            Image(systemName: "checkmark")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .help("In My Music")
        } else {
            Color.clear
        }
    }
}

/// Table row selection holder (see the view's toolchain note above).
/// `Set<UUID>` enables native multi-selection (Shift/Command-click); an
/// empty set is the natural "no selection" state.
@MainActor
final class TableRowSelection: ObservableObject {
    @Published var id: Set<UUID> = []
}

// MARK: - Context menu (native SwiftUI)

/// Collection action closures for the track table context menu; the
/// presentation runs through SwiftUI's native item-based
/// `.contextMenu(forSelectionType:menu:)` attached to the `Table`
/// (M5 Phase 3 fix: reliable two-finger trackpad secondary click).
struct TrackCollectionActions<Row: TrackDisplayRow> {
    /// nil ⇒ "Add to My Music" is never offered (e.g. inside All My Music).
    var onAdd: (([Row]) -> Void)?
    /// nil ⇒ "Remove from My Music" is never offered (e.g. non-member rows
    /// in a source table). M6.2: the implementation opens the confirmation
    /// dialog — the CONFIRMED CASCADE removal runs from the dialog confirm
    /// action, never directly from the menu.
    var onRemove: (([Row]) -> Void)?

    var hasAny: Bool { onAdd != nil || onRemove != nil }
}

// MARK: - Playlist context-menu actions (M5 Phase 4, M6.2 destinations)

/// Playlist action closures for the track table context menu, rendered by
/// the SAME native modifier as the My Music items. M6.2: the "Add to
/// Playlist" subsection lists ONLY playlists that do not already contain
/// the selected track — the eligibility is therefore computed per target
/// set (the closure receives the delivered target rows) instead of per view.
/// Each menu entry receives the target rows in displayed-table order (the
/// VM de-duplicates and appends at the end).
struct PlaylistTrackMenuActions<Row: TrackDisplayRow> {
    /// Eligible playlist destinations for the delivered targets (stored
    /// order). M6.2 rule: exclude every playlist that already holds any of
    /// the target refs AND the currently viewed playlist. Empty result ⇒
    /// the submenu is omitted entirely.
    var addDestinations: ([Row]) -> [PlaylistRecord]
    /// Adds the given rows (in displayed-table order) to the target playlist.
    /// Excludes the current playlist in playlist views.
    var onAdd: ((UUID, [Row]) -> Void)?
    /// Offered ONLY when the table displays a playlist: removes the target
    /// rows from the currently viewed playlist (and only from it).
    var onRemoveFromCurrent: (([Row]) -> Void)?
}

// MARK: - M6.2 confirmed "Remove from My Music" state

/// The member track awaiting the removal confirmation. The playlist count
/// is a dialog information detail (how many playlists currently contain the
/// ref); it is computed when the dialog opens — the cascade itself works
/// purely on the ref identity and sees the CURRENT containing playlists.
@MainActor
struct PendingMyMusicRemoval: Equatable {
    let ref: TrackRef
    /// Display title for the dialog title (row display data).
    let title: String
    /// Playlists currently containing the ref (dialog information only).
    let containingPlaylistCount: Int
}

/// Holds the track awaiting the confirm dialog. `@State` cannot be used in
/// this toolchain (missing SwiftUIMacros plugin — see the other dialog
/// state notes), so it lives in a small `@StateObject` beside the view.
@MainActor
final class MyMusicRemovalState: ObservableObject {
    @Published var pending: PendingMyMusicRemoval?
}

