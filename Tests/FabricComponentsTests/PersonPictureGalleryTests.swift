import AppKit
import FabricComponents
import FabricCore
import Foundation
import Testing

/// Offscreen checks of person-picture geometry, fallback, accessibility and request reuse.
@MainActor
struct PersonPictureGalleryTests {
    /// Existing C28 placement sizes plus the narrow and capped profile widths.
    static let sizes: [PersonPictureSize] = [
        .avatar(14), .avatar(16), .avatar(18), .avatar(20), .avatar(24), .avatar(28), .avatar(32), .avatar(36), .avatar(40),
        .avatar(48), .avatar(60), .avatar(64), .avatar(72), .avatar(96), .avatar(100),
        .profile(availableWidth: 180), .profile(availableWidth: 400),
    ]

    /// Reuse cancels only the old account's request. The same MXC in a new account accepts only its own delivery.
    @Test func latePhotoCannotOverwriteThePictureAfterAccountSwitch() throws {
        // Arrange
        let user = try UserId("@portrait:example.org")
        let address = try MxcUri("mxc://example.org/picture")
        let oldAccount = PictureSource()
        let newAccount = PictureSource()
        let picture = PersonPicture()
        let image = try Self.solidPhoto()

        // Act
        picture.show(user, photo: address, from: oldAccount, size: .avatar(36))
        picture.show(user, photo: address, from: newAccount, size: .avatar(36))
        oldAccount.deliver?(.ready(image))
        let before = picture.state.pixels
        newAccount.deliver?(.failed)
        let failure = picture.state
        newAccount.deliver?(.ready(image))
        let after = picture.state

        // Assert
        #expect(before == nil)
        if case .failed(let failed, _) = failure {
            #expect(failed == user)
        } else {
            Issue.record("failure left the current binding loading")
        }
        #expect(after.user == user)
        #expect(after.pixels === image)
        #expect(oldAccount.cancelled == 1)
        #expect(newAccount.cancelled == 0)
        #expect(newAccount.pixels == 72)
    }

    /// A decorative portrait clears a previous VoiceOver name when a neighbouring label names the person.
    @Test func reusedDecorativePictureDoesNotRepeatThePersonsName() {
        // Arrange
        let picture = PersonPictureView(size: .avatar(36), accessibility: .labelled("Example Person"))

        // Act
        let labelled = (picture.isAccessibilityElement(), picture.accessibilityRole(), picture.accessibilityLabel())
        picture.setPictureAccessibility(.decorative)

        // Assert
        #expect(labelled.0 && labelled.1 == .image && labelled.2 == "Example Person")
        #expect(!picture.isAccessibilityElement())
        #expect(picture.accessibilityLabel() == nil)
    }

    /// Synthetic ready pixels, distinct from the neutral tile and the ID-coloured vector.
    private static func solidPhoto() throws -> CGImage {
        let bitmap = try #require(ComponentGallery.blankBitmap(pixelsWide: 8, pixelsHigh: 8))
        let graphics = try #require(NSGraphicsContext(bitmapImageRep: bitmap)).cgContext
        graphics.setFillColor(CGColor(srgbRed: 1, green: 33 / 255, blue: 0, alpha: 1))
        graphics.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        graphics.flush()
        return try #require(bitmap.cgImage)
    }

    /// Reads a rendered pixel from the gallery's RGBA bitmap without conversion through NSBitmapImageRep.colorAt.
    private static func sample(_ data: Data, offset: Int) -> Pixel {
        return Pixel(red: data[offset], green: data[offset + 1], blue: data[offset + 2], alpha: data[offset + 3])
    }

    /// A sampled 8-bit RGBA pixel. Opaque samples allow a few bytes of colour rounding.
    private struct Pixel {
        /// Premultiplied red.
        let red: UInt8
        /// Premultiplied green.
        let green: UInt8
        /// Premultiplied blue.
        let blue: UInt8
        /// Opacity.
        let alpha: UInt8

        /// Checks opacity and colour independently of the renderer.
        func matches(_ other: Pixel) -> Bool {
            alpha == other.alpha && abs(Int(red) - Int(other.red)) <= 4
                && abs(Int(green) - Int(other.green)) <= 4 && abs(Int(blue) - Int(other.blue)) <= 4
        }
    }
}

/// A controllable source that retains the delivery to model an in-flight callback racing cancellation.
@MainActor
private final class PictureSource: PersonPictureSource {
    /// How much resolution the component requested.
    var pixels: Int?
    /// Old deliveries remain callable.
    var deliver: ((PersonPictureDelivery) -> Void)?
    /// Counts requests this account had to release.
    var cancelled = 0

    /// Nothing in the cache for a new account.
    func keptPhoto(_ uri: MxcUri) -> CGImage? { nil }

    /// Records demand and returns its cancellation action.
    func requestPicture(_ uri: MxcUri, pixels: Int, deliver: @escaping (PersonPictureDelivery) -> Void) -> () -> Void {
        self.pixels = pixels
        self.deliver = deliver
        return { [weak self] in self?.cancelled += 1 }
    }

    /// The known-URI fixtures never need an address read.
    func lookupPicture(_ user: UserId, in room: RoomId?, deliver: @escaping (MxcUri?) -> Void) -> () -> Void {
        deliver(nil)
        return {}
    }
}
