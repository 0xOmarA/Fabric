import AppKit
import CoreImage
import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricSync
import FabricTestTime
import FabricTestViews
import Synchronization
import Testing

@testable import FabricUI

/// The paths through revision 3's room forms a person takes end to end (DESIGN.md 3.16 to 3.18): a public room's address
/// typed and changed after the server refuses it, an unnamed room, people found by name on New Group or Room's People
/// step, co-creators ticked through the sheet, the directory's address band, the space browser's rows by join rule,
/// and the photo's Edit in Name and Photo.
@MainActor
struct RoomFormFlowTests {
    @Test(arguments: [false, true])
    func longNamesKeepTheIdentifyingAddressAndRemoveButton(compact: Bool) throws {
        let people = try ["print", "digital"].map { try UserId("@operations.team.communication.international.publications.office.\($0):example.org") }
        let name = "Jules Jackson · Global Communications and Publications"
        let field = PeopleTokenField(placeholder: "People", compact: compact)
        let picker = PeoplePicker(field: field, people: nil, server: "example.org", style: compact ? .newMessage : .forms)
        let matches = PersonSuggestion.list(people.map { ($0, name) })
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 376, height: 154), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = field
        picker.show(matches)
        picker.choose(matches[0])
        picker.show(PersonSuggestion.list([(people[1], name)]))
        let details = TestViews.all(NSTextField.self, in: picker.panel)
        #expect(details.contains { $0.stringValue.contains("digital") })
        picker.choose(matches[1])
        for width: CGFloat in [376, 264, 620, 318] {
            window.setContentSize(CGSize(width: width, height: 154))
            window.layoutIfNeeded()
            field.layoutSubtreeIfNeeded()
            for (index, chip) in field.chips.enumerated() {
                let identity = index == 0 ? "print" : "digital"
                let title = chip.titleField
                let close = chip.removeButton
                #expect(title.stringValue.contains(identity))
                #expect(title.attributedStringValue.size().width <= title.bounds.width + 0.5)
                #expect(close.bounds.width >= 20 && chip.bounds.contains(close.convert(close.bounds, to: chip)))
                #expect(close.accessibilityLabel()?.contains(people[index].rawValue) == true)
            }
        }
        let first = try #require(field.chips.first)
        #expect(first.removeButton.accessibilityPerformPress())
        #expect(field.tokens.compactMap(\.user) == [people[1]])
    }

    /// The room topic and the request to join are multiline fields. A soft
    /// return must not send the first half of the text to the room.
    @Test(arguments: [2, 4])
    func shiftReturnInAMultilineFormKeepsEditing(_ lines: Int) throws {
        let box = FormTextBox(dialogText: "", placeholder: "", lines: lines)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 160), styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = box
        var submitted: [String] = []
        box.onReturn = { [weak box] in submitted.append(box?.text ?? "") }
        try #require(window.makeFirstResponder(box.field))
        let editor = try #require(box.field.currentEditor() as? NSTextView)
        func press(_ modifiers: NSEvent.ModifierFlags) throws {
            let key = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            window.sendEvent(key)
        }
        editor.insertText("Cover", replacementRange: editor.selectedRange())
        try press(.shift)
        editor.insertText("Spine", replacementRange: editor.selectedRange())
        #expect(submitted.isEmpty)
        #expect(window.firstResponder === editor && box.text == "Cover\nSpine")
        try press([])
        #expect(submitted == ["Cover\nSpine"])
    }

    /// The room the scripted creator makes.
    nonisolated private static let room = try! RoomId("!made:example.org")
    /// The space browsed.
    nonisolated private static let space = try! RoomId("!fabric:example.org")
    /// People of the scenarios.
    nonisolated private static let alice = try! UserId("@alice:example.org")
    nonisolated private static let ava = try! UserId("@ava:example.org")
    nonisolated private static let bob = try! UserId("@bob:example.org")

    /// A Create the server refuses for another reason than the address says why under the field and leaves Create as
    /// the one way to try again: no second, smaller Try Again beside the sentence (V1N-13).
    @Test func aRefusedCreateOffersCreateAlone() async throws {
        var script = ScriptedRoomGateways.Script()
        script.create = { _ in .failed(.connection(.noAnswer)) }
        let model = CreateRoomModel(creator: ScriptedRoomGateways(script), offer: .plainRoomsOnly, time: ManualTimeSource().timeSource)
        let sheet = CreateRoomSheetController(model: model, context: NewRoomContext())
        _ = NSWindow(contentViewController: sheet)
        var draft = NewRoomDraft()
        draft.name = "General"
        sheet.prefill(draft, step: 3)

        sheet.createPressed()
        await model.settled()
        Self.apply(sheet)
        let words = TestViews.visibleWords(in: sheet.view)
        let buttons = TestViews.all(FormButton.self, in: sheet.view).map(\.title)

        #expect(words.contains(RoomAdminCopy.failure(.connection(.noAnswer))), "\(words)")
        #expect(!buttons.contains(FormsCopy.tryAgain), "\(buttons)")
        #expect(buttons.filter { $0 == FormsCopy.create }.count == 1, "\(buttons)")
    }

    /// A room alias has at most 255 bytes with its `#`, `:` and server (the spec's grammar): on example.org the address
    /// may have 242 characters, and Next keeps step 2 for a 243-character one, saying how long it may be; the model
    /// refuses an address no alias could hold.
    @Test func anAddressLongerThanAnAliasMayBeStaysOnStepTwo() async throws {
        let model = CreateRoomModel(creator: ScriptedRoomGateways(ScriptedRoomGateways.Script()), offer: .plainRoomsOnly, time: ManualTimeSource().timeSource)
        let sheet = CreateRoomSheetController(model: model, context: NewRoomContext(server: "example.org"))
        _ = NSWindow(contentViewController: sheet)
        var draft = NewRoomDraft()
        draft.name = "General"
        draft.rule = .public
        draft.typedAddress = String(repeating: "a", count: 243)

        let fits = CreateRoomModel.addressProblem(String(repeating: "a", count: 242), visibility: .publicRoom, server: "example.org")
        let noServer = CreateRoomModel.addressProblem(String(repeating: "a", count: 254), visibility: .privateRoom)
        sheet.prefill(draft, step: 2)
        sheet.next()
        let step = sheet.stepShown
        let words = TestViews.visibleWords(in: sheet.view)

        #expect(fits == nil)
        #expect(noServer == .addressTooLong(maximum: 253))
        #expect(step == 2)
        #expect(words.contains(RoomCopy.problem(.addressTooLong(maximum: 242))))
    }

    /// Step 3 with the People field holding the keyboard, as the sheet leaves it: a Matrix ID entered there and then
    /// Create invites that person, whether it was typed (the field editor's text) or set through Accessibility (a value
    /// VoiceOver, Voice Control or a password manager's fill sets on the field). While a field has the keyboard AppKit
    /// keeps its text in the window's field editor, which an assistive application sees as well as the field: a value
    /// set on the field alone left the two disagreeing (the field read the ID, the editor nothing), and the editor wrote
    /// its empty text back when editing ended, so Create found no one to invite.
    @Test(arguments: [PeopleEntry.typed, .setThroughAccessibility])
    func aMatrixIDEnteredInThePeopleFieldIsInvited(_ entry: PeopleEntry) async throws {
        let specs = Recorded<CreateRoomSpec>()
        var script = ScriptedRoomGateways.Script()
        script.create = { spec in
            specs.append(spec)
            return .created(Self.room)
        }
        let model = CreateRoomModel(creator: ScriptedRoomGateways(script), offer: .plainRoomsOnly, time: ManualTimeSource().timeSource)
        let sheet = CreateRoomSheetController(model: model)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = sheet
        sheet.next()
        sheet.next()
        let input = try #require(sheet.picker?.field.input)
        window.makeFirstResponder(input)
        let editing = input.currentEditor() != nil
        let fields = AccessibilityAudit.audit(window.contentView).elements.filter { $0.label == FormsCopy.peoplePlaceholder }
        let views = TestViews.all(PeopleTokenField.self, in: window.contentView ?? sheet.view).count

        switch entry {
        case .typed:
            input.currentEditor()?.insertText(Self.bob.rawValue)
        case .setThroughAccessibility:
            input.setAccessibilityValue(Self.bob.rawValue)
        }
        let edited = input.currentEditor()?.string
        window.makeFirstResponder(nil)
        let shown = input.stringValue
        sheet.createPressed()
        await model.settled()
        window.close()

        #expect(editing)
        #expect(fields.count == 1 && views == 1, "the window holds \(views) People fields, \(fields.count) read: \(fields.map(\.path))")
        #expect(edited == Self.bob.rawValue, "the field editor, which holds the field's text while it has the keyboard, kept \(edited ?? "nothing")")
        #expect(shown == Self.bob.rawValue)
        #expect(specs.values.map(\.invitees) == [[Self.bob]])
    }

    /// Step 3 drawn again while a Matrix ID is typed but not yet a chip (the model moved to another state, the co-creator
    /// line came or went) keeps the same People field with what it holds, so the ID typed is still invited: a rebuilt step
    /// with a fresh field had dropped it, and had left an earlier copy that an assistive application could fill instead.
    @Test func stepThreeDrawnAgainKeepsTheFieldAndWhatItHolds() async throws {
        let specs = Recorded<CreateRoomSpec>()
        var script = ScriptedRoomGateways.Script()
        script.create = { spec in
            specs.append(spec)
            return .created(Self.room)
        }
        let model = CreateRoomModel(creator: ScriptedRoomGateways(script), offer: .plainRoomsOnly, time: ManualTimeSource().timeSource)
        let sheet = CreateRoomSheetController(model: model)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = sheet
        sheet.next()
        sheet.next()
        let before = try #require(sheet.picker?.field.input)
        window.makeFirstResponder(before)
        before.currentEditor()?.insertText(Self.bob.rawValue)

        sheet.showStep(3)
        let after = sheet.picker?.field.input
        let fields = TestViews.all(PeopleTokenField.self, in: window.contentView ?? sheet.view).count
        sheet.createPressed()
        await model.settled()
        window.close()

        #expect(after === before)
        #expect(fields == 1)
        #expect(specs.values.map(\.invitees) == [[Self.bob]])
    }

    /// How a Matrix ID reaches the People field.
    enum PeopleEntry: Sendable, CaseIterable {
        /// Typed on the keyboard, into the field editor.
        case typed
        case setThroughAccessibility
    }

    /// The name may stay empty (3.17.2): Next passes step 1 with no name, and Create sends the room unnamed instead of
    /// refusing it on step 3, where there is no name field.
    @Test func anEmptyNameReachesTheCreation() async throws {
        let specs = Recorded<CreateRoomSpec>()
        var script = ScriptedRoomGateways.Script()
        script.create = { spec in
            specs.append(spec)
            return .created(Self.room)
        }
        let model = CreateRoomModel(creator: ScriptedRoomGateways(script), offer: .plainRoomsOnly, time: ManualTimeSource().timeSource)
        let sheet = CreateRoomSheetController(model: model)
        _ = NSWindow(contentViewController: sheet)

        sheet.next()
        sheet.next()
        let step = sheet.stepShown
        sheet.createPressed()
        await model.settled()

        #expect(step == 3)
        #expect(specs.values.map(\.name) == [""])
        #expect(model.state == .created(Self.room))
    }

    /// Co-creators through the sheet (3.17.2, owner decision 16): a person chip's menu offers Co-creator only for a room
    /// on a version that has additional creators, never in space mode; once someone is ticked step 3 shows the
    /// co-creator line, and the ticked person reaches the creation as a co-creator.
    @Test func coCreatorItemFollowsTheOfferAndReachesTheCreation() async throws {
        let specs = Recorded<CreateRoomSpec>()
        var script = ScriptedRoomGateways.Script()
        script.create = { spec in
            specs.append(spec)
            return .created(Self.room)
        }
        let offering = RoomCreationOffer(spaceMembers: .notOffered, coCreators: .offered)
        let model = CreateRoomModel(creator: ScriptedRoomGateways(script), offer: offering, time: ManualTimeSource().timeSource)
        let offered = CreateRoomSheetController(model: model)
        let plain = CreateRoomSheetController(
            model: CreateRoomModel(creator: ScriptedRoomGateways(), offer: .plainRoomsOnly, time: ManualTimeSource().timeSource))
        let spaceMode = CreateRoomSheetController(
            model: CreateRoomModel(creator: ScriptedRoomGateways(), offer: offering, time: ManualTimeSource().timeSource), context: NewRoomContext(isSpace: true))
        var draft = NewRoomDraft()
        draft.name = "Plans"
        draft.people = [PersonToken(user: Self.ava, name: "Ava"), PersonToken(user: Self.bob, name: "Bob")]
        for sheet in [offered, plain, spaceMode] {
            _ = NSWindow(contentViewController: sheet)
            sheet.prefill(draft, step: 3)
        }
        let menuTitles = { (sheet: CreateRoomSheetController) in sheet.picker?.field.menu(forChipAt: 0).items.map(\.title) ?? [] }

        let titles = [menuTitles(offered), menuTitles(plain), menuTitles(spaceMode)]
        let lineBefore = TestViews.visibleWords(in: offered.view).contains(FormsCopy.coCreatorsLine)
        let tick = offered.picker?.field.menu(forChipAt: 0).items.first { $0.title == FormsCopy.coCreator }
        _ = tick.flatMap { item in item.action.map { NSApplication.shared.sendAction($0, to: item.target, from: item) } }
        let lineAfter = TestViews.visibleWords(in: offered.view).contains(FormsCopy.coCreatorsLine)
        offered.createPressed()
        await model.settled()

        #expect(titles[0].contains(FormsCopy.coCreator))
        #expect(!titles[1].contains(FormsCopy.coCreator) && !titles[2].contains(FormsCopy.coCreator))
        #expect(!lineBefore && lineAfter)
        #expect(specs.values.map(\.coCreators) == [[Self.ava]])
        #expect(specs.values.map(\.invitees) == [[Self.ava, Self.bob]])
    }

    /// The space browser's rows follow each child's join rule (3.16.3): a public child wears `number` and offers Join, a
    /// `knock` child wears `lock` and offers Ask to Join, an invite-only child says it needs an invitation, and a
    /// `restricted` or `knock_restricted` child naming the space offers its members Join. Join All joins only the rows
    /// that offer Join, never knocking; Ask to Join sends the knock with the message typed in its popover.
    @Test func spaceBrowserRowsFollowTheirJoinRules() async throws {
        let children = [
            Self.child("alpha", rule: nil), Self.child("knock", rule: .knock), Self.child("board", rule: .invite), Self.child("team", rule: .restricted),
            Self.child("mixed", rule: .knockRestricted, allowed: [Self.space]), Self.child("elsewhere", rule: .knockRestricted, allowed: [try RoomId("!other:example.org")]),
        ]
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .page(SpaceChildrenPage(children: children, nextBatch: nil)) }
        let gateways = ScriptedRoomGateways(script)
        let model = SpaceExplorerModel(space: Self.space, browser: gateways, time: ManualTimeSource().timeSource)
        let page = SpaceBrowserPageController(model: model, spaceName: "Fabric", topic: nil)
        page.view.frame = CGRect(x: 0, y: 0, width: 820, height: 640)
        var asks: [AskToJoinPopoverController] = []
        page.showAsk = { ask, _ in asks.append(ask) }
        await model.settled()
        Self.apply(page)
        let labels = { TestViews.all(RoomRowView.self, in: page.view).map { $0.accessibilityLabel() ?? "" } }
        let titled = { (title: String) in TestViews.all(FormButton.self, in: page.view).filter { $0.title == title } }

        let rows = labels()
        let joins = titled(FormsCopy.join).count
        let askButtons = titled(FormsCopy.askToJoin)
        Self.press(titled(FormsCopy.joinAll).first)
        await model.settled()
        Self.apply(page)
        Self.press(page.question?.joinButton)
        await model.settled()
        Self.apply(page)
        Self.press(titled(FormsCopy.askToJoin).first)
        let askedBeforeSending = gateways.asked
        let ask = try #require(asks.first)
        _ = ask.view
        ask.messageBox.text = "Hello"
        ask.sendRequest()
        await model.settled()
        Self.apply(page)
        let words = TestViews.visibleWords(in: page.view)

        #expect(rows.count == 6)
        #expect(rows[0].contains("public room") && rows[1].contains("private room") && rows[3].contains("private room"))
        #expect(rows[2].contains(FormsCopy.needsInvitation))
        #expect(joins == 3 && askButtons.count == 2)
        #expect(askedBeforeSending == ["children after -", "join !alpha:example.org", "join !team:example.org", "join !mixed:example.org"])
        #expect(gateways.asked.last == "knock !knock:example.org (Hello)")
        #expect(words.contains(FormsCopy.requestSent))
        #expect(model.state.knocked == [try RoomId("!knock:example.org")])
    }

    /// Allowed rooms are checked against the rooms the account is in ([C60], 3.16.3): a restricted child whose allowed
    /// rooms are neither the browsed space nor a room the account is in says only members of that room can join and has
    /// no button, so Join All sends no /join for it; the same child offers Join when the account is in an allowed room;
    /// a knock_restricted child that allows a room the account is in offers Join instead of Ask to Join; a child the
    /// account already asked to join (its stored membership is `knock`) shows "Request sent" and sends no second knock;
    /// the space without a topic shows its main address, from its own chunk, under the title.
    @Test func spaceBrowserOffersFollowTheRoomsTheAccountIsIn() async throws {
        let other = try RoomId("!other:example.org")
        let children = [
            SpaceChild(
                id: try RoomId("!outside:example.org"), name: UserText("outside"), topic: nil, memberCount: 3, isSpace: false, joined: false,
                joinRule: .restricted, allowedRooms: [other], inAllowedRoom: false, allowedName: UserText("Design Team")),
            SpaceChild(
                id: try RoomId("!inside:example.org"), name: UserText("inside"), topic: nil, memberCount: 3, isSpace: false, joined: false,
                joinRule: .restricted, allowedRooms: [other], inAllowedRoom: true),
            SpaceChild(
                id: try RoomId("!either:example.org"), name: UserText("either"), topic: nil, memberCount: 3, isSpace: false, joined: false,
                joinRule: .knockRestricted, allowedRooms: [other], inAllowedRoom: true),
            SpaceChild(
                id: try RoomId("!asked:example.org"), name: UserText("asked"), topic: nil, memberCount: 3, isSpace: false, joined: false, joinRule: .knock,
                knocked: true),
        ]
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .page(SpaceChildrenPage(children: children, nextBatch: nil, spaceAddress: "#fabric:example.org")) }
        let gateways = ScriptedRoomGateways(script)
        let model = SpaceExplorerModel(space: Self.space, browser: gateways, time: ManualTimeSource().timeSource)
        let page = SpaceBrowserPageController(model: model, spaceName: "Fabric", topic: nil)
        page.view.frame = CGRect(x: 0, y: 0, width: 820, height: 640)
        await model.settled()
        Self.apply(page)
        let titled = { (title: String) in TestViews.all(FormButton.self, in: page.view).filter { $0.title == title } }

        let offers = children.map { $0.offer(in: Self.space) }
        let words = TestViews.visibleWords(in: page.view)
        let asks = titled(FormsCopy.askToJoin).count
        model.knock(children[3], message: "Again")
        Self.press(titled(FormsCopy.joinAll).first)
        await model.settled()
        Self.apply(page)
        Self.press(page.question?.joinButton)
        await model.settled()

        #expect(offers == [.membersOnly(UserText("Design Team")), .join, .join, .askToJoin])
        #expect(words.contains(FormsCopy.membersOnly("Design Team")))
        #expect(words.contains(FormsCopy.requestSent))
        #expect(words.contains("#fabric:example.org"))
        #expect(asks == 0)
        #expect(gateways.asked == ["children after -", "join !inside:example.org", "join !either:example.org"])
    }

    /// The space browser's second header row (3.16.3) shows the space's topic, and its main address when it has none.
    @Test func spaceBrowserHeaderShowsTheAddressWithoutATopic() {
        let address = "#design:example.org"

        let withTopic = SpaceBrowserPageController.secondRow(topic: "Everything about design", address: address)
        let withoutTopic = SpaceBrowserPageController.secondRow(topic: nil, address: address)
        let emptyTopic = SpaceBrowserPageController.secondRow(topic: "", address: address)
        let neither = SpaceBrowserPageController.secondRow(topic: nil, address: nil)

        #expect(withTopic == "Everything about design")
        #expect(withoutTopic == address && emptyTopic == address)
        #expect(neither.isEmpty)
    }

    /// Name and Photo's Edit over the avatar (3.18.2) opens its menu; Choose Photo… takes the file the panel gives, which
    /// enables Save Changes, and saving sends the photo.
    @Test func namePhotoEditChoosesAPhotoAndSavesIt() async throws {
        let settings = RoomSettings(name: "Plans", topic: "", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)
        let gateways = ScriptedRoomGateways()
        let model = RoomSettingsModel(room: Self.room, settings: settings, editor: gateways, time: ManualTimeSource().timeSource)
        let sheet = SettingsEditSheet(model: model, kind: .name)
        var menus: [NSMenu] = []
        sheet.showMenu = { menu, _ in menus.append(menu) }
        let file = URL(filePath: "garden.png")
        let panels = PanelRecord(answer: [file])
        sheet.chooser = PanelFileChooser(panels: panels.panels)
        let reads = Recorded<URL>()
        let picture = try #require(Self.picture())
        sheet.readPhoto = { url in
            reads.append(url)
            return picture
        }
        let window = ShownWindow.holding(sheet)
        let save = { TestViews.all(FormButton.self, in: sheet.view).first { $0.title == FormsCopy.saveChanges } }

        let enabledAtFirst = save()?.isEnabled
        Self.press(sheet.editPhotoButton)
        let items = menus.first?.items.map(\.title)
        let choose = menus.first?.items.first { $0.title == FormsCopy.choosePhoto }
        _ = choose.flatMap { item in item.action.map { NSApplication.shared.sendAction($0, to: item.target, from: item) } }
        await sheet.photoSettled()
        let enabledAfterChoosing = save()?.isEnabled
        Self.press(save())
        await model.settled()

        #expect(enabledAtFirst == false)
        #expect(items == [FormsCopy.choosePhoto])
        #expect(sheet.photo == .choose(RoomPhotoChoice(file: file)))
        #expect(enabledAfterChoosing == true)
        #expect(gateways.asked == ["apply \(RoomSettingChange.photo(RoomPhotoChoice(file: file)))"])
        #expect(reads.values == [file])
        #expect(panels.asked == [.openPicture])
        #expect(panels.windows.count == 1 && panels.windows.first === window)
    }

    /// A save the server refuses for an account limit with a page (a room photo over a storage quota, the spec's first
    /// example) says the limit, "This limit can be raised." when the server says so, and Learn More, which opens the
    /// page, with no Try Again, since saving again would be refused again (DESIGN 3.21.3; C-303). Fails if Try Again
    /// shows, Learn More is missing or opens another page.
    @Test func aSaveRefusedForAnAccountLimitOffersLearnMoreNotTryAgain() async throws {
        let page = try #require(URL(string: "https://example.org/storage"))
        let settings = RoomSettings(name: "Plans", topic: "", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)
        let model = RoomSettingsModel(room: Self.room, settings: settings, editor: LimitEditor(page: page), time: ManualTimeSource().timeSource)
        let sheet = SettingsEditSheet(model: model, kind: .name)
        var opened: [URL] = []
        sheet.openPage = { opened.append($0) }
        let sheetWindow = ShownWindow.holding(sheet)
        sheet.prefill(settings.with(name: "Garden"))
        let save = try #require(TestViews.all(FormButton.self, in: sheet.view).first { $0.title == FormsCopy.saveChanges })

        Self.press(save)
        await model.settled()
        sheet.view.layoutSubtreeIfNeeded()
        let problem = sheet.saveProblem
        let titles = TestViews.all(FormButton.self, in: sheet.view).map(\.title)
        TestViews.all(FormButton.self, in: sheet.view).first { $0.title == FormsCopy.learnMore }.map(Self.press)
        sheetWindow.close()

        #expect(problem?.hasSuffix("You've reached a limit on your server. This limit can be raised.") == true, "\(String(describing: problem))")
        #expect(!titles.contains(FormsCopy.tryAgain) && titles.contains(FormsCopy.learnMore), "\(titles)")
        #expect(opened == [page], "\(opened)")
    }

    /// The account limit's line on a refused save names the account's server, which the window gives the form, as the
    /// other room forms' limit lines do (C-303). Fails if it says "your server" though the form knows the server.
    @Test func aSaveRefusedForAnAccountLimitNamesTheAccountsServer() async throws {
        let page = try #require(URL(string: "https://example.org/storage"))
        let settings = RoomSettings(name: "Plans", topic: "", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)
        let model = RoomSettingsModel(
            room: Self.room, settings: settings, editor: LimitEditor(page: page), server: "example.org", time: ManualTimeSource().timeSource)
        let sheet = SettingsEditSheet(model: model, kind: .name)
        let sheetWindow = ShownWindow.holding(sheet)
        sheet.prefill(settings.with(name: "Garden"))
        let save = try #require(TestViews.all(FormButton.self, in: sheet.view).first { $0.title == FormsCopy.saveChanges })

        Self.press(save)
        await model.settled()
        let problem = sheet.saveProblem
        sheetWindow.close()

        #expect(problem?.hasSuffix("You've reached a limit on example.org. This limit can be raised.") == true, "\(String(describing: problem))")
    }

    /// A save while another runs is never dropped (second audit S7): Save Changes keeps the Name sheet with the name
    /// typed and says another change is still being saved, and the Allow Guests box goes back to what the room keeps
    /// instead of showing a value that was not saved.
    @Test func aSaveWhileAnotherRunsKeepsWhatWasTypedAndTheBoxItsValue() async throws {
        let settings = RoomSettings(name: "Plans", topic: "", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)
        let release = Gate()
        let model = RoomSettingsModel(room: Self.room, settings: settings, editor: HeldEditor(release: release), time: ManualTimeSource().timeSource)
        let sheet = SettingsEditSheet(model: model, kind: .name)
        let sheetWindow = ShownWindow.holding(sheet)
        let tab = RoomSettingsTabController(model: model)
        let tabWindow = ShownWindow.holding(tab)
        let guests = try #require(TestViews.all(DetailsCheckbox.self, in: tab.view).first)
        model.save(settings.with(topic: "First"))
        await model.awaitHeld(at: release)
        sheet.prefill(settings.with(name: "Garden"))
        let save = try #require(TestViews.all(FormButton.self, in: sheet.view).first { $0.title == FormsCopy.saveChanges })

        Self.press(save)
        guests.isOn.toggle()
        Self.press(guests)
        let problem = sheet.saveProblem
        let kept = sheet.draft.name
        let box = guests.isOn
        release.open()
        await model.settled()
        sheetWindow.close()
        tabWindow.close()

        #expect(problem == FormsCopy.anotherSaveRuns)
        #expect(kept == "Garden")
        #expect(box == false)
    }

    /// Edit over the avatar shows only where the account may set the room's photo (second audit S12): a room whose
    /// power levels keep the account from writing its photo draws the avatar without Edit, one that lets it draws Edit,
    /// and a guest, who sets no room photo, gets none either.
    @Test func editPhotoShowsOnlyWhereThePhotoCanBeSet() async throws {
        let settings = RoomSettings(name: "Plans", topic: "", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)
        let time = ManualTimeSource().timeSource
        let refused = RoomSettingsModel(room: Self.room, settings: settings, editor: PhotoPermission(allowed: false), time: time)
        let allowed = RoomSettingsModel(room: Self.room, settings: settings, editor: PhotoPermission(allowed: true), time: time)
        let guest = RoomSettingsModel(
            room: Self.room, settings: settings, editor: PhotoPermission(allowed: true), capabilities: LiveCapabilities(AccountCapabilities(access: .guest, versions: .unknown(.notYetLoaded))), time: time)
        await refused.settled()
        await allowed.settled()
        await guest.settled()

        let sheets = [refused, allowed, guest].map { SettingsEditSheet(model: $0, kind: .name) }
        let windows = sheets.map { ShownWindow.holding($0) }
        let offered = sheets.map { $0.editPhotoButton != nil }
        windows.forEach { $0.close() }

        #expect(offered == [false, true, false])
    }

    /// Name and Photo's Edit offers Choose Photo… to VoiceOver through its own getter, the one route an assistive
    /// application out of process reads (row B11): performing it asks for one picture as the menu's item does, without
    /// the menu, and the chosen file enables Save Changes.
    @Test func namePhotoEditOffersChoosePhotoAsAVoiceOverAction() async throws {
        let settings = RoomSettings(name: "Plans", topic: "", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)
        let model = RoomSettingsModel(room: Self.room, settings: settings, editor: ScriptedRoomGateways(), time: ManualTimeSource().timeSource)
        let sheet = SettingsEditSheet(model: model, kind: .name)
        var menus: [NSMenu] = []
        sheet.showMenu = { menu, _ in menus.append(menu) }
        let file = URL(filePath: "garden.png")
        let panels = PanelRecord(answer: [file])
        sheet.chooser = PanelFileChooser(panels: panels.panels)
        let picture = try #require(Self.picture())
        sheet.readPhoto = { _ in picture }
        let window = ShownWindow.holding(sheet)
        let save = { TestViews.all(FormButton.self, in: sheet.view).first { $0.title == FormsCopy.saveChanges } }

        let actions = sheet.editPhotoButton?.accessibilityCustomActions() ?? []
        let performed = actions.first?.handler?()
        await sheet.photoSettled()

        #expect(actions.map(\.name) == [FormsCopy.choosePhoto])
        #expect(performed == true)
        #expect(menus.isEmpty)
        #expect(panels.asked == [.openPicture])
        #expect(panels.windows.count == 1 && panels.windows.first === window)
        #expect(sheet.photo == .choose(RoomPhotoChoice(file: file)))
        #expect(save()?.isEnabled == true)
    }

    /// A saved room portrait uses the shared 96 pt binding, and the removal is only a draft until Save.
    @Test func nameAndPhotoShowsTheExistingImageAndOffersItsRemoval() async throws {
        let address = try MxcUri("mxc://example.org/room-portrait")
        let settings = RoomSettings(name: "Plans", topic: "", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed, avatar: address)
        let source = try DeliveringAvatars()
        let gateway = ScriptedRoomGateways()
        gateway.avatarSource = source
        let model = RoomSettingsModel(room: Self.room, settings: settings, editor: gateway, time: ManualTimeSource().timeSource)
        let sheet = SettingsEditSheet(model: model, kind: .name)
        let window = ShownWindow.holding(sheet)
        defer { window.close() }
        let avatar = try #require(TestViews.all(AvatarView.self, in: sheet.view).first)
        let visible = avatar.content
        let menu = sheet.photoMenu().items.map(\.title)
        let actions = try #require(sheet.editPhotoButton?.accessibilityCustomActions())

        let remove = try #require(actions.first { $0.name == AccountFormCopy.removePhoto })
        let removed = remove.handler?()
        let draft = sheet.photo
        let card = try #require(TestViews.all(AvatarView.self, in: sheet.view).first)
        let appliedBeforeSave = gateway.asked
        let save = try #require(TestViews.all(FormButton.self, in: sheet.view).first { $0.title == FormsCopy.saveChanges })
        Self.press(save)
        await model.settled()

        #expect(visible == .photo(source.image) && avatar.side == 96)
        #expect(source.asked.map(\.uri) == [address])
        #expect(menu == [FormsCopy.choosePhoto, AccountFormCopy.removePhoto])
        #expect(removed == true && draft == .remove)
        #expect(card.content == .roomMonogram(roomID: Self.room.rawValue, name: "Plans"))
        #expect(appliedBeforeSave.isEmpty)
        #expect(gateway.asked == ["apply removePhoto"])
    }

    /// A chosen file that is not a picture is not taken: the photo stays as it was, Save Changes stays off, and the
    /// sheet says why under the photo; the file is read once, when it is chosen, never again as the sheet redraws.
    @Test func aFileThatIsNotAPictureIsRefusedWithAWord() async throws {
        let settings = RoomSettings(name: "Plans", topic: "", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)
        let model = RoomSettingsModel(room: Self.room, settings: settings, editor: ScriptedRoomGateways(), time: ManualTimeSource().timeSource)
        let sheet = SettingsEditSheet(model: model, kind: .name)
        var menus: [NSMenu] = []
        sheet.showMenu = { menu, _ in menus.append(menu) }
        let file = URL(filePath: "notes.txt")
        let panels = PanelRecord(answer: [file])
        sheet.chooser = PanelFileChooser(panels: panels.panels)
        let reads = Recorded<URL>()
        sheet.readPhoto = { url in
            reads.append(url)
            return nil
        }
        let window = ShownWindow.holding(sheet)
        let save = { TestViews.all(FormButton.self, in: sheet.view).first { $0.title == FormsCopy.saveChanges } }

        Self.press(sheet.editPhotoButton)
        let choose = menus.first?.items.first { $0.title == FormsCopy.choosePhoto }
        _ = choose.flatMap { item in item.action.map { NSApplication.shared.sendAction($0, to: item.target, from: item) } }
        await sheet.photoSettled()
        let words = TestViews.visibleWords(in: sheet.view)

        #expect(sheet.photo == .unchanged)
        #expect(save()?.isEnabled == false)
        #expect(words.contains(FormsCopy.notAPicture("notes.txt")))
        #expect(reads.values == [file])
        #expect(panels.windows.count == 1 && panels.windows.first === window)
    }

    /// Choosing a photo never holds the sheet (3.18.2): Choose Photo… returns while the chosen file is still being read
    /// (the test, on the main actor, runs on while the read waits), the photo is not taken yet, and it is taken when the
    /// read ends.
    @Test func namePhotoReadsTheChosenFileWithoutHoldingTheSheet() async throws {
        let settings = RoomSettings(name: "Plans", topic: "", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)
        let model = RoomSettingsModel(room: Self.room, settings: settings, editor: ScriptedRoomGateways(), time: ManualTimeSource().timeSource)
        let sheet = SettingsEditSheet(model: model, kind: .name)
        var menus: [NSMenu] = []
        sheet.showMenu = { menu, _ in menus.append(menu) }
        let file = URL(filePath: "large.png")
        let panels = PanelRecord(answer: [file])
        sheet.chooser = PanelFileChooser(panels: panels.panels)
        let picture = try #require(Self.picture())
        let gate = PhotoGate()
        sheet.readPhoto = { _ in
            await gate.wait()
            return picture
        }
        let window = ShownWindow.holding(sheet)

        Self.press(sheet.editPhotoButton)
        let choose = menus.first?.items.first { $0.title == FormsCopy.choosePhoto }
        _ = choose.flatMap { item in item.action.map { NSApplication.shared.sendAction($0, to: item.target, from: item) } }
        await gate.started()
        let photoWhileReading = sheet.photo
        await gate.open()
        await sheet.photoSettled()

        #expect(photoWhileReading == .unchanged)
        #expect(sheet.photo == .choose(RoomPhotoChoice(file: file)))
        #expect(panels.windows.count == 1 && panels.windows.first === window)
    }

    /// A one-pixel picture.
    private static func picture() -> CGImage? {
        let pixel = CGRect(x: 0, y: 0, width: 1, height: 1)
        return CIContext().createCGImage(CIImage(color: CIColor(red: 0.2, green: 0.6, blue: 0.4)).cropped(to: pixel), from: pixel)
    }

    /// A child of the space browser scenarios, not joined, with `rule` and `allowed` rooms.
    nonisolated private static func child(_ name: String, rule: JoinRule?, allowed: [RoomId] = []) -> SpaceChild {
        SpaceChild(
            id: try! RoomId("!\(name):example.org"), name: UserText(name), topic: nil, memberCount: 3, isSpace: false, joined: false, joinRule: rule,
            allowedRooms: allowed)
    }

    /// Presses `button` as a click would: its action reaches its target.
    private static func press(_ button: NSButton?) {
        guard let button, let action = button.action else {
            Issue.record("no button to press")
            return
        }
        _ = NSApplication.shared.sendAction(action, to: button.target, from: button)
    }

    /// Runs the controller's constraint pass, where it draws its model's state.
    private static func apply(_ controller: NSViewController) {
        controller.view.needsUpdateConstraints = true
        controller.view.layoutSubtreeIfNeeded()
    }
}

