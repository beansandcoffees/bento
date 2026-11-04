import Foundation
import Testing
import AVFoundation
@testable import BentoCore

@Suite("FileSystemSafety")
struct FileSystemSafetyTests {

    /// Core M2 guarantee: scanning the source library is read-only.
    /// Byte contents, sizes, mtimes and the file set must be unchanged.
    @Test("Scan and metadata never modify source files")
    func scanAndMetadataNeverModifySourceFiles() async throws {
        let root = TestLibraryFactory.makeRoot("integrity")
        defer { try? FileManager.default.removeItem(at: root) }

        try TestLibraryFactory.writeSilentAudioFile(
            root.appendingPathComponent("One.wav"), seconds: 0.3
        )
        try TestLibraryFactory.writeID3TaggedMP3(
            root.appendingPathComponent("Two.mp3"),
            title: "Guard Track", artist: "Integrity Suite", album: "Safety"
        )
        try TestLibraryFactory.writeRawFiles(["cover.jpg", ".DS_Store"], in: root)

        let before = try IntegritySnapshot.capture(root)

        let outcome = try await SourceScanner.scan(folder: root)
        let reader = TrackMetadataReader()
        for file in outcome.audioFiles {
            _ = await reader.read(from: file)
        }

        let after = try IntegritySnapshot.capture(root)
        #expect(before == after, "source files were altered during scanning")
        #expect(before.firstDifference(against: after) == nil)
    }

    /// End-to-end through the view model orchestration: scan → metadata →
    /// remove source. Files should remain identical and untouched.
    @Test("ViewModel pipeline is read-only and removal keeps files")
    func viewModelPipelineIsReadOnly() async throws {
        let root = TestLibraryFactory.makeRoot("vm-integrity")
        defer { try? FileManager.default.removeItem(at: root) }

        try TestLibraryFactory.writeSilentAudioFile(
            root.appendingPathComponent("A.wav"), seconds: 0.3
        )
        try TestLibraryFactory.writeSilentAudioFile(
            root.appendingPathComponent("B.m4a"), seconds: 0.4,
            fileSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44100.0,
                AVNumberOfChannelsKey: 1
            ]
        )
        let before = try IntegritySnapshot.capture(root)

        let viewModel = await MusicLibraryViewModel()
        await viewModel.addSource(at: root)

        // Wait (bounded) for the scan to settle.
        var state: ScanState?
        for _ in 0 ..< 200 {
            state = await viewModel.scanStates.values.first
            if case .completed = state { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try #require(state != nil, "scan state was never set")
        guard case .completed(let tracks, let skipped) = try #require(state) else {
            Issue.record("scan did not complete; state: \(String(describing: state))")
            return
        }
        #expect(tracks == 2, "both audio files should be discovered")
        #expect(skipped == 0)

        let allTracks = await viewModel.allTracks
        #expect(allTracks.count == 2)
        #expect(allTracks.map(\.fileExtension).sorted() == ["m4a", "wav"])

        // Removing the source drops the reference only.
        let sourceID = try #require(await viewModel.sources.first?.id)
        await viewModel.removeSource(id: sourceID)
        let sourcesAfterRemoval = await viewModel.sources
        #expect(sourcesAfterRemoval.isEmpty)
        #expect(FileManager.default.fileExists(atPath: root.path),
                "source folder must still exist")

        let after = try IntegritySnapshot.capture(root)
        #expect(before == after, "files must be untouched by the pipeline")
    }
}
