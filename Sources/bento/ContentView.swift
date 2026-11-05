import SwiftUI
import BentoCore

struct ContentView: View {
    /// M5 Phase 1: Persistence-backed ViewModel — sources survive restarts,
    /// restored with their original persistent IDs and scanned on launch.
    /// A failing persistence directory degrades gracefully to session-only.
    @StateObject private var viewModel = MusicLibraryViewModel.createPersistent()
    @StateObject private var playback = PlaybackViewModel()

    var body: some View {
        Group {
            // D5: with no sources there is no active playback possible, so
            // the plain empty state is shown without the player bar.
            if viewModel.sources.isEmpty {
                EmptyStateView(onChooseFolder: { viewModel.addSource() })
            } else {
                LibraryView(viewModel: viewModel, playback: playback)
            }
        }
        .frame(minWidth: 860, minHeight: 480)
        .onAppear {
            // D1 wiring: source removal flows to the playback layer, which
            // then stops or continues depending on what was playing.
            viewModel.onSourceRemoved = { sourceID in
                playback.sourceWasRemoved(sourceID)
            }
        }
    }
}
