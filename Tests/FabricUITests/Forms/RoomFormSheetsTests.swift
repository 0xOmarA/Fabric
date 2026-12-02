import AppKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricSync
import FabricTestTime
import Testing

@testable import FabricUI

/// Revision 3's room forms (DESIGN.md 3.15 to 3.18): what New Group or Room offers and sends, how Add People's chips
/// gate Add and what they invite, which suggestions show a user ID, the directory page's guest header, the Settings
/// tab's words, and the join sheet's room card.
@MainActor
struct RoomFormSheetsTests {
    /// The space in scope of the space scenarios.
    nonisolated private static let space = ScopeSpace(id: try! RoomId("!design:example.org"), name: "Design Team", mayAddRooms: true)
    /// A room of the scenarios.
    nonisolated private static let room = try! RoomId("!lobby:example.org")

    /// The join rules follow the server's offer and the scope (3.17.2): with no space in scope only Only Invited People
    /// and Anyone; with a space whose members the server can admit, People in Design Team between them and chosen at
    /// once; without restricted joins, no space rule and Only Invited People chosen.
    @Test func newGroupJoinRulesFollowTheOfferAndTheScope() {
        // Arrange
        let offered = RoomCreationOffer(spaceMembers: .offered, coCreators: .notOffered)
        let inSpace = NewRoomContext(space: Self.space)

        // Act
        let alone = CreateRoomSheetController.rules(context: NewRoomContext(), offer: offered)
        let scoped = CreateRoomSheetController.rules(context: inSpace, offer: offered)
        let withoutRestricted = CreateRoomSheetController.rules(context: inSpace, offer: .plainRoomsOnly)

        // Assert
        #expect(alone == [.invite, .public])
        #expect(scoped == [.invite, .restricted, .public])
        #expect(CreateRoomSheetController.preselectedRule(context: inSpace, offer: offered) == .restricted)
        #expect(withoutRestricted == [.invite, .public])
        #expect(CreateRoomSheetController.preselectedRule(context: inSpace, offer: .plainRoomsOnly) == .invite)
    }

    /// The advertised default controls the visible rules and the native menu selects a joined space by identity.
    @Test func creationShowsAdvertisedJoinRulesAndUsesTheChosenSpace() throws {
        // Arrange
        let west = ScopeSpace(id: try RoomId("!west:example.org"), name: Self.space.name)
        let context = NewRoomContext(joinedSpaces: [Self.space, west])
        let facts = { (version: String) throws -> RoomCreationVersions in
            let json = #"{"capabilities":{"m.room_versions":{"default":"\#(version)","available":{"6":"stable","10":"stable"}}}}"#
            let document = try JSONDocument.parse(Array(json.utf8))
            return RoomCreationVersions(capabilities: .known(try ServerCapabilities(json: document.root)))
        }
        let advertised = Knowledge.known(SupportedVersions(versions: ["v1.3"]))
        let modern = try RoomCreationOffer(facts("10")).withAdvertisedRules(advertised)
        let old = try RoomCreationOffer(facts("6")).withAdvertisedRules(advertised)
        let custom = try RoomCreationOffer(facts("org.example.custom")).withAdvertisedRules(advertised)
        let unspecified = RoomCreationOffer(RoomCreationVersions(capabilities: .confirmedAbsent)).withAdvertisedRules(advertised)
        let olderAPI = try RoomCreationOffer(facts("10")).withAdvertisedRules(.known(SupportedVersions(versions: ["v1.2"])))
        let model = CreateRoomModel(creator: ScriptedRoomGateways(), offer: modern, time: ManualTimeSource().timeSource)
        let sheet = CreateRoomSheetController(model: model, context: context)
        let window = NSWindow(contentViewController: sheet)
        defer { window.close() }
        var menu: NSMenu?
        sheet.showSpaceMenu = { offered, _ in menu = offered }

        // Act
        sheet.next()
        let list = try #require(Self.views(of: FormChoiceList.self, in: sheet.view).first)
        let rows = list.rows
        let combined = try #require(rows.first { $0.label.stringValue == "People in a space or who ask to join" })
        combined.radio.performClick(nil)
        sheet.next()
        let refused = Self.words(in: sheet.view)
        let add = try #require(Self.views(of: NSButton.self, in: sheet.view).first { $0.toolTip == FormsCopy.addAllowedSpace })
        add.performClick(nil)
        let lastItem = menu?.items.last
        let item = try #require(lastItem)
        let action = try #require(item.action)
        let selected = NSApplication.shared.sendAction(action, to: item.target, from: item)
        sheet.next()
        let fields = CreateRoomSheetController.fields(of: sheet.draft, context: sheet.context)

        // Assert
        #expect(CreateRoomSheetController.rules(context: context, offer: modern) == [.invite, .restricted, .knock, .knockRestricted, .public])
        let limitedRules = [old, custom, unspecified].map { CreateRoomSheetController.rules(context: context, offer: $0) }
        #expect(limitedRules == Array(repeating: [.invite, .public], count: 3))
        #expect(CreateRoomSheetController.rules(context: context, offer: olderAPI) == [.invite, .restricted, .knock, .public])
        #expect(CreateRoomSheetController.rules(context: NewRoomContext(), offer: modern) == [.invite, .knock, .public])
        #expect(rows.count == 5 && refused.contains(FormsCopy.requestsLine))
        #expect(refused.contains("Choose at least one space whose members can join."))
        let offeredSpaceIDs = menu?.items.compactMap { $0.representedObject as? String }
        #expect(offeredSpaceIDs == [Self.space.id.rawValue, west.id.rawValue])
        #expect(selected && sheet.stepShown == 3)
        #expect(fields.joining == .spaceMembers([west.id], mayRequest: true) && fields.place == .standalone)
    }

