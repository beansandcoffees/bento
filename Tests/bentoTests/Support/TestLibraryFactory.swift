import Foundation
import AVFoundation
import CryptoKit

/// Helpers to build a small, reproducible temporary test library.
///
/// Two kinds of fixtures are used:
/// - *Raw* files (plain bytes with an audio extension) for discovery tests –
///   discovery is name-based and does not need decodable audio.
/// - *Real* audio files (silent PCM written with AVAudioFile) for metadata
///   tests. A hand-crafted ID3v2.4 tag provides an mp3-with-tags fixture.
enum TestLibraryFactory {
    enum FixtureError: Error {
        case audioBufferUnavailable
        case audioFileWriteFailed
    }

    // MARK: - Directory scaffolding

    /// Fresh unique root directory for one test.
    static func makeRoot(_ label: String) -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("bento-m2-tests-\(label)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true
        )
        return root
    }

    /// Creates an empty directory (including intermediates).
    static func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true
        )
    }

    // MARK: - Raw fixture files (discovery level)

    /// A file with arbitrary content; used for extension/discovery tests only.
    static func writeRawFile(_ url: URL, bytes: Int = 16) throws {
        try Data(repeating: 0x41, count: bytes).write(to: url)
    }

    /// Raw files with the given audio extensions/patterns in their parent folder.
    /// Returns the created URLs.
    @discardableResult
    static func writeRawFiles(_ names: [String], in directory: URL) throws -> [URL] {
        try names.map { name in
            let url = directory.appendingPathComponent(name)
            try writeRawFile(url)
            return url
        }
    }

    // MARK: - Real audio fixtures (metadata level)

    /// Writes a real, silent audio file whose container follows the URL's
    /// extension (wav, aiff, caf, m4a…). Tags are absent for these fixtures.
    static func writeSilentAudioFile(
        _ url: URL,
        seconds: Double = 0.3,
        fileSettings override: [String: Any]? = nil
    ) throws {
        let sampleRate = 44100.0
        let frameCount = AVAudioFrameCount(sampleRate * seconds)
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate,
                                   channels: 1)
        guard let format = format else { throw FixtureError.audioBufferUnavailable }

        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)
        guard let buffer = buffer else { throw FixtureError.audioBufferUnavailable }
        buffer.frameLength = frameCount   // contents are silent (zeroed memory)

        let file: AVAudioFile
        if let override = override {
            file = try AVAudioFile(forWriting: url, settings: override)
        } else {
            file = try AVAudioFile(forWriting: url, settings: format.settings)
        }
        try file.write(from: buffer)
    }

    /// An mp3 fixture carrying an ID3v2.4 title/artist/album tag, followed by
    /// a minimal MPEG-1 Layer III frame so that parsers find audio after the tag.
    static func writeID3TaggedMP3(
        _ url: URL,
        title: String,
        artist: String,
        album: String
    ) throws {
        var frames = Data()
        for (identifier, text) in [("TIT2", title), ("TPE1", artist), ("TALB", album)] {
            // Text frame payload for ID3v2.4: encoding byte 0x03 (UTF-8) + text.
            var payload = Data([0x03])
            payload.append(text.data(using: .utf8) ?? Data())
            frames.append(tagFrame(identifier: identifier, content: payload))
        }

        var tag = Data("ID3".utf8)
        tag.append(contentsOf: [0x04, 0x00, 0x00])   // version 2.4, no flags
        tag.append(syncsafe(Int(frames.count)))
        tag.append(frames)

        // One dummy MPEG-1 Layer III frame (44.1 kHz, 128 kbit/s, mono).
        // The frame body is silence-bytes; parsers mainly need a plausible header.
        var audio = Data([0xFF, 0xFB, 0x90, 0xC0])
        audio.append(Data(repeating: 0x00, count: 413))

        var data = tag
        data.append(audio)
        try data.write(to: url)
    }

    /// An mp3 fixture carrying an ID3v2.4 frame set *including* an APIC
    /// (artwork) frame with embedded PNG data — a lightweight, hand-crafted
    /// artwork fixture that needs no media-generation pipeline.
    static func writeID3ArtworkMP3(
        _ url: URL,
        title: String,
        png: Data
    ) throws {
        // APIC payload (v2.4): encoding + MIME + picture type + description + bytes.
        var apic = Data([0x03])                       // UTF-8 text encoding
        apic.append(Data("image/png".utf8))
        apic.append(0x00)
        apic.append(contentsOf: [0x03])               // front cover
        apic.append(0x00)                             // empty description
        apic.append(png)

        var frames = Data()
        frames.append(tagFrame(identifier: "TIT2", content: Data([0x03]) + title.data(using: .utf8)!))
        frames.append(tagFrame(identifier: "APIC", content: apic))

        var tag = Data("ID3".utf8)
        tag.append(contentsOf: [0x04, 0x00, 0x00])    // version 2.4, no flags
        tag.append(syncsafe(frames.count))
        tag.append(frames)

        // Same dummy MPEG-1 Layer III frame as the tag-only fixture.
        var audio = Data([0xFF, 0xFB, 0x90, 0xC0])
        audio.append(Data(repeating: 0x00, count: 413))

        var data = tag
        data.append(audio)
        try data.write(to: url)
    }

    private static func tagFrame(identifier: String, content: Data) -> Data {
        var frame = Data(identifier.utf8.prefix(4))
        var size = UInt32(content.count).bigEndian
        frame.append(Data(bytes: &size, count: 4))
        frame.append(contentsOf: [0x00, 0x00])       // frame flags
        frame.append(content)
        return frame
    }

    private static func syncsafe(_ size: Int) -> Data {
        var value = UInt32(size)
        return Data([
            UInt8((value >> 21) & 0x7F), UInt8((value >> 14) & 0x7F),
            UInt8((value >> 7) & 0x7F), UInt8(value & 0x7F)
        ])
    }
}

// MARK: - Source file integrity snapshot

/// Immutable snapshot of a directory tree: path → (size, mtime, content hash).
/// Used to prove that scans never modify, move, rename, or delete source files.
struct IntegritySnapshot: Equatable {
    struct Entry: Equatable {
        var size: Int
        var modificationDate: Date
        var contentHash: Data
    }

    private var entries: [String: Entry] = [:]

    static func capture(_ root: URL) throws -> IntegritySnapshot {
        var snapshot = IntegritySnapshot()
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: []
        ) else {
            throw NSError(domain: "IntegritySnapshot", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "snapshot failed"])
        }

        var rootPath = root.path
        if rootPath.hasSuffix("/") { rootPath.removeLast() }

        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let data = try Data(contentsOf: url)
            let relative = String(url.path.dropFirst(rootPath.count + 1))
            snapshot.entries[relative] = Entry(
                size: values.fileSize ?? data.count,
                modificationDate: values.contentModificationDate ?? Date(timeIntervalSince1970: 0),
                contentHash: Data(Insecure.MD5.hash(data: data))
            )
        }
        return snapshot
    }

    /// Nil when identical; otherwise a human-readable description of the first
    /// difference (added/removed/changed entries).
    func firstDifference(against other: IntegritySnapshot) -> String? {
        if self == other { return nil }
        for (path, entry) in entries {
            let candidate = other.entries[path]
            if candidate != entry {
                return "modified: \(path)"
            }
        }
        for path in other.entries.keys where entries[path] == nil {
            return "added: \(path)"
        }
        for path in entries.keys where other.entries[path] == nil {
            return "removed: \(path)"
        }
        return "unknown difference"
    }
}
