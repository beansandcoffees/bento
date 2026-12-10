import Foundation
import Testing
@testable import BentoCore

/// feat/playlist-header refinement: ONE shared projection of a track list's
/// rows into the four header statistics (Songs / Duration / Artists /
/// Albums) for ALL three header contexts. These tests pin the counting
/// rules down on DIRECT row fixtures — no store, no view, no filesystem —
/// for BOTH input shapes the views feed in:
/// - `[Track]` (scanned source tracks, always available rows), and
/// - `[MyMusicRow]` (resolved Songs/playlist rows, unavailable entries
///   included as `track == nil`).
@Suite("TrackListHeaderStats")
struct TrackListHeaderStatsTests {

    // MARK: - Fixtures

    /// A scanned source track (`Track` = the row type of source tables).
    private func track(
        _ sourceID: UUID,
        _ filename: String,
        artist: String? = nil,
        album: String? = nil,
        duration: Double? = nil
    ) -> Track {
        Track(
            sourceID: sourceID,
            fileURL: URL(fileURLWithPath: "/fixtures/\(filename)"),
            title: nil, artist: artist, album: album, duration: duration,
            sourceRoot: URL(fileURLWithPath: "/fixtures")
        )
    }

    /// A resolved Songs/playlist row whose ref is available.
    private func availableRow(
        _ sourceID: UUID,
        _ path: String,
        artist: String? = nil,
        album: String? = nil,
        duration: Double? = nil
    ) -> MyMusicRow {
        let ref = TrackRef(sourceID: sourceID, relativePath: path)!
        let track = Track(
            sourceID: sourceID,
            fileURL: URL(fileURLWithPath: "/fixtures/\(path)"),
            title: nil, artist: artist, album: album, duration: duration,
            sourceRoot: URL(fileURLWithPath: "/fixtures")
        )
        return MyMusicRow(
            id: track.id, ref: ref, track: track,
            resolution: .available, sourceName: "Fixture"
        )
    }

    /// An entry that does not resolve right now (track == nil) — exactly how
    /// `MyMusicResolver` represents offline sources, missing files, removed
    /// sources and unknown sources. The row STAYS visible, so it must count
    /// as a Song and contribute nothing else.
    private func unavailableRow(
        _ sourceID: UUID,
        _ path: String,
        resolution: MyMusicResolution
    ) -> MyMusicRow {
        let ref = TrackRef(sourceID: sourceID, relativePath: path)!
        return MyMusicRow(
            id: MyMusicResolver.placeholderID(for: ref), ref: ref, track: nil,
            resolution: resolution, sourceName: "Fixture"
        )
    }

    // MARK: - Empty lists

    @Test("An empty list shows zero everywhere and 00:00 Min.")
    func emptyListIsAllZeros() {
        let stats = TrackListHeaderStats(rows: [Track]())

        #expect(stats.songCount == 0)
        #expect(stats.artistCount == 0)
        #expect(stats.albumCount == 0)
        #expect(stats.durationText == "00:00 Min.")
        #expect(stats.songLabel == "0 Songs")
        #expect(stats.artistLabel == "0 Artists")
        #expect(stats.albumLabel == "0 Albums")
    }

    // MARK: - Song count

    @Test("Source tracks: every scanned track counts, metadata sums up")
    func trackRowsFeedTheSameProjection() {
        let source = UUID()
        let rows = [
            track(source, "1.mp3", artist: "Ada", album: "One", duration: 90),
            track(source, "2.mp3", artist: "Ada", album: "Two", duration: 30),
            track(source, "3.mp3"),
        ]

        let stats = TrackListHeaderStats(rows: rows)

        #expect(stats.songCount == 3)
        #expect(stats.artistCount == 1)
        #expect(stats.albumCount == 2)
        #expect(stats.durationText == "02:00 Min.")
    }

    @Test("Every entry counts as a Song — including offline and unresolved ones")
    func unavailableEntriesCountAsSongsOnly() {
        let source = UUID()
        let rows = [
            availableRow(source, "A/01.mp3", artist: "Ada", album: "One", duration: 90),
            unavailableRow(source, "A/02.mp3", resolution: .sourceOffline),
            unavailableRow(source, "B/03.mp3", resolution: .fileMissing),
            unavailableRow(source, "C/04.mp3", resolution: .sourceRemoved),
            unavailableRow(source, "D/05.mp3", resolution: .unknownSource),
        ]

        let stats = TrackListHeaderStats(rows: rows)

        #expect(stats.songCount == 5)
        #expect(stats.artistCount == 1)
        #expect(stats.albumCount == 1)
        #expect(stats.durationText == "01:30 Min.")
    }

    @Test("Entries without metadata count as Songs but never as Artists/Albums/duration")
    func missingMetadataCountsSongOnly() {
        let source = UUID()
        let rows = [
            availableRow(source, "no-tags-1.mp3"),
            availableRow(source, "no-tags-2.mp3"),
        ]

        let stats = TrackListHeaderStats(rows: rows)

        #expect(stats.songCount == 2)
        #expect(stats.artistCount == 0)
        #expect(stats.albumCount == 0)
        #expect(stats.durationText == "00:00 Min.")
    }

    // MARK: - Distinct names