    /// What the sheet sends (3.17.2): Anyone makes a public room whose address is the name's letters and digits joined
    /// by hyphens; People in Design Team restricts it to the space and the space switch places it there, but never in a
    /// space whose `m.space.child` level the account is below; people chips are invited and a grey chip's text goes
    /// along for the model to refuse; a space never asks for encryption.
    @Test func newGroupFieldsCarryTheDraft() throws {
        // Arrange
        var draft = NewRoomDraft()
        draft.name = "Design Review: Q3 & Q4"
        draft.rule = .public
        draft.people = [PersonToken(user: try UserId("@ava:example.org"), name: "Ava"), PersonToken(unknown: "bob")]
        var restricted = draft
        restricted.rule = .restricted
        restricted.addToSpace = true

        // Act
        let open = CreateRoomSheetController.fields(of: draft, context: NewRoomContext())
        let scoped = CreateRoomSheetController.fields(of: restricted, context: NewRoomContext(space: Self.space))
        let space = CreateRoomSheetController.fields(of: draft, context: NewRoomContext(isSpace: true))
        let belowChildLevel = CreateRoomSheetController.fields(
            of: restricted, context: NewRoomContext(space: ScopeSpace(id: Self.space.id, name: Self.space.name, mayAddRooms: false)))

        // Assert
        #expect(open.visibility == .publicRoom)
        #expect(open.address == "design-review-q3-q4")
        #expect(open.invitees == "@ava:example.org, bob")
        #expect(open.joining == .byVisibility)
        #expect(open.place == .standalone)
        #expect(open.encrypted)
        #expect(scoped.visibility == .privateRoom)
        #expect(scoped.address.isEmpty)
        #expect(scoped.joining == .spaceMembers(Self.space.id))
        #expect(scoped.place == .inSpace(Self.space.id))
        #expect(belowChildLevel.joining == .spaceMembers(Self.space.id))
        #expect(belowChildLevel.place == .standalone)
        #expect(space.isSpace)
        #expect(!space.encrypted)
    }

