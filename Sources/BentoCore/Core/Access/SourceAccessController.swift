import Foundation
import AppKit

/// Separates *source access* (choosing and reaching a folder) from *scanning*.
/// Access is always user-approved via the native folder picker; nothing is
/// scanned automatically and no unrelated directories are visited.
///
/// Sandboxing note (M2): the development build is not sandboxed, so read
/// permission comes from the user's explicit folder choice. This component is
/// the single future seam where security-scoped bookmarks will be introduced
/// if the app ever ships sandboxed — deliberately without speculative APIs
/// being added now.
public enum SourceAccessController {
    /// Presents the native folder picker. Returns the chosen folder URL,
    /// or nil when the user cancels.
    @MainActor
    public static func selectMusicFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose a Music Folder"
        panel.message = "bentō indexes this folder in place. Your files are never changed."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true

        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url
    }

    /// Checks whether a source URL still exists and is readable.
    public static func accessibility(of url: URL) -> SourceAccessibility {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else { return .missing }
        guard fm.isReadableFile(atPath: url.path) else { return .noPermission }
        return .accessible
    }
}

public enum SourceAccessibility: Equatable {
    case accessible
    case missing
    case noPermission
}
