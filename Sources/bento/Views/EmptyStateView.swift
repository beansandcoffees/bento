import SwiftUI

/// Shown when no music source is referenced in this session.
struct EmptyStateView: View {
    let onChooseFolder: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "plus.rectangle.on.folder")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            VStack(spacing: 6) {
                Text("No Music Source Selected")
                    .font(.title2.weight(.medium))
                Text("Choose a folder with your music. bentō scans it in place —\nfiles are never moved, renamed, or changed.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button("Choose Music Folder…", action: onChooseFolder)
                .buttonStyle(.borderedProminent)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