    /// `newGroupSheetStepsFieldsAndFooters`: the three steps read Step 1 to 3 with Next, Back and Next, Back and Create;
    /// Back keeps what was typed; space mode's step 2 has no encryption row.
    @Test func newGroupSheetStepsFieldsAndFooters() throws {
        // Arrange
        let model = CreateRoomModel(creator: ScriptedRoomGateways(), offer: .plainRoomsOnly, time: ManualTimeSource().timeSource)
        let sheet = CreateRoomSheetController(model: model)
        let space = CreateRoomSheetController(model: model, context: NewRoomContext(isSpace: true))
        _ = NSWindow(contentViewController: sheet)
        _ = NSWindow(contentViewController: space)
        let name = try #require(Self.views(of: FormTextBox.self, in: sheet.view).first)

        // Act
        name.text = "Plans"
        var steps: [[String]] = [Self.words(in: sheet.view)]
        sheet.next()
        steps.append(Self.words(in: sheet.view))
        sheet.next()
        steps.append(Self.words(in: sheet.view))
        sheet.showStep(1)
        let kept = Self.views(of: FormTextBox.self, in: sheet.view).first?.text
        space.showStep(2)
        let spaceWords = Self.words(in: space.view)

        // Assert
        #expect(steps[0].contains("Step 1 of 3") && steps[0].contains("Next") && !steps[0].contains("Back"))
        #expect(steps[1].contains("Step 2 of 3") && steps[1].contains("Back") && steps[1].contains("Who can join") && steps[1].contains("End-to-end encryption"))
        #expect(steps[2].contains("Step 3 of 3") && steps[2].contains("Create") && steps[2].contains("People"))
        #expect(kept == "Plans")
        #expect(sheet.draft.name == "Plans")
        #expect(spaceWords.contains("Create Space") && !spaceWords.contains("End-to-end encryption"))
    }

    /// Step 1 carries Slack's help line under the name field (`channel-management/005`): two lines at most in 13 pt
    /// `prefsDescriptionText` 18.5 pt apart, its frame 2 pt under the name field's edge (the box's frame reaches past it
    /// for the focus halo), so its first glyphs sit 7.5 pt under the edge, and above the Topic label; space mode words it for spaces. The name field has no leading `#`.
    @Test func newGroupStepOneHasSlacksHelpLineUnderTheName() throws {
        // Arrange
        let model = CreateRoomModel(creator: ScriptedRoomGateways(), offer: .plainRoomsOnly, time: ManualTimeSource().timeSource)
        let sheet = CreateRoomSheetController(model: model)
        let space = CreateRoomSheetController(model: model, context: NewRoomContext(isSpace: true))
        _ = NSWindow(contentViewController: sheet)
        _ = NSWindow(contentViewController: space)
        sheet.view.layoutSubtreeIfNeeded()

        // Act
        let name = try #require(sheet.nameBox)
        let help = try #require(Self.views(of: NSTextField.self, in: sheet.view).first { $0.stringValue == FormsCopy.nameHelp })
        let topic = try #require(Self.views(of: NSTextField.self, in: sheet.view).first { $0.stringValue == FormsCopy.topicLabel })
        let root = sheet.view
        let nameFrame = root.convert(name.bounds, from: name)
        let helpFrame = root.convert(help.bounds, from: help)
        let topicFrame = root.convert(topic.bounds, from: topic)
        let edge = nameFrame.insetBy(dx: name.haloOutset, dy: name.haloOutset)
        let gap = root.isFlipped ? helpFrame.minY - edge.maxY : edge.minY - helpFrame.maxY
        let helpAboveTopic = root.isFlipped ? helpFrame.maxY <= topicFrame.minY : helpFrame.minY >= topicFrame.maxY
        let spaceWords = Self.words(in: space.view)

        // Assert
        #expect(abs(gap - 2) < 0.5, "\(gap)")
        #expect(helpAboveTopic)
        #expect(help.font?.pointSize == 13)
        #expect(help.textColor == FabricColor.color(.prefsDescriptionText))
        #expect(abs(helpFrame.height - 37) < 1, "two lines 18.5 pt apart: \(helpFrame.height)")
        #expect(help.maximumNumberOfLines == 2)
        #expect(!Self.words(in: sheet.view).contains("#"))
        #expect(spaceWords.contains(FormsCopy.spaceNameHelp))
    }

