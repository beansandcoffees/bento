import Foundation
import Testing
@testable import BentoCore

/// M5 Phase 1 tests: stable track identity (`TrackRef`).
@Suite("TrackRef")
struct TrackRefTests {

    // MARK: - Stability

    @Test("Relative path is stable across scans and simulated restarts")
    func relativePathIsStable() throws {
        let root = TestLibraryFactory.makeRoot("trackref-stable")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = try makeFile("Album One/Song 01.mp3", in: root)

        // Rescan: the helper + Track construction produce the identical ref.
        let first = try #require(TrackRef.relativePath(of: file, in: root))
        let trackFirst = Track(sourceID: TestSource.id, fileURL: file, sourceRoot: root)
        let trackRescan = Track(sourceID: TestSource.id, fileURL: file, sourceRoot: root)

        // "Restart": the persisted value goes through JSON round-trip.
        let persisted = try JSONEncoder().encode(trackFirst.stableRef)
        let restored = try #require(try JSONDecoder().decode(TrackRef?.self, from: persisted))

        #expect(first == restored.relativePath)
        #expect(trackFirst.stableRef == trackRescan.stableRef)
        #expect(trackFirst.stableRef == restored)
    }

    @Test("Same file in different sources produces different references")
    func sourceIDsSeparateIdentities() {
        let path = "Song.mp3"
        let refA = TrackRef(sourceID: UUID(), relativePath: path)
        let refB = TrackRef(sourceID: UUID(), relativePath: path)

        guard let refA, let refB else {
            Issue.record("plain relative path must be accepted")
            return
        }
        #expect(refA != refB)
        #expect(refA.relativePath == refB.relativePath)
    }

    @Test("Stored source ID must appear in the reference")
    func sourceIDRoundTrip() throws {
        let sourceID = UUID()
        let ref = try #require(TrackRef(sourceID: sourceID, relativePath: "a/b.mp3"))
        #expect(ref.sourceID == sourceID)
        let restored = try JSONDecoder().decode(TrackRef.self, from: JSONEncoder().encode(ref))
        #expect(restored.sourceID == sourceID)
    }

    // MARK: - Path handling

    @Test("Nested directories and Unicode filenames are preserved lexically")
    func nestedPathsAndUnicode() throws {
        let root = TestLibraryFactory.makeRoot("trackref-unicode")
        defer { try? FileManager.default.removeItem(at: root) }

        let names = [
            "Mükemmel Albüm/Björn Günter.mp3",
            "Interlude – 中文/Besame Mucho.flac"
        ]
        for name in names {
            let file = try makeFile(name, in: root)
            let relative = try #require(TrackRef.relativePath(of: file, in: root))
            #expect(relative == name,
                    "relative path must stay lexically intact: \(relative)")
        }
    }

    @Test("File outside the source root is rejected (no prefix trick)")
    func outsideRootRejected() throws {
        let root = TestLibraryFactory.makeRoot("trackref-outside")
        defer { try? FileManager.default.removeItem(at: root) }
        let evilDirectory = root.deletingLastPathComponent()
            .appendingPathComponent(root.lastPathComponent + "-evil")
        try TestLibraryFactory.makeDirectory(evilDirectory)
        try makeContentFile(evilDirectory.appendingPathComponent("Song.mp3"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // The "/root" prefix must not distract the containment check.
        #expect(TrackRef.relativePath(of: evilDirectory, in: root) == nil)
        #expect(TrackRef.relativePath(of: root.deletingLastPathComponent(), in: root) == nil)
    }

    @Test("Escaping, absolute and malformed relative paths are rejected")
    func malformedPathsRejected() {
        let sourceID = UUID()
        let rejected = [
            "",                       // empty
            "/",                      // absolute root
            "/absolute/Song.mp3",     // absolute
            "..",                     // escaping
            "../outside.mp3",         // escaping
            "a/../../b.mp3",          // escaping mid-path
            ".",                      // dot component
            "./Song.mp3",             // dot component prefix
            "a/./b.mp3",              // dot component inside
            "a//b.mp3",               // empty component
            "a/",                     // trailing slash (empty component)
            "Song.mp3\u{0000}.x",     // NUL byte embedded
        ]
        for path in rejected {
            #expect(TrackRef(sourceID: sourceID, relativePath: path) == nil,
                    "path must be rejected: \(path)")
        }
        #expect(TrackRef(sourceID: sourceID, relativePath: "a/b.mp3") != nil)
    }

    @Test("Decoding a stored TrackRef with an escaping path throws")
    func decodeRejectsEscapingPath() throws {
        let sourceID = UUID().uuidString.uppercased()
        let json = """
        {"relativePath": "../../escape.mp3", "sourceID": "\(sourceID)"}
        """
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(TrackRef.self, from: Data(json.utf8))
        }
    }

    @Test("Case differences remain distinct lexical identities")
    func caseSensitivityPreservedLexically() {
        let sourceID = UUID()
        let lowercase = TrackRef(sourceID: sourceID, relativePath: "a/track.mp3")
        let uppercase = TrackRef(sourceID: sourceID, relativePath: "a/TRACK.MP3")

        guard let lowercase, let uppercase else {
            Issue.record("both plain paths must be accepted")
            return
        }
        #expect(lowercase != uppercase,
                "identity is lexical: case spelling differences are distinct refs")
    }

    @Test("Track without source root carries no stable reference")
    func withoutRootNoStableRef() {
        let track = Track(sourceID: UUID(), fileURL: URL(fileURLWithPath: "/tmp/a.mp3"))
        #expect(track.stableRef == nil)
    }

    // MARK: - Fixtures

    enum TestSource {
        static let id = UUID()
    }

    /// Writes a small placeholder file (discovery-level is enough for identity).
    private func makeFile(_ relative: String, in root: URL) throws -> URL {
        let file = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try makeContentFile(file)
        return file
    }

    private func makeContentFile(_ file: URL) throws {
        try Data("bento-m5-trackref".utf8).write(to: file)
    }
}