    @Test("Repeated artist and album names collapse; the placeholder — never counts")
    func repeatedNamesCollapse() {
        let source = UUID()
        let rows = [
            availableRow(source, "1.mp3", artist: "Ada", album: "Same", duration: 10),
            availableRow(source, "2.mp3", artist: "Ada", album: "Same", duration: 10),
            availableRow(source, "3.mp3", artist: "  ", album: "—", duration: 10),
            availableRow(source, "4.mp3", artist: "—", album: "   ", duration: 10),
            availableRow(source, "5.mp3", artist: "", album: nil, duration: 10),
        ]

        let stats = TrackListHeaderStats(rows: rows)

        #expect(stats.songCount == 5)
        #expect(stats.artistCount == 1, "blank and — entries must not create a second artist")
        #expect(stats.albumCount == 1, "blank and — entries must not create a second album")
    }

    @Test("Whitespace differences in artist/album names collapse after trimming")
    func trimmedNamesCollapse() {
        let source = UUID()
        let rows = [
            track(source, "1.mp3", artist: "Ada Lovelace", album: " Night Music ", duration: 10),
            track(source, "2.mp3", artist: "  Ada Lovelace  ", album: "Night Music", duration: 10),
        ]

        let stats = TrackListHeaderStats(rows: rows)

        #expect(stats.artistCount == 1)
        #expect(stats.albumCount == 1)
    }

    @Test("Identical album titles count ONCE regardless of the artist")
    func sameTitleDifferentArtistsIsOneAlbum() {
        let source = UUID()
        let rows = [
            availableRow(source, "1.mp3", artist: "Ada", album: "Greatest Hits", duration: 10),
            availableRow(source, "2.mp3", artist: "Bob", album: "Greatest Hits", duration: 10),
        ]

        let stats = TrackListHeaderStats(rows: rows)

        #expect(stats.artistCount == 2)
        #expect(stats.albumCount == 1,
                "album metadata has no identity beyond its title — equal titles count once")
    }

    // MARK: - Duration formatting and rounding

    @Test("The total is rounded ONCE over the sum, not per track")
    func totalRoundedOnce() {
        let source = UUID()
        // 3 × 10.4 s = 31.2 s → 31 s. Per-track rounding would drift to 30 s.
        let rows = [
            track(source, "1.mp3", duration: 10.4),
            track(source, "2.mp3", duration: 10.4),
            track(source, "3.mp3", duration: 10.4),
        ]

        #expect(TrackListHeaderStats(rows: rows).durationText == "00:31 Min.")
    }

    @Test("Formats mm:ss below one hour and h:mm:ss from one hour onward")
    func durationFormats() {
        #expect(TrackListHeaderStats.format(totalSeconds: 0) == "00:00 Min.")
        #expect(TrackListHeaderStats.format(totalSeconds: 5) == "00:05 Min.")
        #expect(TrackListHeaderStats.format(totalSeconds: 305) == "05:05 Min.")
        #expect(TrackListHeaderStats.format(totalSeconds: 3599) == "59:59 Min.")
        #expect(TrackListHeaderStats.format(totalSeconds: 3600) == "1:00:00 Min.")
        #expect(TrackListHeaderStats.format(totalSeconds: 7384) == "2:03:04 Min.")
        #expect(TrackListHeaderStats.format(totalSeconds: 3599.7) == "1:00:00 Min.")
    }

    @Test("Non-finite and non-positive durations are ignored, not summed")
    func invalidDurationsIgnored() {
        let source = UUID()
        let rows = [
            track(source, "1.mp3", duration: 60),
            track(source, "2.mp3", duration: 0),
            track(source, "3.mp3", duration: -5),
            track(source, "4.mp3", duration: .infinity),
            track(source, "5.mp3", duration: .nan),
            track(source, "6.mp3", duration: nil),
        ]

        #expect(TrackListHeaderStats(rows: rows).durationText == "01:00 Min.")
    }

    // MARK: - Header labels

    @Test("Labels pluralize and keep zero values visible")
    func unitLabels() {
        #expect(TrackListHeaderStats.unitLabel(0, singular: "Song") == "0 Songs")
        #expect(TrackListHeaderStats.unitLabel(1, singular: "Song") == "1 Song")
        #expect(TrackListHeaderStats.unitLabel(128, singular: "Song") == "128 Songs")
        #expect(TrackListHeaderStats.unitLabel(1, singular: "Artist") == "1 Artist")
        #expect(TrackListHeaderStats.unitLabel(42, singular: "Artist") == "42 Artists")
        #expect(TrackListHeaderStats.unitLabel(0, singular: "Album") == "0 Albums")
        #expect(TrackListHeaderStats.unitLabel(17, singular: "Album") == "17 Albums")
    }

    @Test("The header labels of a mixed playlist keep the fixed statistic order")
    func headerLabelsOrder() {
        let source = UUID()
        let rows = [
            availableRow(source, "1.mp3", artist: "Ada", album: "One", duration: 125),
            availableRow(source, "2.mp3", artist: "Ada", album: "Two", duration: 60),
        ]

        let stats = TrackListHeaderStats(rows: rows)

        #expect(stats.durationText == "03:05 Min.")
        #expect(stats.songLabel == "2 Songs")
        #expect(stats.artistLabel == "1 Artist")
        #expect(stats.albumLabel == "2 Albums")
    }
}
