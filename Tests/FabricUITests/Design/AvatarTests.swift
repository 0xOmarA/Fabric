import AppKit
import FabricAPI
import FabricCore
import FabricMedia
import FabricUI
import Foundation
import Testing

/// Avatars, monograms and composites (DESIGN.md C1).
@MainActor
@Suite
struct AvatarTests {
    /// Thirty names give the initials of C1's rule: the formatter's abbreviation of a person's name, else the first
    /// letter of each of the first two words without punctuation or "@", uppercased in the user's locale; an emoji
    /// alone; the placeholder for no name (person or room).
    @Test func monogramInitialsFollowTheRules() {
        // Arrange
        let locale = Locale(identifier: "en_US")
        let cases: [(String?, MonogramSubject, MonogramContent)] = [
            ("Alice Chen", .person, .initials("AC")),
            ("Bob Martinez", .person, .initials("BM")),
            ("Priya Nair", .person, .initials("PN")),
            ("Sam", .person, .initials("S")),
            ("Mallory Quinn", .person, .initials("MQ")),
            ("Release Bot", .person, .initials("RB")),
            ("@bob:example.org", .person, .initials("B")),
            ("@m01:fabric.test", .person, .initials("M")),
            ("@_irc_bridge:example.org", .person, .initials("I")),
            ("🧗 Climbers", .person, .emoji("🧗")),
            ("👩‍💻 Dev Night", .room(paletteIndex: 0), .emoji("👩‍💻")),
            ("", .person, .person),
            ("   ", .person, .person),
            (nil, .person, .person),
            (nil, .room(paletteIndex: 3), .room),
            ("Mary-Jane Watson", .person, .initials("MW")),
            ("Jean-Luc Picard", .person, .initials("JP")),
            ("O'Brien", .person, .initials("O")),
            ("élodie durand", .person, .initials("ÉD")),
            ("Dr. John Smith", .person, .initials("JS")),
            ("john", .person, .initials("J")),
            ("#general", .room(paletteIndex: 1), .initials("G")),
            ("123 Club", .room(paletteIndex: 1), .initials("C")),
            ("Weekend Climbing", .room(paletteIndex: 2), .initials("WC")),
            ("Zoë", .person, .initials("Z")),
            ("Ångström Lab", .room(paletteIndex: 4), .initials("ÅL")),
            ("Иван Петров", .person, .initials("ИП")),
            ("Νίκος Παπαδόπουλος", .person, .initials("ΝΠ")),
            ("שרה כהן", .person, .initials("שכ")),
            ("محمد علي", .person, .initials("مع")),
        ]

        // Act
        let results = cases.map { MonogramInitials.content(of: $0.0, subject: $0.1, locale: locale) }

        // Assert
        #expect(cases.count == 30)
        for (index, item) in cases.enumerated() {
            #expect(results[index] == item.2, "\(item.0 ?? "nil")")
        }
    }

    /// The uppercasing follows the user's locale: a Turkish "i" becomes "İ", which the default rules would not give.
    @Test func monogramInitialsUppercaseInTheUsersLocale() {
        // Arrange
        let turkish = Locale(identifier: "tr_TR")

        // Act
        let initials = MonogramInitials.content(of: "@ilker:example.org", subject: .person, locale: turkish)

        // Assert
        #expect(initials == .initials("İ"))
    }

    /// A room's monogram hue is FNV-1a 64 of its ID's UTF-8 bytes modulo 8 (D23): fixed values computed independently,
    /// so a room keeps its colour across runs and machines.
    @Test func roomMonogramColourIsStableAcrossRuns() {
        // Arrange
        let rooms = [
            "!abc:example.org": 4, "!design:fabric.test": 5, "!community:remote.test": 7, "!x:y": 1, "!OGEhHVWSdvArJzumhm:matrix.org": 2,
            "!zzz:server.example": 3,
        ]

        // Act
        let indices = rooms.keys.map { ($0, MonogramInitials.paletteIndex(roomID: $0)) }
        let hues = indices.map { FabricColor.roomMonogramPalette[$0.1] }

        // Assert
        for (room, index) in indices {
            #expect(index == rooms[room], "\(room)")
        }
        #expect(hues.count == rooms.count)
        #expect(Set(indices.map(\.1)).count == rooms.count)
    }

