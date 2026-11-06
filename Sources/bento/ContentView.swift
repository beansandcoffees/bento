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

    /// Fixed sidebar width (M5 Phase 2 layout): compact, no draggable
    /// divider yet — 210 pt sits inside the 200–240 pt target range at every
    /// supported window size; the track table takes all remaining width.
    static let sidebarWidth: CGFloat = 210

    init(app: AppModel) {
        self.app = app
        _library = ObservedObject(wrappedValue: app.library)
    }

    var body: some View {
        VStack(spacing: 0) {
            startupPersistenceBanner

            // D5: with no sources there is no active playback possible, so
            // the plain empty state is shown without sidebar and player bar.
            // (M5 Phase 2 keeps this initial full-window empty state.)
            if library.sources.isEmpty {
                EmptyStateView(onChooseFolder: { library.addSource() })
            } else {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        SidebarView(
                            viewModel: library,
                            navigation: app.navigation,
                            playlists: app.playlists
                        )
                            .frame(width: Self.sidebarWidth)

                        Divider()

                        // Right content area: the track table (primary).
                        LibraryView(
                            viewModel: library,
                            playback: app.playback,
                            navigation: app.navigation,
                            collections: app.collections,
                            playlists: app.playlists
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }

                    Divider()

                    // Compact full-width player bar — the ONLY player UI.
                    PlayerBarView(viewModel: app.playback)
                }
            }
        }
        .frame(minWidth: 860, minHeight: 480)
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
            .padding(.top, 10)
        }
    }
}

/// Dismissal state of the per-window startup advisory (toolchain note: an
/// ObservableObject store instead of `@State` — see the view above).
@MainActor
final class StartupNoticeState: ObservableObject {
    @Published var dismissed = false
}
