import Foundation
import SwiftUI

/// Sidebar navigation destination (M5 Phase 2).
///
/// - `source(id)`: the right-hand track table shows ONLY that source's
///   discovered tracks; double-click builds the playback queue from that
///   source's snapshot alone.
/// - `myMusic`: the "All My Music" collection context. Membership management
///   is NOT implemented yet (later M5 phase), so the right side shows an
///   explicit empty state — scanned source tracks are deliberately NOT
///   treated as curated collection content.
/// - `playlist(id)`: a persisted playlist record (M5 Phase 4). The right
///   side shows the playlist's stored tracks in saved order; entries are
///   resolved against the current scan state exactly like All My Music.
public enum SidebarSelection: Hashable, Sendable {
    case source(UUID)
    case myMusic
    case playlist(UUID)

    // MARK: - Pure routing rules (unit-testable without UI)

    /// Destination used on application start: the first registered source,
    /// or "All My Music" when no source is registered. Phase 2 does not
    /// persist the last selection (deliberate product decision).
    public static func initialSelection(for sources: [MusicSource]) -> SidebarSelection {
        if let first = sources.first {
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
            return initialSelection(for: remainingSources)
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
/// - Startup leaves the choice to `reconcile(with:)`: first source, else
///   "All My Music".
///
/// Note: `@Published` here, no `@State` — the installed Command Line Tools
/// lack the `SwiftUIMacros` plugin required by `@State` in the macOS 27 SDK.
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
    public func reconcile(with sources: [MusicSource]) {
        guard let current = selection else {
            selection = SidebarSelection.initialSelection(for: sources)
            return
        }
        if !current.isValid(for: sources) {
            selection = SidebarSelection.initialSelection(for: sources)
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
            selection = SidebarSelection.initialSelection(for: remainingSources)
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
