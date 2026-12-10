import SwiftUI
import BentoCore

@main
struct BentoApp: App {
    /// M5 Phase 6: the ONE app-scoped dependency container. `@StateObject`
    /// guarantees a single stored instance for the entire app run. The store
    /// initializes synchronously inside `AppModel.init`; a failing
    /// persistence directory degrades the whole session to memory-only
    /// instead of crashing startup.
    @StateObject private var appModel = AppModel()

    /// M7 Build 1: the bundled IBM Plex Mono files are registered ONCE per
    /// process here, before any view resolves an `M7Type` style. The
    /// registration reads the font files from the SwiftPM resource bundle
    /// (`bento_bento.bundle`) inside the .app, so the UI type never depends
    /// on system-installed font copies. Idempotent (already-registered is
    /// tolerated); failures degrade to system-font rendering and are caught
    /// by the M7 font tests.
    init() {
        M7Theme.registerBundledFonts()
    }

    var body: some Scene {
        // Product decision (M5 Phase 6, follow-up): bentō is intentionally a
        // SINGLE-WINDOW application. The native SwiftUI `Window` scene
        // (available since macOS 13, well inside the macOS 14 target)
        // presents its content in a single, unique window: it installs NO
        // "New Window" menu item, so ⌘N and the File menu cannot spawn a
        // second main window — there is no hidden second route either
        // (`Window` can only ever represent itself with ONE instance).
        // Consequently the shared `AppModel` can never be touched by
        // duplicated window content.
        //
        // Documented platform behavior for a `Window`-only app: closing the
        // window quits the app (no non-functional "no windows open" zombie
        // state); a later activation/relaunch restores the single window
        // with the persisted library state.
        //
        // `.contentMinSize` makes the scene enforce the content's minimum
        // frame (960 × 480 as of feat/shuffle-repeat, set inside
        // `ContentView`) at the window level.
        //
        // M7 iteration 2:
        // - `.hiddenTitleBar` hides the visible "bentō" title and lets the
        //   app background continue behind the title-bar area. The NATIVE
        //   traffic lights, window dragging, resizing and frame restoration
        //   are preserved; the content keeps top padding for the controls.
        // - `.defaultSize` applies the documented initial size ONLY when no
        //   saved window geometry exists (bentō restores the last frame;
        //   a saved geometry always wins). `M7WindowFit` clamps the frame
        //   into the available display on smaller screens.
        Window("bentō", id: "main") {
            ContentView(app: appModel)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(
            width: M7Theme.initialWindowSize.width,
            height: M7Theme.initialWindowSize.height
        )
    }
}