    /// Add People (3.17.3): Add is disabled while no person is chosen and a grey chip alone does not enable it; Add
    /// invites each chosen person by Matrix ID once the grey chip is removed.
    @Test func addPeopleInvitesTheChosenPeople() async throws {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let model = InviteModel(room: Self.room, inviter: gateways, people: gateways, time: ManualTimeSource().timeSource)
        let sheet = InviteSheetController(model: model, title: InviteTitle(name: "lobby", glyph: .number)) {}
        _ = NSWindow(contentViewController: sheet)
        let add = { Self.views(of: FormButton.self, in: sheet.view).first { $0.title == FormsCopy.add } }

        // Act
        let emptyEnabled = add()?.isEnabled
        sheet.prefill([PersonToken(unknown: "bob")])
        let greyEnabled = add()?.isEnabled
        sheet.prefill([PersonToken(user: try UserId("@ava:example.org"), name: "Ava"), PersonToken(unknown: "bob")])
        let mixedEnabled = add()?.isEnabled
        sheet.prefill([PersonToken(user: try UserId("@ava:example.org"), name: "Ava")])
        let chosenEnabled = add()?.isEnabled
        sheet.add()
        await model.settled()

        // Assert
        #expect(emptyEnabled == false)
        #expect(greyEnabled == false && mixedEnabled == false)
        #expect(chosenEnabled == true)
        #expect(gateways.asked == ["invite @ava:example.org"])
    }

    /// Add People's footer is an outlined Cancel, then Add in green, as the neighbouring creation sheets' footers (DESIGN
    /// 3.17.3; C-84: Add stood alone, the title's × the only way out by pointer); Cancel closes the sheet and invites
    /// nobody. Fails if Cancel is missing, comes after Add, is not outlined, or invites someone or leaves the sheet open.
    @Test func addPeopleOffersCancelBesideAdd() async throws {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let model = InviteModel(room: Self.room, inviter: gateways, people: gateways, time: ManualTimeSource().timeSource)
        var closed = 0
        let sheet = InviteSheetController(model: model, title: InviteTitle(name: "lobby", glyph: .number)) { closed += 1 }
        _ = NSWindow(contentViewController: sheet)
        sheet.prefill([PersonToken(user: try UserId("@ava:example.org"), name: "Ava")])
        sheet.view.layoutSubtreeIfNeeded()
        let buttons = Self.views(of: FormButton.self, in: sheet.view)
        let cancel = try #require(buttons.first { $0.title == FormsCopy.cancel }, "\(buttons.map(\.title))")
        let add = try #require(buttons.first { $0.title == FormsCopy.add })
        let cancelX = cancel.convert(cancel.bounds, to: sheet.view).minX
        let addX = add.convert(add.bounds, to: sheet.view).minX

        // Act
        cancel.performClick(nil)
        await model.settled()

        // Assert
        #expect(cancelX < addX, "Cancel at \(cancelX), Add at \(addX)")
        #expect(cancel.style == .outlined && add.style == .green)
        #expect(closed == 1)
        #expect(gateways.asked.isEmpty)
    }

    /// An invitation the server refuses because the account reached a limit says so in the person's result row, naming
    /// the account's server, with no Try Again, which would be refused again (DESIGN 3.21.3; C-303); any other failure
    /// keeps its Try Again. Fails if the limit's row offers Try Again, says the general refusal or says "your server".
    @Test func anInvitationRefusedForAnAccountLimitNamesTheServerAndOffersNoTryAgain() async throws {
        // Arrange
        let limit = RoomAdminFailure.connection(.refused(.unrecognizedCode(try ErrorCode("M_USER_LIMIT_EXCEEDED"))))
        var script = ScriptedRoomGateways.Script()
        script.invite = { _ in .failed(limit) }
        let gateways = ScriptedRoomGateways(script)
        let model = InviteModel(room: Self.room, inviter: gateways, people: gateways, time: ManualTimeSource().timeSource)
        let sheet = InviteSheetController(model: model, title: InviteTitle(name: "lobby", glyph: .number), server: "example.org") {}
        _ = NSWindow(contentViewController: sheet)

        // Act
        sheet.prefill([PersonToken(user: try UserId("@ava:example.org"), name: "Ava")])
        sheet.add()
        await model.settled()
        sheet.view.layoutSubtreeIfNeeded()
        let titles = Self.views(of: FormButton.self, in: sheet.view).map(\.title)
        let words = Self.words(in: sheet.view)

        // Assert
        #expect(!titles.contains(FormsCopy.tryAgain), "\(titles)")
        #expect(words.contains("You've reached a limit on example.org."), "the account's server is named: \(words)")
    }