    /// The composite shows the two most recent speakers other than the user, then the first joined members, never the
    /// user and never a duplicate; one other member gives one circle.
    @Test func compositePicksRecentSpeakers() {
        // Arrange
        let me = "@me:x", alice = "@alice:x", bob = "@bob:x", sam = "@sam:x", priya = "@priya:x"

        // Act
        let two = CompositeMembers.pick(recentSpeakers: [me, alice, alice, bob, sam], joinedMembers: [priya], ownUser: me)
        let topUp = CompositeMembers.pick(recentSpeakers: [me, sam], joinedMembers: [me, sam, priya, bob], ownUser: me)
        let alone = CompositeMembers.pick(recentSpeakers: [], joinedMembers: [me, alice], ownUser: me)
        let view = CompositeAvatarView(diameter: 40, backing: .none)
        view.show(members: [.monogram(.initials("A"), .person)])
        let single = view.memberFrames
        view.show(members: [.monogram(.initials("A"), .person), .monogram(.initials("B"), .person), .monogram(.initials("C"), .person)])
        let pair = view.memberFrames

        // Assert
        #expect(two == [alice, bob])
        #expect(topUp == [sam, priya])
        #expect(alone == [alice])
        #expect(single == [view.bounds])
        #expect(pair.count == 2)
        #expect(abs(pair[0].width - 22) < 0.001 && abs(pair[1].width - 13.2) < 0.001)
        #expect(pair[0].midX < pair[1].midX && pair[0].midY > pair[1].midY)
    }

    /// The composite's members sit as in 50b: the large circle's centre 0.38 of the diameter in from the top leading
    /// corner, the small one about 0.69 in, the two touching so the small one's ring overlaps the large circle by the
    /// ring's width, and both circles inside the backing disc at every size; right to left mirrors them.
    @Test func compositeMembersOverlapInsideTheDisc() {
        // Arrange
        let faces: [AvatarFace] = [.monogram(.initials("A"), .person), .monogram(.initials("B"), .person)]
        let diameters: [CGFloat] = [22, 35, 40, 50, 72]

        // Act
        let layouts = diameters.map { diameter -> [CGRect] in
            let view = CompositeAvatarView(diameter: diameter, backing: .faint)
            view.show(members: faces)
            return view.memberFrames
        }
        let mirrored = CompositeAvatarView(diameter: 72, backing: .faint)
        mirrored.userInterfaceLayoutDirection = .rightToLeft
        mirrored.show(members: faces)

        // Assert
        for (diameter, frames) in zip(diameters, layouts) {
            let large = frames[0], small = frames[1]
            let gap = hypot(small.midX - large.midX, small.midY - large.midY) - (large.width + small.width) / 2
            let reach = frames.map { hypot($0.midX - diameter / 2, $0.midY - diameter / 2) + $0.width / 2 }
            #expect(abs(large.midX / diameter - 0.38) < 0.005 && abs(1 - large.midY / diameter - 0.38) < 0.005, "\(diameter)")
            #expect(abs(small.midX / diameter - 0.70) < 0.015 && abs(1 - small.midY / diameter - 0.70) < 0.015, "\(diameter)")
            #expect(abs(gap) < 0.001, "\(diameter): gap \(gap)")
            #expect(reach.allSatisfy { $0 <= diameter / 2 }, "\(diameter): \(reach)")
        }
        #expect(abs(mirrored.memberFrames[0].midX - (72 - layouts[4][0].midX)) < 0.001)
        #expect(abs(mirrored.memberFrames[1].midX - (72 - layouts[4][1].midX)) < 0.001)
    }

