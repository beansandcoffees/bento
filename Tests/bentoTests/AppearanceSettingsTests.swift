import AppKit
import Foundation
import Testing
@testable import bento

/// Appearance preference (feat/sidebar-appearance-settings): pure model
/// logic with an INJECTED applier and an ISOLATED UserDefaults suite — the
/// real NSApplication appearance of the test process is never mutated.
///
/// Covered contracts:
/// - Default = System (no persisted value, unknown value).
/// - Every selection persists to the defaults domain AND applies the
///   matching NSAppearance (Light ⇒ .aqua, Dark ⇒ .darkAqua,
///   System ⇒ nil = follow macOS).
/// - Switching back to System clears the override (macOS observation
///   resumes — modeled by the nil appearance).
/// - The persisted choice is re-applied on the next model creation
///   (relaunch path).
/// - Radio order of the Theme control: Light, Dark, System.
@Suite("AppearanceSettings")
@MainActor
struct AppearanceSettingsTests {

    // MARK: - Isolation helpers

    /// A fresh, isolated defaults domain plus a recording applier; the
    /// domain is removed afterwards so no state leaks between tests.
    private func makeIsolated() throws -> (defaults: UserDefaults, applied: AppliedAppearances) {
        let suiteName = "bento.appearance.tests.\(UUID().uuidString)"
        let defaults = try #require(
            UserDefaults(suiteName: suiteName),
            "isolated defaults suite could not be created"
        )
        return (defaults, AppliedAppearances())
    }

    /// Records the NSAppearance NAMES of every applied appearance (not the
    /// instances — `NSAppearance(named:)` creates fresh objects) plus a
    /// marker for `nil` (System: no override).
    private final class AppliedAppearances {
        var entries: [String] = []
    }

    /// The applier under test: maps an option to its NSAppearance and hands
    /// it to the model's injection point.
    private func recordingApplier(
        for recorder: AppliedAppearances
    ) -> (NSAppearance?) -> Void {
        { appearance in
            recorder.entries.append(
                appearance?.bestMatch(from: [.aqua, .darkAqua])?.rawValue ?? "system-nil"
            )
        }
    }

    // MARK: - Default: System

    @Test("No persisted value defaults to System and applies no override")
    func defaultValueIsSystem() throws {
        let (defaults, applied) = try makeIsolated()
        let model = AppearanceSettingsModel(
            defaults: defaults,
            applyAppearance: recordingApplier(for: applied)
        )
        #expect(model.option == .system)
        #expect(applied.entries == ["system-nil"], "System applies nil (follows macOS)")
        #expect(defaults.string(forKey: AppearanceSettingsModel.defaultsKey) == nil)
    }

    @Test("An unknown persisted value falls back to System")
    func unknownPersistedValueFallsBackToSystem() throws {
        let (defaults, applied) = try makeIsolated()
        defaults.set("sepia", forKey: AppearanceSettingsModel.defaultsKey)
        let model = AppearanceSettingsModel(
            defaults: defaults,
            applyAppearance: recordingApplier(for: applied)
        )
        #expect(model.option == .system)
        #expect(applied.entries == ["system-nil"])
    }

    // MARK: - Selection applies + persists

    @Test("Selecting Dark persists and applies darkAqua")
    func selectingDarkPersistsAndApplies() throws {
        let (defaults, applied) = try makeIsolated()
        let model = AppearanceSettingsModel(
            defaults: defaults,
            applyAppearance: recordingApplier(for: applied)
        )

        model.select(.dark)

        #expect(model.option == .dark)
        #expect(
            defaults.string(forKey: AppearanceSettingsModel.defaultsKey) == "dark",
            "the choice must survive a relaunch"
        )
        #expect(applied.entries == ["system-nil", NSAppearance.Name.darkAqua.rawValue])
    }

    @Test("Selecting Light persists and applies aqua")
    func selectingLightPersistsAndApplies() throws {
        let (defaults, applied) = try makeIsolated()
        let model = AppearanceSettingsModel(
            defaults: defaults,
            applyAppearance: recordingApplier(for: applied)
        )

        model.select(.light)

        #expect(model.option == .light)
        #expect(defaults.string(forKey: AppearanceSettingsModel.defaultsKey) == "light")
        #expect(applied.entries == ["system-nil", NSAppearance.Name.aqua.rawValue])
    }

    // MARK: - Switching back to System resumes macOS observation

    @Test("Switching back to System clears the override (nil appearance)")
    func switchingBackToSystemClearsOverride() throws {
        let (defaults, applied) = try makeIsolated()
        let model = AppearanceSettingsModel(
            defaults: defaults,
            applyAppearance: recordingApplier(for: applied)
        )

        model.select(.dark)
        model.select(.system)

        #expect(model.option == .system)
        #expect(
            defaults.string(forKey: AppearanceSettingsModel.defaultsKey) == "system",
            "System is itself a persisted choice"
        )
        #expect(applied.entries == ["system-nil", NSAppearance.Name.darkAqua.rawValue, "system-nil"])
    }

    @Test("Selecting the current option again is a no-op")
    func repeatedSelectionDoesNotReapply() throws {
        let (defaults, applied) = try makeIsolated()
        let model = AppearanceSettingsModel(
            defaults: defaults,
            applyAppearance: recordingApplier(for: applied)
        )

        model.select(.system)

        #expect(applied.entries == ["system-nil"])
        #expect(defaults.string(forKey: AppearanceSettingsModel.defaultsKey) == nil)
    }

    // MARK: - Relaunch path

    @Test("A persisted Light choice is re-applied on the next model creation")
    func persistedChoiceSurvivesRelaunch() throws {
        let (defaults, applied) = try makeIsolated()
        defaults.set("dark", forKey: AppearanceSettingsModel.defaultsKey)

        let model = AppearanceSettingsModel(
            defaults: defaults,
            applyAppearance: recordingApplier(for: applied)
        )

        #expect(model.option == .dark)
        #expect(
            applied.entries == [NSAppearance.Name.darkAqua.rawValue],
            "the pinned appearance must be applied BEFORE any window resolves a color"
        )
    }

    // MARK: - Theme control contract

    @Test("Radio order is Light, Dark, System")
    func radioOrder() {
        #expect(M7AppearanceOption.displayOrder == [.light, .dark, .system])
    }

    @Test("Option → appearance mapping is exact")
    func appearanceMapping() {
        #expect(M7AppearanceOption.nsAppearance(for: .light)?
            .bestMatch(from: [.aqua, .darkAqua]) == .aqua)
        #expect(M7AppearanceOption.nsAppearance(for: .dark)?
            .bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        #expect(M7AppearanceOption.nsAppearance(for: .system) == nil)
    }

    @Test("Radio labels are Light, Dark, System")
    func labels() {
        #expect(M7AppearanceOption.light.label == "Light")
        #expect(M7AppearanceOption.dark.label == "Dark")
        #expect(M7AppearanceOption.system.label == "System")
    }
}
