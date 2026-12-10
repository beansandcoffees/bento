import AppKit
import CoreText
import SwiftUI

// MARK: - M7 Build 1 design tokens (FigCraft specifications)
//
// Central, single-source design system for the M7 visual refresh:
//
// 1. SURFACES — Light and Dark window/content/playbar colors from the
//    FigCraft sheets (Light Mode / Dark Mode). Every color is a DYNAMIC
//    AppKit color resolved by the current appearance, so Light/Dark follow
//    the system automatically; there is no in-app appearance switcher.
// 2. TYPOGRAPHY — IBM Plex Mono bundled with the app (Regular + Medium
//    under the accompanying OFL license in `Sources/bento/Fonts`). The
//    fonts are registered ONCE per process against the BUNDLED files, so
//    the rendered type never depends on system-installed copies. A future
//    weight is added by dropping the file into `Sources/bento/Fonts`, one
//    entry in `bundledFontResources` and one PostScript constant here.
// 3. BRANDING — the bentō wordmark is loaded from the bundled SVGs
//    (vector, rendered by AppKit's SVG engine) and the displayed version
//    string is read from `CFBundleShortVersionString` with a "v" prefix.
//
// All exact values (hex colors, point sizes) come from the FigCraft
// specification sheets; nothing here was measured off pixels. Where the
// spec is silent the code keeps the PREVIOUS native style — those spots
// are marked with a "FigCraft: unspecified" note and must not be silently
// extended.

// MARK: Colors

/// FigCraft Light/Dark palette as appearance-dynamic SwiftUI colors.
enum M7Color {

    /// Window background: Light "Mate Ivory" #FBFAF6, Dark "Warm Graphite" #302F2B.
    static let windowBackground = dynamic(
        light: Color(hex: 0xFBFAF6),
        dark: Color(hex: 0x302F2B)
    )

    /// Content/playbar card surface ("Foreground"): Light "Pale Ivory"
    /// #F8F6F1, Dark "Mate Graphite" #43423E.
    static let surface = dynamic(
        light: Color(hex: 0xF8F6F1),
        dark: Color(hex: 0x43423E)
    )

    /// "Font & symbols": Light "Warm Graphite" #302F2B, Dark "Mate Ivory" #FBFAF6.
    static let textPrimary = dynamic(
        light: Color(hex: 0x302F2B),
        dark: Color(hex: 0xFBFAF6)
    )

    /// "Accents": "Burnt Vermilion" #D36B3D (same in Light and Dark).
    static let accent = Color(hex: 0xD36B3D)

    /// feat/playlist-emoji: darker Burnt Vermilion for the shared playlist
    /// dialog's SOLID primary action fill ("Create"/"Save") with a LIGHT
    /// label in both modes. The plain #D36B3D with a #FFFFFF label reaches
    /// only ≈ 3.55:1 contrast — below the 4.5:1 WCAG AA requirement at the
    /// dialog's 14 pt Plex Mono Regular label size — so this scoped shade
    /// (≈ 82 % of the accent, same hue family) is used ONLY for these
    /// primary actions: ≈ 5.0:1 with a #FFFFFF label in Light AND Dark.
    static let primaryActionFill = Color(hex: 0xAD5832)

    /// "Music Controls Buttons — Background": Light Warm Graphite 12 %,
    /// Dark Warm Graphite #302F2B (solid, darker than the card surface).
    static let controlButtonFill = dynamic(
        light: Color(hex: 0x302F2B).opacity(0.12),
        dark: Color(hex: 0x302F2B)
    )

    /// "Music Controls Buttons — Symbol": Light Warm Graphite #302F2B,
    /// Dark Mate Ivory #FBFAF6.
    static let controlButtonSymbol = dynamic(
        light: Color(hex: 0x302F2B),
        dark: Color(hex: 0xFBFAF6)
    )

    /// "Album Cover Empty — Background": Light Warm Graphite 20 %,
    /// Dark Mate Ivory 20 %.
    static let albumCoverFill = dynamic(
        light: Color(hex: 0x302F2B).opacity(0.2),
        dark: Color(hex: 0xFBFAF6).opacity(0.2)
    )

