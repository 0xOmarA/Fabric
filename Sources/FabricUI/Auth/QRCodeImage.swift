internal import AppKit
internal import FabricComponents
internal import Foundation

/// Access to the kit's exact-byte encoder for the existing verification round-trip tests.
enum QRCodeImage {
    /// Encodes the payload through the same implementation the verification sheet draws.
    static func image(for payload: Data) -> NSImage? {
        FabricComponents.QRCodeImage.image(for: payload)
    }
}
