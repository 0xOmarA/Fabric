import AppKit
import FabricAPI
import FabricCore
import FabricMedia
import FabricPresentation
import FabricUI
import Foundation
import Testing

/// Monograms (DESIGN.md C28, 2.6.11, D35): the hue from the full Matrix ID by FNV-1a's top three bits, eight hues clear
/// of each other and of the status colours, and the initials rules.
@Suite
struct MonogramTests {
    /// The vectors of 2.1 and C28 (recomputed for the top-three-bits rule, Appendix C.1 item 3): each ID's FNV-1a 64
    /// hash and hue; the hash is a fixed function of the bytes, never Swift's per-process seeded `Hasher`, so the same
    /// table holds in every process; over 10,000 seeded synthetic user IDs every hue gets 0.85 to 1.15 of the mean.
    @Test func monogramHueIsStableAcrossRuns() {
        // Arrange
        let vectors: [(String, UInt64, Int)] = [
            ("@ava:example.org", 0xA775_6381_DE0B_5587, 5), ("@ben:example.org", 0x112E_9CA0_FD48_2EF8, 0),
            ("@noor:example.org", 0x426E_84E9_6036_CED5, 2), ("!design:example.org", 0x3CBF_F252_849B_2526, 1),
            ("@élodie:example.net", 0xE859_1456_6D23_8711, 7),
        ]
        var generator = SplitMix(seed: 7)

        // Act
        let hashes = vectors.map { MonogramHue.fnv1a($0.0) }
        let hues = vectors.map { MonogramHue.index(for: $0.0) }
        var counts = [Int](repeating: 0, count: MonogramHue.count)
        for _ in 0..<10_000 {
            counts[MonogramHue.index(for: "@" + generator.localpart() + ":example.org")] += 1
        }

        // Assert
        #expect(hashes == vectors.map(\.1))
        #expect(hues == vectors.map(\.2))
        let mean = 10_000.0 / Double(MonogramHue.count)
        #expect(counts.allSatisfy { Double($0) >= 0.85 * mean && Double($0) <= 1.15 * mean }, "\(counts)")
    }

    /// A fixed table of 16 Matrix IDs and their hue indices, the same for a person under any display name: the hue
    /// follows the ID alone.
    @Test @MainActor func monogramHueFollowsTheId() {
        // Arrange
        let ids = [
            "@ava:example.org", "@ben:example.org", "@noor:example.org", "@maya:example.org", "@priya:example.org", "@sam:example.org",
            "@mallory:example.org", "@alice:example.org", "@bob:example.org", "@chloe:example.org", "@release:example.org",
            "@élodie:example.net", "@ava:example.net", "!design:example.org", "!climbing:example.org", "!notices:example.org",
        ]

        // Act
        let indices = ids.map(MonogramHue.index(for:))
        let renamed = ids.map { MonogramPalette.hue(for: $0) }

        // Assert
        #expect(indices == ids.map { Int(MonogramHue.fnv1a($0) >> 61) })
        #expect(renamed.map(\.name) == indices.map { MonogramPalette.hues[$0].name })
        #expect(Set(indices).count >= 6, "\(indices)")
    }

    /// 2.6.11: the eight hues are at least ΔE00 20 apart (orange and ochre the closest, 20.5), at least 12 from
    /// `failure`, `presenceOnline`, `listPresence`, `primaryGreen`, `listSelected` and the list pane in every appearance,
    /// white initials reach 4.5:1 on both stops, and no stop is hot pink: from hue 300° to 360° chroma at most 0.12, and
    /// none within 15° of 340 above 0.10. Slack's avatar pink and the first renders' space tile substituted fail.
    @Test func monogramHuesAreDistinctAndClearOfStatus() {
        // Arrange
        let hues = MonogramPalette.hues
        let guarded: [SRGBValue] = DesignAppearance.allCases.flatMap { appearance in
            [
                FabricColor.resolved(.failure, in: appearance), FabricColor.resolved(.presenceOnline, in: appearance),
                FabricColor.resolved(.listPresence, in: appearance), FabricColor.resolved(.primaryGreen, in: appearance),
                FabricColor.resolved(.listSelected, in: appearance), ContrastRules.baseColour(.pane, in: appearance),
            ]
        }

        // Act
        var closest = Double.infinity
        for (index, first) in hues.enumerated() {
            for second in hues.dropFirst(index + 1) {
                closest = min(closest, Double(first.top.deltaE2000(to: second.top)))
            }
        }
        let nearestGuarded = hues.map { hue in guarded.map { Double(hue.top.deltaE2000(to: $0)) }.min() ?? 0 }
        let white = SRGBValue(hex: 0xFFFFFF)

        // Assert
        #expect(closest >= 20, "\(closest)")
        #expect(nearestGuarded.allSatisfy { $0 >= 12 }, "\(nearestGuarded)")
        #expect(hues.allSatisfy { white.contrast(with: $0.top) >= 4.5 && white.contrast(with: $0.bottom) >= 4.5 })
        #expect(hues.allSatisfy { Self.notHotPink($0.top) && Self.notHotPink($0.bottom) })
        #expect(!Self.notHotPink(SRGBValue(hex: 0xB5508F)))
        #expect(!Self.notHotPink(SRGBValue(hex: 0xD571CC)))
    }