    /// "Album Cover Empty — Symbol": Light Warm Graphite 50 %,
    /// Dark Mate Ivory 50 %.
    static let albumCoverSymbol = dynamic(
        light: Color(hex: 0x302F2B).opacity(0.5),
        dark: Color(hex: 0xFBFAF6).opacity(0.5)
    )

    // FigCraft: unspecified → intentionally NOT themed (kept native):
    // separator colors, secondary text, selection fills (the native accent
    // tint mechanism is used; the documented Hover colors are explicitly
    // NOT used as selection fills).

    private static func dynamic(light: Color, dark: Color) -> Color {
        let nsColor = NSColor(name: NSColor.Name("M7DynamicColor")) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return isDark ? nsColorFromSwiftUI(dark) : nsColorFromSwiftUI(light)
        }
        return Color(nsColor: nsColor)
    }

    private static func nsColorFromSwiftUI(_ color: Color) -> NSColor {
        NSColor(color)
    }
}

// MARK: Typography

/// The bundled UI typeface and the FigCraft semantic type scale.
///
/// Styles are addressed by the PostScript names of the BUNDLED faces
/// (`IBMPlexMono-Regular` / `IBMPlexMono-Medium`), which CoreText resolves
/// against the process-registered bundle fonts — a system-installed IBM
/// Plex Mono is never consulted for these styles.
enum M7Type {

    static let fontRegularPostScriptName = "IBMPlexMono-Regular"
    static let fontMediumPostScriptName = "IBMPlexMono-Medium"

    // --- FigCraft Fonts sheet (sizes in pt) ---------------------------------

    /// Sidebar "Title": 12 pt, Medium, Uppercase (uppercase applied by `Text`).
    static var sidebarSectionTitle: Font { medium(12) }

    /// Sidebar "Entry": 13 pt, Regular. (M7 iteration 2: raised from the
    /// documented 12 pt per product decision — "try 13 pt for sidebar
    /// entries".)
    static var sidebarEntry: Font { regular(13) }

    /// Content header "Title": 60 pt, Medium.
    static var headerTitle: Font { medium(60) }

    /// "Meta Infos": 12 pt, Regular.
    static var metaInfo: Font { regular(12) }

    /// Playbar "Area Titles" (Current Song / Music Controls): first playbar
    /// layout pass — IBM Plex Mono Regular at 12 pt (was 12 pt Medium; the
    /// Regular face keeps the titles lighter above the card surface).
    static var playbarAreaTitle: Font { regular(12) }

    /// Playbar/list "Song": 12 pt, Regular.
    static var song: Font { regular(12) }

    /// Playbar "Button Labels": M7 iteration 4 — 12 pt Regular (Medium
    /// intentionally dropped; headings stay Medium).
    static var playbarButtonLabel: Font { regular(12) }

    /// Settings panel heading (feat/sidebar-appearance-settings): 20 pt,
    /// Medium — the compact 190 pt sidebar column cannot carry the 60 pt
    /// content-header scale, and the panel title must not be a native
    /// system font. Same bundled IBM Plex Mono Medium as every other
    /// heading (mockup evidence: prominent panel title over the narrow
    /// column).
    static var settingsPanelTitle: Font { medium(20) }

    /// Version note under the wordmark: 10 pt Regular (M7 final product
    /// decision).
    static var versionNote: Font { regular(10) }

    // "Playlist › List Header" (9 pt, Regular) is deliberately NOT applied:
    // the native `Table` header row keeps its native styling in Build 1.

    static func regular(_ size: CGFloat) -> Font {
        .custom(fontRegularPostScriptName, size: size)
    }

    static func medium(_ size: CGFloat) -> Font {
        .custom(fontMediumPostScriptName, size: size)
    }
}

// MARK: Initial window metrics (M7 iteration 2)

extension M7Theme {

    /// Initial window size used ONLY when no saved window geometry exists
    /// (documented "Main Window 1149x865 px" as the starting value in
    /// logical points). Applied via `Window.defaultSize`; a saved geometry
    /// (bentō restores the last frame across relaunches) always wins, and
    /// `M7WindowFit` clamps the frame into the available display when the
    /// screen is smaller.
    static let initialWindowSize = CGSize(width: 1149, height: 865)
}

