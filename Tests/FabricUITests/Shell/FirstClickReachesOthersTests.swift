import AppKit
import FabricAPI
import FabricComponents
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricVoIP
import SwiftUI
import Testing

@testable import FabricPresentation
@testable import FabricUI

/// A click that only brings Fabric forward from another app never acts for other people (the lead's rule in
/// `FirstClick.swift`). For each control that does something others see, in its own form or window laid out as the app
/// lays it out, a real first mouse-down to the window that is not key (`InactiveWindowClick`) meets the control and only
/// brings the window forward: nothing reaches the server's stand-in; the second click acts and it does. Each fails
/// without its refusal in `FirstClick.swift` or where the control is made.
@MainActor
@Suite(.serialized)
struct FirstClickReachesOthersTests {
    /// The room of the forms.
    nonisolated private static let room = try! RoomId("!lobby:example.org")
    /// A person to invite.
    nonisolated private static let ava = try! UserId("@ava:example.org")

    /// The settings of the room.
    private static let settings = RoomSettings(name: "Plans", topic: "Weekly", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)

    // MARK: A1, the room forms

    /// Room Settings' Save Changes in the Name and Photo sheet, and the tab's Allow Guests box, save on the second click
    /// only.
    @Test func roomSettingsSaveChangesAndAllowGuestsActOnlyOnTheSecondClick() async throws {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let model = RoomSettingsModel(room: Self.room, settings: Self.settings, editor: gateways, time: ManualTimeSource().timeSource)
        let tab = RoomSettingsTabController(model: model)
        let tabWindow = InactiveWindowClick.window(tab)
        let sheet = SettingsEditSheet(model: model, kind: .name)
        let sheetWindow = InactiveWindowClick.window(sheet)
        let box = try #require(InactiveWindowClick.views(of: FormTextBox.self, in: sheet.view).first)
        box.text = "Ideas"
        box.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        InactiveWindowClick.lay(sheet)
        let save = try #require(InactiveWindowClick.views(of: FormButton.self, in: sheet.view).first { $0.title == FormsCopy.saveChanges })

        // Act
        let saveFirst = InactiveWindowClick.first("Save Changes", on: save)
        await model.settled()
        let afterSaveFirst = gateways.asked
        let saveSecond = InactiveWindowClick.second("Save Changes", on: save)
        await model.settled()
        let afterSaveSecond = gateways.asked
        InactiveWindowClick.lay(tab)
        let guests = try #require(InactiveWindowClick.views(of: DetailsCheckbox.self, in: tab.view).first)
        let guestsFirst = InactiveWindowClick.first("Allow Guests", on: guests)
        await model.settled()
        let afterGuestsFirst = gateways.asked
        let guestsSecond = InactiveWindowClick.second("Allow Guests", on: guests)
        await model.settled()
        [tabWindow, sheetWindow].forEach { $0.close() }

        // Assert
        #expect(saveFirst.refused, "\(saveFirst)")
        #expect(afterSaveFirst.isEmpty)
        #expect(saveSecond.acted, "\(saveSecond)")
        #expect(afterSaveSecond == ["apply \(RoomSettingChange.name("Ideas"))"])
        #expect(guestsFirst.refused, "\(guestsFirst)")
        #expect(afterGuestsFirst == afterSaveSecond)
        #expect(guestsSecond.acted, "\(guestsSecond)")
        #expect(gateways.asked == afterSaveSecond + ["apply \(RoomSettingChange.guests(.allowed))"])
    }

    /// Row A16's step 8 in the sheet's own window: a real first mouse-down on Save Changes in the Name sheet, while the
    /// window is not key, is refused and keeps the typed name; Save Changes pressed after it, as the person's next click
    /// and the row's driver press it (Accessibility's press), renames the room.
    @Test func saveChangesPressedAfterARefusedFirstClickSaves() async throws {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let model = RoomSettingsModel(room: Self.room, settings: Self.settings, editor: gateways, time: ManualTimeSource().timeSource)
        let sheet = SettingsEditSheet(model: model, kind: .name)
        let window = InactiveWindowClick.window(sheet)
        let box = try #require(InactiveWindowClick.views(of: FormTextBox.self, in: sheet.view).first)
        box.text = "Ideas"
        box.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        InactiveWindowClick.lay(sheet)
        let save = try #require(InactiveWindowClick.views(of: FormButton.self, in: sheet.view).first { $0.title == FormsCopy.saveChanges })

        // Act
        let first = InactiveWindowClick.first("Save Changes", on: save)
        await model.settled()
        let afterFirst = (asked: gateways.asked, typed: box.text, enabled: save.isEnabled)
        _ = save.accessibilityPerformPress()
        await model.settled()
        window.close()

        // Assert
        #expect(first.refused, "\(first)")
        #expect(afterFirst.asked.isEmpty && afterFirst.typed == "Ideas" && afterFirst.enabled)
        #expect(gateways.asked == ["apply \(RoomSettingChange.name("Ideas"))"])
    }

