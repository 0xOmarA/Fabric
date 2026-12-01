import AppKit
import FabricCore
import FabricPlatform
import FabricPresentation
import FabricTestTime
@testable import FabricUI
import SwiftUI
import Testing

/// The report form tells the truth about a report on its way (the lead's decision on the third audit's RP1 and RP2): a
/// report cannot be taken back once its request has left, so while it sends the sheet says it is sending and offers no
/// button that claims to stop it; once the server has not answered in time it says the report is still on its way and
/// offers Don't Send, which takes it back only while nothing of it has left this Mac and says which happened; one press
/// of Send Report files one report. Each sheet is the one the window shows (`FormHosting.report`), laid out in a window
/// that is never shown, and read through its accessibility tree as VoiceOver reads it.
@MainActor
@Suite(.serialized)
struct ReportCancelIsTrueTests {
    /// The room reported.
    nonisolated static let room = try! RoomId("!room:example.org")
    /// The receipt and edit both name the test account's receiving server.
    nonisolated static let confirmation = "Thanks. Your report was sent to example.org's administrators."

    /// While the report sends the sheet shows that it is sending, that closing does not stop it, and no Cancel, Try
    /// Again or Send Report; pressing Send Report twice records one report.
    @Test func whileSendingNothingClaimsToStopItAndOnePressFilesOneReport() async throws {
        // Arrange
        let release = Gate()
        var script = ScriptedRoomGateways.Script()
        script.report = { _, _ in
            await release.wait()
            return .sent
        }
        let gateways = ScriptedRoomGateways(script)
        let model = ReportModel(target: .room(Self.room), reporter: gateways, time: ManualTimeSource().timeSource)
        let sheet = await Self.sheet(model)
        let before = await sheet.read(showing: RoomCopy.reportButton)

        // Act
        try await sheet.press(RoomCopy.reportButton)
        model.send(reason: "Spam")
        await model.awaitHeld(at: release)
        let sending = await sheet.read(showing: RoomCopy.reportSending)
        release.open()
        await model.settled()
        let sent = await sheet.read(showing: Self.confirmation)
        sheet.close()

        // Assert
        #expect(before.buttons.contains(RoomCopy.reportButton) && before.buttons.contains(RoomCopy.cancel))
        #expect(model.state == .sent)
        #expect(sending.texts.contains(RoomCopy.reportSending))
        #expect(sending.texts.contains(RoomCopy.reportCannotBeStopped))
        #expect(!sending.buttons.contains(RoomCopy.cancel), "\(sending.buttons)")
        #expect(!sending.buttons.contains(RoomCopy.tryAgain) && !sending.buttons.contains(RoomCopy.reportButton), "\(sending.buttons)")
        #expect(sent.buttons.contains(RoomCopy.done) && sent.texts.contains(Self.confirmation))
        #expect(gateways.asked == ["report "])
    }

    /// When the server has not answered in time the sheet says the report is still on its way and offers Don't Send and
    /// Close, never Try Again; Don't Send on a report nothing of which has left this Mac takes it back and says it was
    /// not sent; Send Report is not offered again, so no second report is filed.
    @Test func dontSendTakesBackAReportThatHasNotLeft() async throws {
        // Arrange
        let time = ManualTimeSource()
        let release = Gate()
        var script = ScriptedRoomGateways.Script()
        script.report = { _, _ in
            await release.wait()
            return .withdrawn
        }
        script.withdrawReport = { .withdrawn }
        let gateways = ScriptedRoomGateways(script)
        let model = ReportModel(target: .room(Self.room), reporter: gateways, time: time.timeSource)
        let sheet = await Self.sheet(model)
        model.send(reason: "Spam")
        await model.awaitHeld(at: release)
        await time.settle()

        // Act
        await time.advance(by: ReportModel.limit)
        let waiting = await sheet.read(showing: RoomCopy.reportWaiting)
        try await sheet.press(RoomCopy.reportDontSend)
        release.open()
        await model.settled()
        let withdrawn = await sheet.read(showing: RoomCopy.reportWithdrawn)
        sheet.close()

        // Assert
        #expect(waiting.texts.contains(RoomCopy.reportWaiting))
        #expect(waiting.buttons.contains(RoomCopy.reportDontSend) && waiting.buttons.contains(RoomCopy.reportKeepSending), "\(waiting.buttons)")
        #expect(!waiting.buttons.contains(RoomCopy.tryAgain) && !waiting.buttons.contains(RoomCopy.reportButton), "\(waiting.buttons)")
        #expect(model.state == .withdrawn)
        #expect(withdrawn.texts.contains(RoomCopy.reportWithdrawn))
        #expect(!withdrawn.buttons.contains(RoomCopy.reportButton))
        #expect(gateways.asked == ["report Spam", "withdraw report 1"])
    }