    /// Whether a stop passes 2.6.11's pink assertion.
    static func notHotPink(_ stop: SRGBValue) -> Bool {
        let lch = stop.oklch
        if lch.hue(isWithin: 300, 360) && lch.chroma > 0.12 {
            return false
        }
        return !(lch.hueDistance(to: 340) <= 15 && lch.chroma > 0.10)
    }

    /// 30 names, emoji, right-to-left, CJK and bare user IDs: people take the formatter's abbreviation or the first
    /// letters of two words, a bare ID its localpart's first letter, only the first initial below 28 pt, an emoji
    /// alone, the figure when no character remains; rooms take one letter at every size.
    @Test func monogramInitialsFollowTheRules() {
        // Arrange
        let locale = Locale(identifier: "en_US")
        let people: [(String?, CGFloat, MonogramFace)] = [
            ("Alice Chen", 36, .initials("AC")), ("Alice Chen", 20, .initials("A")), ("王小明", 36, .initials("王")), ("欧阳娜娜", 36, .initials("欧阳")),
            ("Sam", 36, .initials("S")), ("김민준", 36, .initials("민준")), ("山田 太郎", 36, .initials("山田")), ("@bob:example.org", 36, .initials("B")),
            ("@m01:example.org", 36, .initials("M")), ("@_irc_bridge:example.org", 36, .initials("I")), ("🧗 Climbers", 36, .emoji("🧗")),
            ("…", 36, .personFigure), ("Mary-Jane Watson", 36, .initials("MW")), ("O'Brien", 36, .initials("O")),
            ("élodie durand", 36, .initials("ÉD")), ("Dr. John Smith", 36, .initials("JS")), ("Иван Петров", 36, .initials("ИП")),
            ("Νίκος Παπαδόπουλος", 36, .initials("ΝΠ")), ("שרה כהן", 36, .initials("שכ")), ("محمد علي", 36, .initials("مع")),
            ("Иван Петров", 24, .initials("И")), (nil, 36, .initials("A")),
        ]
        let rooms: [(String?, MonogramFace)] = [
            ("#general", .initials("G")), ("123 Club", .initials("C")), ("ドラえもん", .initials("ド")), ("Weekend Climbing", .initials("W")),
            ("👩‍💻 Dev Night", .emoji("👩‍💻")), ("Ångström Lab", .initials("Å")), (nil, .initials("D")), ("design-review", .initials("D")),
        ]

        // Act
        let personFaces = people.map { MonogramInitials.person(name: $0.0, userID: "@ava:example.org", side: $0.1, locale: locale) }
        let roomFaces = rooms.map { MonogramInitials.room(name: $0.0, roomID: "!design:example.org", locale: locale) }

        // Assert
        #expect(people.count + rooms.count == 30)
        for (index, item) in people.enumerated() {
            #expect(personFaces[index] == item.2, "\(item.0 ?? "nil") at \(item.1)")
        }
        for (index, item) in rooms.enumerated() {
            #expect(roomFaces[index] == item.1, "\(item.0 ?? "nil")")
        }
    }
}

/// A seeded generator for synthetic IDs (SplitMix64), the same sequence in every process.
struct SplitMix {
    /// The state.
    var state: UInt64

    /// A generator seeded with `seed`.
    init(seed: UInt64) {
        state = seed
    }

    /// The next 64 random bits.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// A localpart of 3 to 12 letters and digits.
    mutating func localpart() -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        let length = 3 + Int(next() % 10)
        return String((0..<length).map { _ in alphabet[Int(next() % UInt64(alphabet.count))] })
    }
}

