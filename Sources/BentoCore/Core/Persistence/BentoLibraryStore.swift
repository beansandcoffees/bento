import Foundation

/// Der einzige Gatekeeper für alle bentō-eigenen persistenten Metadaten
/// (M5 Phase 1: Quellen-Stabilidentität; My Music/Playlists folgen später).
///
/// Datenschutzeigenschaften:
/// - **Atomic writes**: Serialize + `Data.write(.atomic)` — ein Absturz oder
///   Stromausfall hinterlässt entweder die alte oder die neue integre Datei,
///   nie einen Teilschreibzustand.
/// - **Last-known-good backup**: jede erfolgreiche Speicherung schreibt
///   dieselben Bytes zusätzlich nach `library.json.bak` (separater
///   Write-Vorgang), damit nach einer On-Disk-Korrumpierung (Schreibfehler,
///   manueller Edit, Festplattenfehler) noch ein gültiger Vorherzustand
///   existiert.
/// - **Recovery ohne Seitenwirkung**: beim Ladefehl der Hauptdatei wird die
///   Datei NICHT angetastet — auch nicht zum Testen. Recovery geschieht
///   in-memory aus dem Backup; nur die nächste user-initiierte Änderung
///   schreibt die (wieder gültigen) Inhalte zurück.
/// - **Never silently overwrite**: falls Haupt- UND Backupdatei unbrauchbar
///   sind ODER das Schema (z. B. höhere Version) nicht lesbar ist, geht der
///   Store in einen Read-only-Modus: es wird nie wieder etwas geschrieben,
///   die on-disk Daten bleiben unverändert erhalten.
/// - **Kein Debounce**: jede user-initiierte Änderung wird sofort atomar
///   persistent — Datenkorrektheit hat Vorrang vor Schreibfrequenz (das
///   Dokument ist klein; Korrektheit vor Performance).
///
/// Eigentumstrennung (Contract): Der Store schreibt ausschließlich in sein
/// eigenes Verzeichnis. Audio-Dateien der Quellen werden nie berührt — der
/// Read-only-Contract über die Quellinhalte bleibt unangetastet.
@MainActor
public final class BentoLibraryStore {

    // MARK: - Outcomes

    /// Ergebnis des Ladens (Kontakt mit Disk).
    public enum LoadResult: Equatable, Sendable {
        /// Es existierte (noch) keine Persistenzdaten — sauberer Erststart.
        case fresh
        /// Die Hauptdatei war vollständig lesbar (unterstütztes Schema).
        case loaded
        /// Hauptdatei beschädigt, Backup recoverable — im Memory wiederher-
        /// gestellt; die beschädigte Hauptdatei bleibt auf Disk unangetastet.
        case recoveredFromBackup
        /// Beide Dateien unbrauchbar ODER nicht unterstütztes Schema.
        /// Store ist im Read-only-Modus: on-disk Daten bleiben unberührt,
        /// es wird nie wieder geschrieben, bis der User informiert handeln kann.
        case rejected(LoadFailure)
    }

    public enum LoadFailure: Equatable, Sendable {
        /// Dokument dekodierbar, aber mit einer zukünftigen Schema-Version.
        case unsupportedSchemaVersion(Int)
        /// Haupt- UND Backup-Datei fehlen/unlesbar/damaged.
        case unreadableDocuments
    }

    public enum SaveResult: Equatable, Sendable {
        /// Hauptdatei + Backup erfolgreich atomar geschrieben.
        case saved
        /// Hauptdatei ok (integre Zustand), Backup-Schreiben schlug fehl;
        /// ein bereits vorhandenes Backup bleibt unverändert erhalten.
        case savedWithoutBackup
        /// Read-only-Modus: nichts geschrieben, nichts in-memory verändert.
        case skippedReadOnly
        /// Schreibvorgang fehlgeschlagen (I/O, Rechte, Encoding-Fehler).
        case failed(reason: String)
    }

    // MARK: - State

    /// Persistenzverzeichnis; Haupt- und Backupdatei leben darin.
    public let directory: URL
    /// Arbeitskopie des Dokuments. Mutiert wird NUR via `mutate(_:)`,
    /// damit Änderung + sofortiger Save zusammen passieren.
    public private(set) var document: LibraryDocument
    /// false ⇒ der Store verweigert ALLE Schreibvorgänge (Safe-Mode).
    public private(set) var canPersist = true
    /// Diagnostisches Ergebnis des letzten Ladens.
    public private(set) var loadResult: LoadResult?

    private var primaryURL: URL {
        directory.appendingPathComponent("library.json", isDirectory: false)
    }
    private var backupURL: URL {
        directory.appendingPathComponent("library.json.bak", isDirectory: false)
    }

    /// URL der Hauptdatei (auch für Tests sichtbar).
    public var primaryFileURL: URL { primaryURL }
    /// URL der Backupdatei (auch für Tests sichtbar).
    public var backupFileURL: URL { backupURL }

    private let decoder: JSONDecoder
    private let encoder: JSONEncoder

    // MARK: - Init

    /// Store für ein beliebiges (i. d. R. temporäres) Verzeichnis. Erstellt
    /// das Verzeichnis notfalls. Kann werfen, wenn das Dateisystem das nicht
    /// erlaubt — der Anrufer entscheidet dann, ob die Session ohne
    /// Persistenz weiterläuft.
    public init(directory: URL) throws {
        self.directory = directory
        self.document = .empty
        self.decoder = JSONDecoder()
        self.encoder = JSONEncoder()
        self.encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
    }

