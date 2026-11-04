import Foundation

/// Extension-based allow list for audio discovery. Deliberately simple:
/// discovery decides *by name*, whether the content decodes is up to the
/// metadata layer and never causes a crash.
///
/// Supported initially: mp3, m4a, aac, wav, aif/aiff, flac, caf.
/// Explicitly not recognized (native macOS lacks decoders): ogg/vorbis, wma,
/// dsf/dff (DSD), mka.
public struct AudioFileFilter {
    public static let supportedExtensions: Set<String> = [
        "mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "caf"
    ]

    /// Returns true when a file name should be treated as an audio track.
    ///
    /// Rejects:
    /// - hidden files and macOS metadata (`.DS_Store`, AppleDouble `._*`,
    ///   Spotlight/FS artifacts, anything starting with ".")
    /// - images, documents and all files without a supported audio extension,
    ///   including Windows-style temp files (`~$foo.mp3`).
    public static func isSupportedAudioFile(_ fileName: String) -> Bool {
        guard !fileName.isEmpty, !fileName.hasPrefix(".") else { return false }
        guard !fileName.hasPrefix("~$") else { return false }
        let ext = (fileName as NSString).pathExtension.lowercased()
        return supportedExtensions.contains(ext)
    }
}
