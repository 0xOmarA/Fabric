import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Testing

/// The composer's trust row (DESIGN.md 3.11.8, 3.14.6): what an encrypted conversation says about the trust of the people
/// in it, at the top of the message box for as long as it holds. A changed identity comes first and offers Review
/// Devices…; devices their owner has not verified say what the user can do and offer no button (only the owner can verify
/// them); a quiet conversation shows no row. The words carry every warning: the shield is `metaText`, never a colour
/// alone, and VoiceOver reads the sentence and the link.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ComposerTrustRowTests {
    /// Alice, whose identity changed.
    static let alice = try! UserId("@alice:example.org")
    /// Bob, with devices he has not verified.
    static let bob = try! UserId("@bob:example.org")
    /// Carol.
    static let carol = try! UserId("@carol:example.org")

    /// The sentence with the isolation marks names are wrapped in taken out.
    static func plain(_ text: String) -> String {
        text.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
    }

    /// A conversation where Bob has one device he has not verified shows one line above the box naming him, its tooltip and
    /// VoiceOver help saying what it means, Show Devices… and a close control; VoiceOver reads the line as static text,
    /// and the shield is no element and no red.
    @Test func aDeviceItsOwnerHasNotVerifiedIsSaidAboveTheBoxWithWhatToDo() {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, formatting: false)
        let window = ComposerSurfaceBehaviourTests.window()
        window.contentView?.addSubview(surface)
        let quietRows = surface.fillRows

        // Act
        surface.showTrust(ConversationTrust(changed: [], unsigned: [UnsignedDevicesOwner(user: Self.bob, name: UserText("Bob"), devices: 1)]))
        ComposerSurfaceTests.lay(surface)

        // Assert
        let row = surface.trustRow
        #expect(quietRows.isEmpty)
        #expect(surface.fillRows.count == 1)
        guard case .trust = surface.fillRows.first else {
            Issue.record("the trust row is not the box's first band: \(surface.fillRows)")
            return
        }
        #expect(!row.isHidden)
        #expect(row.frame.height == surface.fillRows.first?.height)
        #expect(Self.plain(row.sentence.stringValue) == "Bob has a device they haven't verified")
        #expect(row.sentence.accessibilityLabel() == row.sentence.stringValue)
        #expect(row.sentence.accessibilityRole() == .staticText)
        #expect(row.sentence.toolTip == "Those devices can't read what you send here. Only their owners can verify them.")
        #expect(row.sentence.accessibilityHelp() == row.sentence.toolTip)
        #expect(row.sentence.maximumNumberOfLines == 1)
        #expect(row.frame.height == 36)
        #expect(!surface.trustReview.isHidden)
        #expect(surface.trustReview.title == "Show Devices…")
        #expect(!surface.trustClose.isHidden)
        #expect(surface.trustClose.frame.minX >= row.sentence.frame.maxX)
        #expect(row.sentence.frame.maxX <= row.bounds.maxX)
    }

    /// A changed identity comes before devices nobody verified: the row says Alice's identity changed and that messages
    /// wait, offers Review Devices… as a link VoiceOver reads, and Review Devices… asks the host once.
    @Test func aChangedIdentityComesFirstAndReviewDevicesAsksTheHost() {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, formatting: false)
        var reviews = 0
        surface.reviewDevices = { reviews += 1 }

        // Act
        surface.showTrust(
            ConversationTrust(
                changed: [HeldPerson(user: Self.alice, name: UserText("Alice"), verified: true)],
                unsigned: [UnsignedDevicesOwner(user: Self.bob, name: UserText("Bob"), devices: 2)]))
        ComposerSurfaceTests.lay(surface)
        let row = surface.trustRow
        _ = surface.trustReview.sendAction(surface.trustReview.action, to: surface.trustReview.target)

        // Assert
        #expect(
            Self.plain(row.sentence.stringValue)
                == "Alice's identity changed. Messages you send here wait until you verify them again or choose Send Anyway.")
        #expect(!surface.trustReview.isHidden)
        #expect(surface.trustReview.title == "Review Devices…")
        #expect(surface.trustReview.accessibilityRole() == .link)
        #expect(surface.trustReview.frame.minX >= row.sentence.frame.maxX)
        #expect(reviews == 1)
    }

    /// This Mac not verified (the owner's report 9): every person here whose client follows the specification hides what is
    /// sent from it, so the row says so before anything but a changed identity, its Verify This Mac… asks the host to start
    /// verifying, and its close covers this Mac's line itself (the host keeps it closed until the next launch); it never
    /// blames the people here.
    @Test func anUnverifiedMacSaysPeopleMayNotSeeWhatIsSentAndOffersVerifyThisMac() {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, formatting: false)
        var verifies = 0
        var reviews = 0
        surface.verifyThisMac = { verifies += 1 }
        surface.reviewDevices = { reviews += 1 }
        let unsigned = [UnsignedDevicesOwner(user: Self.bob, name: UserText("Bob"), devices: 1)]

        // Act
        surface.showTrust(ConversationTrust(changed: [], unsigned: unsigned, thisMacUnverified: true))
        ComposerSurfaceTests.lay(surface)
        let words = Self.plain(surface.trustRow.sentence.stringValue)
        let link = surface.trustReview.isHidden ? nil : surface.trustReview.title
        let closable = !surface.trustClose.isHidden
        _ = surface.trustReview.sendAction(surface.trustReview.action, to: surface.trustReview.target)
        let behindChange = ComposerTrustCopy(
            ConversationTrust(changed: [HeldPerson(user: Self.alice, name: UserText("Alice"), verified: true)], unsigned: [], thisMacUnverified: true))

        // Assert
        #expect(words == "This Mac isn't verified, so some people may not see what you send from it.")
        #expect(link == "Verify This Mac…")
        #expect(closable)
        #expect(ComposerTrustCopy(ConversationTrust(changed: [], unsigned: unsigned, thisMacUnverified: true))?.covers == [ComposerTrustCopy.thisMacCover])
        #expect(verifies == 1)
        #expect(reviews == 0)
        #expect(behindChange?.offersReview == true)
        #expect(!ConversationTrust(changed: [], unsigned: [], thisMacUnverified: true).isQuiet)
    }

    /// The line about this Mac at the narrowest composer (the critic's A124): it wraps instead of being cut, every word of
    /// it shows, and its link and close sit beside its first line; the closable line about unverified devices still takes
    /// one line.
    @Test func theUnverifiedMacLineWrapsWholeAtTheNarrowestWidth() {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, formatting: false)
        surface.frame.size.width = 380

        // Act
        surface.showTrust(ConversationTrust(changed: [], unsigned: [], thisMacUnverified: true))
        ComposerSurfaceTests.lay(surface)
        let row = surface.trustRow
        let lines = row.lines(forWidth: row.bounds.width)
        let needed = row.sentence.sizeThatFits(CGSize(width: row.sentence.frame.width, height: .greatestFiniteMagnitude)).height

        // Assert
        #expect(lines >= 2)
        #expect(row.sentence.frame.height >= needed.rounded(.down))
        #expect(row.sentence.lineBreakMode == .byWordWrapping)
        #expect(abs(surface.trustClose.frame.midY - surface.trustReview.frame.midY) <= 4)
        #expect(surface.trustClose.frame.minY < row.sentence.frame.midY)
    }

    /// Review Devices sits on the first line of a wrapped trust notice.
    @Test func wrappedTrustNoticeAlignsItsActionWithTheFirstLine() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, formatting: false)
        let row = surface.trustRow
        let person = HeldPerson(user: try UserId("@sender:example.org"), name: UserText("Sender"), verified: true)
        let width: CGFloat = 375

        // Act
        surface.showTrust(ConversationTrust(changed: [person], unsigned: []))
        row.setFrameSize(NSSize(width: width, height: ComposerFillRow.trust(lines: row.lines(forWidth: width)).height))
        row.layout()
        let sentenceBaseline = row.sentence.frame.minY + row.sentence.firstBaselineOffsetFromTop
        let cell = try #require(surface.trustReview.cell)
        let title = cell.titleRect(forBounds: surface.trustReview.bounds)
        let titleTop = surface.trustReview.isFlipped ? title.minY : surface.trustReview.bounds.maxY - title.maxY
        let actionBaseline = surface.trustReview.frame.minY + titleTop + surface.trustReview.firstBaselineOffsetFromTop

        // Assert
        #expect(row.sentence.frame.height >= 2 * surface.trustReview.frame.height)
        #expect(abs(sentenceBaseline - actionBaseline) <= 0.5)
        #expect(surface.trustReview.frame.minY >= 0 && surface.trustReview.frame.maxX <= row.bounds.maxX)
    }

    /// The row goes when its cause goes: a conversation that turns quiet shows no row and no band.
    @Test func theRowGoesWhenTheConversationTurnsQuiet() {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, formatting: false)
        surface.showTrust(ConversationTrust(changed: [], unsigned: [UnsignedDevicesOwner(user: Self.bob, name: UserText("Bob"), devices: 1)]))
        ComposerSurfaceTests.lay(surface)
        let shown = surface.fillRows.count

        // Act
        surface.showTrust(.quiet)
        ComposerSurfaceTests.lay(surface)

        // Assert
        #expect(shown == 1)
        #expect(surface.fillRows.isEmpty)
        #expect(surface.trustRow.isHidden)
    }

    /// A changed identity names one person by name, two by both names and more by their count; the one line about devices
    /// their owners have not verified leads with the names, three by name and from four the first two and how many more,
    /// and counts a person's devices; a quiet conversation has no words.
    @Test func theWordsNameOneOrTwoPeopleAndCountMore() {
        // Arrange
        let people = [(Self.alice, "alice"), (Self.bob, "bob"), (Self.carol, "carol")]
        let changed = people.map { HeldPerson(user: $0.0, name: UserText($0.1), verified: false) }
        let unsigned = people.map { UnsignedDevicesOwner(user: $0.0, name: UserText($0.1), devices: 1) }

        // Act
        let words = [
            ComposerTrustCopy(ConversationTrust(changed: Array(changed.prefix(2)), unsigned: [])),
            ComposerTrustCopy(ConversationTrust(changed: changed, unsigned: [])),
            ComposerTrustCopy(ConversationTrust(changed: [], unsigned: [UnsignedDevicesOwner(user: Self.bob, name: UserText("bob"), devices: 3)])),
            ComposerTrustCopy(ConversationTrust(changed: [], unsigned: Array(unsigned.prefix(2)))),
            ComposerTrustCopy(ConversationTrust(changed: [], unsigned: unsigned)),
            ComposerTrustCopy(
                ConversationTrust(changed: [], unsigned: unsigned + [UnsignedDevicesOwner(user: try! UserId("@dan:example.org"), name: UserText("dan"), devices: 1)])),
        ].map { $0.map { Self.plain($0.sentence) } }

        // Assert
        #expect(
            words == [
                "alice and bob changed identity. Messages you send here wait until you verify them again or choose Send Anyway.",
                "3 people here changed identity. Messages you send here wait until you verify them again or choose Send Anyway.",
                "bob has 3 devices they haven't verified",
                "alice and bob have devices they haven't verified",
                "alice, bob and carol have devices they haven't verified",
                "alice, bob and 2 others have devices they haven't verified",
            ])
        #expect(ComposerTrustCopy(.quiet) == nil)
    }

    /// The close control hides the line at once and hands the host every device the line covered; a changed identity
    /// and devices Fabric could not get have no close control.
    @Test func closingTheLineHidesItAndHandsOnTheDevicesItCovered() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, formatting: false)
        var closed: [Set<String>] = []
        surface.closeTrustLine = { closed.append($0) }
        let owners = [
            UnsignedDevicesOwner(user: Self.alice, name: UserText("alice"), devices: 1, deviceIDs: [try DeviceId("PHONE")]),
            UnsignedDevicesOwner(user: Self.bob, name: UserText("bob"), devices: 2, deviceIDs: [try DeviceId("LAPTOP"), try DeviceId("TABLET")]),
        ]
        surface.showTrust(ConversationTrust(changed: [], unsigned: owners))
        ComposerSurfaceTests.lay(surface)

        // Act
        _ = surface.trustClose.sendAction(surface.trustClose.action, to: surface.trustClose.target)
        ComposerSurfaceTests.lay(surface)
        let changed = ComposerTrustCopy(ConversationTrust(changed: [HeldPerson(user: Self.alice, name: UserText("alice"), verified: true)], unsigned: owners))
        let unread = ComposerTrustCopy(ConversationTrust(changed: [], unsigned: [], unreadDevices: [UnreadDevicesOwner(user: Self.bob, name: UserText("bob"))]))

        // Assert
        #expect(closed == [["@alice:example.org|PHONE", "@bob:example.org|LAPTOP", "@bob:example.org|TABLET"]])
        #expect(surface.trustRow.isHidden)
        #expect(surface.fillRows.isEmpty)
        #expect(changed?.closable == false)
        #expect(unread?.closable == false)
    }

    /// The box does not move when the line closes or comes back: on every layout pass the tool row and the placeholder
    /// keep their distance from the surface's bottom edge, and the surface grows and shrinks by the line's band alone:
    /// 35 pt, its 36 pt less the 1 pt rule it shares with the box's top edge.
    @Test func theBoxStaysPutWhenTheLineClosesOrComesBack() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, formatting: false)
        let window = ComposerSurfaceBehaviourTests.window()
        window.contentView?.addSubview(surface)
        let owner = UnsignedDevicesOwner(user: Self.bob, name: UserText("bob"), devices: 1, deviceIDs: [try DeviceId("PHONE")])
        var passes: [(height: CGFloat, tools: CGFloat, text: CGFloat)] = []
        let record = {
            let tools = surface.convert(surface.plusButton.bounds, from: surface.plusButton)
            let text = surface.convert(surface.placeholderField.bounds, from: surface.placeholderField)
            let fromBottom: (NSRect) -> CGFloat = { surface.isFlipped ? surface.bounds.height - $0.maxY : $0.minY }
            passes.append((surface.frame.height, fromBottom(tools), fromBottom(text)))
        }
        surface.heightChanged = {
            ComposerSurfaceTests.lay(surface)
            record()
        }
        ComposerSurfaceTests.lay(surface)
        record()

        // Act
        surface.showTrust(ConversationTrust(changed: [], unsigned: [owner]))
        ComposerSurfaceTests.lay(surface)
        record()
        _ = surface.trustClose.sendAction(surface.trustClose.action, to: surface.trustClose.target)
        ComposerSurfaceTests.lay(surface)
        record()
        surface.showTrust(ConversationTrust(changed: [], unsigned: [owner]))
        ComposerSurfaceTests.lay(surface)
        record()

        // Assert
        let quiet = try #require(passes.first)
        #expect(passes.allSatisfy { $0.tools == quiet.tools && $0.text == quiet.text }, "\(passes)")
        #expect(Set(passes.map(\.height)) == [quiet.height, quiet.height + 35], "\(passes)")
    }

    /// Show Devices… ends the line about devices their owners have not verified, before its close control, and asks the
    /// host to list exactly the people it is about, however many; a changed identity offers Review Devices… instead.
    @Test func showDevicesListsThePeopleTheLineIsAbout() {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, formatting: false)
        let owners = [(Self.alice, "alice"), (Self.bob, "bob"), (Self.carol, "carol")].map { UnsignedDevicesOwner(user: $0.0, name: UserText($0.1), devices: 1) }
        var listed: [[UserId]] = []
        var reviews = 0
        surface.showPeople = { listed.append($0) }
        surface.reviewDevices = { reviews += 1 }

        // Act
        surface.showTrust(ConversationTrust(changed: [], unsigned: owners))
        ComposerSurfaceTests.lay(surface)
        let row = surface.trustRow
        let title = surface.trustReview.title
        let hidden = surface.trustReview.isHidden
        _ = surface.trustReview.sendAction(surface.trustReview.action, to: surface.trustReview.target)
        let two = ComposerTrustCopy(ConversationTrust(changed: [], unsigned: Array(owners.prefix(2))))
        let changed = ComposerTrustCopy(ConversationTrust(changed: [HeldPerson(user: Self.alice, name: UserText("alice"), verified: false)], unsigned: owners))

        // Assert
        #expect(!hidden)
        #expect(title == "Show Devices…")
        #expect(listed == [[Self.alice, Self.bob, Self.carol]])
        #expect(reviews == 0)
        #expect(surface.trustReview.accessibilityRole() == .link)
        #expect(surface.trustReview.frame.minX >= row.sentence.frame.maxX)
        #expect(surface.trustReview.frame.maxX <= surface.trustClose.frame.minX)
        #expect(two?.showsPeople == [Self.alice, Self.bob])
        #expect(changed?.showsPeople == [])
        #expect(changed?.offersReview == true)
    }

    /// Devices Fabric could not get come after a changed identity and before devices nobody verified: the row says what
    /// is sent may not reach the person yet and that Fabric keeps asking, with no button, for one, two or more people.
    @Test func devicesFabricCouldNotGetComeBetweenAChangedIdentityAndUnverifiedDevices() {
        // Arrange
        let unread = [(Self.alice, "alice"), (Self.bob, "bob"), (Self.carol, "carol")].map { UnreadDevicesOwner(user: $0.0, name: UserText($0.1)) }
        let unsigned = [UnsignedDevicesOwner(user: Self.bob, name: UserText("bob"), devices: 1)]
        let changed = [HeldPerson(user: Self.alice, name: UserText("alice"), verified: false)]

        // Act
        let one = ComposerTrustCopy(ConversationTrust(changed: [], unsigned: unsigned, unreadDevices: Array(unread.prefix(1))))
        let two = ComposerTrustCopy(ConversationTrust(changed: [], unsigned: [], unreadDevices: Array(unread.prefix(2))))
        let many = ComposerTrustCopy(ConversationTrust(changed: [], unsigned: [], unreadDevices: unread))
        let withChange = ComposerTrustCopy(ConversationTrust(changed: changed, unsigned: [], unreadDevices: unread))

        // Assert
        #expect(
            one.map { Self.plain($0.sentence) }
                == "Fabric couldn't get alice's devices from their server, so what you send here may not reach them yet. Fabric keeps asking and sends the keys when their server answers.")
        #expect(
            two.map { Self.plain($0.sentence) }
                == "Fabric couldn't get the devices of alice and bob from their servers, so what you send here may not reach them yet. Fabric keeps asking and sends the keys when their servers answer.")
        #expect(many.map { Self.plain($0.sentence) }?.hasPrefix("Fabric couldn't get the devices of 3 people here") == true)
        #expect(one?.offersReview == false)
        #expect(withChange?.offersReview == true)
    }

    /// Devices whose keys failed the check come last: the row says so only when no one has unverified devices, counts one
    /// person's devices, names two people and counts more, says what fixes it (signing in again on that device, which is
    /// the other person's to do), and offers nothing to press here; it never blames verification or the server.
    @Test func devicesAServerListsWronglyComeLastWithNothingToPress() {
        // Arrange
        let wrong = [(Self.alice, "alice"), (Self.bob, "bob"), (Self.carol, "carol")].map {
            UnsignedDevicesOwner(user: $0.0, name: UserText($0.1), devices: 1)
        }
        let unsigned = [UnsignedDevicesOwner(user: Self.bob, name: UserText("bob"), devices: 1)]

        // Act
        let one = ComposerTrustCopy(ConversationTrust(changed: [], unsigned: [], wronglyListed: Array(wrong.prefix(1))))
        let oneMany = ComposerTrustCopy(
            ConversationTrust(changed: [], unsigned: [], wronglyListed: [UnsignedDevicesOwner(user: Self.bob, name: UserText("bob"), devices: 2)]))
        let two = ComposerTrustCopy(ConversationTrust(changed: [], unsigned: [], wronglyListed: Array(wrong.prefix(2))))
        let many = ComposerTrustCopy(ConversationTrust(changed: [], unsigned: [], wronglyListed: wrong))
        let behindUnsigned = ComposerTrustCopy(ConversationTrust(changed: [], unsigned: unsigned, wronglyListed: wrong))

        // Assert
        #expect(
            one.map { Self.plain($0.sentence) }
                == "One of alice's devices has keys that don't check out, so it won't get what you send here. Signing in again on that device fixes it.")
        #expect(
            oneMany.map { Self.plain($0.sentence) }
                == "2 of bob's devices have keys that don't check out, so they won't get what you send here. Signing in again on those devices fixes it.")
        #expect(two.map { Self.plain($0.sentence) }?.hasPrefix("Devices of alice and bob have keys that don't check out") == true)
        #expect(many.map { Self.plain($0.sentence) }?.hasPrefix("3 people here have a device with keys that don't check out") == true)
        #expect([one, oneMany, two, many].allSatisfy { copy in copy.map { !$0.sentence.contains("server") && !$0.sentence.contains("verif") } == true })
        #expect(behindUnsigned.map { Self.plain($0.sentence) }?.contains("haven't verified") == true)
        #expect(one?.offersReview == false)
        #expect(!ConversationTrust(changed: [], unsigned: [], wronglyListed: Array(wrong.prefix(1))).isQuiet)
    }
}