    /// Standard-Verzeichnis: `Application Support/bento`.
    /// Kann werfen, wenn das App-Support-Verzeichnis nicht erstellt werden
    /// kann (sehr seltenes OS-Level-Fall); der Anrufer fällt dann auf
    /// session-only zurück.
    public static func defaultStore() throws -> BentoLibraryStore {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        )
        let directory = base.appendingPathComponent("bento", isDirectory: true)
        return try BentoLibraryStore(directory: directory)
    }

    // MARK: - Load

    /// Lädt Persistenzdaten von Disk; setzt `document` + `canPersist`.
    /// Diese Methode verändert NIE Dateien auf Disk (auch kein Recovery-Write).
    public func load() -> LoadResult {
        let fm = FileManager.default

        // Fall 1: Hauptdatei fehlt → Backup holen oder sauberer Erststart.
        guard fm.fileExists(atPath: primaryURL.path) else {
            switch readDocument(at: backupURL).classify() {
            case .usable(let document):
                applyRecoverable(document)
                return finish(.recoveredFromBackup)
            case .unsupported(let version):
                enterReadOnlyMode()
                return finish(.rejected(.unsupportedSchemaVersion(version)))
            case .damaged:
                document = .empty
                canPersist = true
                return finish(.fresh)
            }
        }

        // Fall 2: Hauptdatei existiert und wird gelesen/dekodiert.
        switch readDocument(at: primaryURL).classify() {
        case .usable(let document):
            self.document = document
            canPersist = true
            return finish(.loaded)

        case .unsupported(let version):
            // Zukünftige Schema-Version: für uns nicht lesbar — das Dokument
            // wird NICHT durch einen Leerzustand ersetzt (Read-only-Modus).
            enterReadOnlyMode()
            return finish(.rejected(.unsupportedSchemaVersion(version)))

        case .damaged:
            break   // → Backup-Fallback (Fall 3)
        }

        // Fall 3: Hauptdatei beschädigt → Backup nur LESEND recovern.
        switch readDocument(at: backupURL).classify() {
        case .usable(let document):
            applyRecoverable(document)
            return finish(.recoveredFromBackup)
        case .unsupported(let version):
            enterReadOnlyMode()
            return finish(.rejected(.unsupportedSchemaVersion(version)))
        case .damaged:
            enterReadOnlyMode()
            return finish(.rejected(.unreadableDocuments))
        }
    }

    private func finish(_ result: LoadResult) -> LoadResult {
        loadResult = result
        return result
    }

    /// Safe-Mode: leeres Arbeitsdokument + alle Schreibvorgänge verweigert.
    /// On-Disk-Daten bleiben unverändert (nie silent overwrite).
    private func enterReadOnlyMode() {
        document = .empty
        canPersist = false
    }

    /// Pure in-memory Recovery: KEIN Schreibvorgang. `canPersist` bleibt
    /// true, damit die nächste user-initiierte Änderung das Dokument wieder
    /// gültig zurückschreiben darf — der Load selbst lässt die beschädigte
    /// Hauptdatei unangetastet auf Disk.
    private func applyRecoverable(_ document: LibraryDocument) {
        self.document = document
        canPersist = true
    }

    // MARK: - Mutation + Save

    /// Wendet Änderung an und speichert sofort atomar — kein Debounce:
    /// user-initiierte Änderungen sind danach garantiert auf Disk.
    ///
    /// Im Read-only-Modus wird die Änderung NICHT einmal in-memory
    /// angewandt: on-disk Daten und Arbeitskopie bleiben unverändert und
    /// konsistent zueinander.
    @discardableResult
    public func mutate(_ change: (inout LibraryDocument) -> Void) -> SaveResult {
        guard canPersist else { return .skippedReadOnly }
        change(&document)
        return save()
    }

    /// Schreibt `document` atomar in die Hauptdatei und aktualisiert danach
    /// das Backup. Rückgabewert macht alle Fehler explizit sichtbar.
    @discardableResult
    public func save() -> SaveResult {
        guard canPersist else { return .skippedReadOnly }

        let data: Data
        do {
            data = try encoder.encode(document)
        } catch {
            return .failed(reason: "encoding failed: \(error.localizedDescription)")
        }

        do {
            try data.write(to: primaryURL, options: [.atomic])
        } catch {
            return .failed(reason: error.localizedDescription)
        }

        // Backup NACH erfolgreicher Primärschreibung: es enthält damit immer
        // den letzten GUTEN Zustand (nie einen defekten).
        do {
            try data.write(to: backupURL, options: [.atomic])
        } catch {
            return .savedWithoutBackup
        }
        return .saved
    }

    // MARK: - Decoding helpers

    /// Liest und dekodiert eine Datei; das Ergebnis wird via `classify()`
    /// in usable / unsupported / damaged eingeteilt.
    private func readDocument(at url: URL) -> DecodedDocument {
        guard let data = try? Data(contentsOf: url) else {
            return DecodedDocument(document: nil, unsupportedVersion: nil)
        }
        guard let document = try? decoder.decode(LibraryDocument.self, from: data) else {
            return DecodedDocument(document: nil, unsupportedVersion: nil)
        }
        return DecodedDocument(document: document,
                               unsupportedVersion: document.schemaVersion)
    }

    private struct DecodedDocument {
        let document: LibraryDocument?
        let unsupportedVersion: Int?

        enum Classification {
            case usable(LibraryDocument)
            case unsupported(Int)
            case damaged
        }

        func classify() -> Classification {
            if let document,
               document.schemaVersion == LibraryDocument.currentSchemaVersion {
                return .usable(document)
            }
            if let unsupportedVersion {
                return .unsupported(unsupportedVersion)
            }
            return .damaged
        }
    }
}
