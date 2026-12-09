import SwiftUI

// MARK: - Settings panel (feat/sidebar-appearance-settings)
//
// TEMPORARY in-app panel that replaces the sidebar navigation while open
// (same 190 pt column, same window-background surface). Scope: Appearance
// with ONE Theme control (native radio group, Light / Dark / System).
//
// Panel structure follows the sidebar rhythm (see `SidebarView`): the
// section content shares the 20 pt horizontal inset — the left edges of
// the SETTINGS title, the APPEARANCE header and the Theme control line up
// exactly; the native radio options indent slightly (8 pt) below Theme.
// Colors are the M7 tokens only; the icon controls use the shared compact
// `M7IconButton` (hover / pressed / focus feedback, identical hit area).
//
// Closing restores the navigation EXACTLY as it was: the navigation stays
// mounted underneath the panel (opacity-hidden), so its scroll position,
// disclosure states and selection are untouched — and the right-hand
// playlist, table selection and Playbar are never re-rendered at all
// (they are sibling subtrees of `ContentView`).

@MainActor
final class SettingsPanelState: ObservableObject {
    /// Session-scoped presentation flag — deliberately NOT persisted: the
    /// panel is a temporary overlay, every launch starts on the navigation.
    @Published var isPresented = false
}

struct SettingsPanelView: View {
    /// The ONE appearance preference owner (applies + persists changes).
    @ObservedObject var appearance: AppearanceSettingsModel
    /// Restores the sidebar navigation (invoked by the close button).
    let onClose: () -> Void

    var body: some View {
        // Opaque window-background fill: the panel fully covers the
        // navigation mounted beneath it (no see-through text ghosts).
        VStack(alignment: .leading, spacing: 0) {
            titleRow
            appearanceSection
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(M7Color.windowBackground)
    }

    // MARK: - Title row ("Settings" + close button)

    private var titleRow: some View {
        HStack(alignment: .top, spacing: 6) {
            Text("Settings".uppercased())
                .font(M7Type.settingsPanelTitle)
                .foregroundStyle(M7Color.textPrimary)
                .lineLimit(1)
                // Mockup detail: a hairline under the panel title that
                // matches the RENDERED WIDTH of the word — the rule is an
                // overlay on the Text itself, so it can never be wider
                // than the glyphs.
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(M7Color.rowSeparator)
                        .frame(height: 1)
                        .offset(y: 6)
                }
            Spacer(minLength: 0)
            // Upper-right corner close control (plain xmark symbol).
            closeButton
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        // Gap UNDERLINE → APPEARANCE: 24 pt row padding (the rule sits
        // ~6 pt below the text, so the visual gap is ~18 pt; previously
        // 16 pt padding ≈ 10 pt visual gap — raised by ~8 pt per the
        // spacing review).
        .padding(.bottom, 24)
    }

    private var closeButton: some View {
        M7IconButton(
            systemImage: "xmark",
            accessibilityDescription: "Close Settings",
            helpText: "Close Settings",
            action: onClose
        )
    }

    // MARK: - Appearance section (one Theme control)

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Appearance".uppercased())
                .font(M7Type.sidebarSectionTitle)
                .foregroundStyle(M7Color.textPrimary)
                .lineLimit(1)
                .padding(.bottom, 16)

            // Control label on the SHARED content left edge (20 pt, like
            // SETTINGS and APPEARANCE)…
            Text("Theme")
                .font(M7Type.sidebarEntry)
                .foregroundStyle(M7Color.textPrimary)
                // Gap Theme → Light: 12 pt total. The first radio option
                // carries 3 pt top padding (see below), so 9 pt here +
                // 3 pt there = 12 pt.
                .padding(.bottom, 9)

            // …and the native radio group slightly indented below it.
            // `labelsHidden` removes the picker's own visible label
            // (Theme is rendered above); "Theme" stays the group's
            // ACCESSIBLE label for VoiceOver.
            //
            // Final spacing pass: each option label carries 3 pt vertical
            // padding — ≈ +6 pt between adjacent options (Light↔Dark,
            // Dark↔System). The Picker itself is untouched: native radio
            // buttons, arrow-key navigation and the accessibility group
            // label all stay exactly as they are.
            Picker("Theme", selection: themeSelection) {
                ForEach(M7AppearanceOption.displayOrder, id: \.self) { option in
                    Text(option.label)
                        .padding(.vertical, 3)
                        .tag(option)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .font(M7Type.sidebarEntry)
            .foregroundStyle(M7Color.textPrimary)
            .accessibilityLabel("Theme")
            .padding(.leading, 8)
        }
        .padding(.horizontal, 20)
    }

    /// Selection binding onto the preference model (persist + apply on
    /// every change, immediate app-wide effect).
    private var themeSelection: Binding<M7AppearanceOption> {
        Binding(
            get: { appearance.option },
            set: { appearance.select($0) }
        )
    }
}