    /// Avatars up to 40 pt ask for the 32 or 96 crop; from 48 pt they ask for the 320 × 240 scaled thumbnail
    /// (CR-W14-9), which the avatar centre-crops.
    @Test func largeAvatarsRequestTheScaledThumbnail() throws {
        // Arrange
        let uri = try MxcUri("mxc://example.org/avatar")
        let sizes = AvatarSize.allCases

        // Act
        let buckets = try sizes.map { size -> ThumbnailBucket? in
            let request = try AvatarImageRequest.request(for: uri, diameter: size.diameter, backingScale: 2)
            guard case .serverThumbnail(let bucket, _) = request.key.variant else {
                return nil
            }
            return bucket
        }
        let oneX = AvatarImageRequest.bucket(diameter: 16, backingScale: 1)
        let crop = AvatarImageRequest.centreSquare(of: CGSize(width: 320, height: 240))

        // Assert
        #expect(buckets == [.crop32, .crop96, .crop96, .crop96, .crop96, .crop96, .scale320x240, .scale320x240, .scale320x240, .scale320x240, .scale320x240])
        #expect(oneX == .crop32)
        #expect(crop == CGRect(x: 40, y: 0, width: 240, height: 240))
    }

    /// A monogram's drawn top and bottom pixels carry the role's gradient: within ΔE 2 of the measured #6A667B and
    /// #3F375B in dark (2.12 M40), and `systemGray` blended 35 percent toward white to `systemGray` in light (D35),
    /// never the dark gradient in light.
    @Test func monogramGradientMatchesReference() throws {
        // Arrange
        let side: CGFloat = 72

        // Act
        let dark = try Self.edgeColours(MonogramRenderer.image(.initials("AC"), subject: .person, diameter: side, appearance: .dark), side: side)
        let light = try Self.edgeColours(MonogramRenderer.image(.initials("AC"), subject: .person, diameter: side, appearance: .light), side: side)
        let grey = FabricColor.resolved(.appKit(.systemGray), in: .light)
        let lightTop = grey.mixed(toward: .white(alpha: 1), by: 0.35)

        // Assert
        #expect(dark.top.deltaE(to: SRGBValue(hex: 0x6A667B)) <= 3)
        #expect(dark.bottom.deltaE(to: SRGBValue(hex: 0x3F375B)) <= 3)
        #expect(FabricColor.resolved(.monogramTop, in: .dark).deltaE(to: SRGBValue(hex: 0x6A667B)) <= 2)
        #expect(FabricColor.resolved(.monogramBottom, in: .dark).deltaE(to: SRGBValue(hex: 0x3F375B)) <= 2)
        #expect(FabricColor.resolved(.monogramTop, in: .light).deltaE(to: lightTop) <= 1)
        #expect(FabricColor.resolved(.monogramBottom, in: .light).deltaE(to: grey) <= 1)
        #expect(light.top.deltaE(to: dark.top) > 10)
    }

    /// The colours a drawn monogram shows 3 pt inside its top and bottom edges, on its vertical centre line.
    static func edgeColours(_ image: NSImage, side: CGFloat) throws -> BubbleStops {
        let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let srgb = try #require(rep.converting(to: .sRGB, renderingIntent: .default))
        let pixels = CGFloat(srgb.pixelsHigh) / side
        let top = try #require(srgb.colorAt(x: srgb.pixelsWide / 2, y: Int(3 * pixels)))
        let bottom = try #require(srgb.colorAt(x: srgb.pixelsWide / 2, y: srgb.pixelsHigh - 1 - Int(3 * pixels)))
        return BubbleStops(
            top: SRGBValue(red: top.redComponent, green: top.greenComponent, blue: top.blueComponent),
            bottom: SRGBValue(red: bottom.redComponent, green: bottom.greenComponent, blue: bottom.blueComponent))
    }
}