/// The initials and member rules C28 keeps from revision 2, and the avatar image request (CR-W14-9).
@Suite
struct AvatarRuleTests {
    /// CJK names keep their initials whatever the user's locale: in Chinese, Japanese and Korean locales, as in
    /// English, a Chinese name gives its family name, a Korean name its given name, a spaced Japanese name its family
    /// name, an unspaced Japanese name its first letter and a spaced kana name the first letter of each word.
    @Test func monogramInitialsOfCJKNamesHoldInCJKLocales() {
        // Arrange
        let locales = ["zh_Hans_CN", "zh_Hant_TW", "ja_JP", "ko_KR"].map { Locale(identifier: $0) }
        let cases: [(String, MonogramFace)] = [
            ("王 小明", .initials("王")), ("김 민준", .initials("민준")), ("남궁민수", .initials("민수")), ("山田 太郎", .initials("山田")),
            ("山田太郎", .initials("山")), ("やまだ たろう", .initials("やた")),
        ]

        // Act
        let results = locales.map { locale in cases.map { MonogramInitials.person(name: $0.0, userID: "@x:example.org", side: 36, locale: locale) } }

        // Assert
        for (locale, faces) in zip(locales, results) {
            #expect(faces == cases.map(\.1), "\(locale.identifier): \(faces)")
        }
    }

    /// Initials are uppercased in the user's locale: a bare user ID's dotless i becomes a dotted capital in Turkish.
    @Test func monogramInitialsUppercaseInTheUsersLocale() {
        // Arrange
        let turkish = Locale(identifier: "tr_TR")

        // Act
        let initials = MonogramInitials.person(name: "@ilker:example.org", userID: "@ilker:example.org", side: 36, locale: turkish)

        // Assert
        #expect(initials == .initials("İ"))
    }

    /// The member stack shows the two most recent speakers other than the user, topped up from the earliest joined
    /// members, never the user and never more than two; the second avatar lies over the first's bottom trailing corner,
    /// each at 0.67 of the side.
    @Test @MainActor func memberStackPicksRecentSpeakers() {
        // Arrange
        let me = "@me:x", alice = "@alice:x", bob = "@bob:x", sam = "@sam:x", priya = "@priya:x"

        // Act
        let two = MemberStackMembers.pick(recentSpeakers: [me, alice, alice, bob, sam], joinedMembers: [priya], ownUser: me)
        let topUp = MemberStackMembers.pick(recentSpeakers: [me, sam], joinedMembers: [me, sam, priya, bob], ownUser: me)
        let alone = MemberStackMembers.pick(recentSpeakers: [], joinedMembers: [me, alice], ownUser: me)
        let stack = MemberStackView(side: 36, surface: .card, first: .personMonogram(userID: alice, name: "Alice"), second: .personMonogram(userID: bob, name: "Bob"))

        // Assert
        #expect(two == [alice, bob])
        #expect(topUp == [sam, priya])
        #expect(alone == [alice])
        #expect(stack.first.side == 24 && stack.second.side == 24)
        #expect(stack.first.frame.minX == 0 && stack.first.frame.maxY == 36 && stack.second.frame.maxX == 36 && stack.second.frame.minY == 0)
    }

    /// Avatars of 16 pt and smaller request the 32 px crop at 1x, up to 40 pt the 96 px crop, and from 48 pt the
    /// 320 x 240 scaled thumbnail, centre-cropped to a square (ES 1.2.6, CR-W14-9).
    @Test func largeAvatarsRequestTheScaledThumbnail() throws {
        // Arrange
        let uri = try MxcUri("mxc://example.org/avatar")
        let sides: [CGFloat] = [16, 20, 24, 28, 32, 40, 48, 72, 96]

        // Act
        let buckets = try sides.map { side -> ThumbnailBucket? in
            let request = try AvatarImageRequest.request(for: uri, diameter: side, backingScale: 2)
            guard case .serverThumbnail(let bucket, _) = request.key.variant else {
                return nil
            }
            return bucket
        }
        let oneX = AvatarImageRequest.bucket(diameter: 16, backingScale: 1)
        let crop = AvatarImageRequest.centreSquare(of: CGSize(width: 320, height: 240))

        // Assert
        #expect(buckets == [.crop32, .crop96, .crop96, .crop96, .crop96, .crop96, .scale320x240, .scale320x240, .scale320x240])
        #expect(oneX == .crop32)
        #expect(crop == CGRect(x: 40, y: 0, width: 240, height: 240))
    }
}
