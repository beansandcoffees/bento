import Foundation
import SwiftUI

/// Orchestrates the M2 scan pipeline for all session sources:
/// user-picked folder → file discovery → metadata → published track list.
///
/// - All published state lives on the main actor; scanning and metadata work
///   run off the main thread (background tasks).
/// - Metadata extraction is capped at `maxConcurrentMetadataReads` concurrent
///   operations to stay gentle with future network-mounted sources.
/// - Sources and tracks are session-only in M2 (no persistence by design).
/// - Removing a source only drops in-memory references; files are never touched.
@MainActor
public final class MusicLibraryViewModel: ObservableObject {
    /// How many files are read for metadata in parallel.
    let maxConcurrentMetadataReads = 4
    /// Publish incremental track lists at most every N files (UI smoothness).
    private let publishStrideFiles = 16

    @Published public private(set) var sources: [MusicSource] = []
    @Published public private(set) var tracks: [UUID: [Track]] = [:]
    @Published public private(set) var scanStates: [UUID: ScanState] = [:]

    private let metadataReader = TrackMetadataReader()
    private var scanTasks: [UUID: Task<Void, Never>] = [:]

    /// M3 hook (D1): invoked whenever a source is removed. The playback layer
    /// uses it to stop or continue playback per the approved product rules.
    public var onSourceRemoved: (@MainActor (UUID) -> Void)?

    public init() {}

    /// All tracks across sources for table display (stable, name-sorted).
    public var allTracks: [Track] {
        sources
            .lazy
            .compactMap { self.tracks[$0.id] }
            .flatMap { $0 }
    }

    public var totalTrackCount: Int { allTracks.count }

    // MARK: - User actions

    /// Picker entry point (button). Does nothing when the user cancels.
    public func addSource() {
        guard let url = SourceAccessController.selectMusicFolder() else { return }
        addSource(at: url)
    }

    /// Adds (or rescans) an already-approved folder URL. Separate from the
    /// picker so tests and future sources can use the same path.
    public func addSource(at url: URL) {
        if let existing = sources.first(where: { $0.url == url.standardizedFileURL }) {
            rescan(sourceID: existing.id)
            return
        }
        let source = MusicSource(url: url)
        sources.append(source)
        startScan(for: source)
    }

    public func rescan(sourceID: UUID) {
        guard let source = sources.first(where: { $0.id == sourceID }) else { return }
        startScan(for: source)
    }

    /// Cancels a running scan. Partially discovered tracks stay visible.
    public func cancelScan(sourceID: UUID) {
        scanTasks[sourceID]?.cancel()
    }

    /// Removes the source reference from bentō. NEVER touches files on disk.
    public func removeSource(id: UUID) {
        scanTasks[id]?.cancel()
        scanTasks[id] = nil
        sources.removeAll { $0.id == id }
        tracks[id] = nil
        scanStates[id] = nil
        onSourceRemoved?(id)
    }

    // MARK: - Scan pipeline

    private func startScan(for source: MusicSource) {
        scanTasks[source.id]?.cancel()
        tracks[source.id] = []
        scanStates[source.id] = .scanning(discovered: 0)

        let sourceID = source.id
        let folder = source.url
        let reader = metadataReader

        scanTasks[sourceID] = Task {
            await runScan(sourceID: sourceID, folder: folder, reader: reader)
        }
    }

    private func runScan(sourceID: UUID, folder: URL, reader: TrackMetadataReader) async {
        // 1. Re-verify access (volume could have been unmounted meanwhile).
        switch SourceAccessController.accessibility(of: folder) {
        case .missing:
            scanStates[sourceID] = .unavailable(message:
                "The folder “\(folder.lastPathComponent)” is no longer available."
            )
            return
        case .noPermission:
            scanStates[sourceID] = .unavailable(message:
                "bentō does not have permission to read “\(folder.lastPathComponent)”."
            )
            return
        case .accessible:
            break
        }

        // 2. Discovery pass.
        let outcome: ScanOutcome
        do {
            outcome = try await SourceScanner.scan(folder: folder) { discovered in
                Task { @MainActor in
                    // Ignore unordered late callbacks (an older count arriving later).
                    if case .scanning(let current) = self.scanStates[sourceID] ?? .idle,
                       discovered < current { return }
                    self.scanStates[sourceID] = .scanning(discovered: discovered)
                }
            }
        } catch is CancellationError {
            scanStates[sourceID] = .cancelled(tracks: totalTrackCount)
            return
        } catch let error as ScannerError {
            scanStates[sourceID] = .failed(message: error.localizedDescription)
            return
        } catch {
            scanStates[sourceID] = .failed(message: error.localizedDescription)
            return
        }

        // 3. Metadata pass, concurrency-limited, incrementally published.
        var result: [Track] = []
        var publishedSinceLastPublish = 0

        for chunk in strideChunks(outcome.audioFiles, size: maxConcurrentMetadataReads) {
            if Task.isCancelled {
                scanStates[sourceID] = .cancelled(tracks: result.count)
                return
            }

            let chunkTracks = await withTaskGroup(
                of: Track.self,
                returning: [Track].self
            ) { group -> [Track] in
                for fileURL in chunk {
                    group.addTask {
                        let metadata = await reader.read(from: fileURL)
                        return Track(sourceID: sourceID,
                                     fileURL: fileURL,
                                     title: metadata.title,
                                     artist: metadata.artist,
                                     album: metadata.album,
                                     duration: metadata.duration)
                    }
                }
                var collected: [Track] = []
                for await track in group { collected.append(track) }
                return collected
            }

            result.append(contentsOf: chunkTracks)
            publishedSinceLastPublish += chunkTracks.count

            if publishedSinceLastPublish >= publishStrideFiles {
                publishTracks(sourceID: sourceID, tracks: result)
                publishedSinceLastPublish = 0
            }
        }

        publishTracks(sourceID: sourceID, tracks: result)

        if Task.isCancelled {
            scanStates[sourceID] = .cancelled(tracks: result.count)
            return
        }

        scanStates[sourceID] = .completed(
            tracks: result.count,
            skipped: outcome.unreadableCount
        )
    }

    private func publishTracks(sourceID: UUID, tracks newTracks: [Track]) {
        tracks[sourceID] = newTracks.sorted {
            $0.fileURL.lastPathComponent.localizedStandardCompare($1.fileURL.lastPathComponent) == .orderedAscending
        }
    }

    private func strideChunks(_ array: [URL], size: Int) -> [[URL]] {
        guard !array.isEmpty, size > 0 else { return [] }
        return stride(from: 0, to: array.count, by: size).map {
            Array(array[$0 ..< Swift.min($0 + size, array.count)])
        }
    }
}