    /// Another test of the process announcing an assistive client and withdrawing it while this sheet waits for the
    /// server (as the rename sheet's tests did beside it on 2026-11-22) leaves the sheet's tree up to date: the page the
    /// report moves to once the server has not answered in time still offers Don't Send to VoiceOver.
    @Test func anotherReaderWithdrawingKeepsTheWaitingPageReadable() async throws {
        // Arrange
        let time = ManualTimeSource()
        let release = Gate()
        var script = ScriptedRoomGateways.Script()
        script.report = { _, _ in
            await release.wait()
            return .sent
        }
        let model = ReportModel(target: .room(Self.room), reporter: ScriptedRoomGateways(script), time: time.timeSource)
        let sheet = await Self.sheet(model)
        model.send(reason: "Spam")
        await model.awaitHeld(at: release)
        await time.settle()

        // Act
        AssistiveClient.announce()
        AssistiveClient.withdraw()
        await time.advance(by: ReportModel.limit)
        let waiting = await sheet.read(showing: RoomCopy.reportDontSend)
        let state = model.state
        release.open()
        await model.settled()
        sheet.close()

        // Assert
        #expect(state == .waiting(withdrawFailed: false))
        #expect(waiting.buttons.contains(RoomCopy.reportDontSend) && waiting.texts.contains(RoomCopy.reportWaiting), "\(waiting.buttons) \(waiting.texts)")
    }

    /// Don't Send on a report whose request had already left says it is too late; one Fabric could not take back stays
    /// waiting and says so.
    @Test func dontSendTooLateOrRefusedSaysSo() async throws {
        // Arrange
        let left = await Self.waitingModel(withdrawal: .alreadyLeft)
        let refused = await Self.waitingModel(withdrawal: .failed)

        // Act
        left.model.dontSend()
        left.release.open()
        await left.model.settled()
        refused.model.dontSend()
        refused.release.open()
        await refused.model.settled()

        // Assert
        #expect(left.model.state == .tooLate)
        #expect(refused.model.state == .waiting(withdrawFailed: true))
    }

    /// A report the server refused goes back to the form with the refusal, and a second Send Report then files a second
    /// report, the only way one does.
    @Test func aRefusedReportReturnsToTheFormAndOnlyThenSendsAgain() async {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.report = { _, _ in .failed(.connection(.serverUnavailable)) }
        let gateways = ScriptedRoomGateways(script)
        let model = ReportModel(target: .room(Self.room), reporter: gateways, time: ManualTimeSource().timeSource)

        // Act
        model.send(reason: "Spam")
        await model.settled()
        let refused = model.state
        model.send(reason: "Spam")
        await model.settled()

        // Assert
        #expect(refused == .editing(nil, .connection(.serverUnavailable)))
        #expect(gateways.asked == ["report Spam", "report Spam"])
    }

