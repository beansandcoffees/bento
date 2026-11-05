import Testing
@testable import BentoCore

/// M5 Phase 6: the startup persistence advisory's presentation logic. The
/// copy is the user's ONLY explanation of a badly booted persistence store,
/// so each state must make the CORRECT promise: whether saving is possible,
/// and that on-disk data is never changed/overwritten.
@Suite("StartupPersistenceStatus")
struct StartupPersistenceStatusTests {

    @Test("Rejected loads promise read-only safety, no overwrite, no saving")
    func rejectedStatusCopyClaimsReadOnlySafety() {
        for status in [
            StartupPersistenceStatus.rejectedUnsupportedSchema(version: 99),
            StartupPersistenceStatus.rejectedUnreadable
        ] {
            let text = status.explanationText
            #expect(text.contains("read-only"), "rejected copy must say the session is read-only")
            #expect(text.contains("cannot be saved"), "rejected copy must deny saving for this session")
            #expect(text.contains("Nothing was changed or overwritten"),
                    "rejected copy must promise the disk data stays intact")
        }
    }

    @Test("Unsupported-schema copy names the likely cause (newer app version)")
    func unsupportedSchemaCopyNamesCause() {
        let text = StartupPersistenceStatus.rejectedUnsupportedSchema(version: 7).explanationText
        #expect(text.contains("newer app version"))
    }

    @Test("Session-only copy honestly says nothing is persisted this session")
    func sessionOnlyCopyDeniesPersistence() {
        let text = StartupPersistenceStatus.sessionOnly.explanationText
        #expect(text.contains("without saving"))
        #expect(text.contains("lost when you quit"))
        #expect(text.contains("not touched"), "data on disk must not be claimed to be harmed")
    }

    @Test("Recovery copy claims load success AND that saving resumes")
    func recoveryCopyPromisesResumedSaving() {
        let text = StartupPersistenceStatus.recoveredFromBackup.explanationText
        #expect(text.contains("backup"))
        #expect(text.contains("saving works again"),
                "recovery MUST be able to promise saving resumes (store contract)")
        #expect(text.contains("untouched"), "the damaged primary stays untouched until the next change")
    }
}
