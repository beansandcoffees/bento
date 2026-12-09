import AppKit

// MARK: - Appearance preference (feat/sidebar-appearance-settings)
//
// The M7 design tokens are appearance-DYNAMIC AppKit colors (Light/Dark
// pairs resolved by the ACTIVE appearance), so forcing Light or Dark does
// not require a parallel token set: the preference drives the application
// appearance and every surface — SwiftUI views, the native table header
// (`M7Color.surfaceCG`), the row-layer selection fills and the wordmark
// variant — re-resolves automatically.
//
// Contract:
// - Three options in the documented radio order: Light, Dark, System.
// - DEFAULT is System (nil appearance): the app follows macOS, including
//   automatic Light/Dark switches while it runs.
// - Light/Dark pin the appearance explicitly (`.aqua` / `.darkAqua`).
// - Switching BACK to System clears the override (`nil`) and resumes
//   following macOS appearance changes.
// - The choice is persisted in `UserDefaults` and re-applied on the next
//   launch (before any window resolves a color).
// - Only the application appearance is touched: playback, navigation,
//   selection and persistence are never involved.

/// The three appearance options, in the documented radio order.
enum M7AppearanceOption: String {

    case light
    case dark
    case system

    /// Radio order of the Theme control: Light, Dark, System.
    static let displayOrder: [M7AppearanceOption] = [.light, .dark, .system]

    /// Visible radio label.
    var label: String {
        switch self {
        case .light: return "Light"
        case .dark: return "Dark"
        case .system: return "System"
        }
    }

    /// The appearance to FORCE on the application for this option.
    /// `nil` = no override — the app follows macOS (System).
    static func nsAppearance(for option: M7AppearanceOption) -> NSAppearance? {
        switch option {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// Owner of the appearance preference: loads the persisted choice, applies
/// it to the application and re-applies (and persists) every change.
///
/// The application itself is behind an injectable closure so the pure
/// preference logic (loading, defaults, mapping) is testable WITHOUT
/// mutating the test process's `NSApplication` appearance.
///
/// Toolchain note: an ObservableObject beside the app model instead of
/// `@State`/macros — the installed Command Line Tools lack the
/// `SwiftUIMacros` plugin (same pattern as the sidebar dialog states).
@MainActor
final class AppearanceSettingsModel: ObservableObject {

    /// `UserDefaults` key for the persisted option raw value.
    static let defaultsKey = "bento.appearance"

    /// The current option (single source of truth for the Theme control).
    @Published private(set) var option: M7AppearanceOption

    /// The appearance applier (real app: `NSApplication.appearance`).
    private let applyAppearance: (NSAppearance?) -> Void
    private let defaults: UserDefaults

    /// Loads the persisted option (missing or unknown value ⇒ System) and
    /// applies it immediately, so a pinned Light/Dark survives a relaunch
    /// without flashing the system appearance first.
    init(
        defaults: UserDefaults = .standard,
        applyAppearance: ((NSAppearance?) -> Void)? = nil
    ) {
        self.defaults = defaults
        self.applyAppearance = applyAppearance ?? { appearance in
            NSApplication.shared.appearance = appearance
        }
        let raw = defaults.string(forKey: Self.defaultsKey)
        self.option = raw.flatMap(M7AppearanceOption.init(rawValue:)) ?? .system
        self.applyAppearance(M7AppearanceOption.nsAppearance(for: option))
    }

    /// Applies a new option: persists it and forces the matching appearance
    /// app-wide. Selecting System AGAIN is a no-op (the override is already
    /// absent; macOS observation is untouched). Idempotent overall — a
    /// repeated write never re-loads or restarts anything.
    func select(_ newOption: M7AppearanceOption) {
        guard newOption != option else { return }
        option = newOption
        defaults.set(newOption.rawValue, forKey: Self.defaultsKey)
        applyAppearance(M7AppearanceOption.nsAppearance(for: newOption))
    }
}
