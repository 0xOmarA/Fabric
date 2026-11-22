import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Generates a two-frame solid-colour GIF in the row's private folder.
func writeGIF(to url: URL) throws {
    guard
        let context = CGContext(
            data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 2, nil)
    else {
        throw CocoaError(.fileWriteUnknown)
    }

    let delay = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary
    for color in [CGColor(red: 1, green: 0, blue: 0, alpha: 1), CGColor(red: 0, green: 0, blue: 1, alpha: 1)] {
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        guard let image = context.makeImage() else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, delay)
    }
    guard CGImageDestinationFinalize(destination) else {
        throw CocoaError(.fileWriteUnknown)
    }
}

guard let output = CommandLine.arguments.dropFirst().first else {
    throw CocoaError(.fileWriteUnknown)
}
try writeGIF(to: URL(fileURLWithPath: output))
