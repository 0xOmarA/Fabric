import AppKit
import FabricAPI
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestTime
import FabricUI
import Foundation
import Testing

extension SettingsSheetRenders {
    /// A report of a room through each state after Report is pressed (C-169: only the form being written was drawn), light
    /// and dark: sending, with nothing that claims to stop it; refused, with the reason the person wrote still in the field
    /// and the refusal under it; still on its way once the server has not answered in time, with Don't Send; sent, with
    /// the receiving server named; taken back; and too late to take back. Each render reads the words of its state.
    @Test func reportRendersEveryStateAfterReportIsPressed() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "report-states")
        let typed = "Posting links to a fake sign-in page"
        let refusal = RoomAdminFailure.connection(.refused(.forbidden))
        let room = try RoomId("!plans:example.org")
        let subject = ReportSubject(target: .room(room), server: try ServerName("example.org"), name: "Plans")
        let cases: [(state: String, script: ReportScript, words: [String])] = [
            ("report-sending", .holdSubmit, [RoomCopy.reportSending, RoomCopy.reportCannotBeStopped]),
            ("report-refused-reason-kept", .refuse(refusal), [typed, subject.sentence(of: refusal), RoomCopy.reportButton]),
            ("report-timed-out", .holdSubmitPastTheLimit, [RoomCopy.reportWaiting, RoomCopy.reportDontSend]),
            ("report-sent", .send, ["Thanks. Your report was sent to example.org's administrators."]),
            ("report-taken-back", .takeBack(.withdrawn), [RoomCopy.reportWithdrawn]),
            ("report-too-late", .takeBack(.alreadyLeft), [RoomCopy.reportTooLate]),
        ]
        var outputs: [(state: String, states: [ReportState], words: [String], expected: [String])] = []

        // Act
        for entry in cases {
            for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
                let time = ManualTimeSource()
                let reporter = StagedReporter(entry.script)
                let model = ReportModel(target: .room(room), reporter: reporter, time: time.timeSource)
                let controller = FormHosting.report(model, subject: subject) {}
                let window = FormsRenderFixtures.sheetWindow(controller)
                window.appearance = NSAppearance(named: appearance == .light ? .aqua : .darkAqua)
                window.setContentSize(controller.view.fittingSize)
                controller.view.layoutSubtreeIfNeeded()
                let field = try #require(Self.reportViews(of: NSTextField.self, in: controller.view).first { $0.isEditable })
                field.setAccessibilityValue(typed)
                await SwiftUIElements.mainQueueTurn()
                let reached = try await entry.script.drive(model, typed: typed, time: time)
                window.setContentSize(controller.view.fittingSize)
                controller.view.layoutSubtreeIfNeeded()
                let size = controller.view.fittingSize
                let key = try RenderKey(
                    surface: "s24-sheets", state: entry.state, appearance: appearance,
                    size: DesignSize(width: Int(size.width.rounded(.up)), height: Int(size.height.rounded(.up))))
                let output = try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
                let words = RenderedText.texts(in: output.sidecar) + output.sidecar.views.compactMap { $0.accessibility?.label }
                outputs.append((entry.state, reached, words, entry.words))
                window.close()
                await reporter.release()
            }
        }

        // Assert
        #expect(outputs.count == cases.count * 2)
        let reached = Dictionary(outputs.map { ($0.state, $0.states.last) }, uniquingKeysWith: { first, _ in first })
        #expect(reached["report-sending"] == .sending)
        #expect(reached["report-refused-reason-kept"] == .editing(nil, refusal))
        #expect(reached["report-timed-out"] == .waiting(withdrawFailed: false))
        #expect(reached["report-sent"] == .sent)
        #expect(reached["report-taken-back"] == .withdrawn)
        #expect(reached["report-too-late"] == .tooLate)
        for output in outputs {
            for word in output.expected {
                #expect(RenderedText.contains(word, in: output.words), "\(output.state): \(word) in \(output.words)")
            }
        }
    }

    /// Every view of type `T` in `view`'s subtree, depth first.
    static func reportViews<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
        view.subviews.flatMap { [$0 as? T].compactMap { $0 } + reportViews(of: type, in: $0) }
    }
}

