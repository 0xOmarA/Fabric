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
    /// alone; the placeholder for no name (person or room). The CJK names take the formatter's abbreviation when it is
    /// at most two letters (a Chinese family name, a Korean given name, a spaced Japanese family name), and the first
    /// letter of each word when it is longer (an unspaced Japanese name, a spaced kana name, a katakana room name).
    @Test func monogramInitialsFollowTheRules() {
        // Arrange
        let locale = Locale(identifier: "en_US")
        let cases: [(String?, MonogramSubject, MonogramContent)] = [
            ("Alice Chen", .person, .initials("AC")),
            ("王小明", .person, .initials("王")),
            ("欧阳娜娜", .person, .initials("欧阳")),
            ("Sam", .person, .initials("S")),
            ("김민준", .person, .initials("민준")),
            ("山田 太郎", .person, .initials("山田")),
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
            ("山田太郎", .person, .initials("山")),
            ("O'Brien", .person, .initials("O")),
            ("élodie durand", .person, .initials("ÉD")),
            ("Dr. John Smith", .person, .initials("JS")),
            ("#general", .room(paletteIndex: 1), .initials("G")),
            ("123 Club", .room(paletteIndex: 1), .initials("C")),
            ("ドラえもん", .room(paletteIndex: 5), .initials("ド")),
            ("Weekend Climbing", .room(paletteIndex: 2), .initials("WC")),
            ("やまだ たろう", .person, .initials("やた")),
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

    /// CJK names keep their initials whatever the user's locale: in Chinese, Japanese and Korean locales, as in
    /// English, a Chinese name gives its family name, a Korean name its given name, a spaced Japanese name its family
    /// name, an unspaced Japanese name its first letter and a spaced kana name the first letter of each word.
    @Test func monogramInitialsOfCJKNamesHoldInCJKLocales() {
        // Arrange
        let locales = ["zh_Hans_CN", "zh_Hant_TW", "ja_JP", "ko_KR"].map { Locale(identifier: $0) }
        let cases: [(String, MonogramContent)] = [
            ("王 小明", .initials("王")), ("김 민준", .initials("민준")), ("남궁민수", .initials("민수")), ("山田 太郎", .initials("山田")),
            ("山田太郎", .initials("山")), ("やまだ たろう", .initials("やた")),
        ]

        // Act
        let results = locales.map { locale in cases.map { MonogramInitials.content(of: $0.0, subject: .person, locale: locale) } }

        // Assert
        for (locale, contents) in zip(locales, results) {
            #expect(contents == cases.map(\.1), "\(locale.identifier): \(contents)")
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

    /// A nameless person's placeholder draws as Messages' generic contact [M 09], by its ink: `person.fill`'s white is
    /// 0.58 to 0.68 of the diameter wide (09: 0.625), the head's top 0.19 to 0.26 down (09: 0.225), and the circle that
    /// cuts the body leaves its lowest white row 0.91 to 0.96 down (09: 0.94) and under half as wide as the shoulders;
    /// a nameless room's `person.2.fill` is at least 0.6 wide, its top 0.36 to 0.46 down, on the same cut. At 40 and
    /// 72 pt in dark, where white stands out from the fill by more than half.
    @Test func placeholderGlyphIsSizedAndCutAsTheGenericContact() throws {
        // Arrange
        let diameters: [CGFloat] = [40, 72]

        // Act
        let people = try diameters.map { diameter in
            try Self.whiteInk(MonogramRenderer.image(.person, subject: .person, diameter: diameter, appearance: .dark), side: diameter)
        }
        let rooms = try diameters.map { diameter in
            try Self.whiteInk(MonogramRenderer.image(.room, subject: .person, diameter: diameter, appearance: .dark), side: diameter)
        }

        // Assert
        for ink in people {
            #expect((0.58...0.68).contains(ink.width), "\(ink)")
            #expect((0.19...0.26).contains(ink.top), "\(ink)")
            #expect((0.91...0.96).contains(ink.bottom), "\(ink)")
            #expect(ink.lowestRowWidth < ink.width / 2, "\(ink)")
        }
        for ink in rooms {
            #expect(ink.width >= 0.6, "\(ink)")
            #expect((0.36...0.46).contains(ink.top), "\(ink)")
            #expect((0.91...0.96).contains(ink.bottom), "\(ink)")
        }
    }

    /// The initials are 47 percent of the diameter [M 09, M73]: "AC" on a 72 pt avatar draws 24 pt of capitals (40
    /// percent gives about 20.5), and on a 40 pt one about 13.
    @Test func monogramInitialsTakeTheMeasuredSize() throws {
        // Arrange
        let diameters: [CGFloat] = [72, 40]

        // Act
        let inks = try diameters.map { diameter in
            try Self.whiteInk(MonogramRenderer.image(.initials("AC"), subject: .person, diameter: diameter, appearance: .dark), side: diameter)
        }

        // Assert
        #expect(abs((inks[0].bottom - inks[0].top) * 72 - 24) <= 1, "\(inks[0])")
        #expect(abs((inks[1].bottom - inks[1].top) * 40 - 13.3) <= 1, "\(inks[1])")
    }

    /// A pinned avatar casts C1's shadow (black 30 percent, blur 8, 3 pt down) in light as in dark, so the two differ
    /// only in colour (5.6 G12): 3 pt under the pinned avatar the backdrop is at least 8 percent darker, and darker
    /// than 3 pt above it, while under an unpinned avatar it keeps its colour.
    @Test func pinnedAvatarCastsItsShadowInEveryAppearance() throws {
        // Arrange
        let appearances: [DesignAppearance] = [.light, .dark]

        // Act
        let readings = try appearances.map { appearance in try Self.shadowReading(in: appearance) }

        // Assert
        for (appearance, reading) in zip(appearances, readings) {
            #expect(reading.belowPinned.red <= reading.background.red * 0.92, "\(appearance): \(reading)")
            #expect(reading.belowPinned.red <= reading.abovePinned.red * 0.97, "\(appearance): \(reading)")
            #expect(abs(reading.background.red - reading.belowPlain.red) < 0.005, "\(appearance): \(reading)")
        }
    }

    /// The backdrop's colour beside, 3 pt below and 3 pt above a pinned 72 pt avatar, and 3 pt below an unpinned one,
    /// rendered offscreen in `appearance`.
    static func shadowReading(in appearance: DesignAppearance) throws -> ShadowReading {
        let backdrop = OpaqueBackdrop(frame: CGRect(x: 0, y: 0, width: 240, height: 120))
        let pinned = AvatarView(size: .size72)
        pinned.show(.monogram(.initials("AC"), .person))
        pinned.pinnedShadow = .pinned
        pinned.frame = CGRect(x: 24, y: 24, width: 72, height: 72)
        let plain = AvatarView(size: .size72)
        plain.show(.monogram(.initials("AC"), .person))
        plain.frame = CGRect(x: 144, y: 24, width: 72, height: 72)
        backdrop.addSubview(pinned)
        backdrop.addSubview(plain)
        let window = NSWindow(contentRect: backdrop.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = appearance.appearance
        window.contentView = backdrop
        window.layoutIfNeeded()
        backdrop.layoutSubtreeIfNeeded()
        backdrop.displayIfNeeded()
        let bitmap = try GalleryRenderer.bitmap(of: backdrop)
        window.contentView = nil
        window.close()
        let scale = CGFloat(bitmap.pixelsWide) / backdrop.bounds.width
        func colour(_ x: CGFloat, _ y: CGFloat) throws -> SRGBValue {
            let pixel = try #require(bitmap.colorAt(x: Int(x * scale), y: Int(y * scale)))
            return SRGBValue(red: pixel.redComponent, green: pixel.greenComponent, blue: pixel.blueComponent)
        }
        return try ShadowReading(
            background: colour(120, 4), belowPinned: colour(60, 99), abovePinned: colour(60, 21), belowPlain: colour(180, 99))
    }

    /// The near-white pixels of a drawn monogram, as shares of its side.
    static func whiteInk(_ image: NSImage, side: CGFloat) throws -> WhiteInk {
        // Drawn four times over, so the geometry is read at a quarter point whatever the backing scale.
        let magnified = NSImage(size: CGSize(width: side * 4, height: side * 4), flipped: false) { rect in
            image.draw(in: rect)
            return true
        }
        let rep = try #require(magnified.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let srgb = try #require(rep.converting(to: .sRGB, renderingIntent: .default))
        var rows: [Int: ClosedRange<Int>] = [:]
        for y in 0..<srgb.pixelsHigh {
            for x in 0..<srgb.pixelsWide {
                // The dark fill's brightest stop is under 0.48, so above 0.74 a pixel is more than half white.
                guard let colour = srgb.colorAt(x: x, y: y), min(colour.redComponent, colour.greenComponent, colour.blueComponent) > 0.74 else {
                    continue
                }
                rows[y] = rows[y].map { min($0.lowerBound, x)...max($0.upperBound, x) } ?? x...x
            }
        }
        let pixels = CGFloat(srgb.pixelsHigh)
        let top = try #require(rows.keys.min()), bottom = try #require(rows.keys.max())
        let left = try #require(rows.values.map(\.lowerBound).min()), right = try #require(rows.values.map(\.upperBound).max())
        let lowest = try #require(rows[bottom])
        return WhiteInk(
            width: CGFloat(right - left + 1) / pixels, top: CGFloat(top) / pixels, bottom: CGFloat(bottom + 1) / pixels,
            lowestRowWidth: CGFloat(lowest.upperBound - lowest.lowerBound + 1) / pixels)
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

/// Where a monogram's white placeholder ink lies, as shares of the monogram's side (y down).
struct WhiteInk: CustomStringConvertible {
    /// The ink's width.
    let width: CGFloat
    /// The ink's top below the monogram's top.
    let top: CGFloat
    /// The ink's lowest point below the monogram's top.
    let bottom: CGFloat
    /// The width of the lowest inked row.
    let lowestRowWidth: CGFloat

    /// The shares for test messages.
    var description: String {
        "width \(width) top \(top) bottom \(bottom) lowest row \(lowestRowWidth)"
    }
}

/// The backdrop's colour around a pinned and an unpinned avatar.
struct ShadowReading: CustomStringConvertible {
    /// Away from both avatars.
    let background: SRGBValue
    /// 3 pt below the pinned avatar's bottom.
    let belowPinned: SRGBValue
    /// 3 pt above the pinned avatar's top.
    let abovePinned: SRGBValue
    /// 3 pt below the unpinned avatar's bottom.
    let belowPlain: SRGBValue

    /// The colours for test messages.
    var description: String {
        "background \(String(background.hex, radix: 16)) below \(String(belowPinned.hex, radix: 16)) above \(String(abovePinned.hex, radix: 16)) plain \(String(belowPlain.hex, radix: 16))"
    }
}