    /// Add People's Add, then a failed row's Try Again, invite on the second click only; the sheet's Cancel × takes the
    /// first.
    @Test func addPeoplesAddAndTryAgainInviteOnlyOnTheSecondClick() async throws {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.invite = { _ in .failed(.storage) }
        let gateways = ScriptedRoomGateways(script)
        let model = InviteModel(room: Self.room, inviter: gateways, people: gateways, time: ManualTimeSource().timeSource)
        let sheet = InviteSheetController(model: model, title: InviteTitle(name: "lobby", glyph: .number)) {}
        let window = InactiveWindowClick.window(sheet)
        sheet.prefill([PersonToken(user: Self.ava, name: "Ava")])
        InactiveWindowClick.lay(sheet)
        let add = try #require(InactiveWindowClick.views(of: FormButton.self, in: sheet.view).first { $0.title == FormsCopy.add })

        // Act
        let addFirst = InactiveWindowClick.first("Add", on: add)
        await model.settled()
        let afterAddFirst = gateways.asked
        let addSecond = InactiveWindowClick.second("Add", on: add)
        await model.settled()
        InactiveWindowClick.lay(sheet)
        let afterAddSecond = gateways.asked
        let retry = try #require(InactiveWindowClick.views(of: FormButton.self, in: sheet.view).first { $0.title == FormsCopy.tryAgain })
        let retryFirst = InactiveWindowClick.first("Try Again", on: retry)
        await model.settled()
        let afterRetryFirst = gateways.asked
        let retrySecond = InactiveWindowClick.second("Try Again", on: retry)
        await model.settled()
        window.close()

        // Assert
        #expect(addFirst.refused, "\(addFirst)")
        #expect(afterAddFirst.filter { $0.hasPrefix("invite") }.isEmpty, "\(afterAddFirst)")
        #expect(addSecond.acted, "\(addSecond)")
        #expect(afterAddSecond.filter { $0.hasPrefix("invite") } == ["invite @ava:example.org"])
        #expect(retryFirst.refused, "\(retryFirst)")
        #expect(afterRetryFirst == afterAddSecond)
        #expect(retrySecond.acted, "\(retrySecond)")
        #expect(gateways.asked.filter { $0.hasPrefix("invite") } == ["invite @ava:example.org", "invite @ava:example.org"])
    }

    /// Create Room's Create, and Create again after a refusal (the one way to try again, V1N-13), create the room on the
    /// second click only; Back takes the first.
    @Test func createRoomsCreateAndItsRetryCreateOnlyOnTheSecondClick() async throws {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let model = CreateRoomModel(creator: gateways, offer: .plainRoomsOnly, time: ManualTimeSource().timeSource)
        let sheet = CreateRoomSheetController(model: model)
        let window = InactiveWindowClick.window(sheet)
        var draft = NewRoomDraft()
        draft.name = "Plans"
        sheet.prefill(draft, step: 3)
        InactiveWindowClick.lay(sheet)
        let buttons = { (title: String) in InactiveWindowClick.views(of: FormButton.self, in: sheet.view).first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor } }
        let back = try #require(buttons(FormsCopy.back))

        // Act
        let backFirst = InactiveWindowClick.first("Back", on: back)
        sheet.prefill(draft, step: 3)
        InactiveWindowClick.lay(sheet)
        let createNow = try #require(buttons(FormsCopy.create))
        let createFirst = InactiveWindowClick.first("Create", on: createNow)
        await model.settled()
        let afterCreateFirst = gateways.asked
        let createSecond = InactiveWindowClick.second("Create", on: createNow)
        await model.settled()
        InactiveWindowClick.lay(sheet)
        let afterCreateSecond = gateways.asked
        let retry = try #require(buttons(FormsCopy.create))
        let noSecondWay = buttons(FormsCopy.tryAgain) == nil
        let retryFirst = InactiveWindowClick.first("Create", on: retry)
        await model.settled()
        let afterRetryFirst = gateways.asked
        let retrySecond = InactiveWindowClick.second("Create", on: retry)
        await model.settled()
        window.close()

