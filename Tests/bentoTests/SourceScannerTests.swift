import Foundation
import Testing
import os
@testable import BentoCore

@Suite("SourceScanner")
struct SourceScannerTests {

    // MARK: - Discovery

    @Test("Recursive discovery finds only supported audio files")
    func recursiveDiscovery() async throws {
        let root = TestLibraryFactory.makeRoot("discovery")
        defer { try? FileManager.default.removeItem(at: root) }

        let album1 = root.appendingPathComponent("Artist/Album 1")
        let album2 = root.appendingPathComponent("Artist/Album 2/CD1")
        try TestLibraryFactory.makeDirectory(album1)
        try TestLibraryFactory.makeDirectory(album2)

        try TestLibraryFactory.writeRawFiles([
            "01 Song.mp3", "02 Song.wav", "03 Song.flac"
        ], in: album1)
        try TestLibraryFactory.writeRawFiles([
            "deep.caf", "quiet.m4a", "image.jpg", ".DS_Store",
            "._deep.caf", "cover.png", "notes.txt"
        ], in: album2)
        try TestLibraryFactory.writeRawFiles([
            ".hidden.mp3", "song.aiff"
        ], in: root)

        let outcome = try await awaitSourceScan(root)

        #expect(outcome.audioFiles.count == 6)
        #expect(Set(outcome.audioFiles.map(\.lastPathComponent)) ==
                ["01 Song.mp3", "02 Song.wav", "03 Song.flac",
                 "deep.caf", "quiet.m4a", "song.aiff"])
        #expect(outcome.unreadableCount == 0)
    }

    @Test("Empty directory yields no files")
    func emptyDirectory() async throws {
        let root = TestLibraryFactory.makeRoot("empty")
        defer { try? FileManager.default.removeItem(at: root) }
        try TestLibraryFactory.makeDirectory(root)

        let outcome = try await awaitSourceScan(root)
        #expect(outcome.audioFiles.isEmpty)
        #expect(outcome.unreadableCount == 0)
    }

    @Test("Symlinks are not followed")
    func symlinksSkipped() async throws {
        let root = TestLibraryFactory.makeRoot("symlinks")
        defer { try? FileManager.default.removeItem(at: root) }

        try TestLibraryFactory.writeRawFiles(["real.wav"], in: root)

        // Outside target: must not be pulled in via symlinks.
        let outside = TestLibraryFactory.makeRoot("symlinks-outside")
        defer { try? FileManager.default.removeItem(at: outside) }
        try TestLibraryFactory.writeRawFiles(["forbidden.wav"], in: outside)

        let outsideFile = outside.appendingPathComponent("forbidden.wav")
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("linked.wav"),
            withDestinationURL: outsideFile
        )
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("linked-dir"),
            withDestinationURL: outside
        )

        let outcome = try await awaitSourceScan(root)
        #expect(outcome.audioFiles.map(\.lastPathComponent) == ["real.wav"],
                "symlinked files/directories must be skipped")
    }

    // MARK: - Error handling

    @Test("Unreadable subfolder is skipped but counted",
          .enabled(if: NSUserName() != "root"))
    func unreadableSubfolder() async throws {
        let root = TestLibraryFactory.makeRoot("permissions")
        defer {
            // Restore access so the cleanup removeItem can work.
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("blocked").path
            )
            try? FileManager.default.removeItem(at: root)
        }

        let blocked = root.appendingPathComponent("blocked")
        try TestLibraryFactory.makeDirectory(blocked)
        try TestLibraryFactory.writeRawFiles(["secret.mp3"], in: blocked)
        try TestLibraryFactory.writeRawFiles(["open.wav"], in: root)

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o000], ofItemAtPath: blocked.path
        )

        let outcome = try await awaitSourceScan(root)

        #expect(outcome.audioFiles.map(\.lastPathComponent) == ["open.wav"],
                "files outside the blocked folder must still be found")
        #expect(outcome.unreadableCount >= 1,
                "the blocked folder must be reported as skipped")
        #expect(outcome.firstUnreadableError != nil)
    }

    @Test("Missing source does not crash")
    func missingSourceHandled() async {
        let missing = TestLibraryFactory.makeRoot("missing")
        try? FileManager.default.removeItem(at: missing)   // ensure absent

        do {
            let outcome = try await SourceScanner.scan(folder: missing)
            // Some platforms return an empty enumerator instead of nil:
            // accepting an empty result keeps this test platform-honest.
            #expect(outcome.audioFiles.isEmpty)
        } catch {
            #expect(error is ScannerError, "unexpected error type: \(error)")
        }
    }

    // MARK: - Cancellation

    @Test("Scan can be cancelled mid-discovery")
    func scanCancellable() async throws {
        let root = TestLibraryFactory.makeRoot("cancel")
        defer { try? FileManager.default.removeItem(at: root) }
        try TestLibraryFactory.makeDirectory(root)

        var names: [String] = []
        for index in 0 ..< 25 { names.append("file\(index).mp3") }
        try TestLibraryFactory.writeRawFiles(names, in: root)

        // The first progress callback blocks the walker until the test has
        // cancelled the scan. This makes the race deterministic.
        let firstCallServed = OSAllocatedUnfairLock(initialState: false)
        let resumeSignal = DispatchSemaphore(value: 0)

        let task = Task {
            try await SourceScanner.scan(folder: root, progressStride: 1) { _ in
                let alreadyPaused = firstCallServed.withLock { state -> Bool in
                    let previous = state
                    state = true
                    return previous
                }
                if !alreadyPaused { resumeSignal.wait() }
            }
        }

        // Give the walker time to reach the first progress callback…
        try await Task.sleep(nanoseconds: 300_000_000)
        // …then cancel while it is parked inside the callback.
        task.cancel()
        resumeSignal.signal()

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }

    // MARK: - Helpers

    /// Runs the scanner to completion (non-cancellation path).
    private func awaitSourceScan(_ folder: URL) async throws -> ScanOutcome {
        try await SourceScanner.scan(folder: folder)
    }
}
