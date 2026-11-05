import SwiftUI
import BentoCore

struct ContentView: View {
    /// M5 Phase 1: Persistence-backed ViewModel — sources survive restarts,
    /// restored with their original persistent IDs and scanned on launch.
    /// A failing persistence directory degrades gracefully to session-only.
    ///
    /// M5 Phase 3: `viewModel` and `collections` share ONE
    /// `BentoLibraryStore` instance, so `store.document` remains the single
    /// authoritative persistence state (sources, My Music membership and the
    /// retired-source records all live in the same document; the store is
    /// loaded by `MusicLibraryViewModel.init` before the collection state
    /// reads through to it).
    @StateObject private var viewModel: MusicLibraryViewModel
    @StateObject private var playback = PlaybackViewModel()
    /// M5 Phase 2: the ONE authoritative sidebar navigation state.
    @StateObject private var navigation = LibraryNavigationModel()
    /// M5 Phase 3: the ONE owner of My Music membership operations.
    @StateObject private var collections: CollectionsViewModel
    /// M5 Phase 4: the ONE owner of playlist management operations.
    @StateObject private var playlists: PlaylistsViewModel

    /// Fixed sidebar width (M5 Phase 2 layout): compact, no draggable
    /// divider yet — 210 pt sits inside the 200–240 pt target range at every
    /// supported window size; the track table takes all remaining width.
    static let sidebarWidth: CGFloat = 210

    init() {
        let store = try? BentoLibraryStore.defaultStore()
        _viewModel = StateObject(wrappedValue: MusicLibraryViewModel(store: store))
        _collections = StateObject(wrappedValue: CollectionsViewModel(store: store))
        _playlists = StateObject(wrappedValue: PlaylistsViewModel(store: store))
    }

    var body: some View {
        Group {
            // D5: with no sources there is no active playback possible, so
            // the plain empty state is shown without sidebar and player bar.
            // (M5 Phase 2 keeps this initial full-window empty state.)
            if viewModel.sources.isEmpty {
                EmptyStateView(onChooseFolder: { viewModel.addSource() })
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        SidebarView(
                            viewModel: viewModel,
                            navigation: navigation,
                            playlists: playlists
                        )
                            .frame(width: Self.sidebarWidth)

                        Divider()

                        // Right content area: the track table (primary).
                        LibraryView(
                            viewModel: viewModel,
                            playback: playback,
                            navigation: navigation,
                            collections: collections,
                            playlists: playlists
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }

                    Divider()

                    // Compact full-width player bar — the ONLY player UI.
                    PlayerBarView(viewModel: playback)
                }
            }
        }
        .frame(minWidth: 860, minHeight: 480)
        .onAppear {
            // D1 wiring: source removal flows to the playback layer, which
            // then stops or continues depending on what was playing — and
            // routes the sidebar destination afterwards (fallback rule).
            viewModel.onSourceRemoved = { sourceID in
                playback.sourceWasRemoved(sourceID)
                navigation.handleSourceRemoval(
                    sourceID,
                    remainingSources: viewModel.sources
                )
            }
            // Seeded start (restart): first registered source, else All My
            // Music. Sources are restored synchronously before this point.
            navigation.reconcile(with: viewModel.sources)
            // M5 Phase 4: after a playlist deletion that is live for the
            // session, a selected playlist view must not show stale tracks —
            // fallback destination is "All My Music".
            playlists.onPlaylistDeleted = { deletedID in
                navigation.handlePlaylistDeletion(deletedID)
            }
        }
        .onChange(of: viewModel.sources) { oldSources, newSources in
            // Source-set changes route the navigation: a newly added source
            // becomes the selected destination (its scan is immediately
            // visible); otherwise stale references are only repaired.
            navigation.noteSources(previous: oldSources, current: newSources)
        }
    }
}
