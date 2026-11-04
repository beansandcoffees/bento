import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Cheap, deterministic bitmap helpers shared between the artwork test
/// suites: solid-color CGImages and a minimal PNG encoder via ImageIO.
/// No media-generation pipeline is involved.
enum ImageFixtures {

    /// Encodes a solid-color RGBA bitmap as PNG data via ImageIO.
    static func makePNGData(width: Int, height: Int,
                            red: CGFloat = 0.2, green: CGFloat = 0.4,
                            blue: CGFloat = 0.8) -> Data? {
        guard let image = makeSolidImage(width: width, height: height,
                                         red: red, green: green, blue: blue) else { return nil }

        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            out, UTType.png.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return out as Data
    }

    /// A solid-color CGImage of arbitrary size (sizes let tests tell results
    /// apart without needing CGImage equality).
    static func makeSolidImage(width: Int, height: Int,
                               red: CGFloat, green: CGFloat, blue: CGFloat) -> CGImage? {
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
