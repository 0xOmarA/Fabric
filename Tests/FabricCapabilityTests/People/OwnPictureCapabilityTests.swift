import AppKit
import FabricAppRole
import enum FabricComponents.DefaultAvatarPalette
import enum FabricComponents.DefaultAvatarRenderer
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
///
/// The two pictures' colours are chosen for each run away from that run's monogram (`pictureColours(awayFrom:)`): the
/// monogram's colours follow the user ID, which a full run numbers differently from a run of this suite alone, and a
/// fixed orange picture drawn through the server's thumbnail (244, 153, 65) lay nearer to an orange or yellow
/// monogram's centre ((238, 162, 58), (245, 208, 85)) than to its own uploaded colour (255, 147, 0), so "the picture
/// shows" read as "the monogram shows" in about one full run in four.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct OwnPictureCapabilityTests {
    /// Alice's first picture was set by another client before she signed in: the rail's own avatar draws it, and the
    /// account menu's item and the profile menu's header show it. Another client then sets a second picture, which the
    /// server writes into her member event in the room she shares with Bob: the rail draws the second. Each picture is
    /// one colour, the two chosen far from her monogram's and from each other. Synapse writes the member event in the
    /// background after it answered the photo's write, so the test waits until the server serves Bob the member event
    /// with the second photo before the app looks again; a test that looked before missed it on a loaded Mac
    /// (2026-11-16: the app's parked long poll asked once at the write, found nothing new, and was never asked again).
    /// A menu item's picture arrives from the photo cache after the item is made, so the test keeps both menus until
    /// they show a photo rather than the monogram drawn meanwhile (the account menu, made first, lost that race on a
    /// loaded Mac).
    @Test(arguments: HomeserverKind.allCases) func ownPictureSetElsewhereShowsOnTheRailAndInTheMenus(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let monogram = try Self.centre(of: DefaultAvatarRenderer.image(DefaultAvatarPalette.pair(for: alice.userID), side: 36))
            let colours = Self.pictureColours(awayFrom: monogram)
            let firstFile = try Self.png(colours.first)
            let secondFile = try Self.png(colours.second)
            let (firstColour, secondColour) = (try Self.centre(of: firstFile), try Self.centre(of: secondFile))
            let firstPicture = try await scenario.server.upload(firstFile, contentType: "image/png", as: alice)
            try await scenario.server.setAvatar(firstPicture, of: alice)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let window = try app.window
            let tile = window.shell.rail.profileTile

            // Act
            try await app.settle("the rail's own avatar to draw a photo") { Self.isPhoto(window.shell.rail.ownAvatarContent) }
            let first = try #require(Self.centre(ofPhoto: window.shell.rail.ownAvatarContent))
            let accountMenu = window.accountMenu()
            let profileMenu = window.profileMenu()
            let shown = { () -> (account: NSImage?, profile: NSImage?) in
                (accountMenu.items.first { $0.image != nil && $0.identifier != MenuCard.workspace }?.image, profileMenu.items.first?.image)
            }
            try await app.settle("the menus' own pictures drawn") {
                let images = shown()
                return [images.account, images.profile].allSatisfy { image in
                    image.flatMap { try? Self.centre(of: $0) }.map { !Self.near($0, monogram) } == true
                }
            }
            let accountItem = try #require(shown().account)
            let profileHead = try #require(shown().profile)
            let menus = (try Self.centre(of: accountItem), try Self.centre(of: profileHead))
            let secondPicture = try await scenario.server.upload(secondFile, contentType: "image/png", as: alice)
            try await scenario.server.setAvatar(secondPicture, of: alice)
            try await scenario.server.untilMember(alice.userID, in: room, as: bob.account, hasAvatar: secondPicture)
            let session = try app.session
            do {
                try await app.settle("the rail's own avatar to draw the new photo") {
                    Self.centre(ofPhoto: window.shell.rail.ownAvatarContent).map { Self.closest($0, to: secondColour, not: [firstColour, monogram]) } == true
                }
            } catch {
                let centre = String(describing: try? Self.centre(of: tile))
                let reads = session.settings.ownProfile
                let photo = String(describing: session.ownPhoto?.rawValue)
                let drawn = window.statistics.ownPhotosShown
                let held = String(describing: Self.centre(ofPhoto: window.shell.rail.ownAvatarContent))
                Issue.record(
                    """
                    at rest: own photo \(photo), second picture \(secondPicture), photos drawn \(drawn), tile centre \(centre), photo centre \(held), \
                    first colour \(firstColour), second colour \(secondColour), monogram \(monogram), renames \(reads.renames), sent \(reads.sent)
                    """)
                throw error
            }
            let second = try #require(Self.centre(ofPhoto: window.shell.rail.ownAvatarContent))

            // Assert
            #expect(
                Self.closest(first, to: firstColour, not: [secondColour, monogram]),
                "the tile's photo's centre was \(first), the uploaded picture's \(firstColour), the other's \(secondColour), the monogram's \(monogram)")
            #expect(Self.near(menus.0, firstColour), "the account menu's picture centre was \(menus.0), the uploaded picture's \(firstColour)")
            #expect(Self.near(menus.1, firstColour), "the profile menu's picture centre was \(menus.1), the uploaded picture's \(firstColour)")
            #expect(
                Self.closest(second, to: secondColour, not: [firstColour, monogram]),
                "the tile's photo's centre was \(second), the uploaded picture's \(secondColour), the other's \(firstColour), the monogram's \(monogram)")
            #expect(!Self.near(firstColour, secondColour))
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
            #expect(content == .defaultAvatar(userID: alice.userID))
            #expect(window.statistics.ownPhotosShown == 0)
        }
    }

    /// Every pair of colours `pictureColours(awayFrom:)` can choose stays far from the monogram of every pair of the
    /// palette, drawn as the rail draws it, and from each other: further than twice the most a thumbnail moved a
    /// picture's colour (66, measured: (255, 147, 0) drew as (244, 153, 65)), so a drawn picture is always nearer its own
    /// colour than the monogram or the other picture. The orange and yellow monograms the fixed orange picture met are
    /// among them.
    @Test func pictureColoursStayFarFromEveryMonogram() throws {
        // Arrange
        let monograms = try DefaultAvatarPalette.pairs.map { try Self.centre(of: DefaultAvatarRenderer.image($0, side: 36)) }

        // Act
        let margins = monograms.map { monogram in
            let colours = Self.pictureColours(awayFrom: monogram)
            return (monogram, Self.separation(colours.first, colours.second, from: monogram))
        }

        // Assert
        #expect(monograms.count == DefaultAvatarPalette.pairs.count && monograms.count > 20)
        let close = margins.filter { $0.1 <= 2 * 66 }.map { "\($0.0): \($0.1)" }
        #expect(close.isEmpty, "monograms the chosen pictures come within 132 of: \(close)")
    }

    /// The pictures' candidate colours: saturated, and far from one another.
    static let candidates: [(Int, Int, Int)] = [
        (255, 0, 0), (255, 128, 0), (255, 220, 0), (0, 200, 0), (0, 210, 230), (0, 64, 255), (230, 0, 230),
    ]

    /// The run's two picture colours: of every two candidates, the two whose smallest distance (to `monogram`, the
    /// centre of the run's monogram, and to each other) is the largest, in candidate order.
    static func pictureColours(awayFrom monogram: (Int, Int, Int)) -> (first: (Int, Int, Int), second: (Int, Int, Int)) {
        var best = (first: candidates[0], second: candidates[1])
        var bestSeparation = -1
        for (index, first) in candidates.enumerated() {
            for second in candidates[(index + 1)...] {
                let separation = separation(first, second, from: monogram)
                if separation > bestSeparation {
                    best = (first, second)
                    bestSeparation = separation
                }
            }
        }
        return best
    }

    /// The smallest of the distances between `first`, `second` and `monogram`, rounded down.
    static func separation(_ first: (Int, Int, Int), _ second: (Int, Int, Int), from monogram: (Int, Int, Int)) -> Int {
        Int(Double(min(distance(first, monogram), distance(second, monogram), distance(first, second))).squareRoot())
    }

    /// The squared distance between two colours.
    static func distance(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Int {
        (a.0 - b.0) * (a.0 - b.0) + (a.1 - b.1) * (a.1 - b.1) + (a.2 - b.2) * (a.2 - b.2)
    }

    /// A 96 by 96 PNG of the one colour `colour`.
    static func png(_ colour: (Int, Int, Int)) throws -> Data {
        try png(red: UInt8(colour.0), green: UInt8(colour.1), blue: UInt8(colour.2))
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

    /// The sRGB colour at the centre of the photo an avatar shows, converted from the image's own colour space; nil while
    /// it shows the monogram. The rail's tile is judged by the picture it holds, not by its pixels read back through
    /// `cacheDisplay`: those come back in the window's colour space untagged, so a decoded green (0, 205, 0) read as
    /// Display P3's (105, 204, 74), nearer a grey monogram than the green, and the check waited for a photo already drawn.
    static func centre(ofPhoto content: AvatarContent?) -> (Int, Int, Int)? {
        guard case .photo(let image) = content else {
            return nil
        }
        return try? pixel(of: NSBitmapImageRep(cgImage: image))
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
        others.allSatisfy { distance(colour, expected) < distance(colour, $0) }
    }

    /// Whether `colour` is within a thumbnail's re-encoding of `expected`: the server's thumbnail drops the source's
    /// colour profile, which moves a channel by up to about 30 (measured: blue (0, 64, 255) drew as (26, 93, 247)); the
    /// two test pictures are chosen more than 132 apart (`pictureColoursStayFarFromEveryMonogram`), and the test checks
    /// that they are not near each other, so the old picture never passes for the new.
    static func near(_ colour: (Int, Int, Int), _ expected: (Int, Int, Int)) -> Bool {
        abs(colour.0 - expected.0) <= 40 && abs(colour.1 - expected.1) <= 40 && abs(colour.2 - expected.2) <= 40
    }
}
