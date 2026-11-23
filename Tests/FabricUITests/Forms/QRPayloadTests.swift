import AppKit
import CoreImage
import FabricComponents
import FabricCrypto
import Foundation
import Testing

@testable import FabricUI

/// Showing and scanning the verification code: the bytes that go into a QR image come back out exactly.
@MainActor
struct QRPayloadTests {
    /// A code like the one a verification flow shows, with bytes that are not valid text.
    private static func verificationBytes() throws -> [UInt8] {
        try VerificationQRCode(
            mode: .selfVerifyingTrustedMaster, flowId: "flow-with-a-longer-identifier-1234", firstKey: QRCodeKey(validating: (0..<32).map { UInt8(truncatingIfNeeded: $0 * 7 + 0x80) }),
            secondKey: QRCodeKey(validating: (0..<32).map { UInt8(255 - $0) }), sharedSecret: QRSharedSecret(validating: (0..<16).map { UInt8(truncatingIfNeeded: $0 + 0xF0) })
        ).encoded
    }

    /// The image the sheet shows for `bytes`, as a CoreImage image the detector can read.
    private static func shownImage(_ bytes: [UInt8]) throws -> CIImage {
        let image = try #require(FabricComponents.QRCodeImage.image(for: Data(bytes)))
        let data = try #require(image.tiffRepresentation)
        return try #require(CIImage(data: data))
    }

    /// The code the sheet draws is read back byte for byte, including bytes that are not text.
    @Test func shownVerificationCodeIsReadBackByteForByte() throws {
        // Arrange
        let bytes = try Self.verificationBytes()
        let image = try Self.shownImage(bytes)

        // Act
        let scanned = QRPayloadDetector.payload(in: image)

        // Assert
        #expect(bytes.contains { $0 >= 0x80 })
        #expect(scanned == bytes)
        #expect(try VerificationQRCode(decoding: try #require(scanned)).flowId == "flow-with-a-longer-identifier-1234")
    }

    /// A short payload and the longest byte-mode payloads read back too.
    @Test func shortAndLongPayloadsReadBackToo() throws {
        // Arrange
        let payloads: [[UInt8]] = [[0x00, 0xFF, 0x10], (0..<300).map { UInt8($0 % 251) }]

        // Act
        let scanned = try payloads.map { QRPayloadDetector.payload(in: try Self.shownImage($0)) }

        // Assert
        #expect(scanned.map { $0?.count } == payloads.map { $0.count })
        #expect(scanned == payloads)
    }

    /// An image with no code yields nothing.
    @Test func imageWithoutACodeYieldsNothing() {
        // Arrange
        let blank = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 200))

        // Act
        let scanned = QRPayloadDetector.payload(in: blank)

        // Assert
        #expect(scanned == nil)
    }

    /// The bit stream reader takes only byte-mode segments and refuses short or other-mode streams.
    @Test func bitStreamReaderTakesOnlyByteModeSegments() {
        // Arrange
        let byteMode: [UInt8] = [0x40, 0x2A, 0xBC, 0xD0]
        let numericMode: [UInt8] = [0x10, 0x20, 0x30]
        let truncated: [UInt8] = [0x40, 0x23]

        // Act
        let bytes = QRPayloadDetector.bytes(inDataCodewords: byteMode, version: 1)
        let refused = QRPayloadDetector.bytes(inDataCodewords: numericMode, version: 1)
        let short = QRPayloadDetector.bytes(inDataCodewords: truncated, version: 1)

        // Assert
        #expect(bytes == [0xAB, 0xCD])
        #expect(refused == nil)
        #expect(short == nil)
    }
}
