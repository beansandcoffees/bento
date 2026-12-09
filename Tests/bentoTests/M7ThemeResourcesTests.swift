import Foundation
import CoreText
import Testing
@testable import bento

/// M7 Build 1: the bundled IBM Plex Mono fonts and wordmark assets are
/// actually present in the SwiftPM resource bundle, register cleanly for
/// the process, and resolve to files INSIDE the bundle — the UI type must
/// never depend on system-installed font copies.
@Suite("M7ThemeResources")
struct M7ThemeResourcesTests {

    // MARK: - Bundled fonts

    @Test("M7: bundled IBM Plex Mono Regular + Medium exist in the resource bundle")
    func bundledFontFilesExist() throws {
        let urls = M7Theme.bundledFontURLs()
        #expect(urls.count == 2)
        let names = Set(urls.map(\.lastPathComponent))
        #expect(names == Set(["IBMPlexMono-Regular.ttf", "IBMPlexMono-Medium.ttf"]))
    }

    @Test("M7: bundled fonts register for the process (idempotent)")
    func registrationSucceeds() {
        #expect(M7Theme.registerBundledFonts())
        // Second run must stay successful ("already registered" tolerated).
        #expect(M7Theme.registerBundledFonts())
    }

    @Test("M7: resolved PostScript names map to files INSIDE the bundle")
    func resolvedFontsAreBundledCopies() throws {
        M7Theme.registerBundledFonts()
        let bundlePath = try #require(
            M7Theme.resourceBundle.bundleURL.standardizedFileURL.path
        )
        for postScriptName in [M7Type.fontRegularPostScriptName, M7Type.fontMediumPostScriptName] {
            let fileURL = try #require(
                M7Theme.bundledFontFileURL(postScriptName: postScriptName)
            )
            let filePath = fileURL.standardizedFileURL.path
            // The backing file must live inside the resource bundle
            // (bento_bento.bundle), never in a system font directory.
            #expect(filePath.hasPrefix(bundlePath))
        }
    }

    // MARK: - Branding assets

    @Test("M7: wordmark SVGs exist and load as vector images")
    func wordmarkAssetsLoad() {
        #expect(M7Theme.wordmarkImage(dark: false) != nil)
        #expect(M7Theme.wordmarkImage(dark: true) != nil)
    }

    @Test("M7: wordmark aspect ratio matches the SVG viewBox")
    func wordmarkAspectRatio() {
        #expect(abs(M7Theme.wordmarkAspectRatio - 4.7876) < 0.001)
    }

    @Test("M7: display version is prefixed and non-empty")
    func displayVersion() {
        let version = M7Theme.displayVersion
        #expect(version.hasPrefix("v"))
        #expect(version.count > 1)
    }
}
