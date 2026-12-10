import SwiftUI
import BentoCore

struct ContentView: View {
    /// M5 Phase 6: the ONE app-scoped model container created ONCE in
    /// `BentoApp` (`@StateObject`). Every window observes the same instances,
    /// so a second window can no longer fork the persistence state or start a
    /// duplicate scan pipeline. See the `AppModel` documentation for the
    /// shared-by-design behavior (navigation, playback, persistence).
    let app: AppModel

    /// The library layer is the only member re-read in THIS body
    /// (`sources.isEmpty` branch + startup status banner); the other models
    /// are observed by the child views that actually render them.
    @ObservedObject private var library: MusicLibraryViewModel

    /// M5 Phase 6: non-blocking startup persistence advisory (recovered
    /// backup, rejected load, session-only fallback). Per-window dismissal,
    /// never blocks, never claims a failed save succeeded. The dismissal
    /// flag lives in an ObservableObject store because `@State` is unusable
    /// in this toolchain (missing `SwiftUIMacros` plugin — same pattern as
    /// `SidebarView`'s dialog states).
    @StateObject private var startupNotice = StartupNoticeState()

    /// M7 iteration 2: sidebar width 190 pt (FigCraft documented 156 pt was
    /// visibly too narrow in Build 1 — "MUSIC SOUR…" truncated; per product
    /// decision the sidebar starts at 190 pt with slightly more padding).
    static let sidebarWidth: CGFloat = 190

    init(app: AppModel) {
        self.app = app
        _library = ObservedObject(wrappedValue: app.library)
    }

    var body: some View {
        // M7 final layout: the sidebar column and the right content column
        // are SIBLINGS spanning the full window height (top inset down to
        // the window bottom edge). Both bottom-anchored elements therefore
        // share ONE window-level bottom reference:
        //   sidebar branding footer bottom = window bottom − windowBottomInset
        //   player card bottom             = window bottom − windowBottomInset
        // (The previous structure ended the sidebar column at the library
        // card's bottom edge — a different parent bottom than the player
        // card — so equal padding could not align the footer with the card;
        // screenshot evidence showed the footer well above the card.)
        // Surfaces: window background (Light "Mate Ivory" #FBFAF6 / Dark
        // "Warm Graphite" #302F2B), content + playbar cards ("Foreground":
        // #F8F6F1 / #43423E, corner radius 10); the sidebar sits directly
        // on the window background.
        VStack(spacing: 0) {
            startupPersistenceBanner

            // M6.4 correction: zero sources no longer replace the whole
            // interface with a full-window empty state. The normal window
            // layout stays: the sidebar keeps Songs, every playlist and the
            // ＋ Add Music Folder control reachable, and the content area
            // surfaces the small empty-state message of the current
            // destination instead.
            HStack(alignment: .top, spacing: 0) {
                SidebarView(
                    viewModel: library,
                    navigation: app.navigation,
                    playlists: app.playlists,
                    appearance: app.appearance
                )
                    .frame(width: Self.sidebarWidth)

                // Right column: library card on top (fills all remaining
                // height), bottom-anchored player area below.
                VStack(spacing: 0) {
                    // The track table (primary) on the content card surface.
                    // The card background is attached AFTER the flexible
                    // frame so it always covers the fully expanded card.
                    LibraryView(
                        viewModel: library,
                        playback: app.playback,
                        playbackDisplay: app.playbackDisplay,
                        navigation: app.navigation,
                        collections: app.collections,
                        playlists: app.playlists
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(M7Color.surface)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .padding(.leading, M7Layout.sidebarLibraryGap)
                    .padding(.trailing, M7Layout.outerMargin)

                    // Player area — the ONLY player UI. Area titles
                    // ("Current Song" / "Music Controls") live ABOVE the
                    // card inside `PlayerBarView`; horizontally aligned
                    // with the content card (same gap). 20 pt gap to the
                    // heading group, 32 pt below the card (shared bottom
                    // reference with the sidebar footer).
                    PlayerBarView(viewModel: app.playback)
                        .padding(.leading, M7Layout.sidebarLibraryGap)
                        .padding(.trailing, M7Layout.outerMargin)
                        .padding(.top, M7Layout.libraryPlayerGap)
                        .padding(.bottom, M7Layout.windowBottomInset)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // Top padding leaves room for the traffic lights of the
            // hidden-title-bar window; the left outer margin offsets both
            // columns from the window edge.
            .padding(.top, M7Layout.windowTopInset)
            .padding(.leading, M7Layout.outerMargin)
            // The columns reach the window's bottom edge — the SHARED
            // anchor for the footer and the player card.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(M7Color.windowBackground)
        // feat/shuffle-repeat: raised from 860 pt so the five labeled
        // transport buttons fit while both slider tracks keep ≈86 pt each
        // at the minimum (see `PlayerBarView.minimumContentWidth`).
        .frame(minWidth: 960, minHeight: 480)
        .background(M7WindowFit())
        .onAppear {
            // M6.3 seeded start (restart): ALL MY MUSIC is the default
            // destination on every fresh launch — even when sources are
            // restored (they stay collapsed in the sidebar). Sources are
            // restored synchronously before this point (single `AppModel`),
            // so every window reconciles idempotently.
            app.navigation.reconcile(with: library.sources)
        }
        .onChange(of: library.sources) { oldSources, newSources in
            // Source-set changes route the navigation: a newly added source
            // becomes the selected destination (its scan is immediately
            // visible); otherwise stale references are only repaired.
            app.navigation.noteSources(previous: oldSources, current: newSources)
        }
    }

    // MARK: - Startup persistence advisory (M5 Phase 6)

    /// Shown for the three boot outcomes the user must know about:
    /// `recoveredFromBackup` (data recovered, saving resumes), rejected
    /// loads (read-only safe mode, nothing overwritten) and the session-only
    /// fallback (no persistent storage). Healthy boots show nothing.
    @ViewBuilder
    private var startupPersistenceBanner: some View {
        if let status = library.startupPersistenceStatus, !startupNotice.dismissed {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(status.explanationText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                Spacer(minLength: 8)
                Button("Dismiss") {
                    startupNotice.dismissed = true
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.top, M7Layout.windowTopInset)
        }
    }
}

/// Dismissal state of the per-window startup advisory (toolchain note: an
/// ObservableObject store instead of `@State` — see the view above).
@MainActor
final class StartupNoticeState: ObservableObject {
    @Published var dismissed = false
}
