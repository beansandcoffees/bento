import SwiftUI
import BentoCore

// MARK: - Shared application state (M5 Phase 6)

/// The ONE app-scoped dependency container, owned by `BentoApp` via
/// `@StateObject` and handed to every `ContentView` instance.
///
/// Why this exists: before Phase 6 each `ContentView` instantiation created
/// its OWN `BentoLibraryStore` and its OWN ViewModel graph. A second window
/// (⌘N) therefore meant two independent in-memory documents reading/writing
/// the SAME `library.json` — a genuine stale-state/lost-change risk. Now the
/// store and all cross-window models are created EXACTLY ONCE per app run:
///
/// - `store`: the single `BentoLibraryStore` instance (single writer to
///   `library.json` + `library.json.bak` by construction). `nil` = session-
///   only mode (storage could not be initialized; the session keeps working
///   in memory, exactly as before).
/// - `library`: loads the store (once, in `init`), restores persisted sources
///   and starts their scans — ONCE, so a second window never restarts a
///   duplicate scan pipeline.
/// - `playback`: ONE `PlaybackViewModel` + ONE `AVPlayer` for the whole app;
///   every window's player bar mirrors the same playback session (no double
///   audio playback, no second queue).
/// - `navigation`: the ONE sidebar destination. SHARED-BY-DESIGN consequence
///   (documented behavior): changing the navigation destination in window A
///   also switches window B — there is one authoritative selection, not two
///   independent ones. Per-window TABLE row selection is unaffected (it lives
///   in the per-view `TableRowSelection`).
/// - `collections` + `playlists`: membership owners reading through to the
///   same store document.
///
/// Lifecycle notes:
/// - Created via `@StateObject` in `BentoApp`: SwiftUI guarantees a single
///   stored instance even if the scene graph is re-evaluated. Callback wiring
///   (`onSourceRemoved`, `onPlaylistDeleted`) happens HERE, not in a view —
///   it runs exactly once and is not window-lifetime-bound.
/// - `init(store:)` + `init(engine:)` are test seams only; the app always
///   uses `init()`, which uses the default Application-Support store and the
///   real `AVPlayerPlaybackEngine` (a failing store degrades to session-only,
///   never crashes startup).
@MainActor
final class AppModel: ObservableObject {

    /// The single persistence store; `nil` ⇒ session-only session.
    let store: BentoLibraryStore?
    /// Library sources, scans and persistence boot status.
    let library: MusicLibraryViewModel
    /// The ONE playback session shared by every window.
    let playback: PlaybackViewModel
    /// M7 polish: display-only playback projection for the track table's
    /// indicator — the table hierarchy must not re-render on 0.25 s
    /// progress ticks (see `PlaybackDisplayModel`).
    let playbackDisplay: PlaybackDisplayModel
    /// The ONE authoritative sidebar destination (shared by design).
    let navigation: LibraryNavigationModel
    /// My Music membership owner (same store as `library`).
    let collections: CollectionsViewModel
    /// Playlist management owner (same store as `library`).
    let playlists: PlaylistsViewModel
    /// Appearance preference (feat/sidebar-appearance-settings): loads the
    /// persisted Theme choice in `init` (applying it immediately so a
    /// pinned Light/Dark survives the relaunch) and owns every later
    /// change. App-scoped ONCE — the application appearance is process-wide.
    let appearance: AppearanceSettingsModel

    /// Builds the complete, wired model graph. The store MUST already be in
    /// its boot state (unloaded) — `MusicLibraryViewModel.init` performs the
    /// single `load()`; callers passing a recovered store therefore keep the
    /// existing single-loader contract.
    init(store: BentoLibraryStore?, engine: AudioPlaybackEngine? = nil) {
        self.store = store

        let library = MusicLibraryViewModel(store: store)
        self.library = library
        self.playback = PlaybackViewModel(engine: engine ?? AVPlayerPlaybackEngine())
        self.playbackDisplay = PlaybackDisplayModel(source: playback)
        self.navigation = LibraryNavigationModel()
        self.collections = CollectionsViewModel(store: store)
        // M6.1: the playlist layer performs authoritative My Music imports
        // inside its own atomic document mutations; the optional coupling
        // keeps collection observers and session-only membership in sync.
        self.playlists = PlaylistsViewModel(store: store, collections: collections)
        // M6.2: the reverse coupling — the confirmed "Remove from My Music"
        // cascade removes playlist entries inside ITS own store mutation and
        // uses this link to refresh playlist observers (and to remove the
        // entries from session playlists in session-only mode).
        collections.playlists = self.playlists

        // Appearance preference (feat/sidebar-appearance-settings): the
        // persisted choice is loaded and applied HERE, before any window
        // resolves a token color — no Light/Dark flash on relaunch. Only
        // the application appearance is touched; library, playback and
        // navigation are unaffected.
        self.appearance = AppearanceSettingsModel()

        // D1 wiring (previously done in `ContentView.onAppear`): the removal
        // of a source first updates playback (stop-or-continue), then routes
        // the sidebar destination. Weak references avoid a VM↔container cycle.
        library.onSourceRemoved = { [weak self, weak library] sourceID in
            guard let self else { return }
            let remaining = library?.sources ?? self.library.sources
            self.playback.sourceWasRemoved(sourceID)
            self.navigation.handleSourceRemoval(sourceID, remainingSources: remaining)
        }

        // M6.4: the explicit (confirmed) source removal carries its whole
        // membership cascade INSIDE the removal mutation (single writer:
        // `MusicLibraryViewModel`); this hook synchronizes the membership
        // layers afterwards (collection observers, honest persistence
        // reporting, session-only cleanup). Weak reference — no cycle.
        library.onSourceRemovalCascade = { [weak self] sourceID, outcome in
            guard let self else { return }
            self.collections.applySourceRemovalCascade(
                of: sourceID, persistedOutcome: outcome
            )
        }

        // Phase 4 deletion routing: a selected playlist view must not show
        // stale tracks after the playlist is deleted.
        playlists.onPlaylistDeleted = { [weak self] deletedID in
            guard let self else { return }
            self.navigation.handlePlaylistDeletion(deletedID)
        }
    }

    /// App entry point: default Application-Support store (`nil` = session-
    /// only when the directory cannot be created) + real AVPlayer engine.
    convenience init() {
        self.init(store: AppModel.makeDefaultStore())
    }

    /// Isolated so tests can mirror the exact app fallback rule.
    private static func makeDefaultStore() -> BentoLibraryStore? {
        try? BentoLibraryStore.defaultStore()
    }
}
