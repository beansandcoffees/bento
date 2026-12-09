import AppKit
import Foundation
import Testing
@testable import bento

/// Header title contrast after theme switches (feat/sidebar-appearance-
/// settings). The header cells' attributed strings carry a foreground
/// color that SwiftUI resolved ONCE at capture time; before the fix the
/// STALE resolved color kept rendering after Light → Dark → Light —
/// nearly-white labels on the pale ivory header.
///
/// Verified isolated fixture: an offscreen bitmap renders the themed
/// header (`M7TableHeaderView`) under FORCED appearances with a stale,
/// dark-session-captured (white) title color. The draw must re-resolve
/// the title color per active appearance — proven by sampling pixel
/// luminance: dark text must appear in Light, light text in Dark.
/// Layout (frame, fonts, column rects) is never touched.
@Suite("M7HeaderContrast")
@MainActor
struct M7HeaderContrastTests {

    private let headerWidth: CGFloat = 120
    private let headerHeight: CGFloat = 50

    /// Simulates the capture state after a Dark session: a RESOLVED
    /// near-white foreground baked into the cell's attributed string.
    private func makeTableWithStaleTitle() -> NSTableView {
        let table = NSTableView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title"))
        column.title = "Title"
        table.addTableColumn(column)
        let cell = M7TableHeaderCell()
        cell.attributedStringValue = NSAttributedString(
            string: "Title",
            attributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.white
            ]
        )
        table.tableColumns[0].headerCell = cell
        let header = M7TableHeaderView()
        header.frame = NSRect(x: 0, y: 0, width: headerWidth, height: headerHeight)
        table.headerView = header
        return table
    }

    /// Renders the themed header of the fixture into an offscreen bitmap
    /// with the GIVEN appearance forced as the current drawing appearance.
    private func renderHeader(
        of table: NSTableView, appearanceName: NSAppearance.Name
    ) throws -> NSBitmapImageRep {
        let appearance = try #require(NSAppearance(named: appearanceName))
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(headerWidth), pixelsHigh: Int(headerHeight),
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.current = context
        appearance.performAsCurrentDrawingAppearance {
            table.headerView?.draw(
                NSRect(x: 0, y: 0, width: headerWidth, height: headerHeight)
            )
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    private func luminances(of rep: NSBitmapImageRep) throws -> (min: CGFloat, max: CGFloat) {
        var minLuminance = CGFloat(1)
        var maxLuminance = CGFloat(0)
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let color = rep.colorAt(x: x, y: y) else { continue }
                let luminance = color.brightnessComponent
                minLuminance = min(minLuminance, luminance)
                maxLuminance = max(maxLuminance, luminance)
            }
        }
        return (minLuminance, maxLuminance)
    }

    @Test("Stale captured color: Light renders DARK title text (contrast restored)")
    func lightHeaderHasDarkText() throws {
        let table = makeTableWithStaleTitle()
        let rep = try renderHeader(of: table, appearanceName: .aqua)
        let luminance = try luminances(of: rep)
        // Pale ivory background sits near 0.96; a dark secondary-label
        // title must pull the minimum well below it. The BUG renders all
        // pixels at the stale near-white level (min ≈ 0.96).
        #expect(
            luminance.min < 0.55,
            "Light header must contain dark title pixels (min luminance \(luminance.min))"
        )
    }

    @Test("Stale captured color: Dark renders LIGHT title text")
    func darkHeaderHasLightText() throws {
        let table = makeTableWithStaleTitle()
        let rep = try renderHeader(of: table, appearanceName: .darkAqua)
        let luminance = try luminances(of: rep)
        // Dark graphite background sits near 0.26; a light secondary-label
        // title must lift the maximum well above it.
        #expect(
            luminance.max > 0.6,
            "Dark header must contain light title pixels (max luminance \(luminance.max))"
        )
    }

    @Test("Light → Dark → Light round trip: contrast follows each appearance")
    func roundTripRefreshesContrast() throws {
        let table = makeTableWithStaleTitle()
        let light = try luminances(of: renderHeader(of: table, appearanceName: .aqua))
        let dark = try luminances(of: renderHeader(of: table, appearanceName: .darkAqua))
        let lightAgain = try luminances(of: renderHeader(of: table, appearanceName: .aqua))
        // The SAME (stale-colored) fixture must produce DARK text in light
        // mode BOTH times and LIGHT text in dark mode — i.e. the draw
        // re-resolves every time, no remembered color anywhere.
        #expect(light.min < 0.55)
        #expect(dark.max > 0.6)
        #expect(lightAgain.min < 0.55)
    }

    @Test("Re-coloring keeps every attribute except the foreground")
    func recolorKeepsFontAndOthers() throws {
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        let original = NSMutableAttributedString(
            string: "Duration",
            attributes: [.font: font, .foregroundColor: NSColor.white]
        )
        original.addAttribute(
            .paragraphStyle,
            value: NSMutableParagraphStyle(),
            range: NSRange(location: 0, length: original.length)
        )
        let recolored = M7TableSurfaceController.appearanceIndependentTitle(from: original)

        #expect(recolored.string == "Duration")
        #expect(
            (recolored.attribute(.font, at: 0, effectiveRange: nil) as? NSFont) == font,
            "the font must stay the system one (no layout change)"
        )
        #expect(
            recolored.attribute(.paragraphStyle, at: 0, effectiveRange: nil) != nil,
            "other attributes are preserved"
        )
        let color = try #require(
            recolored.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        )
        #expect(
            color != NSColor.white,
            "the stale resolved foreground is replaced by a dynamic color"
        )
    }
}
