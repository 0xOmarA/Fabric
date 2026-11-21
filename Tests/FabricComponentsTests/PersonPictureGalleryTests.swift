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

    /// Wrong fit, blank fallback, or missing loaded pixels fails in any supported role and appearance.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func picturesKeepTheirBoundsAndPaintTheCurrentState(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let user = try UserId("@portrait:example.org")
        let image = try Self.solidPhoto()
        let states: [PersonPictureState] = [
            .unknown, .generated(user), .loading(user, nil), .failed(user, nil),
            .loading(user, image), .failed(user, image), .photo(user, image),
        ]
        let skeleton = NSColor(srgbRed: 107 / 255, green: 114 / 255, blue: 128 / 255, alpha: 1)
        let photo = Pixel(red: 255, green: 33, blue: 0, alpha: 255)
        let fallbackFigure = Pixel(red: 224, green: 30, blue: 90, alpha: 255)
        let fallbackBackground = Pixel(red: 253, green: 244, blue: 247, alpha: 255)
        let skeletonPixel = Pixel(red: 107, green: 114, blue: 128, alpha: 255)

        // Act
        let pixels = try Self.sizes.flatMap { role in
            try states.map { state in
                let picture = PersonPictureView(size: role)
                picture.unknownFill = skeleton
                picture.show(state)
                let size = picture.intrinsicContentSize
                let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in picture })
                let image = try #require(bitmap.cgImage)
                let data = try #require(image.dataProvider?.data as Data?)
                try #require(image.bitsPerPixel == 32 && image.bitsPerComponent == 8 && image.alphaInfo == .premultipliedLast)
                try #require(data.count >= image.bytesPerRow * image.height)
                let inset = image.height / 8
                let centreColumn = (inset..<(image.height - inset)).map { row in
                    Self.sample(data, offset: row * image.bytesPerRow + image.width / 2 * 4)
                }
                let cornerAlpha = Self.sample(data, offset: 0).alpha
                return (role, state, size, centreColumn, cornerAlpha)
            }
        }

        // Assert
        for (role, state, size, centreColumn, cornerAlpha) in pixels {
            let expectedSide: CGFloat = switch role {
            case .avatar(let side): side
            case .profile(let width): width == 180 ? 140 : 240
            }
            #expect(size == CGSize(width: expectedSide, height: expectedSide))
            #expect(cornerAlpha == 0)
            if state.pixels != nil {
                #expect(centreColumn.allSatisfy { $0.matches(photo) })
            } else if case .unknown = state {
                #expect(centreColumn.allSatisfy { $0.matches(skeletonPixel) })
            } else {
                #expect(centreColumn.contains { $0.matches(fallbackFigure) })
                #expect(centreColumn.contains { $0.matches(fallbackBackground) })
            }
        }
    }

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
