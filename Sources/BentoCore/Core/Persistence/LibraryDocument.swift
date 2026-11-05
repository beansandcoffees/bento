import Foundation

/// Persistente Identität eines Quellordners (M5 Phase 1).
///
/// Die `id` ist die eine, dauerhafte Quellidentität: sie wird beim erstmaligen
/// Hinzufügen des Ordners erzeugt, im Dokument gespeichert und bei jedem
/// Neustart sowie bei jedem Rescan unverändert wiederverwendet. Die URL
/// standardisiert (kanonisiert) die User-Auswahl, damit derselbe Ordner nicht
/// doppelt registriert werden kann.
///
/// `bookmark` ist für security-scoped Bookmarks reserviert und bleibt in
/// Phase 1 konstant `nil` (die App ist noch nicht sandboxed).
public struct SourceRecord: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var url: URL
    public var bookmark: Data?

    public init(id: UUID = UUID(), url: URL, bookmark: Data? = nil) {
        self.id = id
        self.url = url.standardizedFileURL
        self.bookmark = bookmark
    }
}

/// Persistenzmodell für eine zukünftige Playlist (M5 Phase 1: Schema-Anker,
/// noch keine Verwaltungslogik oder UI — das Feld bleibt in Phase 1 leer).
///
/// `trackRefs` erhält bewusst die Einfügereihenfolge; spätere Phasen bauen
/// die Playlist-Ordnung direkt auf diesem Array auf.
public struct PlaylistRecord: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var name: String
    public var dateCreated: Date
    public var trackRefs: [TrackRef]

    public init(id: UUID = UUID(), name: String,
                dateCreated: Date = Date(), trackRefs: [TrackRef] = []) {
        self.id = id
        self.name = name
        self.dateCreated = dateCreated
        self.trackRefs = trackRefs
    }
}

/// Anker der gesamten bentō-Persistenz (M5 Phase 1): Schema-Version,
/// registrierte Quellen und die (in Phase 1 noch leeren) Sammlungsfelder.
///
/// Schema versioning:
/// - `currentSchemaVersion` gibt die das aktuelle Lese-/Schreibformat an.
/// - Ein Dokument mit höherer Version wird NICHT überschrieben (Künftige
///   App-Versionen migrieren); die Datei bleibt unverändert auf Disk.
/// - `retiredSources` ist die kleinste saubere Darstellung für zukünftige
///   Orphan-Auflösung: nach explizitem Entfernen einer Quelle bleibt ihre
///   Identität + Wurzel-URL hier erhalten. Wird derselbe Ordner später wieder
///   hinzugefügt, kehrt der Datensatz mit UNVERÄNDERTER Quell-ID zurück —
///   dadurch brechen spätere My-Music-/Playlist-Referenzen bei einem
///   Entfernen-Wieders hinzufügen-Zyklus nicht.
public struct LibraryDocument: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    /// Aktive (registrierte) Quellen — stabil über App-Neustarts.
    public var sources: [SourceRecord]
    /// Zukünftiges "My Music"-Membership (Phase 1: IMMER leer).
    public var myMusic: [TrackRef]
    /// Zukünftige Playlists (Phase 1: IMMER leer).
    public var playlists: [PlaylistRecord]
    /// Identitätentrie explizit entfernter Quellen (Orphan-Auflösung).
    public var retiredSources: [SourceRecord]

    public static let empty = LibraryDocument(
        schemaVersion: LibraryDocument.currentSchemaVersion,
        sources: [],
        myMusic: [],
        playlists: [],
        retiredSources: []
    )

    public init(schemaVersion: Int = LibraryDocument.currentSchemaVersion,
                sources: [SourceRecord] = [],
                myMusic: [TrackRef] = [],
                playlists: [PlaylistRecord] = [],
                retiredSources: [SourceRecord] = []) {
        self.schemaVersion = schemaVersion
        self.sources = sources
        self.myMusic = myMusic
        self.playlists = playlists
        self.retiredSources = retiredSources
    }
}
