import Foundation
import Testing
@testable import BentoCore

/// feat/playlist-emoji (revised shared dialog): the OPTIONAL playlist emoji
/// (`PlaylistRecord.emoji`, stored separately from the name) is now written
/// ONLY through the ATOMIC combined mutations
/// `createPlaylist(named:emoji:)` / `renamePlaylist(id:to:emoji:)` — name
/// and emoji change together in ONE record write, exactly like the dialog's
/// "Create"/"Save" action.
///
/// Coverage (no new persistence path, no schema change):
/// - Legacy documents: a v2 `library.json` WITHOUT the emoji field loads
///   normally and every playlist reads `emoji == nil`.
/// - `normalizedEmoji`: accepts exactly ONE complete emoji grapheme
///   (flags, skin tones, keycaps, ZWJ sequences, VS-16 text-presentation
///   emoji) and rejects plain letters, bare digits and multi-emoji input.
/// - Atomic create: name + emoji in one persisted record; invalid name or
///   emoji rejects the WHOLE creation with no record.
/// - Atomic rename: name + emoji in one write; name-only edits PRESERVE
///   the emoji (2-argument overload); clearing stores `nil`; identical
///   drafts report `.unchanged` without a write.
/// - Invalid input reports the outcome with NO write (document and disk
///   bytes untouched).
/// - Emoji survives renaming and a store reload (app-restart round trip).
/// - Session-only mode (no store) applies the change in memory.
@Suite("PlaylistEmoji")
@MainActor
struct PlaylistEmojiTests {

    // MARK: - Fixture (store-only; emoji tests need no scanned sources)

    private func makeStoreDirectory(label: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pl-emoji-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        return directory
    }

