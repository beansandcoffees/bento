import Foundation
import Testing
@testable import BentoCore

/// M6.2: the "Add to Playlist" submenu MUST list ONLY playlists that do not
/// already contain the selected TrackRef. These tests pin the pure
/// destination filtering down by STABLE TrackRef identity — never by name,
/// never per view state — for all three offering contexts (source, All My
/// Music, other playlists).
@Suite("PlaylistDestinationFilter")
@MainActor
struct PlaylistDestinationFilterTests {

    private func makeRef(_ sourceID: UUID, _ path: String) -> TrackRef {
        TrackRef(sourceID: sourceID, relativePath: path)!
    }

    private func makePlaylist(
        _ name: String,
        refs: [TrackRef]
    ) -> PlaylistRecord {
        PlaylistRecord(name: name, trackRefs: refs)
    }

    @Test("A playlist holding the ref is excluded — by TrackRef identity, not name")
    func excludesHoldersByIdentity() {
        let source = UUID()
        let ref = makeRef(source, "Album/01 Song.mp3")
        let holder = makePlaylist("Mix", refs: [ref])
        let other = makePlaylist("Mix", refs: [])   // SAME display name!

        let eligible = PlaylistDestinationFilter.eligible(
            for: [ref], in: [holder, other], excluding: nil
        )

        #expect(eligible.map(\.id) == [other.id],
                "an identically named playlist without the ref stays eligible")
        #expect(!eligible.contains { $0.id == holder.id })
    }

    @Test("A track in several playlists hides ALL of them")
    func excludesEveryHolder() {
        let source = UUID()
        let ref = makeRef(source, "Song.mp3")
        let alpha = makePlaylist("Alpha", refs: [ref])
        let beta = makePlaylist("Beta", refs: [ref])
        let gamma = makePlaylist("Gamma", refs: [])

        let eligible = PlaylistDestinationFilter.eligible(
            for: [ref], in: [alpha, beta, gamma], excluding: nil
        )

        #expect(eligible.map(\.id) == [gamma.id]
                || eligible.map(\.id) == [gamma.id])
        #expect(eligible.count == 1)
    }

    @Test("The track in EVERY playlist yields an empty list (submenu omitted)")
    func trackInEveryPlaylistOmitsSubmenu() {
        let source = UUID()
        let ref = makeRef(source, "Song.mp3")
        let alpha = makePlaylist("Alpha", refs: [ref])
        let beta = makePlaylist("Beta", refs: [ref])

        let eligible = PlaylistDestinationFilter.eligible(
            for: [ref], in: [alpha, beta], excluding: nil
        )

        #expect(eligible.isEmpty,
                "fully-covered tracks must not produce an Add to Playlist submenu")
    }

    @Test("The currently viewed playlist is never its own destination")
    func excludesCurrentPlaylist() {
        let source = UUID()
        let ref = makeRef(source, "Song.mp3")
        let current = makePlaylist("Current", refs: [])
        let other = makePlaylist("Other", refs: [])

        let eligible = PlaylistDestinationFilter.eligible(
            for: [ref], in: [current, other], excluding: current.id
        )

        #expect(eligible.map(\.id) == [other.id])
    }

    @Test("Stored playlist order is preserved in the eligible list")
    func preservesStoredOrder() {
        let source = UUID()
        let ref = makeRef(source, "Song.mp3")
        let first = makePlaylist("First", refs: [])
        let second = makePlaylist("Holds It", refs: [ref])
        let third = makePlaylist("Third", refs: [])

        let eligible = PlaylistDestinationFilter.eligible(
            for: [ref], in: [first, second, third], excluding: nil
        )

        #expect(eligible.map(\.name) == ["First", "Third"],
                "the document order survives the filtering")
    }

    @Test("Batch target (defensive): a playlist holding ANY target ref is excluded")
    func multiRefTargetExcludesHolders() {
        let source = UUID()
        let refA = makeRef(source, "A.mp3")
        let refB = makeRef(source, "B.mp3")
        let holdsA = makePlaylist("Holds A", refs: [refA])
        let holdsB = makePlaylist("Holds B", refs: [refB])
        let clean = makePlaylist("Clean", refs: [])

        // Multi-selections get no playlist submenu in the UI (M6.2 rule);
        // the filter is still defensive and excludes any holder.
        let eligible = PlaylistDestinationFilter.eligible(
            for: [refA, refB], in: [holdsA, holdsB, clean], excluding: nil
        )

        #expect(eligible.map(\.id) == [clean.id])
    }

    @Test("An empty ref set yields no destinations (no submenu for identity-less rows)")
    func emptyRefsYieldNoDestinations() {
        let playlist = makePlaylist("Anything", refs: [])

        #expect(PlaylistDestinationFilter.eligible(
            for: [], in: [playlist], excluding: nil
        ).isEmpty)
    }

    @Test("Duplicate entries of the same ref inside a playlist never leak membership confusion")
    func duplicateRefsInsidePlaylistDoNotBreakFiltering() {
        let source = UUID()
        let ref = makeRef(source, "Song.mp3")
        // Defensive duplication (normalized documents never contain it).
        let holder = makePlaylist("Holder", refs: [ref, ref])

        let eligible = PlaylistDestinationFilter.eligible(
            for: [ref], in: [holder], excluding: nil
        )

        #expect(eligible.isEmpty)
    }
}
