import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricComponents
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricPresentation
import FabricProtocol
import FabricStrings
import FabricSync
import FabricUI
import Foundation
import ImageIO
import Testing

/// What the details show for a conversation's facts (DESIGN.md 3.13.2 to 3.13.4, 3.13.6), through `DetailsPlan`, the
/// one statement of the rows' gates the production window builds the sheet and the panel from: each gated row is
/// present exactly when the room's power and the account allow it, and the notification level reads the room's rules.
@MainActor
@Suite
struct DetailsPlanTests {
    /// The user.
    nonisolated static let me = try! UserId("@me:fabric.test")
    /// The room's creator.
    nonisolated static let alice = try! UserId("@alice:fabric.test")
    /// The room.
    nonisolated static let room = try! RoomId("!room0:fabric.test")

    /// Shared Conversations says the list is empty only when the completed read can establish it.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func sharedConversationsDistinguishWaitingPartialAndEmpty(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 400, height: 300)
        let waiting = DetailsPlan.sharedCards([], server: .loading(total: nil), caption: .thisMacOnly)
        let partial = DetailsPlan.sharedCards([], server: .notServed, caption: .thisMacOnly)
        let failed = DetailsPlan.sharedCards([], server: .unavailable(.unavailable), caption: .serverDidNotList)
        let refused = DetailsPlan.sharedCards([], server: .unavailable(.notAllowed), caption: .serverDidNotList)
        let empty = DetailsPlan.sharedCards([], server: .complete(total: 0), caption: .none)
        let details = DetailsPage.cards(title: L10n.detailsSharedConversations(), cards: waiting) { _ in }
        let page = try #require(details.cards)
        page.frame.size = size

