import Foundation
import Testing
@testable import BentoCore

/// M6.4 regression: the per-source `ScanState` must report SOURCE-SCOPED
/// track counts. Cancelling a discovery pass previously filled the count
/// with the LIBRARY-WIDE track total (`totalTrackCount`), leaking other
/// sources' tracks into this source's state.
@Suite("ScanCancellationState")
@MainActor
struct ScanCancellationStateTests {

    /// Bounded wait until the source reaches ANY cancelled state; returns
    /// the count payload (nil on timeout).
    private func waitCancelled(of viewModel: MusicLibraryViewModel, sourceID: UUID)
        async -> Int?
    {
        for _ in 0 ..< 200 {
            if case .cancelled(let tracks) = viewModel.scanStates[sourceID] {
                return tracks
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return nil
    }

    @Test("Cancelling a discovery scan reports only THIS source's tracks, never other sources' totals")
    func cancellationCountIsSourceScoped() async throws {
        // Source A: fully scanned first, so the library-wide total is > 0.
        let rootA = TestLibraryFactory.makeRoot("cancel-state-a")
        for name in ["A1.wav", "A2.wav", "A3.wav"] {
            try TestLibraryFactory.writeSilentAudioFile(
                rootA.appendingPathComponent(name), seconds: 0.3
            )
        }

        let viewModel = MusicLibraryViewModel(store: nil)   // session-only
        viewModel.addSource(at: rootA)
        for _ in 0 ..< 200 {
            if case .completed = viewModel.scanStates[viewModel.sources[0].id] { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard case .completed = viewModel.scanStates[viewModel.sources[0].id] else {
            Issue.record("source A did not complete its scan in time")
            return
        }
        #expect(viewModel.totalTrackCount > 0)

        // Source B: cancelled BEFORE its scan task body can start (both
        // calls happen on the main actor without yielding), so the scan
        // always exits through the discovery CancellationError path.
        let rootB = TestLibraryFactory.makeRoot("cancel-state-b")
        try TestLibraryFactory.writeRawFiles(
            ["B1.wav", "B2.wav"], in: rootB
        )
        viewModel.addSource(at: rootB)
        let sourceB = viewModel.sources[1].id
        viewModel.cancelScan(sourceID: sourceB)

        // The cancelled state must count THIS source's (zero) published
        // tracks — never source A's completed tracks.
        let reported = await waitCancelled(of: viewModel, sourceID: sourceB)
        #expect(reported == 0)
    }
}
