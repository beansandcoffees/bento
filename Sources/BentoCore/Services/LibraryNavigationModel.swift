import Foundation
import SwiftUI

/// Sidebar navigation destination (M5 Phase 2).
///
/// - `source(id)`: the right-hand track table shows ONLY that source's
///   discovered tracks; double-click builds the playback queue from that
///   source's snapshot alone.
/// - `myMusic`: the "All My Music" collection context (M6.1). The right side
///   shows exactly the persisted membership resolved against the current
///   scan state — scanned source tracks are still deliberately NOT treated
///   as curated collection content on their own.
/// - `playlist(id)`: a persisted playlist record (M5 Phase 4). The right
///   side shows the playlist's stored tracks in saved order; entries are
///   resolved against the current scan state exactly like All My Music.
public enum SidebarSelection: Hashable, Sendable {
    case source(UUID)
    case myMusic
    case playlist(UUID)

    // MARK: - Pure routing rules (unit-testable without UI)

    /// Destination used on application start (M6.3): ALWAYS "All My Music" —
    /// the curated collection is the navigational center of bentō, and the
    /// collapsed Music Sources section keeps registered sources reachable
    /// instead of grabbing the right-hand content area. The parameter is
    /// deliberately retained (readable call sites; the rule is
    /// source-count-independent). Phase 2 does not persist the last
    /// selection (deliberate product decision — now reinforced by M6.3:
    /// every fresh launch lands on All My Music again).
    public static func initialSelection(for sources: [MusicSource]) -> SidebarSelection {
        _ = sources
        return .myMusic
    }

    /// In-session fallback destination when the CURRENT selection must be
    /// replaced (explicit removal of the selected source, defensive stale
    /// repair): the first remaining registered source wins, else "All My
    /// Music". This is deliberately DIFFERENT from `initialSelection` —
    /// M6.3 changes the LAUNCH rule only and preserves the M5 removal /
    /// repair behavior so the user is never redirected away from the
    /// remaining library when a source disappears mid-session.
    static func fallbackSelection(for remainingSources: [MusicSource]) -> SidebarSelection {
        if let first = remainingSources.first {
            return .source(first.id)
        }
        return .myMusic
    }

    /// Destination after a source was explicitly removed. When the removed
    /// source was NOT selected, the selection stays untouched. When it was
    /// selected, the first remaining source wins; with no remaining source
    /// the context falls back to "All My Music" (the ContentView layer then
    /// shows the full-window empty state again).
    public static func selection(
        afterRemoving removedID: UUID,
        from previous: SidebarSelection,
        remainingSources: [MusicSource]
    ) -> SidebarSelection {
        if case .source(let selectedID) = previous, selectedID == removedID {
            return fallbackSelection(for: remainingSources)
        }
        return previous
    }

    /// A selection is stale when it points at a source that is no longer
    /// registered (defensive; explicit removal routes through
    /// `MusicLibraryViewModel.onSourceRemoved` instead).
    public func isValid(for sources: [MusicSource]) -> Bool {
        if case .source(let id) = self {
            return sources.contains { $0.id == id }
        }
        return true
    }
}

/// Owns the ONE authoritative sidebar selection for the main window.
///
/// Lifecycle: created once in `ContentView` next to the library and playback
/// ViewModels. The selection is value-semantic (`SidebarSelection`), so
/// rescans and scan-state changes never invalidate it — only source identity
/// changes (add/remove) are reconciled. Decay rules:
/// - No automatic reseeding while a valid selection is held.
/// - A newly ADDED source becomes selected (immediate scan feedback, and it
///   keeps the first-add transition out of stale "All My Music").
/// - Removing the selected source falls back via
///   `SidebarSelection.selection(afterRemoving:from:remainingSources:)`.
/// - Startup leaves the choice to `reconcile(with:)`: M6.3 always seeds
///   "All My Music" (registered sources stay collapsed in the sidebar).
///
/// Note: `@Published` here, no `@State`. The pattern is kept unchanged in
/// the Technical Cleanup; the historical note about Command Line Tools
/// lacking the `SwiftUIMacros` plugin is obsolete.
@MainActor
public final class LibraryNavigationModel: ObservableObject {
    @Published public private(set) var selection: SidebarSelection?

    public init(selection: SidebarSelection? = nil) {
        self.selection = selection
    }

    // MARK: - Transitions

    /// Sets the destination (sidebar click from `SidebarView`).
    public func select(_ destination: SidebarSelection) {
        selection = destination
    }

    /// Fixes an invalid/absent selection after the source set changed
    /// (restart, defensive repairs). A valid selection is preserved.
    /// A MISSING selection is seeded with the M6.3 launch destination
    /// ("All My Music") even when sources are registered — the sidebar no
    /// longer auto-navigates to the first source on a fresh start. A STALE
    /// selection keeps the M5 repair rule (first remaining source).
    public func reconcile(with sources: [MusicSource]) {
        guard let current = selection else {
            selection = SidebarSelection.initialSelection(for: sources)
            return
        }
        if !current.isValid(for: sources) {
            selection = SidebarSelection.fallbackSelection(for: sources)
        }
    }

    /// Called whenever the registered source list changed (currently only
    /// through `MusicLibraryViewModel.addSource(at:)`, e.g. the picker path).
    ///
    /// - A newly ADDED source takes over the right side so its scan is
    ///   immediately visible; this also covers the first-add transition out
    ///   of the full-window empty state, where a leftover seed would now be
    ///   misleading ("All My Music" while a source is being scanned).
    /// - Without an addition the selection is merely reconciled (repair of
    ///   stale references, no forced change).
    public func noteSources(previous: [MusicSource], current: [MusicSource]) {
        let previousIDs = Set(previous.map(\.id))
        if let added = current.first(where: { !previousIDs.contains($0.id) }) {
            selection = .source(added.id)
            return
        }
        reconcile(with: current)
    }

    /// Runs when a source was removed from the library. Removes nothing and
    /// touches no persistence; it only routes the sidebar destination.
    public func handleSourceRemoval(_ removedID: UUID, remainingSources: [MusicSource]) {
        guard let current = selection else {
            selection = SidebarSelection.fallbackSelection(for: remainingSources)
            return
        }
        selection = SidebarSelection.selection(
            afterRemoving: removedID,
            from: current,
            remainingSources: remainingSources
        )
    }

    /// Runs AFTER a playlist was deleted (M5 Phase 4). Only a selection that
    /// pointed at the deleted playlist must move; any other destination
    /// (source, All My Music, another playlist) stays untouched. The defined
    /// fallback is "All My Music" so no stale tracks from the deleted
    /// playlist remain visible (`PlaylistsViewModel.onPlaylistDeleted`
    /// triggers this when the removal is live for the session).
    public func handlePlaylistDeletion(_ deletedID: UUID) {
        if selection == .playlist(deletedID) {
            selection = .myMusic
        }
    }
}
