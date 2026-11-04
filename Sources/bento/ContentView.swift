import SwiftUI
import BentoCore

struct ContentView: View {
    @StateObject private var viewModel = MusicLibraryViewModel()

    var body: some View {
        Group {
            if viewModel.sources.isEmpty {
                EmptyStateView(onChooseFolder: { viewModel.addSource() })
            } else {
                LibraryView(viewModel: viewModel)
            }
        }
        .frame(minWidth: 760, minHeight: 440)
    }
}
