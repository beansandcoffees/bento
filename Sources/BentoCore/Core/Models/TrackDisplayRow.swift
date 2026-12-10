import Foundation

/// Display abstraction for the native track table (M5 Phase 3).
///
/// The generic `TrackListView` in the app layer renders both scanned `Track`s
/// (source contexts) and `MyMusicRow`s ("All My Music", including unavailable
/// entries that have no current `Track` object). The protocol is a thin mirror
/// of the table columns; it never touches persistence or playback logic.
public protocol TrackDisplayRow: Identifiable, Hashable, Sendable where ID == UUID {
    /// Primary column text (metadata title or filename fallback).
    var displayTitle: String { get }
    var artist: String? { get }
    var album: String? { get }
    /// Formatted duration, or "—" when not known for this row.
    var durationText: String { get }
    /// RAW duration in seconds as read from the metadata (nil when this row
    /// has no track object behind it). The consumer (header statistics)
    /// filters non-finite and non-positive values; this property only
    /// exposes the value — no formatting, no filtering, no I/O.
    var knownDuration: Double? { get }
    /// Persistent `(sourceID, relativePath)` identity for membership matching;
    /// nil when the producer of the row could not determine a source root.
    var stableRef: TrackRef? { get }
    /// Location of the row's embedded artwork for the cover column; nil ⇒ the
    /// cell shows the placeholder (no file, or the row is not resolvable).
    var artworkFileURL: URL? { get }
    /// false ⇒ the file behind this row is currently not resolvable. Such rows
    /// stay visible, are marked with an availability warning, and never start
    /// playback.
    var isAvailableForDisplay: Bool { get }
    /// One-line explanation why the row is unavailable (nil when available).
    var availabilityDescription: String? { get }
}

/// A scanned source track is shown as available (it exists on disk at scan
/// time). `Track` already carries every other display property.
extension Track: TrackDisplayRow {
    public var isAvailableForDisplay: Bool { true }
    public var availabilityDescription: String? { nil }
    public var artworkFileURL: URL? { fileURL }
    public var knownDuration: Double? { duration }
}