    /// An invitation refused for an account limit the server says can be raised, with its page, says "This limit can be
    /// raised." in the person's row and offers Learn More, which opens that page and nothing else (DESIGN 3.21.3; C-303).
    /// Fails if the second sentence or Learn More is missing or opens another page.
    @Test func anInvitationRefusedForARaisableLimitOffersLearnMore() async throws {
        // Arrange
        let page = try #require(URL(string: "https://example.org/plans"))
        let limit = RoomAdminFailure.connection(.refused(.userLimitExceeded(UserLimit(info: .page(page), upgrade: .raisable))))
        var script = ScriptedRoomGateways.Script()
        script.invite = { _ in .failed(limit) }
        let gateways = ScriptedRoomGateways(script)
        let model = InviteModel(room: Self.room, inviter: gateways, people: gateways, time: ManualTimeSource().timeSource)
        let sheet = InviteSheetController(model: model, title: InviteTitle(name: "lobby", glyph: .number), server: "example.org") {}
        var opened: [URL] = []
        sheet.openPage = { opened.append($0) }
        _ = NSWindow(contentViewController: sheet)

        // Act
        sheet.prefill([PersonToken(user: try UserId("@ava:example.org"), name: "Ava")])
        sheet.add()
        await model.settled()
        sheet.view.layoutSubtreeIfNeeded()
        let words = Self.words(in: sheet.view)
        let learnMore = Self.views(of: FormButton.self, in: sheet.view).first { $0.title == FormsCopy.learnMore }
        learnMore?.performClick(nil)

        // Assert
        #expect(words.contains("You've reached a limit on example.org. This limit can be raised."), "\(words)")
        #expect(learnMore != nil && opened == [page], "\(opened)")
    }

    /// Suggestions show the user ID only for people whose name another suggestion shares, and for people with no name
    /// (3.17.1).
    @Test func suggestionsShowTheUserIDOnlyWhereNamesCollide() throws {
        // Arrange
        let people: [(UserId, String?)] = [
            (try UserId("@ava:example.org"), "Ava Stone"), (try UserId("@ava:matrix.org"), "ava stone"), (try UserId("@bo:example.org"), "Bo"),
            (try UserId("@x:example.org"), nil),
        ]

        // Act
        let list = PersonSuggestion.list(people)

        // Assert
        #expect(list.map(\.showsUserID) == [true, true, false, true])
    }

    /// A guest's directory page has no search field and a 44 pt header; a full account's has both rows (3.16.1).
    @Test func guestDirectoryPageHasNoSearchField() {
        // Arrange
        let guest = LiveCapabilities(AccountCapabilities(access: .guest, versions: .unknown(.notYetLoaded)))
        let member = DirectoryPageController(model: DirectoryModel(directory: ScriptedRoomGateways(), time: ManualTimeSource().timeSource), server: "example.org")
        let guestPage = DirectoryPageController(
            model: DirectoryModel(directory: ScriptedRoomGateways(), capabilities: guest, time: ManualTimeSource().timeSource), server: "example.org",
            placement: .window(CGSize(width: 820, height: 640)))

        // Act
        _ = member.view
        _ = guestPage.view

        // Assert
        #expect(member.searchBox != nil)
        #expect(guestPage.searchBox == nil)
        #expect(Self.words(in: guestPage.view).contains("on example.org"))
    }

    /// Browse Public Rooms searches from an Accessibility confirm on its search box as from Return (VoiceOver, Voice
    /// Control, any Accessibility client): the box's field sends its action, and the directory is asked for the words.
    @Test func confirmingTheDirectorySearchBoxSearches() throws {
        // Arrange
        let model = DirectoryModel(directory: ScriptedRoomGateways(), time: ManualTimeSource().timeSource)
        let page = DirectoryPageController(model: model, server: "example.org")
        _ = page.view
        let box = try #require(page.searchBox)
        let action = try #require(box.field.action)
        box.text = "design"

        // Act
        let sent = box.field.sendAction(action, to: box.field.target)

        // Assert
        #expect(sent)
        #expect(model.state.query?.text == "design")
    }