/// Values a scripted gateway handed over, in order.
private final class Recorded<Value: Sendable>: Sendable {
    /// The values.
    private let stored = Mutex<[Value]>([])

    /// Records `value`.
    func append(_ value: Value) {
        stored.withLock { $0.append(value) }
    }

    /// The values so far.
    var values: [Value] {
        stored.withLock { $0 }
    }
}

/// Holds a photo read until the test opens it, and tells the test when the read has begun.
private actor PhotoGate {
    /// The read waiting to go on.
    private var waiting: CheckedContinuation<Void, Never>?
    /// The test waiting for the read to begin.
    private var watching: CheckedContinuation<Void, Never>?
    private var begun = false
    /// Whether the gate is open.
    private var opened = false

    /// The read: waits until the gate opens.
    func wait() async {
        begun = true
        watching?.resume()
        watching = nil
        guard !opened else {
            return
        }
        await withCheckedContinuation { waiting = $0 }
    }

    /// The test: waits until the read has begun.
    func started() async {
        guard !begun else {
            return
        }
        await withCheckedContinuation { watching = $0 }
    }

    /// Lets the read go on.
    func open() {
        opened = true
        waiting?.resume()
        waiting = nil
    }
}

/// A room settings editor that answers whether the room lets the account set its photo.
/// A room settings editor that refuses every change for an account limit the server says can be raised, with `page`.
private struct LimitEditor: RoomSettingsEditing {
    let page: URL

    /// Refused for the limit.
    func apply(_ change: RoomSettingChange, in room: RoomId) async -> RoomSettingOutcome {
        .failed(.connection(.refused(.userLimitExceeded(UserLimit(info: .page(page), upgrade: .raisable)))))
    }
}

private struct PhotoPermission: RoomSettingsEditing {
    /// Whether the photo may be set.
    let allowed: Bool

    /// Applied.
    func apply(_ change: RoomSettingChange, in room: RoomId) async -> RoomSettingOutcome {
        .applied
    }

    /// As given.
    func photoAllowed(in room: RoomId) async -> Bool {
        allowed
    }
}

/// A room settings editor whose changes wait at a gate.
private struct HeldEditor: RoomSettingsEditing {
    /// Where each change waits.
    let release: Gate

    /// Applied once the gate opens.
    func apply(_ change: RoomSettingChange, in room: RoomId) async -> RoomSettingOutcome {
        await release.wait()
        return .applied
    }
}