extension M7Color {

    /// The shared, subtle Vermilion selection fill (sidebar pill AND table
    /// row selection): Burnt Vermilion #D36B3D at 22 % over the surface.
    /// Selected table text stays in the normal Light/Dark foreground.
    static let selectionFill = Color(hex: 0xD36B3D).opacity(0.22)

    /// The same fill as an AppKit color, for the row-view layer painting
    /// (the SwiftUI `Color`→`NSColor` conversion is not reliably lossless
    /// for opacity, so the AppKit value is derived from the same hex).
    static let selectionFillCG = NSColor(
        srgbRed: CGFloat((0xD36B3D >> 16) & 0xFF) / 255,
        green: CGFloat((0xD36B3D >> 8) & 0xFF) / 255,
        blue: CGFloat(0xD36B3D & 0xFF) / 255,
        alpha: 0.22
    )

    /// The library card surface ("Foreground": #F8F6F1 / #43423E) as an
    /// AppKit color, for the opaque sticky table header. Resolves the
    /// active appearance; the same hex values as `M7Color.surface`.
    static let surfaceCG = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return NSColor(
            srgbRed: CGFloat((dark ? 0x43423E : 0xF8F6F1) >> 16 & 0xFF) / 255,
            green: CGFloat((dark ? 0x43423E : 0xF8F6F1) >> 8 & 0xFF) / 255,
            blue: CGFloat((dark ? 0x43423E : 0xF8F6F1) & 0xFF) / 255,
            alpha: 1
        )
    }

    /// Subtle table row rule: 10 % of the Font & symbols color (Light Warm
    /// Graphite / Dark Mate Ivory). Drawn by SWIFTUI (cell rules + the
    /// decorative pattern below the last row) instead of the native table
    /// grid, so the rules stay stable across selection and focus changes.
    static let rowSeparator = dynamic(
        light: Color(hex: 0x302F2B).opacity(0.1),
        dark: Color(hex: 0xFBFAF6).opacity(0.1)
    )

    // Icon buttons (Settings gear + close): hover/pressed fills derived
    // from the Font & symbols color — the same derivation pattern as the
    // album-cover tokens (12 % / 20 %), visible on BOTH surfaces the
    // buttons sit on (window background and card surface) in Light and
    // Dark. Panel-only tokens; no other control uses them.
    static let iconButtonHoverFill = dynamic(
        light: Color(hex: 0x302F2B).opacity(0.12),
        dark: Color(hex: 0xFBFAF6).opacity(0.12)
    )
    static let iconButtonPressedFill = dynamic(
        light: Color(hex: 0x302F2B).opacity(0.2),
        dark: Color(hex: 0xFBFAF6).opacity(0.2)
    )

    /// The same row rule as an AppKit color for the row-layer hairline
    /// (dynamic by active appearance; same values as `rowSeparator`).
    public static let rowSeparatorCG = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let base: UInt32 = dark ? 0xFBFAF6 : 0x302F2B
        return NSColor(
            srgbRed: CGFloat((base >> 16) & 0xFF) / 255,
            green: CGFloat((base >> 8) & 0xFF) / 255,
            blue: CGFloat(base & 0xFF) / 255,
            alpha: 0.1
        )
    }
}

// MARK: - M7 iteration 4: shared layout reference

/// Single source of truth for the outer spacing of the main window so the
/// sidebar footer and the player card share ONE bottom reference (the
/// library panel's height must not control the footer position).
enum M7Layout {

    /// Top inset leaving room for the traffic lights (hidden title bar).
    static let windowTopInset: CGFloat = 34

    /// Shared bottom inset: player card bottom AND sidebar footer bottom
    /// sit this many points above the window bottom edge.
    static let windowBottomInset: CGFloat = 32

    /// Outer horizontal window margins (left sidebar edge, right content
    /// edge) — review value.
    static let outerMargin: CGFloat = 24

    /// Gap between the sidebar column and the library card — review value.
    static let sidebarLibraryGap: CGFloat = 24

    /// Gap between the library card and the player heading group — review
    /// value (first playbar layout pass: 20 → 28 pt, the track list keeps
    /// the remaining height).
    static let libraryPlayerGap: CGFloat = 28

