import Foundation

/// Pure, display-only statistics for the content header of ANY track-list
/// context (feat/playlist-header refinement): Songs ("All My Music"),
/// individual Music Sources and playlists. Deriving the values here keeps
/// every header stateless: it never duplicates library data, it projects
/// the SAME rows the respective track table renders — resolved `MyMusicRow`s
/// for Songs and playlists, scanned `Track`s for sources (both conform to
/// `TrackDisplayRow`) — so a header can never contradict its table.
///
/// Counting rules (pinned by `TrackListHeaderStatsTests`):
/// - **Songs** = number of entries (rows), INCLUDING entries that currently
///   do not resolve (offline source, missing file, removed source). Such
///   rows stay visible in the table, so they count — exactly like All My
///   Music counts them. Scanned source tracks are always available rows.
/// - **Duration** = sum of the KNOWN durations (`knownDuration`, finite,
///   > 0), rounded ONCE over the total (never per track, so fractional
///   track durations cannot drift). No known duration ⇒ "00:00 Min.".
/// - **Artists / Albums** = distinct KNOWN values from the rows,
///   whitespace-trimmed; blank and placeholder values never count. The "—"
///   the table cells draw for unknown metadata is a DISPLAY fallback only
///   (`TrackDisplayRow.artist` etc. return `nil` for unknown) — it is
///   excluded defensively anyway. Identical trimmed album titles count ONCE
///   regardless of artist: album metadata carries no identity beyond its
///   title string, so two different albums sharing a title necessarily
///   collapse (documented limitation, no album-ID field exists).
///
/// Persistence, playback and the tables themselves are untouched — this
/// type is a pure projection with no I/O and no state.
public struct TrackListHeaderStats: Equatable, Sendable {

    /// Entry count (rows), unavailable entries included.
    public let songCount: Int
    /// Distinct known, non-blank artist names.
    public let artistCount: Int
    /// Distinct known, non-blank album titles (title-only identity).
    public let albumCount: Int
    /// "mm:ss Min." below one hour, "h:mm:ss Min." from one hour onward,
    /// "00:00 Min." when nothing is known.
    public let durationText: String

    public init(songCount: Int, artistCount: Int, albumCount: Int, durationText: String) {
        self.songCount = songCount
        self.artistCount = artistCount
        self.albumCount = albumCount
        self.durationText = durationText
    }

    /// Projects ANY track-list context's rows into header statistics —
    /// `[Track]` (source tables) and `[MyMusicRow]` (Songs and playlist
    /// tables) share this ONE calculation through `TrackDisplayRow`.
    public init(rows: [some TrackDisplayRow]) {
        self.songCount = rows.count

        var knownDuration = 0.0
        var artists = Set<String>()
        var albums = Set<String>()
        for row in rows {
            if let duration = row.knownDuration, duration.isFinite, duration > 0 {
                knownDuration += duration
            }
            if let artist = Self.normalizedName(row.artist) { artists.insert(artist) }
            if let album = Self.normalizedName(row.album) { albums.insert(album) }
        }

        self.artistCount = artists.count
        self.albumCount = albums.count
        self.durationText = Self.format(totalSeconds: knownDuration)
    }

    // MARK: - Header labels (shared by the view and tests)

    /// "3 Songs" / "1 Song" / "0 Songs" — zero values stay VISIBLE.
    public var songLabel: String { Self.unitLabel(songCount, singular: "Song") }
    /// "1 Artist" / "2 Artists" — zero values stay VISIBLE.
    public var artistLabel: String { Self.unitLabel(artistCount, singular: "Artist") }
    /// "1 Album" / "2 Albums" — zero values stay VISIBLE.
    public var albumLabel: String { Self.unitLabel(albumCount, singular: "Album") }

    /// Count with singular/plural unit, always rendered (never hidden at 0).
    static func unitLabel(_ count: Int, singular: String) -> String {
        count == 1 ? "1 \(singular)" : "\(count) \(singular)s"
    }

    // MARK: - Normalization

    /// A metadata value worth counting: non-nil, whitespace-trimmed,
    /// non-blank and never the display placeholder "—".
    static func normalizedName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "—" else { return nil }
        return trimmed
    }

    // MARK: - Duration formatting

    /// Formats a duration TOTAL: "mm:ss Min." below one hour (minutes are
    /// zero-padded, so an empty sum renders the documented "00:00 Min."),
    /// "h:mm:ss Min." from one hour onward (same shape as the per-track
    /// `Track.durationText`). The value is rounded ONCE here — callers
    /// sum the raw durations.
    static func format(totalSeconds rawTotal: Double) -> String {
        let total = Int(rawTotal.rounded())
        let hours = total / 3600
        let minutes = (total / 60) % 60
        let seconds = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d Min.", hours, minutes, seconds)
            : String(format: "%02d:%02d Min.", minutes, seconds)
    }
}
