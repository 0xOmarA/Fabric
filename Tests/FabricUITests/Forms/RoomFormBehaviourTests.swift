import AppKit
import FabricAPI
import FabricComponents
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricSync
import FabricTestTime
import Synchronization
import Testing

@testable import FabricUI

/// What revision 3's room forms do when a person uses them (DESIGN.md 3.15 to 3.18): the people token field's keys and
/// chip menu, typed people reaching Create and Add, Add People's result rows, the Settings tab's edit sheets and alerts,
/// the space browser's paging, Join All and collapse, the directory's row buttons and the join sheet's message.
@MainActor
struct RoomFormBehaviourTests {
    /// A room of the scenarios.
    nonisolated private static let room = try! RoomId("!lobby:example.org")
    /// People of the scenarios.
    nonisolated private static let ava = try! UserId("@ava:example.org")
    nonisolated private static let bob = try! UserId("@bob:example.org")
    nonisolated private static let carol = try! UserId("@carol:example.org")

    /// `addToSpaceSwitchAbsentWithoutSpaceChildPower` (3.17.2): in a space whose `m.space.child` level the account
    /// meets, step 2 ends with the Add to the space switch, on; below that level the switch is absent and off, while
    /// People in the space is still preselected.
    @Test func addToSpaceSwitchAbsentWithoutSpaceChildPower() throws {
        // Arrange
        let space = try RoomId("!design:example.org")
        let offer = RoomCreationOffer(spaceMembers: .offered, coCreators: .notOffered)
        let model = CreateRoomModel(creator: ScriptedRoomGateways(), offer: offer, time: ManualTimeSource().timeSource)
        let allowed = CreateRoomSheetController(model: model, context: NewRoomContext(space: ScopeSpace(id: space, name: "Design Team", mayAddRooms: true)))
        let below = CreateRoomSheetController(model: model, context: NewRoomContext(space: ScopeSpace(id: space, name: "Design Team", mayAddRooms: false)))
        _ = NSWindow(contentViewController: allowed)
        _ = NSWindow(contentViewController: below)

        // Act
        allowed.showStep(2)
        below.showStep(2)
        let allowedWords = Self.words(in: allowed.view)
        let belowWords = Self.words(in: below.view)

        // Assert
        #expect(allowedWords.contains("Add to Design Team") && allowed.draft.addToSpace)
        #expect(!belowWords.contains("Add to Design Team") && !below.draft.addToSpace)
        #expect(allowed.draft.rule == .restricted && below.draft.rule == .restricted)
    }