    /// Target table row pitch (populated row height incl. spacing). The
    /// pitch is enforced by the CELL content (minHeight), because SwiftUI
    /// `Table` derives the actual row height from the cell content and
    /// overrides AppKit's `rowHeight` — this value is the one true pitch
    /// used by the cells AND the decorative rule rhythm below the last row.
    /// M8 refinement: 42 → 50 pt so the 36 pt cover artwork breathes (7 pt
    /// each side) and the rows share the header band's 50 pt rhythm exactly.
    static let tableRowPitch: CGFloat = 50

    /// Sticky header band height: approximately one track row (the rows
    /// render at ~50 pt; the header band matches that rhythm so the header
    /// reads as its own row above the list).
    static let tableHeaderHeight: CGFloat = 50

    /// Horizontal position of the playback indicator, expressed as a shift
    /// from the leading column's center. The leading column is 34 pt wide,
    /// so the icon center sits at 17 + 8 = 25 pt from the table's left edge
    /// (since the M8 track-number column was added BEFORE it, the absolute
    /// distance from the table's left edge grew by that column's width —
    /// the offset itself stays relative to the column and is unchanged).
    /// Exactly +12 pt from the original centered position (13 pt) and
    /// +5 pt from the +7 pt review build (20 pt). All indicator states
    /// (playing / paused / loading) share ONE center — the offset is
    /// applied at the shared call site. The column pair was resized
    /// 26/24 → 34/16 (SAME 50 pt total, so the Title column keeps its
    /// exact position): the widest glyph (playing, ≈14.5 pt) fits with
    /// ≈1.75 pt margin, and the checkmark (≈8.5 pt) and availability
    /// warning (≈13.5 pt) both fit the 16 pt status column.
    static let trackIndicatorOffset: CGFloat = 8

    /// Cover column geometry (M8 track-list columns, refinement pass): the
    /// square artwork is 36 pt (7 pt breathing room each side inside the
    /// 50 pt row pitch; 108 px are needed @3x Retina, so the row thumbnails
    /// decode bounded at 120 px — see `TrackArtworkCache`), the column gives
    /// it 48 pt (≈6 pt insets, aiming for ≈12 pt of visible space between
    /// the cover edge and the title text incl. the native cell inset), and
    /// the radius stays proportionally smaller than the playbar's 5 pt at
    /// 52–68 pt.
    static let trackCoverSize: CGFloat = 36
    static let trackCoverCornerRadius: CGFloat = 4
    static let trackCoverColumnWidth: CGFloat = 48

    /// Track-number column: compact 34 pt start (matching the indicator
    /// column), allowed to grow to 44 pt for 5-digit list positions without
    /// competing for surplus width (the flexible text columns keep it).
    static let trackNumberColumnMin: CGFloat = 34
    static let trackNumberColumnMax: CGFloat = 44

    /// Refinement pass: the row numbers sit slightly right of their column
    /// center. The SAME shift applies to the centered “#” header title (the
    /// header view draws it on the identical horizontal axis), so the header
    /// stays aligned with the number cells for every digit count. Drawing
    /// shift only — it never changes layout or column geometry.
    static let trackNumberShift: CGFloat = 6

    /// Header draw offset for Artist/Album/Duration: the cell text starts at
    /// SwiftUI's internal cell-content inset (not in our source; ≈2 pt), so
    /// the header must draw at the SAME offset to sit flush with the values
    /// below. The old hardcoded `+4` overhung every value. Start value —
    /// visually tunable.
    static let tableHeaderTextInset: CGFloat = 2

    /// Leading padding of the Title CELL text: the Title header stays at its
    /// historical `minX + 4`, so the text is padded to that same axis. This
    /// widens the visible cover→title gap by the padding amount. Padding
    /// (not offset) so the truncation boundary moves with the text and long
    /// titles always truncate INSIDE their cell. Start value — visually
    /// tunable; keep it = 4 − tableHeaderTextInset while the Title header
    /// stays at +4.
    static let trackTitleTextInset: CGFloat = 2