    private func cleanup(_ directories: [URL]) {
        for directory in directories {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// The primary document's exact bytes (used to prove that invalid input
    /// performs no write). Non-throwing: nil when unreadable.
    private func primaryBytes(in directory: URL) -> Data? {
        try? Data(contentsOf: directory.appendingPathComponent("library.json"))
    }

    private func makeFixture(
        label: String
    ) throws -> (store: BentoLibraryStore, playlists: PlaylistsViewModel, directory: URL) {
        let directory = try makeStoreDirectory(label: label)
        let store = try BentoLibraryStore(directory: directory)
        let playlists = PlaylistsViewModel(
            store: store, collections: CollectionsViewModel(store: store)
        )
        return (store, playlists, directory)
    }

    // MARK: - Legacy documents

    @Test("Legacy v2 JSON without the emoji field loads normally (emoji nil)")
    func legacyJSONWithoutEmojiField() throws {
        let directory = try makeStoreDirectory(label: "legacy")
        defer { cleanup([directory]) }

        let playlistID = UUID(uuidString: "DEADBEEF-0000-0000-0000-000000000001")!
        // Handwritten pre-emoji v2 document: no "emoji" key at all, dates in
        // the JSONDecoder default format (seconds since reference date).
        let legacyJSON = """
        {
          "schemaVersion": 2,
          "sources": [],
          "myMusic": [],
          "retiredSources": [],
          "playlists": [
            {
              "id": "\(playlistID.uuidString)",
              "name": "Road Trip",
              "dateCreated": 700000000.0,
              "trackRefs": []
            }
          ]
        }
        """
        try legacyJSON.write(
            to: directory.appendingPathComponent("library.json"),
            atomically: true, encoding: .utf8
        )

        let store = try BentoLibraryStore(directory: directory)
        #expect(store.load() == .loaded)

        let record = try #require(store.document.playlists.first)
        #expect(record.id == playlistID)
        #expect(record.name == "Road Trip")
        #expect(record.emoji == nil)   // older documents open with no emoji

        // A name-only rename over the legacy record keeps emoji nil.
        let playlists = PlaylistsViewModel(
            store: store, collections: CollectionsViewModel(store: store)
        )
        #expect(playlists.renamePlaylist(id: playlistID, to: "Weekend Mix") == .persisted)
        #expect(playlists.playlist(withID: playlistID)?.emoji == nil)
        #expect(playlists.playlist(withID: playlistID)?.name == "Weekend Mix")
    }

    // MARK: - normalizedEmoji (single complete emoji rule)

    @Test("normalizedEmoji accepts one complete emoji grapheme in every documented shape")
    func acceptsSingleCompleteEmojis() {
        // Plain single-scalar pictograph.
        #expect(PlaylistsViewModel.normalizedEmoji(for: "🎉") == "🎉")
        // Whitespace around a valid emoji is trimmed.
        #expect(PlaylistsViewModel.normalizedEmoji(for: "  🎉 \n") == "🎉")
        // Flag: two Regional Indicators → ONE cluster.
        #expect(PlaylistsViewModel.normalizedEmoji(for: "🇩🇪") == "🇩🇪")
        // Skin tone modifier joined to the base emoji → ONE cluster.
        #expect(PlaylistsViewModel.normalizedEmoji(for: "👍🏽") == "👍🏽")
        // Keycap: digit + variation selector-16 + combining keycap.
        #expect(PlaylistsViewModel.normalizedEmoji(for: "1️⃣") == "1️⃣")
        // VS-16 forced emoji presentation of a text-presentation codepoint.
        #expect(PlaylistsViewModel.normalizedEmoji(for: "❤️") == "❤️")
        // Joined ZWJ family sequence → ONE cluster.
        #expect(PlaylistsViewModel.normalizedEmoji(for: "👨‍👩‍👧") == "👨‍👩‍👧")
    }

    @Test("normalizedEmoji rejects plain letters, bare digits and multiple emojis")
    func rejectsNonEmojiAndMultiple() {
        // Plain letters / words (one or more clusters, no emoji presentation).
        #expect(PlaylistsViewModel.normalizedEmoji(for: "a") == nil)
        #expect(PlaylistsViewModel.normalizedEmoji(for: "abc") == nil)
        // Bare digit: emoji-CAPABLE scalar family, but no emoji presentation
        // (the keycap sequence needs VS-16 + combining keycap).
        #expect(PlaylistsViewModel.normalizedEmoji(for: "1") == nil)
        #expect(PlaylistsViewModel.normalizedEmoji(for: "5") == nil)
        // Bare text-presentation codepoint without VS-16 is not emoji input.
        #expect(PlaylistsViewModel.normalizedEmoji(for: "❤") == nil)
        // Multiple emojis (also after trimming) are rejected.
        #expect(PlaylistsViewModel.normalizedEmoji(for: "🎉🚀") == nil)
        #expect(PlaylistsViewModel.normalizedEmoji(for: "🎉 🚀") == nil)
        // Emoji + letter paste.
        #expect(PlaylistsViewModel.normalizedEmoji(for: "🎉a") == nil)
        // Empty / whitespace-only input normalizes to nil (the REMOVE case
        // is distinguished by the caller through the trimmed emptiness).
        #expect(PlaylistsViewModel.normalizedEmoji(for: "") == nil)
        #expect(PlaylistsViewModel.normalizedEmoji(for: "   ") == nil)
    }

    // MARK: - Atomic create

    @Test("createPlaylist persists name AND emoji in ONE record")
    func atomicCreateWithEmoji() throws {
        let fixture = try makeFixture(label: "create")
        defer { cleanup([fixture.directory]) }

        let result = fixture.playlists.createPlaylist(named: "  Road Trip  ", emoji: "🎉")

        #expect(result.outcome == .persisted)
        let record = try #require(result.playlistID.flatMap { fixture.playlists.playlist(withID: $0) })
        #expect(record.name == "Road Trip")          // name trimmed
        #expect(record.emoji == "🎉")                // emoji stored with it
        let persisted = try #require(fixture.store.document.playlists.first)
        #expect(persisted.id == record.id)
        #expect(persisted.name == "Road Trip")
        #expect(persisted.emoji == "🎉")             // ONE document state carries BOTH
    }

    @Test("createPlaylist without an emoji keeps the legacy behavior (emoji nil)")
    func createWithoutEmoji() throws {
        let fixture = try makeFixture(label: "create-plain")
        defer { cleanup([fixture.directory]) }

        let result = fixture.playlists.createPlaylist(named: "Road Trip")

        #expect(result.outcome == .persisted)
        #expect(fixture.playlists.playlist(withID: try #require(result.playlistID))?.emoji == nil)
    }

    @Test("createPlaylist rejects an invalid name or emoji with NO record")
    func atomicCreateRejection() throws {
        let fixture = try makeFixture(label: "create-invalid")
        defer { cleanup([fixture.directory]) }

        // Invalid name: no record, no emoji round trip.
        let badName = fixture.playlists.createPlaylist(named: "   ", emoji: "🎉")
        #expect(badName.outcome == .invalidName)
        #expect(badName.playlistID == nil)
        #expect(fixture.store.document.playlists.isEmpty)

        // Invalid emoji: the WHOLE creation is rejected (no record) —
        // name and emoji are never persisted separately.
        let badEmoji = fixture.playlists.createPlaylist(named: "Road Trip", emoji: "abc")
        #expect(badEmoji.outcome == .invalidEmoji)
        #expect(badEmoji.playlistID == nil)
        #expect(fixture.store.document.playlists.isEmpty)

        // Multi-emoji paste is equally invalid.
        let multiEmoji = fixture.playlists.createPlaylist(named: "Road Trip", emoji: "🎉🚀")
        #expect(multiEmoji.outcome == .invalidEmoji)
        #expect(fixture.store.document.playlists.isEmpty)
    }

    // MARK: - Atomic rename (name + emoji in ONE mutation)

    @Test("renamePlaylist saves name AND emoji in ONE record mutation")
    func atomicRename() throws {
        let fixture = try makeFixture(label: "rename-atomic")
        defer { cleanup([fixture.directory]) }
        let id = try #require(
            fixture.playlists.createPlaylist(named: "Road Trip", emoji: "🎉").playlistID
        )

        #expect(
            fixture.playlists.renamePlaylist(id: id, to: "Weekend Mix", emoji: "🚀")
                == .persisted
        )
        let record = try #require(fixture.playlists.playlist(withID: id))
        #expect(record.name == "Weekend Mix")
        #expect(record.emoji == "🚀")
        #expect(fixture.store.document.playlists.first?.emoji == "🚀")
    }