        // Act
        let blankBeforeDelay = page.loadingRow == nil
        page.showLoadingRow(true)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in page })
        let loading = try #require(page.loadingRow)
        let visibleShapes = loading.shapes.filter { $0.frame.width > 0 }
        page.showLoadingRow(false)
        page.show(partial)
        let localOnly = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in page })
        page.show(failed)
        let remoteFailed = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in page })

        // Assert
        #expect(blankBeforeDelay && waiting.isEmpty)
        #expect(bitmap.pixelsHigh == 600)
        #expect(localOnly.pixelsHigh == 600 && remoteFailed.pixelsHigh == 600)
        #expect(visibleShapes.count == 3)
        #expect(loading.frame.minY == 16)
        #expect(partial.flatMap(\.rows) == [.note(L10n.detailsSharedOnThisMac())])
        #expect(page.cards.flatMap(\.rows) == [.note(L10n.detailsSharedServerFailed()), .button(title: L10n.detailsTryAgain(), command: .tryAgain)])
        #expect(refused.flatMap(\.rows) == [.note(L10n.detailsSharedServerFailed())])
        #expect(empty.flatMap(\.rows) == [.note(L10n.detailsSharedNone())])
        #expect(page.loadingRow == nil)
    }

    /// An unsuccessful remote profile read keeps the identity and takes away the verification action (C-49).
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func profileServerTroubleKeepsKnownIdentity(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let loaded = DetailsPlan.personPage(of: Self.alice, name: "Mara", own: Self.me, account: Self.account())
        let failed = DetailsPlan.personPage(of: Self.alice, name: loaded.name, own: Self.me, account: Self.account(), serverUnavailable: true)
        let body = ProfileBodyView(content: loaded, inset: 14) { _ in }
        let offerBefore = body.cardViews.flatMap(\.rowViews).contains { $0.rowCommand == .verify }

        // Act
        body.show(failed)
        let size = CGSize(width: 380, height: body.height(forWidth: 380))
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in body })

        // Assert
        #expect(offerBefore)
        #expect(bitmap.pixelsWide == 760)
        #expect(body.content.name == loaded.name && body.userID.stringValue == loaded.userID)
        #expect(body.serverStatus.stringValue == L10n.detailsProfileServerUnavailable())
        #expect(!body.serverStatus.isHidden && body.serverStatus.font?.pointSize == 13)
        #expect(body.serverStatus.frame.minY > body.userID.frame.maxY)
        #expect(!body.cardViews.flatMap(\.rowViews).contains { $0.rowCommand == .verify })
    }

    /// The user's own page offers Set a status where a status can be kept and edits only the fields the server lets
    /// them change; another person's page offers Message and neither.
    @Test func ownPageOffersStatusAndTheEditsTheServerAllows() {
        // Arrange
        let advertised = Knowledge<SupportedVersions>.known(SupportedVersions(versions: ["v1.1", "v1.16"]))
        let managed = ServerCapabilities(profileFields: ProfileFieldsCapability(enabled: true, allowed: ["avatar_url"]))
        let nameManaged = AccountCapabilities(
            access: .member, versions: advertised,
            policy: AccountManagementPolicy(versions: advertised, capabilities: .known(managed), authMetadata: .confirmedAbsent))

        // Act
        let own = DetailsPlan.personPage(of: Self.me, name: "Me", own: Self.me, account: Self.account())
        let noStatus = DetailsPlan.personPage(of: Self.me, name: "Me", own: Self.me, account: Self.account(), statusOffered: false)
        let guest = DetailsPlan.personPage(of: Self.me, name: "Me", own: Self.me, account: Self.account(.guest))
        let photoOnly = DetailsPlan.personPage(of: Self.me, name: "Me", own: Self.me, account: nameManaged)
        let other = DetailsPlan.personPage(of: Self.alice, name: "Alice", own: Self.me, account: Self.account())

        // Assert
        #expect(own.buttons == [.setStatus, .overflow] && own.edits == [.name, .photo])
        #expect(noStatus.buttons == [.overflow])
        #expect(!guest.buttons.contains(.setStatus))
        #expect(photoOnly.edits == [.photo])
        #expect(other.buttons == [.message, .overflow] && other.edits.isEmpty)
    }

    /// A member account, or a guest one, on a server advertising `version`.
    static func account(_ access: AccountAccess = .member, version: String = "v1.11") -> AccountCapabilities {
        AccountCapabilities(access: access, versions: .known(SupportedVersions(versions: [version])))
    }

    /// The facts of a joined room version 11 room created by Alice where the user's power is `power` and the power
    /// levels say `levels` besides.
    static func facts(
        power: Int, levels: String = #""invite":50,"state_default":50,"events":{"m.room.name":50,"m.space.child":100}"#, isSpace: Bool = false,
        membership: DetailsMembership = .joined, favourite: Bool = false, notifications: RoomNotificationState? = nil
    ) throws -> DetailsRoomFacts {
        let rules = KnownRoomVersion.v11.rules
        let creators = try rules.creators(createSender: alice, content: try JSONDocument.parse(Array(#"{"room_version":"11"}"#.utf8)).root)
        let json = #"{"users":{"@me:fabric.test":\#(power),"@alice:fabric.test":100},\#(levels)}"#
        let parsed = try rules.powerLevels(from: try JSONDocument.parse(Array(json.utf8)).root, creators: creators)
        let capabilities = RoomCapabilities(
            user: me, powerReading: .known(RoomPowerFacts(rules: rules, creators: creators, levels: parsed)), membership: .joined, encryption: .unencrypted)
        return DetailsRoomFacts(
            topic: "", alias: nil, encryption: .unencrypted, capabilities: capabilities, isSpace: isSpace, membership: membership, joinedCount: 2,
            favourite: favourite, notifications: notifications)
    }

    /// The sheet of `facts` for `account`.
    static func sheet(_ facts: DetailsRoomFacts, account: AccountCapabilities = account()) -> DetailsSheetContent {
        DetailsPlan.sheet(name: "Design Review", room: room, facts: facts, access: .restricted, account: account, isGroup: false, members: nil)
    }

    /// The titles of every row of `cards`.
    static func titles(_ cards: [DetailsCard]) -> [String] {
        cards.flatMap(\.rows).map { row in
            switch row {
            case .label(let label): label.label
            case .toggle(let title, _, _), .notificationLevel(let title, _, _), .staticValue(_, let title, _), .action(let title, _, _, _): title
            case .disclosure(let disclosure): disclosure.title
            case .choice(let choice): choice.title
            case .note(let text): text
            case .conversation(let conversation): conversation.name
            case .link(let title, _), .button(let title, _): title
            }
        }
    }

    /// The Encryption page counts the people with devices they have not verified once, as the last row, in a room of any
    /// size (DESIGN 3.11.8: above ten people the composer says nothing of them), and the row lists them in the Members tab;
    /// with nobody to count, and in a room the account is not joined to, there is no such row.
    @Test func encryptionPageCountsThePeopleWithUnverifiedDevices() throws {
        // Arrange
        let base = try Self.facts(power: 0)
        let encrypted = { (membership: DetailsMembership) in
            DetailsRoomFacts(
                topic: "", alias: nil, encryption: .encrypted(historyShared: false), capabilities: base.capabilities, isSpace: false, membership: membership,
                joinedCount: 40, keySharing: DetailsKeySharingState(account: .unverifiedPeople, room: nil))
        }

        // Act
        let twelve = DetailsPlan.encryptionCards(facts: encrypted(.joined), account: Self.account(), unverifiedPeople: 12)
        let one = DetailsPlan.encryptionCards(facts: encrypted(.joined), account: Self.account(), unverifiedPeople: 1)
        let none = DetailsPlan.encryptionCards(facts: encrypted(.joined), account: Self.account(), unverifiedPeople: 0)
        let held = DetailsPlan.encryptionCards(facts: encrypted(.held), account: Self.account(), unverifiedPeople: 12)

        // Assert
        guard case .disclosure(let row) = twelve.last?.rows.last else {
            Issue.record("the page's last row is not the count: \(String(describing: twelve.last?.rows))")
            return
        }
        #expect(row.title == "12 people have devices they haven't verified")
        #expect(row.command == .showUnverifiedPeople)
        #expect(Self.titles(one).last == "1 person has devices they haven't verified")
        #expect(!Self.titles(none).contains { $0.contains("haven't verified") })
        #expect(!Self.titles(held).contains { $0.contains("haven't verified") })
    }

    /// The Encryption page of an encrypted room whose history is shared (3.13.15): the row with both sentences, then
    /// "Send message keys to:" with Use Default naming the account's choice, a separator, the four policies, the room's
    /// override chosen and its effect under it, then what widening the choice opens (the last week's messages); a held
    /// room's page leaves the key sharing card out, and an unencrypted room has no page.
    @Test func encryptionPageOffersKeySharingWhileJoined() throws {
        // Arrange
        let base = try Self.facts(power: 0)
        let encrypted = { (membership: DetailsMembership) in
            DetailsRoomFacts(
                topic: "", alias: nil, encryption: .encrypted(historyShared: true), capabilities: base.capabilities, isSpace: false, membership: membership,
                joinedCount: 2, keySharing: DetailsKeySharingState(account: .unverifiedPeople, room: .verifiedPeople))
        }

        // Act
        let joined = DetailsPlan.encryptionCards(facts: encrypted(.joined), account: Self.account())
        let held = DetailsPlan.encryptionCards(facts: encrypted(.held), account: Self.account())
        let plain = DetailsPlan.encryptionCards(facts: base, account: Self.account())
        let choice = joined.flatMap(\.rows).compactMap { row -> DetailsChoiceRow? in
            if case .choice(let choice) = row { choice } else { nil }
        }.first

        // Assert
        #expect(
            Self.titles(joined) == [
                L10n.detailsEncrypted(), "\(L10n.detailsEncryptedExplanation()) \(L10n.detailsSharedHistoryExplanation())", L10n.detailsSendKeysTo(),
                L10n.detailsKeysVerifiedPeopleEffect(), L10n.detailsKeysWidening(),
            ])
        #expect(
            choice?.items.map(\.title) == [
                L10n.detailsKeysUseDefault(policy: L10n.detailsKeysUnverifiedPeople()), L10n.detailsKeysEveryone(), L10n.detailsKeysVerifiedDevices(),
                L10n.detailsKeysUnverifiedPeople(), L10n.detailsKeysVerifiedPeople(),
            ])
        #expect(
            choice?.items.map(\.command) == [
                .keySharing(nil), .keySharing(.everyone), .keySharing(.verifiedDevices), .keySharing(.unverifiedPeople), .keySharing(.verifiedPeople),
            ])
        #expect(choice?.chosen == 4)
        #expect(choice?.separatorAfter == 0)
        #expect(held.count == 1)
        #expect(plain.isEmpty)
    }

    /// The fourth choice (EI 1.18): the stored `allDevices` reads as Everyone, which the menu lists first and whose line
    /// under it says its risk, and choosing Everyone writes `allDevices`; every other choice keeps its own policy both ways.
    @Test func everyoneIsEveryDeviceAndSaysItsRisk() throws {
        // Arrange
        let base = try Self.facts(power: 0)
        let stored = SharingPolicySettings(account: .notChosen, room: .overrides(.allDevices))

        // Act
        let state = DetailsKeySharingState(stored)
        let facts = DetailsRoomFacts(
            topic: "", alias: nil, encryption: .encrypted(historyShared: false), capabilities: base.capabilities, isSpace: false, membership: .joined,
            joinedCount: 2, keySharing: state)
        let cards = DetailsPlan.encryptionCards(facts: facts, account: Self.account())
        let roundTrips = SharingPolicy.allCases.map { policy in
            DetailsKeySharingState.policy(DetailsKeySharingState(SharingPolicySettings(account: .chosen(policy), room: .inheritsAccount)).account)
        }

        // Assert
        #expect(state == DetailsKeySharingState(account: .everyone, room: .everyone))
        #expect(DetailsKeySharing.allCases.first == .everyone)
        #expect(DetailsKeySharingState.policy(.everyone) == .allDevices)
        #expect(roundTrips == SharingPolicy.allCases)
        #expect(Self.titles(cards).suffix(2) == [L10n.detailsKeysEveryoneEffect(), L10n.detailsKeysWidening()])
    }

    /// A person whose server lists some of their devices wrongly (EI 1.14): their page says how many, as a row with
    /// nothing to press, beside Verify; one device reads in the singular, and a person with none has no such row.
    @Test func aPersonsPageCountsTheDevicesTheirServerListsWronglyWithNothingToPress() {
        // Arrange
        let account = Self.account()

        // Act
        let two = DetailsPlan.personCards(name: "Bob", account: account, trust: PersonTrust(standing: .unverified, wronglyListed: 2))
        let one = DetailsPlan.personCards(name: "Bob", account: account, trust: PersonTrust(standing: .verified, wronglyListed: 1))
        let none = DetailsPlan.personCards(name: "Bob", account: account, trust: PersonTrust(standing: .unverified))
        let rows = two.flatMap(\.rows).filter { row in
            if case .staticValue(_, let title, _) = row { title == L10n.detailsWronglyListedMany(count: 2) } else { false }
        }

        // Assert
        #expect(Self.titles(two).contains(L10n.detailsWronglyListedMany(count: 2)))
        #expect(rows.count == 1)
        #expect(Self.titles(one).contains(L10n.detailsWronglyListedOne()))
        #expect(!Self.titles(none).contains { $0 == L10n.detailsWronglyListedOne() || $0 == L10n.detailsWronglyListedMany(count: 2) })
    }

    /// A person whose identity changed, after the account verified them or since it first saw them, has a page that says
    /// so above Verify…, with the warning shield and nothing to press; a person whose identity never changed has no such row
    /// (the composer and the timeline say it too; the page said nothing, so a broken verification read as never verified).
    @Test func aPersonsPageSaysTheirIdentityChanged() {
        // Arrange
        let account = Self.account()
        let changed = L10n.detailsIdentityChanged(name: UserText("Bob"))

        // Act
        let broken = DetailsPlan.personCards(name: "Bob", account: account, trust: PersonTrust(standing: .verificationBroken))
        let unacknowledged = DetailsPlan.personCards(name: "Bob", account: account, trust: PersonTrust(standing: .changed))
        let unverified = DetailsPlan.personCards(name: "Bob", account: account, trust: PersonTrust(standing: .unverified))
        let verified = DetailsPlan.personCards(name: "Bob", account: account, trust: PersonTrust(standing: .verified))
        let rows = broken.flatMap(\.rows).filter { row in
            if case .staticValue(.exclamationmarkShield, let title, nil) = row { title == changed } else { false }
        }

        // Assert
        #expect(rows.count == 1)
        #expect(Array(Self.titles(broken).prefix(2)) == [changed, L10n.detailsVerifyPerson(name: UserText("Bob"))])
        #expect(Self.titles(unacknowledged).first == changed)
        #expect(!Self.titles(unverified).contains(changed) && !Self.titles(verified).contains(changed))
    }

    /// The switches show what the conversation holds: Send Read Receipts off in the sheet and in the profile panel when the
    /// switches say so; Show Joins and Leaves is no row of the details any more (the Activity row took its place, DESIGN
    /// 3.8.8.5).
    @Test func switchRowsShowTheConversationsValues() throws {
        // Arrange
        let facts = try Self.facts(power: 0)
        let off = DetailsSwitches(readReceipts: false, joinsAndLeaves: false)

        // Act
        let sheet = DetailsPlan.sheet(name: "Design Review", room: Self.room, facts: facts, access: .restricted, account: Self.account(), isGroup: false, members: nil, switches: off)
        let panel = DetailsPlan.profile(of: Self.alice, name: "Alice", facts: facts, account: Self.account(), switches: off)
        let values = { (cards: [DetailsCard]) in
            cards.flatMap(\.rows).compactMap { row -> Bool? in
                if case .toggle(_, let isOn, _) = row { isOn } else { nil }
            }
        }

        // Assert
        #expect(values(sheet.about) == [false])
        #expect(values(panel.cards) == [false])
    }

    /// Ledger A116: Leave conversation, the About tab's one destructive action, closes the tab in a card of its own after
    /// Report, with a topic or without one, never under the name and topic nearest the tabs.
    @Test func leaveClosesAboutInACardOfItsOwn() throws {
        // Arrange
        let bare = try Self.facts(power: 0)
        let withTopic = DetailsRoomFacts(
            topic: "Launch planning", alias: nil, encryption: .unencrypted, capabilities: bare.capabilities, isSpace: false, membership: .joined,
            joinedCount: 2, favourite: false, notifications: nil)
        let leave = L10n.detailsLeave()

        // Act
        let layouts = [Self.sheet(bare).about, Self.sheet(withTopic).about].map { cards in cards.map { Self.titles([$0]) } }

        // Assert
        for cards in layouts {
            #expect(cards.count > 2 && cards.last == [leave], "\(cards)")
            #expect(!cards.dropLast().joined().contains(leave), "\(cards)")
        }
        #expect(layouts[1].dropLast().joined().contains(L10n.detailsReportConversation()) == layouts[0].dropLast().joined().contains(L10n.detailsReportConversation()))
    }

    /// The Name row's Edit link shows only where the user may change the name or the photo (`m.room.name` at 50 here):
    /// absent at power 0, present at 50, and absent again for a guest on a server older than v1.2 (3.13.6).
    @Test func changeNameHiddenWhenNameStateDenied() throws {
        // Arrange
        let below = try Self.facts(power: 0)
        let reaching = try Self.facts(power: 50)

        // Act
        let link = { (content: DetailsSheetContent) -> DetailsCommand? in
            guard case .label(let name) = content.about.first?.rows.first else {
                return nil
            }
            return name.link?.command
        }
        let denied = link(Self.sheet(below))
        let allowed = link(Self.sheet(reaching))
        let oldGuest = link(Self.sheet(reaching, account: Self.account(.guest, version: "v1.1")))

        // Assert
        #expect(denied == nil)
        #expect(allowed == .editName)
        #expect(oldGuest == nil)
    }

    /// Add People (the Members tab's first row) needs the room's `invite` level: absent at power 0 with `invite` at 50,
    /// present at 50; a guest on v1.1 never gets it.
    @Test func addCellNeedsTheInviteLevel() throws {
        // Arrange
        let below = try Self.facts(power: 0)
        let reaching = try Self.facts(power: 50)
        let rows = { (canInvite: Bool) in
            DetailsMembersFeed.rows(
                of: .loading, facts: DetailsMemberFacts(own: Self.me, canInvite: canInvite, capabilities: reaching.capabilities))
        }

        // Act
        let denied = DetailsPlan.canInvite(facts: below, account: Self.account())
        let allowed = DetailsPlan.canInvite(facts: reaching, account: Self.account())
        let oldGuest = DetailsPlan.canInvite(facts: reaching, account: Self.account(.guest, version: "v1.1"))

        // Assert
        #expect(!denied)
        #expect(allowed)
        #expect(!oldGuest)
        #expect(rows(allowed).rows.first == .addPeople)
        #expect(rows(denied).rows == [.loadingAll])
    }

    /// A space's Invite People… shows where the user's power reaches its `invite` level and not below.
    @Test func spaceInvitePeopleNeedsTheInviteLevel() throws {
        // Arrange
        let below = try Self.facts(power: 0, isSpace: true)
        let reaching = try Self.facts(power: 50, isSpace: true)

        // Act
        let denied = Self.titles(Self.sheet(below).about)
        let allowed = Self.titles(Self.sheet(reaching).about)

        // Assert
        #expect(!denied.contains(L10n.detailsInvitePeople()))
        #expect(allowed.contains(L10n.detailsInvitePeople()))
    }

    /// A space's Browse Conversations is a full account's (the space hierarchy, ES 1.4.7): absent for a guest, present
    /// for a member.
    @Test func browseConversationsAbsentForGuests() throws {
        // Arrange
        let space = try Self.facts(power: 0, isSpace: true)

        // Act
        let guest = Self.titles(Self.sheet(space, account: Self.account(.guest)).about)
        let member = Self.titles(Self.sheet(space).about)

        // Assert
        #expect(!guest.contains(L10n.detailsBrowseConversations()))
        #expect(member.contains(L10n.detailsBrowseConversations()))
    }

    /// A space's Add Conversations… shows where the user may send `m.space.child` (100 here): to an admin, not to a
    /// moderator.
    @Test func spaceInfoOffersAddConversationsToAdmins() throws {
        // Arrange
        let moderator = try Self.facts(power: 50, isSpace: true)
        let admin = try Self.facts(power: 100, isSpace: true)

        // Act
        let moderatorRows = Self.titles(Self.sheet(moderator).about)
        let adminRows = Self.titles(Self.sheet(admin).about)

        // Assert
        #expect(!moderatorRows.contains(L10n.detailsAddConversations()))
        #expect(adminRows.contains(L10n.detailsAddConversations()))
    }

    /// For a guest the sheet's notification pill, the Person kind's Notifications row and Send Read Receipts are absent
    /// (per-room notification levels and receipts need a full account, ES 1.4.7); a member has all three.
    @Test func notificationLevelAndReceiptsAbsentForGuests() throws {
        // Arrange
        let room = try Self.facts(power: 0)
        let guest = Self.account(.guest)

        // Act
        let guestSheet = Self.sheet(room, account: guest)
        let memberSheet = Self.sheet(room)
        let guestPanel = DetailsPlan.profile(of: Self.alice, name: "Alice", facts: room, account: guest)
        let memberPanel = DetailsPlan.profile(of: Self.alice, name: "Alice", facts: room, account: Self.account())

        // Assert
        #expect(guestSheet.notifications == nil)
        #expect(!Self.titles(guestSheet.about).contains(L10n.detailsSendReadReceipts()))
        #expect(!Self.titles(guestPanel.cards).contains(L10n.detailsNotifications()))
        #expect(!Self.titles(guestPanel.cards).contains(L10n.detailsSendReadReceipts()))
        #expect(memberSheet.notifications != nil)
        #expect(Self.titles(memberSheet.about).contains(L10n.detailsSendReadReceipts()))
        #expect(Self.titles(memberPanel.cards).contains(L10n.detailsNotifications()))
        #expect(Self.titles(memberPanel.cards).contains(L10n.detailsSendReadReceipts()))
    }

    /// The level and the menu follow the room's rules: no rule reads the default level, and Hide Alerts then says
    /// nothing will notify, which is what it writes (the override); over an every-message default the menu offers
    /// Mentions and keywords between the two (C-423), which a room under the room rule reads and which writes that rule;
    /// a room hidden through the override reads Hide Alerts with nothing notifying; over a mentions-only default the room
    /// rule still reads Hide Alerts with mentions notifying; a notifying room rule over a mentions-only default reads
    /// Notify for Every Message, which only that default offers.
    @Test func notificationLevelFollowsTheRoomsRules() throws {
        // Arrange
        let state = { (setting: RoomNotificationSetting, base: RoomDefaultLevel) in
            DetailsPlan.notifications(RoomNotificationState(room: Self.room, setting: setting, defaultLevel: base))
        }
        let subtitle = { (shown: (level: DetailsNotificationLevel, menu: DetailsNotificationMenu)) -> String? in
            let menu = DetailsNotificationMenuBuilder.menu(shown.menu, current: shown.level, title: shown.level.title)
            return menu.items.first { $0.title == L10n.detailsHideAlerts() }?.subtitle
        }

        // Act
        let plain = state(.defaultSetting, .everyMessage)
        let roomRule = state(.mentionsAndKeywords, .everyMessage)
        let quietRule = state(.mentionsAndKeywords, .mentionsAndKeywordsOnly)
        let plainTitles = DetailsNotificationMenuBuilder.menu(plain.menu, current: plain.level, title: nil).items.map(\.title)
        let muted = state(.mute, .everyMessage)
        let lifted = state(.allMessages, .mentionsAndKeywordsOnly)
        let sheet = Self.sheet(try Self.facts(power: 0, notifications: RoomNotificationState(room: Self.room, setting: .mute, defaultLevel: .everyMessage)))

        // Assert
        #expect(plain.level == .defaultLevel(.everyMessage))
        #expect(subtitle(plain) == L10n.detailsHideAlertsNothingSubtitle())
        #expect(roomRule.level.title == L10n.detailsLevelMentions(), "\(roomRule.level)")
        #expect(DetailsPlan.setting(for: roomRule.level) == .mentionsAndKeywords)
        #expect(subtitle(roomRule) == L10n.detailsHideAlertsNothingSubtitle())
        #expect(plainTitles == [L10n.detailsUseDefaultEvery(), L10n.detailsLevelMentions(), L10n.detailsHideAlerts()], "\(plainTitles)")
        #expect(quietRule.level == .hidden)
        #expect(subtitle(quietRule) == L10n.detailsHideAlertsMentionsSubtitle())
        #expect(muted.level == .hidden)
        #expect(subtitle(muted) == L10n.detailsHideAlertsNothingSubtitle())
        #expect(lifted.level == .everyMessage)
        #expect(lifted.menu.levels == [.defaultLevel(.mentionsAndKeywords), .everyMessage, .hidden])
        #expect(plain.menu.levels.count == 3)
        #expect(DetailsPlan.setting(for: .hidden) == .mute)
        #expect(DetailsPlan.setting(for: .everyMessage) == .allMessages)
        #expect(DetailsPlan.setting(for: .defaultLevel(.everyMessage)) == .defaultSetting)
        #expect(sheet.notifications == .hidden)
        #expect(sheet.notificationMenu == muted.menu)
    }

    /// The favourite pill reads the room's tag: the filled star on a favourite, the outlined one otherwise, none over a
    /// conversation the user left or for a guest.
    @Test func favouritePillFollowsTheTag() throws {
        // Arrange
        let account = Self.account()

        // Act
        let on = Self.sheet(try Self.facts(power: 0, favourite: true), account: account).star
        let off = Self.sheet(try Self.facts(power: 0, favourite: false), account: account).star
        let held = Self.sheet(try Self.facts(power: 0, membership: .held, favourite: true), account: account).star
        let guest = Self.sheet(try Self.facts(power: 0, favourite: true), account: Self.account(.guest)).star

        // Assert
        #expect(on == .on)
        #expect(off == .off)
        #expect(held == .absent)
        #expect(guest == .absent)
    }

    /// A room has one glyph in its whole sheet, as its sidebar row: `#` for `public` and for `restricted` (members of a
    /// space join without an invitation), the padlock for every other rule, alike in the title, the About tab's Name and
    /// the Settings tab's Name.
    @Test func oneJoinRuleGlyphInTheTitleAboutAndSettings() throws {
        // Arrange
        let facts = try Self.facts(power: 100)
        let rules: [(wire: String, rule: RoomJoinRule)] = [
            ("public", .publicRoom), ("restricted", .restricted([Self.room])), ("invite", .invite), ("knock", .knock),
            ("knock_restricted", .knockRestricted([Self.room])), ("private", .unrecognised("private")),
        ]

        // Act
        let shown = rules.map { wire, rule in
            let sheet = DetailsPlan.sheet(
                name: "Design Review", room: Self.room, facts: facts, access: StoredRoomAccess(joinRule: wire), account: Self.account(), isGroup: false,
                members: nil)
            var title: DetailsValueGlyph?
            if case .room(let isPublic) = sheet.kind {
                title = isPublic ? .number : .lock
            }
            var about: DetailsValueGlyph?
            if case .label(let name)? = sheet.about.first?.rows.first {
                about = name.valueGlyph
            }
            return (wire, title, about, DetailsValueGlyph(joinRule: rule))
        }

        // Assert
        for (wire, title, about, settings) in shown {
            #expect(title == settings, "\(wire): the title's glyph")
            #expect(about == settings, "\(wire): the About tab's Name glyph")
        }
        #expect(shown.map(\.3) == [.number, .number, .lock, .lock, .lock, .lock])
    }

    /// The profile panel and the person page show the presence line and status message they are given under the name,
    /// as Slack's profile shows them; without a report they show neither.
    @Test func profilesShowPresenceAndStatus() throws {
        // Arrange
        let room = try Self.facts(power: 0)

        // Act
        let panel = DetailsPlan.profile(of: Self.alice, name: "Alice", facts: room, account: Self.account(), presence: .online, status: "In a meeting")
        let page = DetailsPlan.personPage(of: Self.alice, name: "Alice", own: Self.me, account: Self.account(), presence: .away, status: "Lunch")
        let quiet = DetailsPlan.personPage(of: Self.alice, name: "Alice", own: Self.me, account: Self.account())

        // Assert
        #expect(panel.presence == .online)
        #expect(panel.status == "In a meeting")
        #expect(page.presence == .away)
        #expect(page.status == "Lunch")
        #expect(quiet.presence == nil && quiet.status == nil)
    }

    /// A delivered photo takes the monogram's place: the profile panel's and the person page's photo, and the Name row's
    /// and a group's title avatar; without one each keeps its monogram.
    @Test func photosReplaceTheMonograms() throws {
        // Arrange
        let photo = try #require(DetailsPlanTests.image())
        let room = try Self.facts(power: 0)

        // Act
        let panel = DetailsPlan.profile(of: Self.alice, name: "Alice", facts: room, account: Self.account(), photo: photo).photo
        let bare = DetailsPlan.profile(of: Self.alice, name: "Alice", facts: room, account: Self.account()).photo
        let page = DetailsPlan.personPage(of: Self.alice, name: "Alice", own: Self.me, account: Self.account(), photo: photo).photo
        let group = DetailsPlan.sheet(
            name: "Trail Planning", room: Self.room, facts: room, access: .restricted, account: Self.account(), isGroup: true, members: nil, photo: photo)
        let nameRow: AvatarContent?
        if case .label(let name) = group.about.first?.rows.first {
            nameRow = name.avatar
        } else {
            nameRow = nil
        }

        // Assert
        #expect(panel == .photo(photo))
        #expect(bare == .defaultAvatar(userID: Self.alice))
        #expect(page == .photo(photo))
        #expect(group.kind == .group(.photo(photo)))
        #expect(nameRow == .photo(photo))
    }

    /// The Person kind's call split button takes the header's call state: absent where the header has none, disabled
    /// where the header's is, Join while a call rings for the user; a conversation the user left has none whatever the
    /// state.
    @Test func profileCallTakesTheHeadersCallState() throws {
        // Arrange
        let joined = try Self.facts(power: 0)
        let held = try Self.facts(power: 0, membership: .held)
        let ringing = CallToolbarItem.join(JoinItem(purpose: .answer, enablement: .enabled))
        let buttons = { (facts: DetailsRoomFacts, call: CallToolbarItem) in
            DetailsPlan.profile(of: Self.alice, name: "Alice", facts: facts, account: Self.account(), call: call).buttons
        }

        // Act
        let none = buttons(joined, .hidden)
        let ready = buttons(joined, .menu(.enabled))
        let refused = buttons(joined, .menu(.disabled))
        let answer = buttons(joined, ringing)
        let left = buttons(held, .menu(.enabled))

        // Assert
        #expect(none == [.overflow])
        #expect(ready == [.call(.menu(.enabled)), .overflow])
        #expect(refused == [.call(.menu(.disabled)), .overflow])
        #expect(answer == [.call(ringing), .overflow])
        #expect(left == [.overflow])
    }

    /// A one-pixel image.
    static func image() -> CGImage? {
        guard let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="),
            let source = CGImageSourceCreateWithData(png as CFData, nil)
        else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

/// A topic's words as the About tab shows them (3.13.2): its HTML rendering's bold and italic runs, as Slack's topic card
/// sets "on track" in bold (`channel-header/039`); the plain topic where it has none.
struct DetailsTopicTextTests {
    /// "Launch Oct 14 <strong>on track</strong> <em>runbook</em>" shows its words with "on track" bold and "runbook"
    /// italic; a topic with no HTML rendering shows its plain text with no runs.
    @Test func topicKeepsItsHTMLRenderingsBoldAndItalicRuns() throws {
        // Arrange
        let rich = RoomTopicContent(
            topic: "Launch Oct 14 on track runbook",
            richTopic: TopicBlock(text: [
                TextContentBlock(mimeType: "text/html", body: "Launch Oct 14 <strong>on track</strong> <em>runbook</em>"),
                TextContentBlock(body: "Launch Oct 14 on track runbook"),
            ]))
        let plain = RoomTopicContent(topic: "Launch Oct 14 on track runbook")

        // Act
        let shown = DetailsTopicText.text(of: rich)
        let bare = DetailsTopicText.text(of: plain)

        // Assert
        let words = shown.text as NSString
        #expect(shown.text == "Launch Oct 14 on track runbook")
        #expect(shown.emphasis == [
            DetailsEmphasis(location: words.range(of: "on track").location, length: 8, bold: true, italic: false),
            DetailsEmphasis(location: words.range(of: "runbook").location, length: 7, bold: false, italic: true),
        ])
        #expect(bare.text == "Launch Oct 14 on track runbook")
        #expect(bare.emphasis.isEmpty)
    }

    /// A spoiler in the topic's HTML rendering stays hidden: the About card shows the previews' word for it, never its
    /// words, and the runs around it keep their places.
    @Test func topicSpoilerStaysHidden() {
        // Arrange
        let rich = RoomTopicContent(
            topic: "Ending [Spoiler] soon",
            richTopic: TopicBlock(text: [
                TextContentBlock(mimeType: "text/html", body: "Ending <span data-mx-spoiler>the butler did it</span> <b>soon</b>"),
            ]))

        // Act
        let shown = DetailsTopicText.text(of: rich)

        // Assert
        #expect(!shown.text.contains("butler"), "\(shown.text)")
        #expect(shown.text == "Ending \(L10n.a11ySpoiler()) soon")
        let words = shown.text as NSString
        #expect(shown.emphasis == [DetailsEmphasis(location: words.range(of: "soon").location, length: 4, bold: true, italic: false)])
    }

    /// A rendering whose words start after whitespace keeps its bold and italic runs, moved to the words once the
    /// whitespace is cut: "&nbsp;<b>x</b> and <i>y</i>" and "<br><b>x</b> and <i>y</i>" show "x and y" with "x" bold and
    /// "y" italic. (HTML's own leading spaces never reach the topic: the content pipeline drops them; a no-break space and
    /// a line break are the whitespace it keeps.)
    @Test func topicStartingWithWhitespaceKeepsItsRuns() {
        // Arrange
        let bodies = ["&nbsp;<b>x</b> and <i>y</i>", "<br><b>x</b> and <i>y</i>", " <b>x</b> and <i>y</i>"]
        let topics = bodies.map { RoomTopicContent(topic: "x and y", richTopic: TopicBlock(text: [TextContentBlock(mimeType: "text/html", body: $0)])) }

        // Act
        let shown = topics.map(DetailsTopicText.text(of:))

        // Assert
        let runs = [DetailsEmphasis(location: 0, length: 1, bold: true, italic: false), DetailsEmphasis(location: 6, length: 1, bold: false, italic: true)]
        for (body, topic) in zip(bodies, shown) {
            #expect(topic.text == "x and y", "\(body)")
            #expect(topic.emphasis == runs, "\(body)")
        }
    }
}