        // Assert
        #expect(backFirst.acted, "\(backFirst)")
        #expect(createFirst.refused, "\(createFirst)")
        #expect(afterCreateFirst.isEmpty)
        #expect(createSecond.acted, "\(createSecond)")
        #expect(afterCreateSecond == ["create Plans"])
        #expect(noSecondWay)
        #expect(retryFirst.refused, "\(retryFirst)")
        #expect(afterRetryFirst == afterCreateSecond)
        #expect(retrySecond.acted, "\(retrySecond)")
        #expect(gateways.asked == ["create Plans", "create Plans"])
    }

    /// A prompt whose confirm others see (Leave, a role's Save Changes) confirms on the second click only; its Cancel and
    /// the confirm of a prompt that acts only here (Jump to Date's Go) take the first.
    @Test func aPromptsConfirmThatOthersSeeActsOnlyOnTheSecondClick() throws {
        // Arrange
        var ended: [NSApplication.ModalResponse] = []
        let leave = PromptSheet(question: PromptQuestion(title: "Leave Plans?", detail: "", confirm: "Leave", cancel: FormsCopy.cancel, destructive: true))
        leave.onEnd = { ended.append($0) }
        let leaveWindow = InactiveWindowClick.window(leave)
        let local = PromptSheet(question: PromptQuestion(title: "Jump to a date", detail: "", confirm: "Go", cancel: FormsCopy.cancel, reach: .onlyHere))
        var localEnded: [NSApplication.ModalResponse] = []
        local.onEnd = { localEnded.append($0) }
        let localWindow = InactiveWindowClick.window(local)
        let confirm = try #require(leave.confirmButton)
        let cancel = try #require(InactiveWindowClick.views(of: FormButton.self, in: leave.view).first { $0.title == FormsCopy.cancel })
        let go = try #require(local.confirmButton)

        // Act
        let confirmFirst = InactiveWindowClick.first("Leave", on: confirm)
        let afterFirst = ended
        let confirmSecond = InactiveWindowClick.second("Leave", on: confirm)
        let afterSecond = ended
        let cancelFirst = InactiveWindowClick.first("Cancel", on: cancel)
        let goFirst = InactiveWindowClick.first("Go", on: go)
        [leaveWindow, localWindow].forEach { $0.close() }

        // Assert
        #expect(confirmFirst.refused, "\(confirmFirst)")
        #expect(afterFirst.isEmpty)
        #expect(confirmSecond.acted, "\(confirmSecond)")
        #expect(afterSecond == [.alertFirstButtonReturn])
        #expect(cancelFirst.acted, "\(cancelFirst)")
        #expect(goFirst.acted, "\(goFirst)")
        #expect(localEnded == [.alertFirstButtonReturn])
    }

    /// Room Settings' Turn On Encryption and Stop Allowing Guests questions, the app's own prompts, confirm on the second
    /// click only; their Cancel takes the first.
    @Test func turnOnEncryptionAndStopAllowingGuestsConfirmOnlyOnTheSecondClick() throws {
        // Arrange
        let prompts = [RoomSettingsTabController.encryptionPrompt(name: "Plans"), RoomSettingsTabController.guestsOffPrompt()]
        var ended: [[NSApplication.ModalResponse]] = [[], []]
        for (index, prompt) in prompts.enumerated() {
            prompt.onEnd = { ended[index].append($0) }
        }
        let windows = prompts.map { InactiveWindowClick.window($0) }
        let confirms = try prompts.map { try #require($0.confirmButton) }
        let cancels = try prompts.map { try #require($0.cancelButton) }

        // Act
        let firsts = confirms.map { InactiveWindowClick.first($0.title, on: $0) }
        let afterFirst = ended
        let cancelFirsts = cancels.map { InactiveWindowClick.wouldTake("Cancel", on: $0) }
        let seconds = confirms.map { InactiveWindowClick.second($0.title, on: $0) }
        windows.forEach { $0.close() }

        // Assert
        #expect(firsts.filter { !$0.refused }.isEmpty, "\(firsts)")
        #expect(afterFirst == [[], []])
        #expect(cancelFirsts.filter { !$0.acted }.isEmpty, "\(cancelFirsts)")
        #expect(seconds.filter { !$0.acted }.isEmpty, "\(seconds)")
        #expect(ended == [[.alertFirstButtonReturn], [.alertFirstButtonReturn]])
    }

    // MARK: A2, a failed message's inline fix

    /// A row laid out in a window, never shown.
    private static func rowWindow(_ view: TimelineRowView) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: view.frame.size), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(view)
        view.layoutSubtreeIfNeeded()
        view.layout()
        return window
    }

    /// The red Try Again of a message the server never answered sends it again on the second click only; Delete, which
    /// removes what never left this Mac, takes the first; a held message's Review Devices…, which only opens the people,
    /// takes it too.
    @Test func aFailedMessagesTryAgainSendsOnlyOnTheSecondClick() throws {
        // Arrange
        let handler = SendingRowHandler()
        let view = TranscriptSendingTests.rowView(showing: try TranscriptSendingTests.echo("gave-up", phase: .failed(.noAnswer)), handler: handler)
        let window = Self.rowWindow(view)
        let held = SendingRowHandler()
        var item = try TranscriptSendingTests.echoItem("held", phase: .blocked(.trustPolicy))
        item.heldBy = [UserText("Ava Chen")]
        item.stamp = EchoStamp(instant: ServerInstant(milliseconds: 1_700_000_000_000), time: "9:00 AM")
        var echo = TimelineItem(id: .item(.outgoing(item.transaction)), content: .outgoing(item))
        echo.placement = RowPlacement(run: .first, ownSender: OwnSender(user: TranscriptSendingTests.me, label: .named(UserText("Noor"))))
        let heldView = TranscriptSendingTests.rowView(showing: echo, handler: held)
        let heldWindow = Self.rowWindow(heldView)
        let tryAgain = try #require(view.inlineFixButton)
        let delete = try #require(view.inlineDeleteButton)
        let review = try #require(heldView.inlineFixButton)

        // Act
        let tryFirst = InactiveWindowClick.first("Try Again", on: tryAgain)
        let afterFirst = handler.performed
        let trySecond = InactiveWindowClick.second("Try Again", on: tryAgain)
        let afterSecond = handler.performed
        let deleteFirst = InactiveWindowClick.first("Delete", on: delete)
        let reviewFirst = InactiveWindowClick.first("Review Devices…", on: review)
        [window, heldWindow].forEach { $0.close() }

        // Assert
        #expect(tryFirst.refused, "\(tryFirst)")
        #expect(afterFirst.isEmpty)
        #expect(trySecond.acted, "\(trySecond)")
        #expect(afterSecond == [.tryAgain])
        #expect(deleteFirst.acted, "\(deleteFirst)")
        #expect(handler.performed == [.tryAgain, .deleteUnsent])
        #expect(reviewFirst.acted, "\(reviewFirst)")
        #expect(held.performed == [.reviewDevices])
    }

    /// Row A17's way to Try Again, in the row's own window: the failure line's accessibility frame is where the row
    /// draws the line, so a click probed across it at its middle, as the row probes it, meets the inline Try Again (the
    /// fix button). The frame was once handed over in the flipped row's space and read from its bottom, over the
    /// message's words, where no probe met Try Again.
    @Test func theFailureLinesFrameIsWhereTryAgainIsDrawn() throws {
        // Arrange
        let view = TranscriptSendingTests.rowView(showing: try TranscriptSendingTests.echo("refused", phase: .failed(.noAnswer)))
        let window = Self.rowWindow(view)
        let line = try #require(view.failureLineElement)
        let tryAgain = try #require(view.inlineFixButton)

        // Act
        let frame = window.convertFromScreen(line.accessibilityFrame())
        let fix = tryAgain.convert(tryAgain.bounds, to: nil)
        let met = stride(from: frame.minX + 4, to: frame.maxX, by: 6).compactMap { x -> String? in
            guard case .view(let hit) = view.windowHit(at: CGPoint(x: x, y: frame.midY)) else {
                return nil
            }
            return String(describing: type(of: hit))
        }
        window.close()

        // Assert
        #expect(frame.contains(CGPoint(x: fix.midX, y: fix.midY)), "line \(frame), Try Again \(fix)")
        #expect(met.contains("RowFixButton"), "\(met)")
    }

    /// The rule reads the act: every act that sends refuses the first click, and only the acts that open or show
    /// something, or touch only what never left this Mac, take it; an act added later refuses until it is decided.
    @Test func theFixesRuleReadsTheAct() {
        // Arrange
        let taking: Set<TimelineRowAction> = [.learnMore, .contactAdministrator, .contactServerSupport, .reviewDevices, .dismissNotice, .deleteUnsent, .showMessage, .openEncryptionSettings, .explainUnreadable, .restoreFromRecoveryKey, .importKeys, .setUpRecovery, .verifyThisMac,
        ]

        // Act
        let answers = Dictionary(uniqueKeysWithValues: TimelineRowAction.allCases.map { ($0, $0.takesFirstClick) })

        // Assert
        #expect(Set(answers.filter(\.value).keys) == taking)
        #expect(answers[.tryAgain] == false && answers[.sendAsFile] == false && answers[.sendAnyway] == false)
    }

    // MARK: Delete Message and the bar over a message

    /// Delete in Delete Message deletes on the second click only; Cancel takes the first.
    @Test func deleteMessagesDeleteActsOnlyOnTheSecondClick() throws {
        // Arrange
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: CGRect(x: 0, y: 0, width: 900, height: 700))
        var answers: [Bool] = []
        let preview = MessagePreview(sender: "Ava", senderID: "@ava:example.org", time: "9:00 AM", text: "Hi")
        let modal = try #require(DeleteMessageModal.show(preview, in: window) { answers.append($0) })
        window.contentView?.layoutSubtreeIfNeeded()
        let delete = modal.card.deleteButton
        let cancel: NSView = modal.card.cancelButton

        // Act
        let deleteFirst = InactiveWindowClick.first("Delete", on: delete)
        let afterFirst = answers
        let cancelAnswer = (cancel as NSView).acceptsFirstMouse(for: InactiveWindowClick.mouseDown(at: InactiveWindowClick.middle(of: cancel), in: window))
        let deleteSecond = InactiveWindowClick.second("Delete", on: delete)
        window.close()

        // Assert
        #expect(deleteFirst.refused, "\(deleteFirst)")
        #expect(afterFirst.isEmpty)
        #expect(cancelAnswer)
        #expect(deleteSecond.acted, "\(deleteSecond)")
        #expect(answers == [true])
    }

    /// A quick reaction on the bar over a message, still up while Fabric is not the active app, reacts on the second
    /// click only; the bar's Add Reaction, Reply in Thread and More take the first.
    @Test func aQuickReactionOnTheBarReactsOnlyOnTheSecondClick() throws {
        // Arrange
        let bar = TimelineHoverBar()
        bar.show([.emoji("👍"), .addReaction, .replyInThread, .more], disabled: [])
        var pressed: [TimelineHoverBar.Cell] = []
        bar.onCell = { cell, _ in pressed.append(cell) }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 80), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        bar.frame = CGRect(x: 20, y: 20, width: bar.width, height: TimelineHoverBar.height)
        window.contentView?.addSubview(bar)
        bar.layoutSubtreeIfNeeded()
        bar.layout()
        let cells = bar.cellButtons

        // Act
        let thumbsUp = try checked(0, of: cells, "the hover bar's quick reactions")
        let reactFirst = InactiveWindowClick.first("👍", on: thumbsUp)
        let afterFirst = pressed
        let reactSecond = InactiveWindowClick.second("👍", on: thumbsUp)
        let afterSecond = pressed
        let others = cells.dropFirst().map { InactiveWindowClick.first($0.accessibilityLabel() ?? "cell", on: $0) }
        window.close()

        // Assert
        #expect(window.isKeyWindow == false)
        #expect(reactFirst.refused, "\(reactFirst)")
        #expect(afterFirst.isEmpty)
        #expect(reactSecond.acted, "\(reactSecond)")
        #expect(afterSecond == [.emoji("👍")])
        #expect(others.filter { !$0.acted }.isEmpty, "\(others)")
        #expect(pressed == [.emoji("👍"), .addReaction, .replyInThread, .more])
    }

    /// A poll's answer in a row of a window that is not key votes on the second click only: the first meets the answer's
    /// button and only brings the window forward, and nothing is voted.
    @Test func aPollAnswerVotesOnlyOnTheSecondClick() throws {
        // Arrange
        let item = try PollCardTests.poll(tally: PollCardTests.tally([0, 0, 0]))
        let handler = PollRowHandler()
        let row = PollCardTests.row(item, room: try PollCardTests.room(), handler: handler)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: PollCardTests.width, height: row.bounds.height), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(row)
        row.layoutSubtreeIfNeeded()
        let answer = try #require(row.pollOptionButtons.first { $0.answer == "wed" })

        // Act
        let first = InactiveWindowClick.first("Wednesday", on: answer)
        let afterFirst = handler.interactions
        let second = InactiveWindowClick.second("Wednesday", on: answer)
        window.close()

        // Assert
        #expect(first.refused, "\(first)")
        #expect(afterFirst.isEmpty)
        #expect(second.acted, "\(second)")
        #expect(handler.interactions == [.vote(["wed"])])
    }

    // MARK: Details rows

    /// A details row laid out 512 pt wide in a window, with the commands it sent.
    private static func detailsRow(_ row: DetailsRow) -> (view: DetailsRowView, window: NSWindow, sent: () -> [DetailsCommand]) {
        var commands: [DetailsCommand] = []
        let view = DetailsRowView(row: row) { commands.append($0) }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 512, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        view.frame = CGRect(x: 0, y: 0, width: 512, height: view.height(forWidth: 512))
        window.contentView?.addSubview(view)
        view.layoutSubtreeIfNeeded()
        return (view, window, { commands })
    }

    /// A first click on the words of Join Earlier Conversation reaches the row, not its label, and only brings the window
    /// forward; the second joins. Invite People…, which opens a sheet, takes the first click on its words.
    @Test func joinEarlierConversationsWordsJoinOnlyOnTheSecondClick() throws {
        // Arrange
        let join = Self.detailsRow(.action(title: "Join Earlier Conversation", symbol: nil, isDestructive: false, command: .joinEarlierConversation))
        let invite = Self.detailsRow(.action(title: "Invite People…", symbol: nil, isDestructive: false, command: .invitePeople))
        let words = InactiveWindowClick.middle(of: join.view.title)
        let inviteWords = InactiveWindowClick.middle(of: invite.view.title)

        // Act
        let joinFirst = InactiveWindowClick.first("Join Earlier Conversation", on: join.view, at: words)
        let afterFirst = join.sent()
        let joinSecond = InactiveWindowClick.second("Join Earlier Conversation", on: join.view, at: words)
        let inviteFirst = InactiveWindowClick.first("Invite People…", on: invite.view, at: inviteWords)
        [join.window, invite.window].forEach { $0.close() }

        // Assert
        #expect(joinFirst.hit === join.view, "\(joinFirst)")
        #expect(joinFirst.refused, "\(joinFirst)")
        #expect(afterFirst.isEmpty)
        #expect(joinSecond.acted, "\(joinSecond)")
        #expect(join.sent() == [.joinEarlierConversation])
        #expect(inviteFirst.acted, "\(inviteFirst)")
        #expect(invite.sent() == [.invitePeople])
    }

    // MARK: A3, the call window

    /// A call window over `facts`, with what it asked the call for and the menus it showed.
    private static func callWindow(_ facts: CallFacts, callBack: Bool = false) -> (CallWindowController, RecordingActions, RecordingMenus) {
        let actions = RecordingActions()
        let menus = RecordingMenus()
        let controller = CallViewController(
            content: CallWindowContent(facts, callBack: callBack), actions: actions, surfaces: QuietSurfaces(),
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()), menus: menus, labels: UserIdLabels(),
            showConversation: { _ in })
        let window = CallWindowController(room: facts.room, callViewController: controller) { _ in }
        window.window?.contentView?.layoutSubtreeIfNeeded()
        return (window, actions, menus)
    }

    /// One turn of the main queue.
    nonisolated private static func turn() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { done.resume() } }
    }

    /// The next `count` requests `actions` hears, or what arrived when none came for 500 main-queue turns: a press that
    /// asked nothing ends the wait by that bound, never by the clock.
    private static func requests(from actions: RecordingActions, count: Int) async -> [RecordedAction] {
        await withTaskGroup(of: [RecordedAction]?.self) { group in
            group.addTask { await actions.next(count) }
            group.addTask {
                for _ in 0..<500 {
                    await Self.turn()
                }
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? []
        }
    }

    /// Whether `menus` showed a menu within 500 main-queue turns.
    private static func showedMenu(_ menus: RecordingMenus) async -> Bool {
        for _ in 0..<500 where menus.shown.isEmpty {
            await Self.turn()
        }
        return !menus.shown.isEmpty
    }

    /// The ended window's Call Back rings the other person on the second click only; its Close closes the window on
    /// the first. In a live call the first click on Mute, Camera, Share Screen, More and Leave acts (the lead's
    /// exception): each asks the call for its change, More opens its menu.
    @Test func callBackRingsOnlyOnTheSecondClickAndALiveCallsControlsTakeTheFirst() async throws {
        // Arrange
        let facts = CallFacts.test(.ended(.remoteHangup(.leftRoom)), media: .voice)
        let (ended, actions, _) = Self.callWindow(facts, callBack: true)
        let callBack = try #require(ended.callViewController.button(for: .callBack))
        let close = try #require(ended.callViewController.button(for: .close))
        var pressed: [CallControl] = []
        let forward = callBack.onPress
        callBack.onPress = { control in
            pressed.append(control)
            forward(control)
        }
        var closed = 0
        let closeWindow = ended.callViewController.closeWindow
        ended.callViewController.closeWindow = {
            closed += 1
            closeWindow()
        }
        let streams = CallMediaFacts(negotiated: CallWindowLookTests.offered, sharing: false, cameraTrack: false)
        let liveFacts = CallFacts.test(.connected(.good), camera: .muted, streams: streams)
        let (live, liveActions, menus) = Self.callWindow(liveFacts)
        let controls: [CallControl] = [.microphone, .camera, .screenShare, .more]
        let circles = controls.compactMap { live.callViewController.circle(for: $0)?.button }

        // Act
        let callBackFirst = InactiveWindowClick.first("Call Back", on: callBack)
        let afterFirst = pressed
        let callBackSecond = InactiveWindowClick.second("Call Back", on: callBack)
        let requests = await Self.requests(from: actions, count: 1)
        let liveFirst = circles.map { InactiveWindowClick.first($0.control.rawValue, on: $0) } + [InactiveWindowClick.first("Leave", on: live.callViewController.leave)]
        let liveRequests = await Self.requests(from: liveActions, count: 4)
        let moreMenu = await Self.showedMenu(menus)
        menus.close()
        let closeFirst = InactiveWindowClick.first("Close", on: close)
        ended.close()
        live.close()

        // Assert
        #expect(callBackFirst.refused, "\(callBackFirst)")
        #expect(afterFirst.isEmpty)
        #expect(callBackSecond.acted, "\(callBackSecond)")
        #expect(pressed == [.callBack])
        #expect(requests == [.callBack(facts.room)])
        #expect(circles.count == controls.count)
        #expect(liveFirst.filter { !$0.acted }.isEmpty, "\(liveFirst)")
        let room = liveFacts.room
        let wanted: [RecordedAction] = [.setMute(.microphone, .muted, room), .turnOnCamera(room), .setSharing(true, room), .hangUp(room)]
        #expect(liveRequests.count == wanted.count && wanted.allSatisfy { liveRequests.contains($0) }, "\(liveRequests)")
        #expect(moreMenu)
        #expect(closeFirst.acted, "\(closeFirst)")
        #expect(closed == 1)
    }

    // MARK: SwiftUI buttons

    /// Three of Settings' buttons, 56 pt apart from 20 pt down: one marked as reaching others, one marked as acting
    /// here only, one unmarked.
    private struct MarkedButtons: View {
        var pressed: (String) -> Void

        var body: some View {
            VStack(alignment: .leading, spacing: 20) {
                Button("Save") { pressed("Save") }.buttonStyle(PrefsButtonStyle(.primary)).firstClick(.others).fixedSize()
                Button("Cancel") { pressed("Cancel") }.buttonStyle(PrefsButtonStyle()).firstClick(.onlyHere).fixedSize()
                Button("Done") { pressed("Done") }.buttonStyle(PrefsButtonStyle()).fixedSize()
            }
            .padding(20).frame(width: 320, height: 220, alignment: .topLeading)
        }
    }

    /// AppKit's hosting of SwiftUI lets a button take the first click from another app: the hosting view answers
    /// `acceptsFirstMouse(for:)` true where a SwiftUI button lies, as Done and Cancel show. A button marked as reaching
    /// others (`firstClick(.others)`: Save of the profile photo, Send Report, Sign Out, Create Identity, Allow…) answers
    /// false, so its first click only brings the window forward; the inventory holds every SwiftUI button to a decision.
    @Test func aSwiftUIButtonMarkedAsReachingOthersRefusesTheFirstClick() throws {
        // Arrange
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 220), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: MarkedButtons { _ in })
        window.contentView = host
        host.setFrameSize(CGSize(width: 320, height: 220))
        host.layoutSubtreeIfNeeded()
        let middles = (0..<3).map { host.convert(CGPoint(x: 40, y: 20 + CGFloat($0) * 56 + PrefsButtonStyle.height / 2), to: nil) }
        let gaps = (0..<2).map { host.convert(CGPoint(x: 40, y: 20 + CGFloat($0) * 56 + PrefsButtonStyle.height + 10), to: nil) }
        let takes = { (point: CGPoint) -> Bool in
            guard case .view(let hit) = host.windowHit(at: point), let down = InactiveWindowClick.mouseDown(at: point, in: window) else {
                return false
            }
            return hit.acceptsFirstMouse(for: down)
        }

        // Act
        let answers = middles.map(takes)
        let between = gaps.map(takes)
        window.close()

        // Assert
        #expect(answers == [false, true, true], "Save, Cancel, Done: \(answers)")
        #expect(between == [false, false])
    }

    /// A Settings checkbox (Show when I'm online and Share my time zone change what others see at once) refuses the first
    /// click from another app on its mark and on its title alike (second audit S13): the title presses the mark through a
    /// tap, and the hosting view takes no click anywhere along the row's line, so that click only brings the window
    /// forward. With help under it the help line takes no click either.
    @Test func aSettingsCheckboxRefusesTheFirstClickOnItsMarkAndItsTitle() throws {
        // Arrange
        var on = false
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 420, height: 120), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let row = PrefsCheckboxRow("Show when I'm online", help: "People see a green dot while you're active.", isOn: Binding(get: { on }, set: { on = $0 }))
        let host = NSHostingView(rootView: row.frame(width: 400, alignment: .topLeading).padding(10))
        window.contentView = host
        host.setFrameSize(CGSize(width: 420, height: 120))
        host.layoutSubtreeIfNeeded()

        // Act
        let titleLine = Self.takingRuns(in: host, window: window, y: 10 + PrefsChoiceMark.side / 2 + PrefsChoiceMark.top)
        let helpLine = Self.takingRuns(in: host, window: window, y: 10 + 22 + 11)
        window.close()

        // Assert
        #expect(titleLine.isEmpty, "the row's line takes the first click at \(titleLine)")
        #expect(helpLine.isEmpty, "the help line takes the first click at \(helpLine)")
    }

    /// The places along the line at `y` (the hosting view's top-down points) where the hosting view takes the first
    /// click, as runs of x.
    private static func takingRuns(in host: NSView, window: NSWindow, y: CGFloat) -> [ClosedRange<CGFloat>] {
        var runs: [ClosedRange<CGFloat>] = []
        var start: CGFloat?
        for x in stride(from: CGFloat(0), through: host.bounds.width, by: 2) {
            let point = host.convert(CGPoint(x: x, y: y), to: nil)
            let takes: Bool = if case .view(let hit) = host.windowHit(at: point), let down = InactiveWindowClick.mouseDown(at: point, in: window) {
                hit.acceptsFirstMouse(for: down)
            } else {
                false
            }
            if takes, start == nil {
                start = x
            } else if !takes, let first = start {
                runs.append(first...(x - 2))
                start = nil
            }
        }
        if let first = start {
            runs.append(first...host.bounds.width)
        }
        return runs
    }

    /// The real Report form: Send Report, its trailing footer button 8 pt after Cancel, files nothing on the first click
    /// from another app while Cancel takes that click (the footer's only taking run). SwiftUI builds the form's
    /// accessibility elements only for a connected assistive application (VoiceOver gets them; an in-process walk does
    /// not), and it acts on no mouse event a test hands the hosting view, so the buttons are found where the hosting view
    /// takes a click, and the press after the refused click is not made here (Send Report's press itself is
    /// `RoomSettingsAndReportTests`'). Without Send Report's mark the point after Cancel takes the click and this fails.
    @Test func reportsSendReportFilesNothingOnTheFirstClick() async throws {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let model = ReportModel(target: .room(Self.room), reporter: gateways, time: ManualTimeSource().timeSource)
        let subject = ReportSubject(target: model.target, server: try ServerName("example.org"), name: "Plans")
        let controller = FormHosting.report(model, subject: subject, close: {})
        let window = InactiveWindowClick.window(controller)
        let host = controller.view
        window.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let lines = stride(from: host.bounds.height - 4, through: host.bounds.height / 2, by: -2).map { ($0, Self.takingRuns(in: host, window: window, y: $0)) }
        let footer = try #require(lines.first { !$0.1.isEmpty }, "no button takes the first click in the form's lower half")
        let cancel = try #require(footer.1.last)
        let sendPoint = host.convert(CGPoint(x: cancel.upperBound + 2 + 8 + 20, y: footer.0), to: nil)

        // Act
        let sendFirst: Bool = if case .view(let hit) = host.windowHit(at: sendPoint), let down = InactiveWindowClick.mouseDown(at: sendPoint, in: window) {
            hit.acceptsFirstMouse(for: down)
        } else {
            true
        }
        await model.settled()
        window.close()

        // Assert
        #expect(footer.1.count == 1, "the footer line takes the first click at \(footer.1)")
        #expect(!sendFirst)
        #expect(gateways.asked.isEmpty)
    }
}