    /// The history footer per option (3.18.5): shared and world-readable histories warn in an encrypted room, joined and
    /// invited say what new members miss, and an unencrypted room distinguishes the two earlier-history audiences.
    @Test func historyFooterNamesSharedEncryptedHistory() {
        // Arrange
        let options: [RoomHistory] = [.invited, .joined, .shared, .worldReadable]

        // Act
        let encrypted = options.map { SettingsWords.historyFooter($0, encrypted: true) }
        let plain = options.map { SettingsWords.historyFooter($0, encrypted: false) }

        // Assert
        let shared = "Encrypted messages sent with this setting may be shared with people invited later."
        #expect(encrypted[2] == shared && encrypted[3] == shared)
        #expect(encrypted[1] == "New members can't read messages sent before they joined.")
        #expect(encrypted[0] == "New members can't read messages sent before they were invited.")
        #expect(plain[2] == "Members can read messages sent before they joined. Joining is required.")
        #expect(plain[3] == "Anyone can read this conversation without joining.")
    }

    /// The Settings tab gives each setting its own card, as Slack's does, with no group captions; a member who can change
    /// nothing has no Edit and each card they cannot change ends with the read-only line; an admin's has Edit and no such
    /// line (3.18.1).
    @Test func roomSettingsSectionsAndReadOnlyRows() {
        // Arrange
        let settings = RoomSettings(name: "Plans", topic: "", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)
        let guest = LiveCapabilities(AccountCapabilities(access: .guest, versions: .unknown(.notYetLoaded)))
        let admin = RoomSettingsTabController(
            model: RoomSettingsModel(room: Self.room, settings: settings, editor: ScriptedRoomGateways(), time: ManualTimeSource().timeSource))
        let member = RoomSettingsTabController(
            model: RoomSettingsModel(room: Self.room, settings: settings, editor: ScriptedRoomGateways(), capabilities: guest, time: ManualTimeSource().timeSource))

        // Act
        let adminWords = Self.words(in: admin.view)
        let memberWords = Self.words(in: member.view)

        // Assert
        let captions = ["General", "Access", "History", "Advanced"]
        let labels = [FormsCopy.nameLabel, FormsCopy.topicLabel, FormsCopy.whoCanJoin, FormsCopy.allowGuests, FormsCopy.newMembersCanRead, FormsCopy.encryption]
        #expect(Self.cardLabels(in: admin.view) == labels + [FormsCopy.internalID])
        #expect(adminWords.filter(captions.contains).isEmpty)
        #expect(adminWords.filter(labels.contains) == labels)
        #expect(adminWords.contains("Edit") && adminWords.contains(FormsCopy.turnOnEncryption))
        #expect(!adminWords.contains(FormsCopy.onlyAdmins))
        #expect(!memberWords.contains("Edit") && !memberWords.contains(FormsCopy.turnOnEncryption))
        #expect(memberWords.filter { $0 == FormsCopy.onlyAdmins }.count == 6)
    }

    /// A conversation's name, topic and picture are state events, never encrypted (DC 9.4's fourth named exception): in an
    /// encrypted conversation the Settings tab says so once, under the Name row; in an unencrypted one it does not.
    @Test func anEncryptedConversationsSettingsSayItsNameTopicAndPictureAreNotEncrypted() {
        // Arrange
        let encrypted = RoomSettings(name: "Plans", topic: "Weekly", joinRule: .invite, history: .shared, encrypted: true, guests: .notAllowed)
        let plain = RoomSettings(name: "Plans", topic: "Weekly", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)
        let tab = { (settings: RoomSettings) in
            RoomSettingsTabController(
                model: RoomSettingsModel(room: Self.room, settings: settings, editor: ScriptedRoomGateways(), time: ManualTimeSource().timeSource))
        }

        // Act
        let encryptedWords = Self.words(in: tab(encrypted).view)
        let plainWords = Self.words(in: tab(plain).view)

        // Assert
        let line = "A conversation's name, topic and picture are not encrypted."
        #expect(encryptedWords.filter { $0 == line }.count == 1)
        #expect(encryptedWords.firstIndex(of: line).map { index in encryptedWords[..<index].contains("Plans") } == true, "the line follows the Name row")
        #expect(!plainWords.contains(line))
    }

