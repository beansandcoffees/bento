import Foundation

/// Der einzige Gatekeeper für alle bentō-eigenen persistenten Metadaten
/// (Schema v2, M6.1: Quellen-Stabilidentität + autoritative My-Music-Membership).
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
/// - **Schema-Migration mit Vorher-Schutz (M6.1)**: ein lesbares Dokument mit
///   einer ÄLTEREN unterstützten Version (v1) wird einmalig auf die aktuelle
///   Version migriert (`LibraryMigration`). Vor dem ersten Migrationsschreib-
///   vorgang werden die originalen v1-Bytes einmalig und unveränderlich nach
///   `library.json.pre-migration-v1` kopiert (atomar, niemals überschrieben).
///   Wurde aus dem Backup recovert, sichert der Snapshot die gültigen
///   Backup-Bytes statt der korrupten Primärbytes. Schlägt die Migration
///   fehl, bleiben die On-Disk-Daten unverändert; der Fehler wird als
///   `LoadResult` sichtbar gemacht. Die Migration ist der EINE erlaubte
///   Write-beim-Laden; alle weiteren Writes sind user-initiierte Saves.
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

    // MARK: - Migration types (M6.1)

    /// Dateiname des einmaligen, unveränderlichen Pre-Migration-Snapshots.
    /// Die Datei enthält die ORIGINAL-Dokument-Bytes der migrierten Quelle:
    /// die Primärdatei, wenn diese gültig v1 war — oder die gültigen
    /// Backup-Bytes, wenn aus einem recoverten Backup migriert wurde
    /// (niemals die beschädigten Primärbytes).
    public static let preMigrationSnapshotName = "library.json.pre-migration-v1"

    public var preMigrationSnapshotFileURL: URL {
        directory.appendingPathComponent(Self.preMigrationSnapshotName, isDirectory: false)
    }

    /// Warum eine v1→v2-Migration nicht (vollständig) abgeschlossen wurde.
    /// In beiden Fällen bleiben die originalen v1-Datenbestände unberührt.
    public enum MigrationFailure: Equatable, Sendable {
        /// Es konnte kein sicherer Vorher-Snapshot erzeugt oder vertrauens-
        /// würdig übernommen werden (I/O-Fehler beim Schreiben, oder eine
        /// bereits existierende Snapshot-Datei ist unlesbar/nicht v1).
        /// Der Store blockt Read-only; die Session läuft ohne Schreibrechte
        /// weiter, bis das Problem behoben ist.
        case snapshotNotAvailable(reason: String)
        /// Snapshot war gesichert; der migrierte v2-Zustand ist in-memory
        /// live, aber das Persistieren schlug fehl. On disk bleibt die
        /// v1-Datei unverändert; der nächste Start (oder die nächste
        /// erfolgreiche Speicherung) schließt die Migration ab.
        case persistenceFailed(reason: String)
    }

    // MARK: - Outcomes

    /// Ergebnis des Ladens (Kontakt mit Disk).
    public enum LoadResult: Equatable, Sendable {
        /// Es existierte (noch) keine Persistenzdaten — sauberer Erststart.
        case fresh
        /// Die Hauptdatei war bereits in der AKTUELLEN Schema-Version lesbar.
        case loaded
        /// Hauptdatei beschädigt, Backup recoverable — im Memory wiederher-
        /// gestellt; die beschädigte Hauptdatei bleibt auf Disk unangetastet.
        /// (Bei einer v1-konformen Backup-Datei folgt direkt die Migration —
        /// dann liefert der Load `.migrated` statt `.recoveredFromBackup`.)
        case recoveredFromBackup
        /// Ein älteres unterstütztes Dokument (M5/v1) wurde erfolgreich
        /// migriert UND das migrierte Dokument erfolgreich auf Disk
        /// geschrieben (Hauptdatei). Vorher-Snapshot existiert danach.
        case migrated(previousSchemaVersion: Int)
        /// Die Migration wurde aus Sicherheitsgründen NICHT abgeschlossen;
        /// die originalen Daten bleiben vollständig erhalten. Siehe
        /// `MigrationFailure` für die konkrete Ursache.
        case migrationFailed(MigrationFailure)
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
    ///
    /// Diese Methode verändert Dateien auf Disk NUR in einem Fall: einer
    /// erfolgreichen Schema-Migration (M6.1). Vor jedem Migrationsschreib-
    /// vorgang wird ein einmaliger, unveränderlicher Pre-Migration-Snapshot
    /// erzeugt; bei jedem Migrationsfehler bleiben die On-Disk-Daten
    /// byte-identisch erhalten und das Ergebnis zeigt den Fehler explizit.
    /// User-initiierte Änderungen werden hier niemals geschrieben.
    public func load() -> LoadResult {
        let fm = FileManager.default

        // Fall 1: Hauptdatei fehlt → Backup holen oder sauberer Erststart.
        guard fm.fileExists(atPath: primaryURL.path) else {
            switch readDocument(at: backupURL).classify() {
            case .usable(let document, let bytes):
                return finish(migrationPipeline(document: document, originalBytes: bytes,
                                                recoveredFromBackup: true))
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
        case .usable(let document, let bytes):
            return finish(migrationPipeline(document: document, originalBytes: bytes,
                                            recoveredFromBackup: false))

        case .unsupported(let version):
            // Zukünftige Schema-Version: für uns nicht lesbar — das Dokument
            // wird NICHT durch einen Leerzustand ersetzt (Read-only-Modus).
            enterReadOnlyMode()
            return finish(.rejected(.unsupportedSchemaVersion(version)))

        case .damaged:
            break   // → Backup-Fallback (Fall 3)
        }

        // Fall 3: Hauptdatei beschädigt → Backup nur LESEND recovern. Der
        // Migration-Snapshot sichert in diesem Fall die GÜLTIGEN Backup-Bytes
        // (die passende v1-Daten), nie die korrupten Primärbytes.
        switch readDocument(at: backupURL).classify() {
        case .usable(let document, let bytes):
            return finish(migrationPipeline(document: document, originalBytes: bytes,
                                            recoveredFromBackup: true))
        case .unsupported(let version):
            enterReadOnlyMode()
            return finish(.rejected(.unsupportedSchemaVersion(version)))
        case .damaged:
            enterReadOnlyMode()
            return finish(.rejected(.unreadableDocuments))
        }
    }

    /// Startet von einem lesbaren Dokument einer beliebigen unterstützten
    /// Version. Bereits aktuell ⇒ normaler Start (Wiederherstellungs-Pfad
    /// meldet weiterhin `.recoveredFromBackup`); älter (v1) ⇒ geschützte
    /// Migration (siehe `runMigration`). Die `originalBytes` sind die exakten
    /// Rohbytes der gerade geladenen Datei (Snapshot-Quelle).
    private func migrationPipeline(
        document: LibraryDocument,
        originalBytes: Data,
        recoveredFromBackup: Bool
    ) -> LoadResult {
        guard LibraryMigration.needsMigration(document) else {
            // Aktuelles Schema (inkl. idempotent re-geladenes v2): unverändert.
            self.document = document
            canPersist = true
            return recoveredFromBackup ? .recoveredFromBackup : .loaded
        }
        return runMigration(document: document, originalBytes: originalBytes)
    }

    /// Führt die v1→v2-Migration unter Vorher-Schutz aus:
    ///
    /// 1. **Snapshot-Sicherung**: eine noch nicht existierende Snapshot-Datei
    ///    wird atomar mit den ORIGINAL-v1-Bytes erzeugt; bereits existierende
    ///    Snapshots werden NIEMALS überschrieben — eine gültige v1-Snapshot-
    ///    Datei wird als vertrauenswürdige Kopie übernommen, eine unlesbare
    ///    oder nicht-v1 Datei BLOCKIERT die Migration (kein stilles Über-
    ///    schreiben eines (un)gültigen Vorher-Zustands).
    /// 2. **Migration + Persistenz**: das migrierte Dokument wird geladen und
    ///    sofort atomar geschrieben (Primary + Backup). Nur der tatsächlich
    ///    erfolgreiche Primary-Write (`.saved` / `.savedWithoutBackup`)
    ///    meldet `.migrated`.
    ///
    /// Fehler: bei Snapshot-Problemen bleiben on-disk UND in-memory die
    /// ORIGINAL-v1-Daten stehen und Schreiben werden verweigert (Read-only).
    /// Bei Save-Fehlern bleibt der v2-Zustand in memory live (wie bei jedem
    /// explizit berichteten Save-Failure), während Disk den alten gültigen
    /// v1-Zustand behält — der nächste Start wiederholt die Migration
    /// deterministisch.
    private func runMigration(document original: LibraryDocument, originalBytes: Data) -> LoadResult {
        let previousVersion = original.schemaVersion
        let snapshotURL = preMigrationSnapshotFileURL
        let fm = FileManager.default

        if fm.fileExists(atPath: snapshotURL.path) {
            // Existierenden Snapshot NIEMALS anfassen: gültig v1 ⇒ vertrauens-
            // würdig, weiter; alles andere (unlesbar, anderes Schema) ⇒
            // Migration blockieren, Daten unberührt.
            switch readDocument(at: snapshotURL).classify() {
            case .usable(let snapshot, _):
                guard snapshot.schemaVersion == 1 else {
                    return finish(blockMigration(
                        original,
                        reason: "the existing pre-migration snapshot does not contain a version 1 document"
                    ))
                }
                // Gültiger v1-Vorher-Snapshot vorhanden — nahtlos weiter.

            case .unsupported, .damaged:
                return finish(blockMigration(
                    original,
                    reason: "the existing pre-migration snapshot is unreadable or conflicting"
                ))
            }
        } else {
            // 1. Schritt: einmaliger atomar geschriebener Original-Snapshot.
            do {
                try originalBytes.write(to: snapshotURL, options: [.atomic])
            } catch {
                return finish(blockMigration(original, reason: error.localizedDescription))
            }
        }

        // 2. Schritt: migrieren und sofort atomar persistieren.
        let migrated = LibraryMigration.migrate(original)
        self.document = migrated
        canPersist = true
        switch save() {
        case .saved, .savedWithoutBackup:
            // Der Primary-Write hat tatsächlich stattgefunden — die Migration
            // ist auf Disk abgeschlossen (exactly-once ab hier garantiert).
            return .migrated(previousSchemaVersion: previousVersion)
        case .failed(let reason):
            return .migrationFailed(.persistenceFailed(reason: reason))
        case .skippedReadOnly:
            // Defensiv unmöglich (canPersist == true), aber nichts behaupten.
            return .migrationFailed(.persistenceFailed(
                reason: "persistence unexpectedly refused the migration save"
            ))
        }
    }

    /// Fail-safe für blockierte Migrationen: die LESBAREN Original-v1-Daten
    /// bleiben im Dokument (niemals ein Reset auf leer — User-Daten dürfen
    /// nicht aus dem Modell verschwinden), und ALLE Schreibvorgänge werden
    /// verweigert, bis das Snapshot-Problem gelöst ist.
    private func blockMigration(_ original: LibraryDocument, reason: String) -> LoadResult {
        self.document = original
        self.canPersist = false
        return .migrationFailed(.snapshotNotAvailable(reason: reason))
    }

    private func finish(_ result: LoadResult) -> LoadResult {
        loadResult = result
        return result
    }

    /// Safe-Mode: leeres Arbeitsdokument + alle Schreibvorgänge verweigert.
    /// On-Disk-Daten bleiben unverändert (nie silent overwrite). Nur für
    /// Fälle, in denen KEINE lesbaren User-Daten existieren — eine blockierte
    /// Migration behält ihre lesbaren Daten bei (siehe `blockMigration`).
    private func enterReadOnlyMode() {
        document = .empty
        canPersist = false
    }

    // MARK: - Mutation + Save

    /// Wendet Änderung an und speichert sofort atomar — kein Debounce:
    /// user-initiierte Änderungen sind danach garantiert auf Disk.
    ///
    /// Im Read-only-Modus wird die Änderung NICHT einmal in-memory
    /// angewandt: on-disk Daten und Arbeitskopie bleiben unverändert und
    /// konsistent zueinander.
    ///
    /// M6.1: Nach jeder Änderung läuft eine defensive Invarianten-Normali-
    /// sierung (Duplikate in My Music / Playlists kollabieren zum ersten
    /// Auftreten) — doppelte Membership kann damit niemals persisted state
    /// werden. Sie entfernt nie etwas anderes und schreibt nie um.
    @discardableResult
    public func mutate(_ change: (inout LibraryDocument) -> Void) -> SaveResult {
        guard canPersist else { return .skippedReadOnly }
        change(&document)
        document = LibraryMigration.normalized(document)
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
    /// in usable / unsupported / damaged eingeteilt. Die exakten Rohbytes
    /// werden mitgeliefert (Quelle für den Migrations-Snapshot).
    private func readDocument(at url: URL) -> DecodedDocument {
        guard let data = try? Data(contentsOf: url) else {
            return DecodedDocument(document: nil, unsupportedVersion: nil, rawData: nil)
        }
        guard let document = try? decoder.decode(LibraryDocument.self, from: data) else {
            return DecodedDocument(document: nil, unsupportedVersion: nil, rawData: data)
        }
        return DecodedDocument(document: document,
                               unsupportedVersion: document.schemaVersion,
                               rawData: data)
    }

    private struct DecodedDocument {
        let document: LibraryDocument?
        let unsupportedVersion: Int?
        let rawData: Data?

        enum Classification {
            case usable(LibraryDocument, Data)
            case unsupported(Int)
            case damaged
        }

        /// M6.1 Klassifikation: jede ältere unterstützte Version (1 … current)
        /// ist lesbar und wird migriert; > current bleibt "unsupported"
        /// (Read-only, nie überschrieben); alles Nicht-Dekodierbare ist
        /// "damaged". Ein dekodierbares Dokument mit Version ≤ 0 ist
        /// unsinnig und bleibt — wie in M5 — unsupported (Read-only-Schutz).
        func classify() -> Classification {
            guard let document else { return .damaged }
            let version = document.schemaVersion
            if version >= 1, version <= LibraryDocument.currentSchemaVersion {
                return .usable(document, rawData ?? Data())
            }
            return .unsupported(version)
        }
    }
}
