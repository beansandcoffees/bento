import SwiftUI

struct ContentView: View {
    var body: some View {
        VStack(spacing: 12) {
            Text("bentō")
                .font(.system(size: 48, weight: .semibold))
            Text("Local-first music player for macOS")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(48)
        .frame(minWidth: 420, minHeight: 280)
    }
}