    /// The token field's keys (3.17.1, 3.17.7): Backspace at the start selects the last chip and a second removes it; a
    /// comma commits the typed ID; Tab commits a pasted list as one chip per entry; Return commits typed text that is no
    /// Matrix ID as a grey chip without pressing the form's default, and with nothing typed presses it.
    @Test func tokenFieldKeysSelectRemoveAndCommit() {
        // Arrange
        let field = PeopleTokenField(placeholder: "Name")
        let picker = PeoplePicker(field: field, people: nil, server: "example.org")
        let editor = NSTextView()
        var returns = 0
        field.onReturn = { returns += 1 }
        field.setTokens([PersonToken(user: Self.ava, name: "Ava"), PersonToken(user: Self.bob, name: "Bob")])
        let key = { (selector: Selector) in field.control(field.input, textView: editor, doCommandBy: selector) }

        // Act
        _ = key(#selector(NSResponder.deleteBackward(_:)))
        let afterFirst = field.tokens.map(\.name)
        let selectedEdge = field.chips.last?.selectionInk
        _ = key(#selector(NSResponder.deleteBackward(_:)))
        let afterSecond = field.tokens.map(\.name)
        field.text = "@carol:example.org,"
        field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        let afterComma = field.tokens.compactMap(\.user)
        field.text = "@dee:example.org, @eve:example.org"
        let tabbed = key(#selector(NSResponder.insertTab(_:)))
        field.text = "nobody"
        let returnedWithText = key(#selector(NSResponder.insertNewline(_:)))
        let returnsWithText = returns
        _ = key(#selector(NSResponder.insertNewline(_:)))

        // Assert
        #expect(afterFirst == ["Ava", "Bob"])
        #expect(selectedEdge == FabricColor.color(.link))
        #expect(afterSecond == ["Ava"])
        #expect(afterComma == [Self.ava, Self.carol])
        #expect(tabbed)
        #expect(field.tokens.map(\.name).suffix(3) == ["@dee:example.org", "@eve:example.org", "nobody"])
        #expect(field.tokens.last?.isUnknown == true)
        #expect(returnedWithText && returnsWithText == 0)
        #expect(returns == 1)
        #expect(field.text.isEmpty)
        _ = picker
    }

    /// The people box draws Slack's focus look (the `link` edge in its halo) while it is edited with no suggestions under
    /// it, and keeps its plain `controlEdge` with no halo while the suggestions panel is open, as Slack's field does under
    /// its autocomplete (3.17.1, `channel-management/015`).
    @Test func peopleBoxKeepsItsPlainEdgeWhileSuggestionsShow() {
        // Arrange
        let box = PeopleFieldBox(placeholder: "Name")
        let picker = PeoplePicker(box: box, people: nil, server: "example.org")
        box.showEditingLook(true)
        let editingEdge = box.edge
        let editingHalo = box.showsHalo

        // Act
        picker.show(PersonSuggestion.list([(Self.ava, "Ava"), (Self.bob, "Bob")]))
        let opened = !picker.panel.isHidden
        let openEdge = box.edge
        let openHalo = box.showsHalo
        picker.show([])
        let closedEdge = box.edge
        let closedHalo = box.showsHalo

        // Assert
        #expect(editingEdge == .link && editingHalo)
        #expect(opened)
        #expect(openEdge == .controlEdge && !openHalo)
        #expect(closedEdge == .link && closedHalo)
    }

    /// ↑ and ↓ move the suggestion highlight and Return adds the highlighted person, once however often they are chosen
    /// (3.17.1).
    @Test func suggestionHighlightMovesAndReturnAddsIt() {
        // Arrange
        let field = PeopleTokenField(placeholder: "Name")
        let picker = PeoplePicker(field: field, people: nil, server: "example.org")
        let editor = NSTextView()
        let suggestions = PersonSuggestion.list([(Self.ava, "Ava"), (Self.bob, "Bob"), (Self.carol, "Carol")])
        let key = { (selector: Selector) in field.control(field.input, textView: editor, doCommandBy: selector) }

        // Act
        picker.show(suggestions)
        _ = key(#selector(NSResponder.moveDown(_:)))
        _ = key(#selector(NSResponder.moveDown(_:)))
        _ = key(#selector(NSResponder.moveUp(_:)))
        let highlighted = picker.panel.highlighted
        _ = key(#selector(NSResponder.insertNewline(_:)))
        picker.show(suggestions, highlighted: 1)
        _ = key(#selector(NSResponder.insertTab(_:)))

        // Assert
        #expect(highlighted == 1)
        #expect(field.tokens.compactMap(\.user) == [Self.bob])
        #expect(picker.panel.isHidden)
    }

    /// A chip's menu (3.17.1, 3.17.2): Remove and Copy User ID, and the checkable Co-creator where the version offers it;
    /// a grey chip offers Remove alone and carries the help "No one with this ID".
    @Test func chipMenuRemovesCopiesAndTicksACoCreator() throws {
        // Arrange
        let field = PeopleTokenField(placeholder: "Name")
        field.pasteboard = NSPasteboard(name: NSPasteboard.Name("fabric.forms.\(UUID().uuidString)"))
        field.offersCoCreator = true
        field.setTokens([PersonToken(user: Self.ava, name: "Ava"), PersonToken(unknown: "carol@")])
        let choose = { (item: NSMenuItem?) in
            if let item, let action = item.action {
                _ = NSApplication.shared.sendAction(action, to: item.target, from: item)
            }
        }

        // Act
        let person = field.menu(forChipAt: 0)
        let grey = field.menu(forChipAt: 1)
        choose(person.items.first { $0.title == FormsCopy.copyUserID })
        choose(person.items.first { $0.title == FormsCopy.coCreator })
        let ticked = field.tokens[0]
        let tickedMenu = field.menu(forChipAt: 0)
        choose(grey.items.first { $0.title == FormsCopy.removeChip })

        // Assert
        #expect(person.items.filter { !$0.isSeparatorItem }.map(\.title) == [FormsCopy.removeChip, FormsCopy.copyUserID, FormsCopy.coCreator])
        #expect(grey.items.map(\.title) == [FormsCopy.removeChip])
        #expect(field.pasteboard.string(forType: .string) == Self.ava.rawValue)
        #expect(ticked.isCoCreator && ticked.title == "Ava (Co-creator)")
        #expect(tickedMenu.items.first { $0.title == FormsCopy.coCreator }?.state == .on)
        #expect(field.tokens.map(\.name) == ["Ava"])
        field.setTokens([PersonToken(unknown: "carol@")])
        #expect(field.chips.first?.toolTip == FormsCopy.noOneWithThisID)
    }

    /// Create sends the people still typed (3.17.2): a typed Matrix ID is invited, and a pasted pair becomes two people;
    /// typed text that is no Matrix ID stops the create with the model's problem and sends nothing.
    @Test func createInvitesThePeopleStillTyped() async throws {
        // Arrange
        let specs = Captured<CreateRoomSpec>()
        var script = ScriptedRoomGateways.Script()
        script.create = { spec in
            specs.append(spec)
            return .created(Self.room)
        }
        let gateways = ScriptedRoomGateways(script)
        let model = CreateRoomModel(creator: gateways, offer: .plainRoomsOnly, time: ManualTimeSource().timeSource)
        let refusing = CreateRoomModel(creator: gateways, offer: .plainRoomsOnly, time: ManualTimeSource().timeSource)
        let sheet = CreateRoomSheetController(model: model)
        let refused = CreateRoomSheetController(model: refusing)
        _ = NSWindow(contentViewController: sheet)
        _ = NSWindow(contentViewController: refused)
        var draft = NewRoomDraft()
        draft.name = "Plans"

        // Act
        sheet.prefill(draft, step: 3)
        try #require(Self.views(of: PeopleTokenField.self, in: sheet.view).first).text = "@ava:example.org, @bob:example.org"
        sheet.createPressed()
        await model.settled()
        refused.prefill(draft, step: 3)
        try #require(Self.views(of: PeopleTokenField.self, in: refused.view).first).text = "ava"
        refused.createPressed()
        await refusing.settled()

        // Assert
        #expect(specs.values.map(\.invitees) == [[Self.ava, Self.bob]])
        #expect(refusing.state == .editing([.inviteeInvalid("ava")], nil))
        #expect(Self.words(in: refused.view).contains("\"ava\" is not a Matrix ID."))
    }

    /// Add sends the people still typed (3.17.3): a typed second ID beside a chip is invited, and a grey chip stops the
    /// invitation with the model's problem instead of being skipped.
    @Test func addInvitesThePeopleStillTyped() async throws {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let model = InviteModel(room: Self.room, inviter: gateways, people: gateways, time: ManualTimeSource().timeSource)
        let refusing = InviteModel(room: Self.room, inviter: gateways, people: gateways, time: ManualTimeSource().timeSource)
        let sheet = InviteSheetController(model: model, title: InviteTitle(name: "lobby", glyph: .number)) {}
        let refused = InviteSheetController(model: refusing, title: InviteTitle(name: "lobby", glyph: .number)) {}
        _ = NSWindow(contentViewController: sheet)
        _ = NSWindow(contentViewController: refused)

        // Act
        sheet.prefill([PersonToken(user: Self.ava, name: "Ava")], typing: "@bob:example.org")
        sheet.add()
        await model.settled()
        refused.prefill([PersonToken(user: Self.ava, name: "Ava")], typing: "bob")
        refused.add()
        await refusing.settled()

        // Assert
        #expect(gateways.asked == ["invite @ava:example.org", "invite @bob:example.org"])
        #expect(refusing.state == .editing([.invalid("bob")]))
        #expect(Self.words(in: refused.view).contains("\"bob\" is not a Matrix ID."))
    }

    /// Add People's rows (3.17.3) name the people being invited, in order, each once, while the invitation runs and once
    /// it ends; Try Again invites only the failed person and keeps everyone else's row.
    @Test func addPeopleRowsNameThePeopleInvitedAndKeepThemAfterTryAgain() async throws {
        // Arrange
        let release = Gate()
        let carolTries = Captured<UserId>()
        var script = ScriptedRoomGateways.Script()
        script.invite = { user in
            guard user == Self.carol else {
                return .invited
            }
            carolTries.append(user)
            if carolTries.values.count == 1 {
                await release.wait()
                return .failed(.storage)
            }
            return .invited
        }
        let gateways = ScriptedRoomGateways(script)
        let model = InviteModel(room: Self.room, inviter: gateways, people: gateways, time: ManualTimeSource().timeSource)
        let sheet = InviteSheetController(model: model, title: InviteTitle(name: "lobby", glyph: .number)) {}
        _ = NSWindow(contentViewController: sheet)
        let rows = { sheet.resultRows.map { $0.accessibilityLabel() ?? "" } }

        // Act
        sheet.prefill([PersonToken(user: Self.ava, name: "Ava"), PersonToken(user: Self.carol, name: "Carol"), PersonToken(user: Self.ava, name: "Ava")])
        sheet.add()
        await model.awaitHeld(at: release)
        Self.apply(sheet)
        let whileInviting = rows()
        release.open()
        await model.settled()
        Self.apply(sheet)
        let failed = rows()
        let failedWords = Self.words(in: sheet.view)
        model.retryFailed()
        await model.settled()
        Self.apply(sheet)
        let afterRetry = rows()

        // Assert
        #expect(whileInviting == ["Ava", "Carol"])
        #expect(failed == ["Ava", "Carol"])
        #expect(failedWords.contains(FormsCopy.tryAgain))
        #expect(afterRetry == ["Ava", "Carol"])
        #expect(gateways.asked == ["invite @ava:example.org", "invite @carol:example.org", "invite @carol:example.org"])
        #expect(model.state == .finished([InviteResult(user: Self.ava, outcome: .invited), InviteResult(user: Self.carol, outcome: .invited)]))
    }

    /// Two invitations fail; the Try Again on Carol's row invites Carol alone: Bob's row still says it failed and keeps
    /// its own Try Again, and the rows keep the order the people were typed in (C-83).
    @Test func tryAgainOnOneRowInvitesOnlyThatPerson() async throws {
        // Arrange
        let tries = Captured<UserId>()
        var script = ScriptedRoomGateways.Script()
        script.invite = { user in
            guard user != Self.ava else {
                return .invited
            }
            tries.append(user)
            return tries.values.filter { $0 == user }.count == 1 ? .failed(.storage) : .invited
        }
        let gateways = ScriptedRoomGateways(script)
        let model = InviteModel(room: Self.room, inviter: gateways, people: gateways, time: ManualTimeSource().timeSource)
        let sheet = InviteSheetController(model: model, title: InviteTitle(name: "lobby", glyph: .number)) {}
        _ = NSWindow(contentViewController: sheet)
        sheet.prefill([PersonToken(user: Self.ava, name: "Ava"), PersonToken(user: Self.bob, name: "Bob"), PersonToken(user: Self.carol, name: "Carol")])
        sheet.add()
        await model.settled()
        Self.apply(sheet)
        let carolRow = try #require(sheet.resultRows.first { $0.accessibilityLabel()?.hasPrefix("Carol") == true })
        let carolRetry = try #require(Self.buttons(in: carolRow).first { $0.title == FormsCopy.tryAgain })

        // Act
        carolRetry.performClick(nil)
        await model.settled()
        Self.apply(sheet)
        let order = sheet.resultRows.map { String(($0.accessibilityLabel() ?? "").prefix(while: { $0 != "," })) }
        let bobRow = sheet.resultRows.first { $0.accessibilityLabel()?.hasPrefix("Bob") == true }
        let bobRetries = bobRow.map { Self.buttons(in: $0).filter { $0.title == FormsCopy.tryAgain }.count } ?? 0

        // Assert
        #expect(gateways.asked == ["invite @ava:example.org", "invite @bob:example.org", "invite @carol:example.org", "invite @carol:example.org"])
        #expect(order == ["Ava", "Bob", "Carol"], "\(order)")
        #expect(bobRetries == 1, "Bob's failed row lost its Try Again")
        #expect(model.state == .finished([
            InviteResult(user: Self.ava, outcome: .invited), InviteResult(user: Self.bob, outcome: .failed(.storage)),
            InviteResult(user: Self.carol, outcome: .invited),
        ]))
    }

    /// Every button under `root`.
    private static func buttons(in root: NSView) -> [NSButton] {
        root.subviews.flatMap { child in [child as? NSButton].compactMap { $0 } + buttons(in: child) }
    }

    /// First focus keeps a wrapped saved topic visible and leaves room to type on the third line.
    @Test func aSelectedTopicKeepsThreeLinesInsideItsFieldEditor() throws {
        // Arrange
        let saved = "Planning for creative sessions and next month’s activities and review."
        let settings = RoomSettings(name: "Plans", topic: saved, joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)
        let gateways = ScriptedRoomGateways()
        let model = RoomSettingsModel(room: Self.room, settings: settings, editor: gateways, time: ManualTimeSource().timeSource)
        let sheet = SettingsEditSheet(model: model, kind: .topic)
        let window = SheetPointerTests.laidOut(SheetWindow(fitting: sheet))
        defer { window.close() }
        let box = try #require(Self.views(of: FormTextBox.self, in: sheet.view).first)

        // Act
        box.field.selectText(nil)
        let editor = try #require(box.field.currentEditor() as? NSTextView)
        let opening = (editor.string, editor.selectedRange(), editor.visibleRect.height)
        let width = box.field.bounds.width - 8
        let attributes = [NSAttributedString.Key.font: FormKit.inputFont]
        let measure = { (text: String) in
            NSAttributedString(string: text, attributes: attributes)
                .boundingRect(with: CGSize(width: width, height: 500), options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        }
        editor.setSelectedRange(NSRange(location: saved.utf16.count, length: 0))
        let addition = "\nBring sketches and draft notes."
        editor.insertText(addition, replacementRange: editor.selectedRange())
        window.layoutIfNeeded()
        let result = editor.string

        // Assert
        #expect(box.alignmentRect(forFrame: box.frame).height == 92)
        #expect(box.field.alignmentRect(forFrame: box.field.frame).height == 72)
        #expect(opening.0 == saved && opening.1 == NSRange(location: 0, length: saved.utf16.count))
        #expect(measure(saved) > 24 && measure(saved) <= 48 && opening.2 >= measure(saved))
        #expect(result == saved + addition)
        #expect(measure(result) > 48 && editor.visibleRect.height >= measure(result))
    }

    /// An edit sheet of the Settings tab (3.18.1, 3.18.2): Save Changes is disabled until something changed, saving sends
    /// only that section's change, the tab then shows the saved value, and the next Edit starts from it.
    @Test func editSheetSavesItsSectionAndTheTabShowsTheResult() async throws {
        // Arrange
        let settings = RoomSettings(name: "Plans", topic: "Weekly", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)
        let gateways = ScriptedRoomGateways()
        let model = RoomSettingsModel(room: Self.room, settings: settings, editor: gateways, time: ManualTimeSource().timeSource)
        let tab = RoomSettingsTabController(model: model)
        _ = NSWindow(contentViewController: tab)
        let sheet = SettingsEditSheet(model: model, kind: .name)
        _ = NSWindow(contentViewController: sheet)
        let save = { Self.views(of: FormButton.self, in: sheet.view).first { $0.title == FormsCopy.saveChanges } }
        let box = try #require(Self.views(of: FormTextBox.self, in: sheet.view).first)

        // Act
        let enabledAtFirst = save()?.isEnabled
        box.text = "Ideas"
        box.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        let enabledAfterTyping = save()?.isEnabled
        Self.press(save())
        await model.settled()
        let tabWords = Self.words(in: tab.view)
        let nextEdit = SettingsEditSheet(model: model, kind: .name).draft

        // Assert
        #expect(enabledAtFirst == false)
        #expect(enabledAfterTyping == true)
        #expect(gateways.asked == ["apply \(RoomSettingChange.name("Ideas"))"])
        #expect(tabWords.contains("Ideas") && !tabWords.contains("Plans"))
        #expect(tabWords.contains("Weekly"))
        #expect(nextEdit == settings.with(name: "Ideas"))
    }

    /// The Settings tab's Allow Guests checkbox, clicked, saves guests allowed and shows itself checked; a room members of
    /// a space may join (`restricted`) is named with `#` there, as in its title and its About tab, not with the padlock.
    @Test func allowGuestsClickSavesAndARestrictedRoomKeepsItsNumber() async throws {
        // Arrange
        let space = try RoomId("!design:example.org")
        let settings = RoomSettings(name: "Plans", topic: "Weekly", joinRule: .restricted([space]), history: .shared, encrypted: false, guests: .notAllowed)
        let gateways = ScriptedRoomGateways()
        let model = RoomSettingsModel(room: Self.room, settings: settings, editor: gateways, time: ManualTimeSource().timeSource)
        let tab = RoomSettingsTabController(model: model)
        _ = NSWindow(contentViewController: tab)
        let checkbox = try #require(Self.views(of: DetailsCheckbox.self, in: tab.view).first)
        let named = Self.words(in: tab.view)

        // Act
        let before = checkbox.isOn
        checkbox.performClick(nil)
        await model.settled()
        let after = Self.views(of: DetailsCheckbox.self, in: tab.view).first?.isOn

        // Assert
        #expect(!before)
        #expect(gateways.asked == ["apply \(RoomSettingChange.guests(.allowed))"])
        #expect(after == true)
        #expect(named.contains("#"))
    }

    /// Who Can Join (3.18.4) lists the same rows whichever is chosen: in a room restricted to a space, choosing Only
    /// Invited People keeps the space row, and choosing it again returns to the room's rule with Save disabled.
    @Test func whoCanJoinKeepsItsRowsWhileChoosing() throws {
        // Arrange
        let space = try RoomId("!design:example.org")
        let settings = RoomSettings(name: "Plans", topic: "", joinRule: .restricted([space]), history: .shared, encrypted: true, guests: .notAllowed)
        let model = RoomSettingsModel(
            room: Self.room, settings: settings, joinRules: [.invite, .knock, .restricted, .knockRestricted, .publicRoom], editor: ScriptedRoomGateways(),
            time: ManualTimeSource().timeSource)
        let sheet = SettingsEditSheet(model: model, kind: .joinRule)
        _ = NSWindow(contentViewController: sheet)
        let titles = { Self.views(of: FormChoiceRow.self, in: sheet.view).map(\.label.stringValue) }
        let choose = { (rule: RoomJoinRule) in
            let index = try #require(sheet.joinRules.firstIndex(of: rule))
            Self.press(Self.views(of: FormChoiceRow.self, in: sheet.view).first { $0.radio.tag == index }?.radio)
        }
        let save = { Self.views(of: FormButton.self, in: sheet.view).first { $0.title == FormsCopy.saveChanges }?.isEnabled }

        // Act
        let before = titles()
        try choose(.invite)
        let afterInvite = titles()
        let draftAfterInvite = sheet.draft.joinRule
        let saveAfterInvite = save()
        try choose(.restricted([space]))
        let afterReturning = titles()

        // Assert
        #expect(before.contains("People in a space") && before.contains("Only invited people"))
        #expect(afterInvite == before)
        #expect(draftAfterInvite == .invite)
        #expect(saveAfterInvite == true)
        #expect(afterReturning == before)
        #expect(sheet.draft == settings)
        #expect(save() == false)
    }

    /// `alertButtonsFollowTheHIGOrder`: Turn On Encryption's question offers Cancel then Turn On, the default, nothing
    /// destructive; Stop Allowing Guests offers Cancel, the default, then the destructive Stop Allowing Guests without
    /// Return. Both are the app's own prompts, whose confirming button refuses the first click from another app.
    @Test func alertButtonsFollowTheHIGOrder() throws {
        // Arrange
        let encryption = RoomSettingsTabController.encryptionPrompt(name: "Plans")
        let guests = RoomSettingsTabController.guestsOffPrompt()
        _ = encryption.view

        // Act
        let turnOn = try #require(encryption.confirmButton)
        let encryptionCancel = try #require(encryption.cancelButton)
        let stop = try #require(guests.confirmButton)
        let guestsCancel = try #require(guests.cancelButton)
        let confirmsTakeFirstClick = ([turnOn, stop] as [NSView]).map { $0.acceptsFirstMouse(for: nil) }
        let cancelsTakeFirstClick = ([encryptionCancel, guestsCancel] as [NSView]).map { $0.acceptsFirstMouse(for: nil) }

        // Assert
        #expect(encryption.title == "Turn On Encryption for \u{201C}Plans\u{201D}?")
        #expect([encryptionCancel.title, turnOn.title] == [FormsCopy.cancel, "Turn On"])
        #expect(turnOn.keyEquivalent == "\r" && turnOn.style != .destructive)
        #expect([guestsCancel.title, stop.title] == [FormsCopy.cancel, GuestCopy.stopAllowingGuestsButton])
        #expect(stop.style == .destructive && stop.keyEquivalent == "")
        #expect(guestsCancel.keyEquivalent == "\r")
        #expect(confirmsTakeFirstClick == [false, false])
        #expect(cancelsTakeFirstClick == [true, true])
    }

    /// The space browser (3.16.3) offers Load More while the hierarchy has further pages, and Join All loads every page
    /// first, joining nothing, and asks; its Join then joins the children past the first page too, each child not
    /// joined yet once.
    @Test func spaceBrowserLoadsMoreAndJoinAllJoinsEveryPage() async throws {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.children = { after in
            after == nil
                ? .page(SpaceChildrenPage(children: [Self.child("alpha", joined: false), Self.child("beta", joined: true)], nextBatch: "p2"))
                : .page(SpaceChildrenPage(children: [Self.child("gamma", joined: false)], nextBatch: nil))
        }
        let gateways = ScriptedRoomGateways(script)
        let paging = ScriptedRoomGateways(script)
        let joining = SpaceExplorerModel(space: Self.room, browser: gateways, time: ManualTimeSource().timeSource)
        let loading = SpaceExplorerModel(space: Self.room, browser: paging, time: ManualTimeSource().timeSource)
        let joinPage = Self.spacePage(joining)
        let loadPage = Self.spacePage(loading)
        await joining.settled()
        await loading.settled()

        // Act
        let firstWords = Self.words(in: loadPage.view)
        Self.press(Self.views(of: FormButton.self, in: loadPage.view).first { $0.title == FormsCopy.loadMore })
        await loading.settled()
        let loadedWords = Self.words(in: loadPage.view)
        Self.press(Self.views(of: FormButton.self, in: joinPage.view).first { $0.title == FormsCopy.joinAll })
        await joining.settled()
        Self.apply(joinPage)
        let askedBeforeJoin = gateways.asked
        Self.press(joinPage.question?.joinButton)
        await joining.settled()

        // Assert
        #expect(firstWords.contains(FormsCopy.loadMore) && !firstWords.contains("gamma"))
        #expect(loadedWords.contains("gamma") && !loadedWords.contains(FormsCopy.loadMore))
        #expect(paging.asked == ["children after -", "children after p2"])
        #expect(askedBeforeJoin == ["children after -", "children after p2"])
        #expect(gateways.asked == ["children after -", "children after p2", "join !alpha:example.org", "join !gamma:example.org"])
        #expect(joining.state.joined == [try RoomId("!alpha:example.org"), try RoomId("!gamma:example.org")])
    }

    /// The space browser's group collapses and expands from its header (3.16.3), and a row's Join joins that child.
    @Test func spaceBrowserGroupCollapsesAndARowJoins() async throws {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .page(SpaceChildrenPage(children: [Self.child("alpha", joined: false), Self.child("beta", joined: true)], nextBatch: nil)) }
        let gateways = ScriptedRoomGateways(script)
        let model = SpaceExplorerModel(space: Self.room, browser: gateways, time: ManualTimeSource().timeSource)
        let page = Self.spacePage(model)
        await model.settled()
        let header = { Self.views(of: NSView.self, in: page.view).first { $0.accessibilityRole() == .disclosureTriangle } }

        // Act
        Self.apply(page)
        _ = try #require(header()).accessibilityPerformPress()
        let collapsed = Self.words(in: page.view)
        _ = try #require(header()).accessibilityPerformPress()
        let expanded = Self.words(in: page.view)
        Self.press(Self.views(of: FormButton.self, in: page.view).first { $0.title == FormsCopy.join })
        await model.settled()

        // Assert
        #expect(!collapsed.contains("alpha") && collapsed.contains("Fabric"))
        #expect(expanded.contains("alpha") && expanded.contains("beta"))
        #expect(gateways.asked == ["children after -", "join !alpha:example.org"])
    }

    /// Browse Public Rooms in a window of its own lists the server's rooms as it opens (3.16.1); a row's Join sends the
    /// join, and Ask to Join first opens its popover, sending nothing until Send Request carries the typed message as the
    /// knock's reason (3.16.2).
    @Test func directoryListsAsItOpensAndRowsJoinAndAsk() async throws {
        // Arrange
        let open = PublicRoomSummary(
            id: try RoomId("!open:example.org"), name: UserText("Open"), topic: nil, alias: nil, memberCount: 3, worldReadable: false, joinRule: .public)
        let knock = PublicRoomSummary(
            id: try RoomId("!knock:example.org"), name: UserText("Knock"), topic: nil, alias: nil, memberCount: 4, worldReadable: false, joinRule: .knock)
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(DirectoryPage(rooms: [open, knock], nextBatch: nil)) }
        script.enter = { _, action in
            if case .knock = action { .knocked } else { .joined }
        }
        let gateways = ScriptedRoomGateways(script)
        let model = DirectoryModel(directory: gateways, time: ManualTimeSource().timeSource)
        let page = DirectoryPageController(model: model, server: "example.org", placement: .window(CGSize(width: 820, height: 640)))
        var asks: [AskToJoinPopoverController] = []
        page.showAsk = { ask, _ in asks.append(ask) }
        _ = NSWindow(contentViewController: page)
        await model.settled()
        let button = { (title: String) in Self.views(of: FormButton.self, in: page.view).first { $0.title == title } }

        // Act
        let listed = Self.words(in: page.view)
        Self.press(button(FormsCopy.join))
        await model.settled()
        Self.press(button(FormsCopy.askToJoin))
        await model.settled()
        let askedBeforeSending = gateways.asked
        let ask = try #require(asks.first)
        _ = ask.view
        ask.messageBox.text = "Hi, I'm Sam"
        ask.sendRequest()
        await model.settled()

        // Assert
        #expect(listed.contains("Open") && listed.contains("Knock"))
        #expect(askedBeforeSending == ["search  since -", "join !open:example.org"])
        #expect(asks.count == 1)
        #expect(gateways.asked == ["search  since -", "join !open:example.org", "knock !knock:example.org (Hi, I'm Sam)"])
        #expect(model.offer(for: open) == .joined && model.offer(for: knock) == .requestSent)
    }

    /// The close button and Escape call the page's close, on the directory and on the space browser (3.16.1, 3.16.3).
    @Test func pagesCloseFromTheirButtonAndEscape() {
        // Arrange
        var closed: [String] = []
        let model = DirectoryModel(directory: ScriptedRoomGateways(), time: ManualTimeSource().timeSource)
        let directory = DirectoryPageController(model: model, server: "example.org")
        directory.close = { closed.append("directory") }
        let space = SpaceBrowserPageController(model: SpaceExplorerModel(space: Self.room, browser: ScriptedRoomGateways(), time: ManualTimeSource().timeSource), spaceName: "", topic: nil, placement: .window(CGSize(width: 820, height: 640)))
        space.close = { closed.append("space") }
        _ = NSWindow(contentViewController: directory)
        _ = NSWindow(contentViewController: space)

        // Act
        for page in [directory as NSViewController, space] {
            Self.press(Self.views(of: FormButton.self, in: page.view).first { $0.accessibilityLabel() == FormsCopy.close })
            page.cancelOperation(nil)
        }

        // Assert
        #expect(closed == ["directory", "directory", "space", "space"])
    }

    /// The join sheet passes what was typed in its request field with Ask to Join, and nothing with Join (3.15.5).
    @Test func joinSheetPassesItsMessage() throws {
        // Arrange
        let messages = Captured<String>()
        let room = JoinSheetRoom(id: "!knock:example.org", name: "Knock Club", address: "#knock:example.org", memberCount: 38)
        let asking = JoinSheetController(room: room, asking: true) { messages.append($0) }
        let joining = JoinSheetController(room: room, asking: false) { messages.append($0) }
        _ = NSWindow(contentViewController: asking)
        _ = NSWindow(contentViewController: joining)

        // Act
        try #require(asking.messageBox).text = "Hi, I'm Sam"
        Self.press(Self.views(of: FormButton.self, in: asking.view).first { $0.title == FormsCopy.askToJoin })
        Self.press(Self.views(of: FormButton.self, in: joining.view).first { $0.title == FormsCopy.join })

        // Assert
        #expect(messages.values == ["Hi, I'm Sam", ""])
    }

    /// A child of the space scenarios.
    nonisolated private static func child(_ name: String, joined: Bool) -> SpaceChild {
        SpaceChild(id: try! RoomId("!\(name):example.org"), name: UserText(name), topic: nil, memberCount: 3, isSpace: false, joined: joined)
    }

    /// A space browser page over `model` named Fabric, laid out at the window's size, loading its first page.
    private static func spacePage(_ model: SpaceExplorerModel) -> SpaceBrowserPageController {
        let page = SpaceBrowserPageController(model: model, spaceName: "Fabric", topic: nil)
        page.view.frame = CGRect(x: 0, y: 0, width: 820, height: 640)
        return page
    }

    /// Presses `button` as a click would: its action reaches its target.
    private static func press(_ button: NSButton?) {
        guard let button, let action = button.action else {
            Issue.record("no button to press")
            return
        }
        _ = NSApplication.shared.sendAction(action, to: button.target, from: button)
    }

    /// Runs the sheet's constraint pass, where it draws its model's state.
    private static func apply(_ controller: NSViewController) {
        controller.view.needsUpdateConstraints = true
        controller.view.layoutSubtreeIfNeeded()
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

/// Values a scripted gateway or a sheet's closure handed over, in order.
private final class Captured<Value: Sendable>: Sendable {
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