    /// In the details sheet the Settings tab fills the body under the header, however tall its cards are, so every card
    /// can be scrolled to; it was once sized to its 320 pt minimum, cutting the third card through.
    @Test func settingsTabFillsTheDetailsSheetsBody() throws {
        // Arrange
        let settings = RoomSettings(name: "Plans", topic: "Weekly", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)
        let form = RoomSettingsTabController(
            model: RoomSettingsModel(room: Self.room, settings: settings, editor: ScriptedRoomGateways(), time: ManualTimeSource().timeSource))
        let content = DetailsSheetContent(
            title: "Plans", kind: .room(isPublic: false), notEncrypted: true, star: .off, notifications: .defaultLevel(.everyMessage),
            members: DetailsMembersTab(count: 2, requests: 0), settings: .plain, about: [])
        let sheet = DetailsSheetController(content: content, tab: .settings, settings: form) { _ in }

        // Act
        let window = sheet.makeWindow(windowHeight: 900)
        window.layoutIfNeeded()
        let header = sheet.header.frame.height
        let scroll = try #require(Self.views(of: NSScrollView.self, in: form.view).first)

        // Assert
        #expect(form.view.frame.height == 640 - header)
        #expect(form.view.frame.width == 580)
        #expect(scroll.frame.height == form.view.frame.height)
        #expect((scroll.documentView?.frame.height ?? 0) > scroll.frame.height)
    }

    /// The join sheet's room card reads the address and member count, and is absent with neither (3.15.5).
    @Test func joinSheetCardNeedsAnAddressOrACount() {
        // Arrange
        let both = JoinSheetRoom(id: "!a:example.org", name: "Climbing Club", address: "#climbing:example.org", memberCount: 1204)
        let count = JoinSheetRoom(id: "!a:example.org", name: "Climbing Club", address: nil, memberCount: 1)
        let neither = JoinSheetRoom(id: "!a:example.org", name: nil, address: nil, memberCount: nil)

        // Act
        let details = [both.detail, count.detail, neither.detail]

        // Assert
        #expect(details == ["#climbing:example.org \u{00B7} 1,204 members", "1 member", nil])
    }

    /// The glyph follows the join rule (2.8): `number` for public and for a chunk without a rule, `lock` otherwise.
    @Test func directoryGlyphFollowsTheJoinRule() {
        // Arrange
        let rules: [JoinRule?] = [nil, .public, .knock, .invite, .restricted, .knockRestricted]

        // Act
        let glyphs = rules.map(JoinRuleGlyph.of)

        // Assert
        #expect(glyphs == [.number, .number, .lock, .lock, .lock, .lock])
    }

    /// Every view of `type` under `root`, in order.
    private static func views<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
        var found: [T] = []
        func walk(_ view: NSView) {
            if let match = view as? T {
                found.append(match)
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return found
    }

    /// The texts of the labels and buttons under `root`, after layout.
    /// The accessibility labels of the cards that are groups, in order: the groups' names, which Slack never draws.
    private static func cardLabels(in root: NSView) -> [String] {
        root.layoutSubtreeIfNeeded()
        var labels: [String] = []
        func walk(_ view: NSView) {
            if view is SettingsCardView, view.accessibilityRole() == .group, let label = view.accessibilityLabel(), !label.isEmpty {
                labels.append(label)
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return labels
    }

    private static func words(in root: NSView) -> [String] {
        root.layoutSubtreeIfNeeded()
        var words: [String] = []
        func walk(_ view: NSView) {
            if !view.isHidden {
                if let field = view as? NSTextField, !field.isEditable, !field.stringValue.isEmpty {
                    words.append(field.stringValue)
                } else if let button = view as? NSButton, !button.title.isEmpty {
                    words.append(button.title)
                }
                view.subviews.forEach(walk)
            }
        }
        walk(root)
        return words
    }
}
