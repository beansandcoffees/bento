import Foundation
import Testing
@testable import BentoCore
@testable import bento

/// M5 Phase 2: sidebar navigation rules — start selection, fallback after
/// source removal, staleness repair. Pure value logic; no UI harness.
/// M6.3: launch-destination rule (always All My Music) and the session-
/// scoped Music Sources disclosure state.
@Suite("SidebarNavigation")
@MainActor
struct SidebarNavigationTests {

    private func source(_ name: String) -> MusicSource {
        MusicSource(url: URL(fileURLWithPath: name))
    }

    // MARK: - Start destination (M6.3)

    @Test("M6.3: Start destination is always All My Music, even with sources")
    func startSelectsMyMusic() {
        let a = source("Alpha")
        let b = source("Beta")
        // The launch rule is source-count-independent: registered sources
        // no longer grab the right side on a fresh start (they stay
        // collapsed in the Music Sources section).
        #expect(SidebarSelection.initialSelection(for: [a, b]) == .myMusic)
        #expect(SidebarSelection.initialSelection(for: [b]) == .myMusic)
        #expect(SidebarSelection.initialSelection(for: []) == .myMusic)
    }

    @Test("M6.3: Fresh-launch reconcile seeds All My Music with sources registered")
    func reconcileSeedsMyMusicOnLaunch() {
        // Exactly the ContentView.onAppear call path on a fresh launch.
        let model = LibraryNavigationModel()
        model.reconcile(with: [source("Alpha")])
        #expect(model.selection == .myMusic)
    }

    @Test("M6.3: Sources disclosure starts collapsed and toggles session-scoped")
    func disclosureStateStartsCollapsedAndToggles() {
        let disclosure = SourcesDisclosureState()

        // M6.3: COLLAPSED on a FRESH launch — no persisted seed.
        #expect(!disclosure.isExpanded)
        disclosure.toggle()
        #expect(disclosure.isExpanded)
        disclosure.toggle()
        #expect(!disclosure.isExpanded)
    }

    @Test("M6.3: Disclosure toggling never mutates the navigation selection")
    func disclosureToggleNeverTouchesNavigation() {
        let a = source("Alpha")
        // A selected source (content + identity) must survive expanding and
        // collapsing the Music Sources section: the disclosure state is
        // entirely view-side and has NO path into the navigation model.
        let navigation = LibraryNavigationModel(selection: .source(a.id))
        let disclosure = SourcesDisclosureState()

        disclosure.toggle()
        #expect(disclosure.isExpanded)
        #expect(navigation.selection == .source(a.id))

        disclosure.toggle()
        #expect(navigation.selection == .source(a.id))
    }

    // MARK: - Fallback after source removal

    @Test("Removing the selected source falls back to the first remaining source")
    func removalFallback_selectsRemainingSource() {
        let a = source("Alpha")
        let b = source("Beta")
        let result = SidebarSelection.selection(
            afterRemoving: a.id, from: .source(a.id), remainingSources: [b]
        )
        #expect(result == .source(b.id))
    }

    @Test("Removing the last selected source falls back to All My Music")
    func removalFallback_lastSourceGoesToMyMusic() {
        let a = source("Alpha")
        let result = SidebarSelection.selection(
            afterRemoving: a.id, from: .source(a.id), remainingSources: []
        )
        #expect(result == .myMusic)
    }

    @Test("Removing a source that was not selected leaves the selection intact")
    func removalFallback_nonSelectedSourceKeepsSelection() {
        let a = source("Alpha")
        let b = source("Beta")
        let c = source("Gamma")
        // Distinctive scenario: another source would be the "first remaining"
        // source, so a buggy rule that always reseeds would flip the
        // selection to it — the correct rule must keep the selection.
        let result = SidebarSelection.selection(
            afterRemoving: b.id, from: .source(c.id), remainingSources: [a, c]
        )
        #expect(result == .source(c.id))
    }

    // MARK: - Navigation model transitions

    @Test("Selection survives rescan-equivalent source reordering and status change")
    func selectionPreservedWhenSourceSetDoesNotChangeSemantically() {
        let model = LibraryNavigationModel()
        let a = source("Alpha")
        model.noteSources(previous: [], current: [a])
        #expect(model.selection == .source(a.id), "a fresh source takes the right side")

        // Rescans/status changes never touch the source set → no routing.
        let before = model.selection
        model.noteSources(previous: [a], current: [a])
        #expect(model.selection == before, "rescans must not redirect the sidebar")
    }

    @Test("Multiple previously unknown sources arriving at once select the new one")
    func batchAddition_selectsAddedSource() {
        let model = LibraryNavigationModel()
        let a = source("Alpha")
        let b = source("Beta")
        model.noteSources(previous: [], current: [a, b])
        #expect(model.selection == .source(a.id))
    }

    @Test("Removing the selected source routes the model to the fallback")
    func modelHandlesRemovalFallback() {
        let a = source("Alpha")
        let b = source("Beta")
        let model = LibraryNavigationModel(selection: .source(a.id))

        model.handleSourceRemoval(a.id, remainingSources: [b])
        #expect(model.selection == .source(b.id))

        model.handleSourceRemoval(b.id, remainingSources: [])
        #expect(model.selection == .myMusic)
    }

    @Test("Reconcile repairs a stale selection without touching valid ones")
    func reconcileBehavior() {
        let a = source("Alpha")
        let b = source("Beta")

        // Valid selection is preserved.
        let valid = LibraryNavigationModel(selection: .source(b.id))
        valid.reconcile(with: [a, b])
        #expect(valid.selection == .source(b.id))

        // Stale source reference is repaired to the start destination.
        let stale = LibraryNavigationModel(selection: .source(UUID()))
        stale.reconcile(with: [a])
        #expect(stale.selection == .source(a.id))

        // Missing selection is seeded with the M6.3 launch destination:
        // All My Music, even when a source is registered.
        let fresh = LibraryNavigationModel()
        fresh.reconcile(with: [b])
        #expect(fresh.selection == .myMusic)
    }

    @Test("Stale repair keeps the M5 rule (first remaining source)")
    func reconcileStaleRepairSelectsFirstRemainingSource() {
        let a = source("Alpha")
        let b = source("Beta")
        let stale = LibraryNavigationModel(selection: .source(UUID()))
        stale.reconcile(with: [a, b])
        #expect(stale.selection == .source(a.id))
    }

    // MARK: - Validity rule

    @Test("Source selections are valid only for registered sources")
    func selectionValidity() {
        let a = source("Alpha")
        #expect(SidebarSelection.source(a.id).isValid(for: [a]))
        #expect(!SidebarSelection.source(UUID()).isValid(for: [a]))
        #expect(SidebarSelection.myMusic.isValid(for: []))
        #expect(SidebarSelection.myMusic.isValid(for: [a]))
        #expect(SidebarSelection.playlist(UUID()).isValid(for: []))
    }
}
