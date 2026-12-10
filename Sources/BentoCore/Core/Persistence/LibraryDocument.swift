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

/// Persistenzmodell für eine Playlist (M5 Phase 1 als Schema-Anker, real
/// verwaltet seit M5 Phase 4).
///
/// `trackRefs` erhält bewusst die Einfügereihenfolge; die Playlist-Ordnung
/// baut direkt auf diesem Array auf.
///
/// `emoji` (feat/playlist-emoji) ist ein OPTIONALES, von `name`
/// getrenntes Deko-Emblem: genau ein vollständiges Emoji-Grapheme-Cluster
/// (der Store pflegt es nur über `PlaylistsViewModel.setEmoji`, das die
/// Normalisierung erzwingt). Rückwärtskompatibilität: ältere Dokumente
/// ohne dieses Feld dekodieren zu `nil` (Codable-Optionals nutzen
/// `decodeIfPresent`) — das Schema-Versionsgate bleibt unberührt, es gibt
/// KEINE Migration und keinen neuen Schreibpfad; `nil` wird als
/// fehlender Key encodiert.
public struct PlaylistRecord: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var name: String
    public var emoji: String?
    public var dateCreated: Date
    public var trackRefs: [TrackRef]

    public init(id: UUID = UUID(), name: String, emoji: String? = nil,
                dateCreated: Date = Date(), trackRefs: [TrackRef] = []) {
        self.id = id
        self.name = name
        self.emoji = emoji
        self.dateCreated = dateCreated
        self.trackRefs = trackRefs
    }
}

/// Anker der gesamten bentō-Persistenz (M5 Phase 1): Schema-Version,
/// registrierte Quellen und die Sammlungsfelder.
///
/// Schema versioning:
/// - `currentSchemaVersion` gibt die das aktuelle Lese-/Schreibformat an.
///   **Version 2 (M6.1)** ist das "autoritative Bibliothek"-Schema: Playlist-
///   Membership ist eine Teilmenge der My-Music-Membership. Alte v1-Dokumente
///   werden beim Laden einmalig deterministisch migriert
///   (`LibraryMigration`), gesichert durch einen einmaligen
///   Pre-Migration-Snapshot von `BentoLibraryStore`.
/// - Ein Dokument mit höherer Version wird NICHT überschrieben (künftige
///   App-Versionen migrieren); die Datei bleibt unverändert auf Disk.
/// - `retiredSources` ist die kleinste saubere Darstellung der Quellen-Identität:
///   nach explizitem Entfernen einer Quelle bleibt ihre Identität + Wurzel-URL
///   hier erhalten. Seit M6.4 löscht die bestätigte Entfernung ALLE My-Music-
///   Referenzen und Playlist-Einträge der Quelle innerhalb derselben Mutation —
///   normale Dokumente enthalten danach keine Referenzen auf eine entfernte
///   Quelle mehr. Der retired-Eintrag bewahrt primär die Quelle-ID: Wird der
///   Ordner später wieder hinzugefügt, kehrt der Datensatz mit UNVERÄNDERTER
///   ID zurück; ältere/detached Bestände, die noch Referenzen tragen, lösen
///   weiterhin über den retired-Eintrag auf (`.sourceRemoved`).
public struct LibraryDocument: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    /// Aktive (registrierte) Quellen — stabil über App-Neustarts.
    public var sources: [SourceRecord]
    /// Autoritative My-Music-Membership in Einfügereihenfolge (M6.1):
    /// jede Playlist-Referenz MUSS Mitglied hier sein (Teilmengen-Invariante).
    public var myMusic: [TrackRef]
    /// Playlists in Erstellungsreihenfolge (M6.1): jede `trackRefs`-Referenz
    /// gehört ebenfalls zu My Music — dieselbe stabile TrackRef-Identität
    /// besitzt dieselbe Original-Datei, egal in wie vielen Playlists sie steht.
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