    @Test("A name-only rename PRESERVES the emoji (2-argument overload)")
    func nameOnlyRenamePreservesEmoji() throws {
        let fixture = try makeFixture(label: "rename-name-only")
        defer { cleanup([fixture.directory]) }
        let id = try #require(
            fixture.playlists.createPlaylist(named: "Road Trip", emoji: "🎉").playlistID
        )

        #expect(fixture.playlists.renamePlaylist(id: id, to: "Weekend Mix") == .persisted)
        let record = try #require(fixture.playlists.playlist(withID: id))
        #expect(record.name == "Weekend Mix")
        #expect(record.emoji == "🎉")     // emoji untouched by the name edit
    }

    @Test("An emoji-only rename PRESERVES the name")
    func emojiOnlyRenamePreservesName() throws {
        let fixture = try makeFixture(label: "rename-emoji-only")
        defer { cleanup([fixture.directory]) }
        let id = try #require(
            fixture.playlists.createPlaylist(named: "Road Trip", emoji: "🎉").playlistID
        )

        #expect(
            fixture.playlists.renamePlaylist(id: id, to: "Road Trip", emoji: "🚀")
                == .persisted
        )
        let record = try #require(fixture.playlists.playlist(withID: id))
        #expect(record.name == "Road Trip")
        #expect(record.emoji == "🚀")
    }

    @Test("Clearing the emoji stores nil (Save on the emptied dialog)")
    func clearEmojiOnRename() throws {
        let fixture = try makeFixture(label: "rename-clear")
        defer { cleanup([fixture.directory]) }
        let id = try #require(
            fixture.playlists.createPlaylist(named: "Road Trip", emoji: "🎉").playlistID
        )

        #expect(
            fixture.playlists.renamePlaylist(id: id, to: "Road Trip", emoji: "  ")
                == .persisted
        )
        #expect(fixture.playlists.playlist(withID: id)?.emoji == nil)
        #expect(fixture.store.document.playlists.first?.emoji == nil)

        // A cleared emoji must not even appear as a written key.
        let bytes = try #require(primaryBytes(in: fixture.directory))
        #expect(String(data: bytes, encoding: .utf8)?.contains("emoji") != true)
    }

    @Test("Identical name AND emoji drafts report .unchanged without a write")
    func unchangedIdenticalDrafts() throws {
        let fixture = try makeFixture(label: "rename-unchanged")
        defer { cleanup([fixture.directory]) }
        let id = try #require(
            fixture.playlists.createPlaylist(named: "Road Trip", emoji: "🎉").playlistID
        )
        let bytesBefore = try #require(primaryBytes(in: fixture.directory))

        #expect(
            fixture.playlists.renamePlaylist(id: id, to: "Road Trip", emoji: "🎉")
                == .unchanged
        )
        #expect(
            fixture.playlists.renamePlaylist(id: id, to: " Road Trip ", emoji: " 🎉 ")
                == .unchanged   // same after trimming
        )
        #expect(primaryBytes(in: fixture.directory) == bytesBefore)
    }

    // MARK: - Invalid input: no write, no in-memory change

    @Test("Invalid rename input reports the outcome and performs NO write")
    func invalidRenameNeverWrites() throws {
        let fixture = try makeFixture(label: "rename-invalid")
        defer { cleanup([fixture.directory]) }
        let id = try #require(
            fixture.playlists.createPlaylist(named: "Road Trip", emoji: "🎉").playlistID
        )
        let bytesBefore = try #require(primaryBytes(in: fixture.directory))
        let documentBefore = fixture.store.document

        // Invalid name (whitespace-only) — even WITH a valid emoji change.
        #expect(
            fixture.playlists.renamePlaylist(id: id, to: "   ", emoji: "🚀")
                == .invalidName
        )
        // Invalid emoji — even WITH a valid name change (ATOMICITY: neither
        // field may leak through when the other is rejected).
        #expect(
            fixture.playlists.renamePlaylist(id: id, to: "Weekend Mix", emoji: "abc")
                == .invalidEmoji
        )
        #expect(
            fixture.playlists.renamePlaylist(id: id, to: "Weekend Mix", emoji: "🎉🚀")
                == .invalidEmoji
        )

        // In-memory document and on-disk bytes are byte-identical.
        #expect(fixture.store.document == documentBefore)
        #expect(primaryBytes(in: fixture.directory) == bytesBefore)
        #expect(fixture.playlists.playlist(withID: id)?.emoji == "🎉")
        #expect(fixture.playlists.playlist(withID: id)?.name == "Road Trip")
        #expect(fixture.playlists.persistenceFailureMessage == nil)
    }

    @Test("Combined rename on an unknown playlist id reports .unchanged")
    func unknownPlaylist() throws {
        let fixture = try makeFixture(label: "rename-unknown")
        defer { cleanup([fixture.directory]) }

        #expect(fixture.playlists.renamePlaylist(id: UUID(), to: "X", emoji: "🎉") == .unchanged)
        #expect(fixture.playlists.renamePlaylist(id: UUID(), to: "X") == .unchanged)
    }

    // MARK: - Preservation: save/reload round trip

    @Test("A saved emoji survives a store reload (app-restart round trip)")
    func emojiSurvivesReload() throws {
        let fixture = try makeFixture(label: "reload")
        defer { cleanup([fixture.directory]) }
        let id = try #require(
            fixture.playlists.createPlaylist(named: "Road Trip", emoji: "🇩🇪").playlistID
        )
        #expect(
            fixture.playlists.renamePlaylist(id: id, to: "Weekend Mix", emoji: "🇩🇪")
                == .persisted
        )
        let original = try #require(fixture.store.document.playlists.first)

        // Simulate the restart: a NEW store over the SAME directory reloads
        // the document from disk, emoji included.
        let reloadedStore = try BentoLibraryStore(directory: fixture.directory)
        #expect(reloadedStore.load() == .loaded)
        let reloaded = try #require(reloadedStore.document.playlists.first)
        #expect(reloaded.id == original.id)
        #expect(reloaded.name == "Weekend Mix")
        #expect(reloaded.emoji == "🇩🇪")
    }

    @Test("A cleared emoji stays absent after a store reload")
    func removalSurvivesReload() throws {
        let fixture = try makeFixture(label: "reload-clear")
        defer { cleanup([fixture.directory]) }
        let id = try #require(
            fixture.playlists.createPlaylist(named: "Road Trip", emoji: "🎉").playlistID
        )
        #expect(
            fixture.playlists.renamePlaylist(id: id, to: "Road Trip", emoji: "")
                == .persisted
        )

        let reloadedStore = try BentoLibraryStore(directory: fixture.directory)
        #expect(reloadedStore.load() == .loaded)
        #expect(reloadedStore.document.playlists.first?.emoji == nil)
    }

    // MARK: - Session-only mode

    @Test("Session-only mode (no store) applies name AND emoji in memory")
    func sessionOnlyEmoji() throws {
        let playlists = PlaylistsViewModel(store: nil)
        let id = try #require(playlists.createPlaylist(named: "Road Trip", emoji: "🎉").playlistID)
        #expect(playlists.playlist(withID: id)?.emoji == "🎉")

        #expect(
            playlists.renamePlaylist(id: id, to: "Weekend Mix", emoji: "🚀")
                == .appliedSessionOnly
        )
        let record = try #require(playlists.playlist(withID: id))
        #expect(record.name == "Weekend Mix")
        #expect(record.emoji == "🚀")

        #expect(playlists.renamePlaylist(id: id, to: "Weekend Mix", emoji: "") == .appliedSessionOnly)
        #expect(playlists.playlist(withID: id)?.emoji == nil)

        #expect(playlists.renamePlaylist(id: id, to: "Weekend Mix", emoji: "abc") == .invalidEmoji)
        #expect(playlists.playlist(withID: id)?.emoji == nil)
    }
}