    /// New Group or Room's creation the server has not answered in time is still on its way: step 3 says so, offers no
    /// Try Again, and Create and Back stay disabled, so a second press makes no second room; the room the server makes
    /// later still ends the form (C-384).
    @Test func aCreationNotAnsweredInTimeIsNotSentAgain() async throws {
        // Arrange
        let time = ManualTimeSource()
        let release = Gate()
        var script = ScriptedRoomGateways.Script()
        script.create = { _ in
            await release.wait()
            return .created(Self.room)
        }
        let gateways = ScriptedRoomGateways(script)
        let model = CreateRoomModel(creator: gateways, offer: .plainRoomsOnly, time: time.timeSource)
        let sheet = CreateRoomSheetController(model: model, context: NewRoomContext(server: "example.org"))
        let window = NSWindow(contentViewController: sheet)
        var draft = NewRoomDraft()
        draft.name = "General"
        sheet.prefill(draft, step: 3)
        sheet.createPressed()
        await model.awaitHeld(at: release)
        await time.settle()

        // Act
        await time.advance(by: CreateRoomModel.limit)
        sheet.view.needsUpdateConstraints = true
        sheet.view.layoutSubtreeIfNeeded()
        let buttons = Self.formButtons(in: sheet.view)
        let words = Self.labels(in: sheet.view)
        let waiting = model.state
        sheet.createPressed()
        release.open()
        await model.settled()
        window.close()

        // Assert
        #expect(waiting == .timedOut)
        #expect(model.state == .created(Self.room), "\(model.state)")
        #expect(words.contains(FormsCopy.creationStillOnItsWay))
        #expect(!buttons.contains { $0.title == FormsCopy.tryAgain })
        #expect(buttons.filter { $0.title == FormsCopy.back || $0.title == FormsCopy.creatingLabel }.allSatisfy { !$0.isEnabled })
        #expect(gateways.asked.filter { $0.hasPrefix("create") }.count == 1, "\(gateways.asked)")
    }

    /// A refusal that comes after New Group or Room said the server had not answered ends the wait: the form goes back
    /// to its fields with the refusal said, so Back and Create work again (C-384).
    @Test func aRefusalAfterTheLimitIsSaid() async throws {
        // Arrange
        let time = ManualTimeSource()
        let release = Gate()
        var script = ScriptedRoomGateways.Script()
        script.create = { _ in
            await release.wait()
            return .refused(.versionNotOffered)
        }
        let gateways = ScriptedRoomGateways(script)
        let model = CreateRoomModel(creator: gateways, offer: .plainRoomsOnly, time: time.timeSource)
        model.create(CreateRoomFields(name: "General", topic: "", visibility: .privateRoom, encrypted: true, address: "", invitees: "", isSpace: false))
        await model.awaitHeld(at: release)
        await time.settle()
        await time.advance(by: CreateRoomModel.limit)
        let waiting = model.state

        // Act
        release.open()
        await model.settled()

        // Assert
        #expect(waiting == .timedOut)
        #expect(model.state == .editing([.refused(.versionNotOffered)], nil), "\(model.state)")
    }

    // MARK: Helpers

