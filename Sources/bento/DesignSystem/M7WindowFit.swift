import AppKit
import SwiftUI

// MARK: - Initial window fitting (M7 iteration 2)
//
// bentō keeps the platform behavior of restoring the last window frame
// across relaunches (verified in M7 Build 1: size is restored after
// quit/relaunch; this helper does NOT touch that path). For the FIRST
// launch — no saved window geometry — the documented initial size
// (1149 × 865 pt) is set through `Window.defaultSize`. On displays smaller
// than that, this helper clamps the frame into the available screen area so
// the initial window always fits, while keeping the 960 × 480 minimum
// (860 × 480 before feat/shuffle-repeat raised the width minimum)
// (enforced by the scene + content).
struct M7WindowFit: NSViewRepresentable {

    func makeNSView(context: Context) -> NSView {
        FitCheckingView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    @MainActor
    private final class FitCheckingView: NSView {

        /// Runs at most once per launch, after SwiftUI has applied either
        /// the restored frame or the default size.
        private static var didRun = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                self?.fitIfNeeded()
            }
        }

        private func fitIfNeeded() {
            guard !Self.didRun, let window else { return }
            Self.didRun = true

            // Saved geometry detection: SwiftUI persists the window frame
            // through the window's frame autosave name. If an autosave name
            // is set AND its defaults entry exists, the restored frame is
            // authoritative — leave it completely untouched.
            let autosaveName = window.frameAutosaveName
            let hasSavedGeometry = !autosaveName.isEmpty
                && UserDefaults.standard.object(
                    forKey: "NSWindow Frame \(autosaveName)"
                ) != nil
            if hasSavedGeometry { return }

            // First launch: clamp the default frame into the visible frame
            // of the display the window landed on (system fallback: main
            // screen), preserving the top edge for the traffic lights.
            guard let screen = window.screen ?? NSScreen.main else { return }
            let visible = screen.visibleFrame
            var frame = window.frame

            if frame.width > visible.width {
                frame.size.width = visible.width
            }
            if frame.height > visible.height {
                frame.size.height = visible.height
            }
            if frame.maxX > visible.maxX {
                frame.origin.x = visible.maxX - frame.width
            }
            if frame.minX < visible.minX {
                frame.origin.x = visible.minX
            }
            if frame.maxY > visible.maxY {
                frame.origin.y = visible.maxY - frame.height
            }
            if frame.minY < visible.minY {
                frame.origin.y = visible.minY
            }

            if frame != window.frame {
                window.setFrame(frame, display: true)
            }
        }
    }
}