/// How a staged report answers, and how the render drives its model there.
enum ReportScript: Sendable {
    /// Recording the report never answers: it is sending.
    case holdSubmit
    /// Recording never answers and the clock passes the form's limit: it is still on its way.
    case holdSubmitPastTheLimit
    /// Recording is refused with this failure.
    case refuse(RoomAdminFailure)
    /// Recorded, and the server took it.
    case send
    /// Recorded, the server does not answer in time, Don't Send is pressed and taking it back ends this way.
    case takeBack(ReportWithdrawal)

    /// Presses Report with `typed` and moves the clock as the script needs; the model's states, the last the one drawn.
    @MainActor
    func drive(_ model: ReportModel, typed: String, time: ManualTimeSource) async throws -> [ReportState] {
        model.send(reason: typed)
        await time.settle()
        switch self {
        case .holdSubmit:
            break
        case .holdSubmitPastTheLimit:
            await time.advance(by: ReportModel.limit)
            try await Self.until(model) { $0 == .waiting(withdrawFailed: false) }
        case .refuse(let failure):
            try await Self.until(model) { $0 == .editing(nil, failure) }
        case .send:
            try await Self.until(model) { $0 == .sent }
        case .takeBack(let ending):
            await time.advance(by: ReportModel.limit)
            try await Self.until(model) { $0 == .waiting(withdrawFailed: false) }
            model.dontSend()
            try await Self.until(model) { $0 == (ending == .withdrawn ? .withdrawn : .tooLate) }
        }
        return [model.state]
    }

    /// Waits, turn by turn, until `model`'s state satisfies `reached`; fails by name after many turns without it.
    @MainActor
    private static func until(_ model: ReportModel, _ reached: (ReportState) -> Bool) async throws {
        for _ in 0..<10_000 where !reached(model.state) {
            await Task.yield()
        }
        guard reached(model.state) else {
            throw ReportRenderFailure.stateNotReached("\(model.state)")
        }
    }
}

/// Why a report render could not reach its state.
enum ReportRenderFailure: Error {
    /// The model stayed in this state.
    case stateNotReached(String)
}

/// A reporter answering as its script says; a held call waits until `release()`.
final class StagedReporter: Reporting {
    /// The script.
    let script: ReportScript
    /// The held calls.
    let held = HeldReportCalls()

    /// A reporter for `script`.
    init(_ script: ReportScript) {
        self.script = script
    }

    /// Records the report, refuses it or holds, as scripted.
    func submit(_ target: ReportTarget, reason: String) async -> ReportSubmission {
        switch script {
        case .holdSubmit, .holdSubmitPastTheLimit:
            await held.hold()
            return .failed(.storage)
        case .refuse(let failure):
            return .failed(failure)
        case .send, .takeBack:
            return .recorded(ReportTicket(bytes: [1]))
        }
    }

    /// Sent, or held when it is to be taken back.
    func end(of ticket: ReportTicket) async -> ReportOutcome {
        if case .takeBack = script {
            await held.hold()
            return .withdrawn
        }
        return .sent
    }

    /// Taking it back ends as scripted.
    func withdraw(_ ticket: ReportTicket) async -> ReportWithdrawal {
        if case .takeBack(let ending) = script {
            return ending
        }
        return .failed
    }

    /// Lets every held call end.
    func release() async {
        await held.release()
    }
}

/// Calls held until released.
actor HeldReportCalls {
    /// The calls waiting.
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// Whether release came already.
    private var released = false

    /// Waits until `release()`.
    func hold() async {
        guard !released else {
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    /// Ends every hold, and every later one at once.
    func release() {
        released = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}