    /// The form buttons under `root`.
    static func formButtons(in root: NSView) -> [FormButton] {
        var found: [FormButton] = []
        func walk(_ view: NSView) {
            if let button = view as? FormButton, !button.isHiddenOrHasHiddenAncestor {
                found.append(button)
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return found
    }

    /// The labels shown under `root`.
    static func labels(in root: NSView) -> [String] {
        var found: [String] = []
        func walk(_ view: NSView) {
            if let field = view as? NSTextField, !field.isEditable, !field.isHiddenOrHasHiddenAncestor {
                found.append(field.stringValue)
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return found
    }

    /// A model whose report is waiting past the limit and whose Don't Send answers `withdrawal`, with the gate holding its
    /// follow until the caller opens it (the model settles only once it is open).
    static func waitingModel(withdrawal: ReportWithdrawal) async -> (model: ReportModel, release: Gate) {
        let time = ManualTimeSource()
        let release = Gate()
        var script = ScriptedRoomGateways.Script()
        script.report = { _, _ in
            await release.wait()
            return .sent
        }
        script.withdrawReport = { withdrawal }
        let model = ReportModel(target: .room(room), reporter: ScriptedRoomGateways(script), time: time.timeSource)
        model.send(reason: "Spam")
        await model.awaitHeld(at: release)
        await time.settle()
        await time.advance(by: ReportModel.limit)
        return (model, release)
    }

    /// The report sheet the window shows over `model`, in a window of its own that is never shown. The test announces an
    /// assistive client itself, as VoiceOver does (`AssistiveClient`, counted), so SwiftUI builds the sheet's tree and keeps
    /// it up to date whatever another test of the process announces or withdraws meanwhile; `close()` withdraws it.
    static func sheet(_ model: ReportModel) async -> HostedReport {
        let subject = ReportSubject(target: model.target, server: try! ServerName("example.org"), name: "Plans")
        let controller = FormHosting.report(model, subject: subject, close: {})
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 460, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        AssistiveClient.announce()
        controller.view.layoutSubtreeIfNeeded()
        return HostedReport(window: window, controller: controller)
    }
}

/// A report sheet hosted in a window, read as VoiceOver reads it.
@MainActor
struct HostedReport {
    /// The window.
    let window: NSWindow
    /// The sheet's controller.
    let controller: NSViewController
    /// The most main-queue turns a read waits for SwiftUI to draw the state it expects.
    static let turns = 200

    /// What the sheet shows: its buttons' names and its texts.
    struct Reading {
        /// The buttons, by name.
        let buttons: [String]
        /// The texts.
        let texts: [String]
        /// Every element's words (label, title or value), whatever its role: a radio's title among them.
        let words: [String]
    }

    /// The sheet's buttons and texts once it shows `expected` (a text or a button's name), waiting main-queue turns, at
    /// most `turns`, for SwiftUI to apply the model's state to its accessibility tree; what it shows then otherwise.
    func read(showing expected: String) async -> Reading {
        var reading = now()
        for _ in 0..<Self.turns where !(reading.buttons + reading.texts + reading.words).contains(expected) {
            await Self.nextTurn()
            controller.view.layoutSubtreeIfNeeded()
            reading = now()
        }
        return reading
    }

    /// Presses the button named `name` through its accessibility action, as VoiceOver does, once the sheet shows it.
    func press(_ name: String) async throws {
        _ = await read(showing: name)
        let button = try #require(nodes().first { $0.role == "AXButton" && ($0.label == name || $0.title == name) }, "no \(name) button")
        #expect(button.perform("AXPress"))
    }

    /// The sheet's buttons and texts now.
    private func now() -> Reading {
        var buttons: [String] = []
        var texts: [String] = []
        var words: [String] = []
        for node in nodes() {
            words += [node.label, node.title, node.value].filter { !$0.isEmpty }
            switch node.role {
            case "AXButton": buttons.append(node.label.isEmpty ? node.title : node.label)
            case "AXStaticText": texts.append(node.value.isEmpty ? node.label : node.value)
            default: break
            }
        }
        return Reading(buttons: buttons, texts: texts, words: words)
    }

    /// Every element of the window's tree.
    private func nodes() -> [AccessibilityElement] {
        guard let start = AccessibilityElement(window) else {
            return []
        }
        var found: [AccessibilityElement] = []
        SuiteDriverCommands.walk([start], depth: 60) { node in
            found.append(node.element)
            return true
        }
        return found
    }

    /// One turn of the main queue.
    private static func nextTurn() async {
        await withCheckedContinuation { (resumed: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { resumed.resume() }
        }
    }

    /// Closes the window and withdraws this sheet's announcement of the client.
    func close() {
        window.close()
        AssistiveClient.withdraw()
    }
}
