import AppKit
import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The signed-in person's own picture where the window shows them (DESIGN 3.3.4 the rail's own avatar, 3.19 the
/// account and profile menus), against tuwunel and Synapse, as their other clients show it: the picture another client
/// set before Fabric signed in shows within the window's first moments, a new one set elsewhere replaces it, and an
/// account without one shows its monogram. The oracle is the picture uploaded: the drawn tile's centre is its colour.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct OwnPictureCapabilityTests {
    /// Alice's picture (orange) was set by another client before she signed in: the rail's own avatar draws it, and the
    /// account menu's item and the profile menu's header show it. Another client then sets a blue picture, which the
    /// server writes into her member event in the room she shares with Bob: the rail draws blue.
    @Test(arguments: HomeserverKind.allCases) func ownPictureSetElsewhereShowsOnTheRailAndInTheMenus(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let orangeFile = try Self.png(red: 255, green: 128, blue: 0)
            let blueFile = try Self.png(red: 0, green: 64, blue: 255)
            let (orangeColour, blueColour) = (try Self.centre(of: orangeFile), try Self.centre(of: blueFile))
            let monogram = try Self.centre(of: DefaultAvatarRenderer.image(DefaultAvatarPalette.pair(for: alice.userID.rawValue), side: 36))
            let orange = try await scenario.server.upload(orangeFile, contentType: "image/png", as: alice)
            try await scenario.server.setAvatar(orange, of: alice)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let window = try app.window
            let tile = window.shell.rail.profileTile

            // Act
            try await app.settle("the rail's own avatar to draw a photo") { Self.isPhoto(window.shell.rail.ownAvatarContent) }
            let first = try Self.centre(of: tile)
            let accountItem = try #require(window.accountMenu().items.first { $0.image != nil }?.image)
            let profileHead = try #require(window.profileMenu().items.first?.image)
            let menus = (try Self.centre(of: accountItem), try Self.centre(of: profileHead))
            let blue = try await scenario.server.upload(blueFile, contentType: "image/png", as: alice)
            try await scenario.server.setAvatar(blue, of: alice)
            let session = try app.session
            do {
                try await app.settle("the rail's own avatar to draw the new photo") {
                    (try? Self.centre(of: tile)).map { Self.closest($0, to: blueColour, not: [orangeColour, monogram]) } == true
                }
            } catch {
                let centre = String(describing: try? Self.centre(of: tile))
                let reads = session.settings.ownProfile
                let photo = String(describing: session.ownPhoto?.rawValue)
                let drawn = window.statistics.ownPhotosShown
                Issue.record("at rest: own photo \(photo), blue \(blue), photos drawn \(drawn), tile centre \(centre), renames \(reads.renames), sent \(reads.sent)")
                throw error
            }
            let second = try Self.centre(of: tile)

            // Assert
            #expect(
                Self.closest(first, to: orangeColour, not: [blueColour, monogram]),
                "the tile's centre was \(first), the uploaded picture's \(orangeColour), the other's \(blueColour), the monogram's \(monogram)")
            #expect(Self.near(menus.0, orangeColour), "the account menu's picture centre was \(menus.0), the uploaded picture's \(orangeColour)")
            #expect(Self.near(menus.1, orangeColour), "the profile menu's picture centre was \(menus.1), the uploaded picture's \(orangeColour)")
            #expect(
                Self.closest(second, to: blueColour, not: [orangeColour, monogram]),
                "the tile's centre was \(second), the uploaded picture's \(blueColour), the other's \(orangeColour), the monogram's \(monogram)")
            #expect(!Self.near(orangeColour, blueColour))
        }
    }

    /// An account whose profile has no picture shows its monogram on the rail, and asks for no picture.
    @Test(arguments: HomeserverKind.allCases) func accountWithoutAPictureShowsItsMonogram(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()

            // Act
            let session = try await app.signIn(alice)
            let reads = session.settings.ownProfile
            try await app.settle("the own profile read") {
                if case .loaded = reads.latest {
                    return true
                }
                return false
            }
            let window = try app.window
            let content = window.shell.rail.ownAvatarContent

            // Assert
            #expect(content == .defaultAvatar(userID: alice.userID.rawValue))
            #expect(window.statistics.ownPhotosShown == 0)
        }
    }

    /// Whether `content` is a photo.
    static func isPhoto(_ content: AvatarContent?) -> Bool {
        if case .photo = content {
            return true
        }
        return false
    }

    /// A 96 by 96 PNG of one colour.
    static func png(red: UInt8, green: UInt8, blue: UInt8) throws -> Data {
        let colour = NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
        let image = NSImage(size: CGSize(width: 96, height: 96), flipped: false) { rect in
            colour.setFill()
            rect.fill()
            return true
        }
        let tiff = try #require(image.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: tiff))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    /// The colour at the centre of the picture file `data`, decoded.
    static func centre(of data: Data) throws -> (Int, Int, Int) {
        try pixel(of: try #require(NSBitmapImageRep(data: data)))
    }

    /// The colour at the centre of `view` as it draws itself.
    static func centre(of view: NSView) throws -> (Int, Int, Int) {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return try pixel(of: bitmap)
    }

    /// The colour at the centre of `image` as it draws.
    static func centre(of image: NSImage) throws -> (Int, Int, Int) {
        let tiff = try #require(image.tiffRepresentation)
        return try pixel(of: try #require(NSBitmapImageRep(data: tiff)))
    }

    /// The sRGB colour of `bitmap`'s centre pixel.
    static func pixel(of bitmap: NSBitmapImageRep) throws -> (Int, Int, Int) {
        let sampled = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)
        let colour = try #require(sampled?.usingColorSpace(.sRGB))
        return (Int((colour.redComponent * 255).rounded()), Int((colour.greenComponent * 255).rounded()), Int((colour.blueComponent * 255).rounded()))
    }

    /// Whether `colour` is nearer to `expected` than to every one of `others`: which of the pictures a tile draws,
    /// whatever colour space the window's drawing is read back in (a tile read through `cacheDisplay` comes back in the
    /// window's space, which moves a profile-less thumbnail's channels by up to 65).
    static func closest(_ colour: (Int, Int, Int), to expected: (Int, Int, Int), not others: [(Int, Int, Int)]) -> Bool {
        func distance(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Int {
            (a.0 - b.0) * (a.0 - b.0) + (a.1 - b.1) * (a.1 - b.1) + (a.2 - b.2) * (a.2 - b.2)
        }
        return others.allSatisfy { distance(colour, expected) < distance(colour, $0) }
    }

    /// Whether `colour` is within a thumbnail's re-encoding of `expected`: the server's thumbnail drops the source's
    /// colour profile, which moves a channel by up to about 30 (measured: blue (0, 64, 255) drew as (26, 93, 247)); the
    /// two test pictures are more than 200 apart on each channel, so the old picture never passes for the new.
    static func near(_ colour: (Int, Int, Int), _ expected: (Int, Int, Int)) -> Bool {
        abs(colour.0 - expected.0) <= 40 && abs(colour.1 - expected.1) <= 40 && abs(colour.2 - expected.2) <= 40
    }
}
