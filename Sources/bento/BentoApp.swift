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
        // frame (860 × 480, set inside `ContentView`) at the window level.
        Window("bentō", id: "main") {
            ContentView(app: appModel)
        }
        .windowResizability(.contentMinSize)
    }
}