    /// M7 final: wordmark width in the sidebar footer (raised from the
    /// documented 62 px starting width per product decision; the SVG
    /// aspect ratio is preserved).
    static let wordmarkWidth: CGFloat = 72
}

// MARK: Font registration + branding assets

/// Central registration of the bundled fonts and access to the branding
/// assets. Called exactly once from `BentoApp.init` before the scene builds;
/// registration is idempotent (an "already registered" status is tolerated).
enum M7Theme {

    /// The SwiftPM-generated resource bundle (`bento_bento.bundle`), which
    /// carries the `Fonts/` and `Branding/` subdirectories.
    static let resourceBundle = Bundle.module

    /// Bundled font files: (resource name, subdirectory) pairs. Adding a
    /// future weight = drop the file into `Sources/bento/Fonts` + one entry
    /// here + one PostScript constant in `M7Type`.
    private static let bundledFontResources: [(name: String, subdirectory: String)] = [
        ("IBMPlexMono-Regular", "Fonts"),
        ("IBMPlexMono-Medium", "Fonts")
    ]

    /// Registers every bundled font file for the lifetime of the process.
    /// Returns false only when a font file could NOT be registered for a
    /// reason other than being already registered (e.g. a missing resource);
    /// SwiftUI's `.custom` then falls back to the system font, so a false
    /// return never crashes — but the font tests will fail loudly.
    @discardableResult
    static func registerBundledFonts() -> Bool {
        var success = true
        for url in bundledFontURLs() {
            var error: Unmanaged<CFError>?
            let registered = CTFontManagerRegisterFontsForURL(
                url as CFURL, .process, &error
            )
            if !registered {
                if let cfError = error?.takeRetainedValue(),
                   CFErrorGetCode(cfError) == 105 { // kCTFontManagerErrorAlreadyRegistered
                    continue // idempotent re-run of the same bundle
                }
                success = false
            }
        }
        return success
    }

    /// File URLs of the bundled font files (verified present by the tests).
    static func bundledFontURLs() -> [URL] {
        bundledFontResources.compactMap { resource in
            bundleResourceURL(
                name: resource.name, extension: "ttf",
                subdirectory: resource.subdirectory
            )
        }
    }

    /// The file URL backing a registered font, used by the tests to prove
    /// that the resolved font comes from the BUNDLE (not a system install).
    static func bundledFontFileURL(postScriptName: String) -> URL? {
        let descriptor = CTFontDescriptorCreateWithNameAndSize(postScriptName as CFString, 0)
        let font = CTFontCreateWithFontDescriptor(descriptor, 0, nil)
        return CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL
    }

    /// The displayed version string: "v" + `CFBundleShortVersionString`.
    /// Falls back to the build-script version constant when no bundle
    /// metadata is present (e.g. plain `swift run` without an app bundle).
    static var displayVersion: String {
        let version = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? "0.1.0"
        return "v" + version
    }

    /// The bentō wordmark from the bundled SVG (vector). `dark` selects the
    /// supplied Light/Dark variant (fill colors are baked into the files).
    static func wordmarkImage(dark: Bool) -> NSImage? {
        let name = dark ? "bento-wordmark-dark" : "bento-wordmark-light"
        guard let url = bundleResourceURL(
            name: name, extension: "svg", subdirectory: "Branding"
        ) else { return nil }
        return NSImage(contentsOf: url)
    }

    /// Bundled SVG aspect ratio (width / height) — the SVG viewBox is
    /// 399.928 × 83.533; derived so the 62 pt start width scales correctly.
    static let wordmarkAspectRatio: CGFloat = 399.928 / 83.533

    /// Subdirectory-tolerant lookup: `.copy` normally preserves the
    /// `Fonts/`/`Branding/` subdirectories in the resource bundle, but the
    /// fallback also finds the files when a packaging step flattens them.
    private static func bundleResourceURL(
        name: String, extension ext: String, subdirectory: String
    ) -> URL? {
        resourceBundle.url(
            forResource: name, withExtension: ext, subdirectory: subdirectory
        ) ?? resourceBundle.url(forResource: name, withExtension: ext)
    }
}

// MARK: Hex convenience

private extension Color {
    /// 0xRRGGBB → Color in the sRGB space.
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}
