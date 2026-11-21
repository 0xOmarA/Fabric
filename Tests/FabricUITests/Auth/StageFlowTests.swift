import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import FabricTestTime
import Foundation
import Testing

@testable import FabricUI

/// The authentication sheet after an answer (fourth audit S-C1, the lead's conditions of 2026-11-17): a flow that states
/// it signals its end keeps the sheet saying Checking… until its next stage or its end, never longer than
/// `UIAStageModel.checkingLimit`; after the limit the sheet says it could not confirm the answer and offers Try Again and
/// Cancel. A flow that does not signal lets the sheet go at the answer. Every flow states which it is, and every place in
/// `Sources/` that asks the sheet for a flow that signals also tells it the flow ended.
@MainActor
struct StageFlowTests {
    /// A password stage.
    private static let passwordStage = UIAStageRequest(session: nil, step: .collectPassword(.user("ada")), previousAttempt: .none)

    /// The repository root, derived from this file's location.
    private static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// Asks `model` the password stage for `flow` as a tracked task of `activity`, keeping the answer.
    private static func ask(_ model: UIAStageModel, for flow: StageFlow, in activity: Activity) -> FlowExchange {
        let exchange = FlowExchange()
        let asking: @MainActor () async -> Void = {
            exchange.answer = await model.responder(for: flow).respond(to: Self.passwordStage)
        }
        activity.root("test.stageFlowExchange", operation: asking)
        return exchange
    }

    /// Each flow, answered: the sheet checks the answer exactly when the flow states it signals its end, and the flow's
    /// end closes it.
    @Test(arguments: StageFlow.allCases)
    func theSheetChecksAnAnswerOnlyForAFlowThatSignalsItsEnd(flow: StageFlow) async {
        // Arrange
        let time = ManualTimeSource()
        let activity = Activity.tracked()
        let model = UIAStageModel(time: time.timeSource)
        let exchange = Self.ask(model, for: flow, in: activity)
        await activity.quiescent()

        // Act
        model.submitPassword("correct horse")
        await activity.quiescent()
        let answered = model.state
        model.ended(flow)
        let afterEnd = model.state

        // Assert
        #expect(exchange.answer == .password(Passphrase("correct horse")))
        #expect(answered == (flow.signalsEnd ? .checking(Self.passwordStage) : .idle), "\(flow)")
        #expect(afterEnd == .idle)
    }

    /// Checking… lasts no longer than its limit: the sheet then says it could not confirm the answer, Try Again checks for
    /// another limit, and Cancel closes the sheet.
    @Test func checkingStopsAtItsLimitAndOffersTryAgainAndCancel() async {
        // Arrange
        let time = ManualTimeSource()
        let activity = Activity.tracked()
        let model = UIAStageModel(time: time.timeSource)
        let exchange = Self.ask(model, for: .changePassword, in: activity)
        await activity.quiescent()
        model.submitPassword("correct horse")
        await activity.quiescent()
        await time.settle()

        // Act
        await time.advance(by: UIAStageModel.checkingLimit - .seconds(1))
        let lastSecond = model.state
        await time.advance(by: .seconds(1))
        let limited = model.state
        model.keepChecking()
        let again = model.state
        await time.advance(by: UIAStageModel.checkingLimit)
        let limitedAgain = model.state
        model.cancel()
        let cancelled = model.state
        await time.advance(by: UIAStageModel.checkingLimit)
        let afterCancel = model.state

        // Assert
        #expect(lastSecond == .checking(Self.passwordStage))
        #expect(limited == .unconfirmed(Self.passwordStage))
        #expect(again == .checking(Self.passwordStage))
        #expect(limitedAgain == .unconfirmed(Self.passwordStage))
        #expect(cancelled == .idle)
        #expect(afterCancel == .idle)
        #expect(exchange.answer == .password(Passphrase("correct horse")), "Cancel on a checked answer does not change the answer given")
    }

    /// The flow's end closes the sheet that could not confirm its answer; another flow's end leaves a checking sheet as it
    /// is.
    @Test func onlyTheAskingFlowsEndClosesTheSheet() async {
        // Arrange
        let time = ManualTimeSource()
        let activity = Activity.tracked()
        let model = UIAStageModel(time: time.timeSource)
        _ = Self.ask(model, for: .contacts, in: activity)
        await activity.quiescent()
        model.submitPassword("correct horse")
        await activity.quiescent()
        await time.settle()

        // Act
        model.ended(.changePassword)
        let otherEnded = model.state
        await time.advance(by: UIAStageModel.checkingLimit)
        let limited = model.state
        model.ended(.contacts)
        let ended = model.state

        // Assert
        #expect(otherEnded == .checking(Self.passwordStage))
        #expect(limited == .unconfirmed(Self.passwordStage))
        #expect(ended == .idle)
    }

    /// The page of a sheet that could not confirm: the stage's title, the sentence that says so, Cancel and Try Again;
    /// its Try Again checks again and its Cancel closes it.
    @Test func theUnconfirmedPageOffersTryAgainAndCancel() async throws {
        // Arrange
        let time = ManualTimeSource()
        let activity = Activity.tracked()
        let model = UIAStageModel(time: time.timeSource)
        let driver = SetupStageDriver(model: model, form: .sheet(SetupServer(name: "example.org")), region: PhoneRegion(code: "GB")) { _ in }
        _ = Self.ask(model, for: .deactivateAccount, in: activity)
        await activity.quiescent()
        let asked = driver.page(for: model.state)
        model.submitPassword("correct horse")
        await activity.quiescent()
        let checking = driver.page(for: model.state)
        await time.settle()
        await time.advance(by: UIAStageModel.checkingLimit)

        // Act
        let unconfirmed = try #require(driver.page(for: model.state))
        driver.perform(.tryAgain)
        let afterTryAgain = model.state
        await time.advance(by: UIAStageModel.checkingLimit)
        driver.perform(.cancel)
        let afterCancel = model.state

        // Assert
        #expect(checking?.isBusy == true && checking?.title == asked?.title)
        #expect(unconfirmed.title == asked?.title)
        #expect(unconfirmed.notice == .refusal(SetupCopy.answerNotConfirmed))
        #expect(unconfirmed.footer.leading?.title == SetupCopy.cancelButton && unconfirmed.footer.leading?.action == .cancel)
        #expect(unconfirmed.footer.trailing?.title == SetupCopy.tryAgain && unconfirmed.footer.trailing?.action == .tryAgain)
        #expect(!unconfirmed.isBusy)
        #expect(afterTryAgain == .checking(Self.passwordStage))
        #expect(afterCancel == .idle)
    }

    /// Every flow is asked for somewhere in `Sources/`, and each file that asks the sheet for a flow that signals its end
    /// tells the sheet the flow ended as many times as it asks (`ended(.flow)`, or `flow: .flow` handed to code there
    /// that ends it), so a presenter cannot state that it signals and forget to.
    @Test(arguments: StageFlow.allCases)
    func everyPresenterOfAFlowThatSignalsTellsTheSheetItEnded(flow: StageFlow) throws {
        // Arrange
        let asks = try Self.presenterCounts.get()[flow] ?? [:]

        // Act
        let silent = asks.filter { $0.value.ends < $0.value.asks }

        // Assert
        #expect(!asks.isEmpty, "no presenter asks the sheet for \(flow)")
        if flow.signalsEnd {
            #expect(silent.isEmpty, "\(flow) states it signals its end, but these ask without telling the sheet: \(silent)")
        }
    }

    /// The cases scan the same source tree. Keep only the counts so the process can release each file after reading it.
    private static let presenterCounts = Result { try readPresenterCounts() }

    /// Every presenting file's number of asks and ends, grouped by flow.
    private static func readPresenterCounts() throws -> [StageFlow: [String: (asks: Int, ends: Int)]] {
        let sources = root.appending(path: "Sources")
        let walker = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        let flows = StageFlow.allCases.map { (flow: $0, name: "\($0)") }
        var found: [StageFlow: [String: (asks: Int, ends: Int)]] = [:]
        for case let file as URL in walker where file.pathExtension == "swift" && file.lastPathComponent != "UIAStageModel.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            guard count("responder(for: .", in: text) > 0 || count("stages(.", in: text) > 0 else {
                continue
            }
            for (flow, name) in flows {
                let asked = count("responder(for: .\(name))", in: text) + count("stages(.\(name))", in: text)
                guard asked > 0 else {
                    continue
                }
                let ends = count("ended(.\(name))", in: text) + count("flow: .\(name)", in: text)
                found[flow, default: [:]][file.lastPathComponent] = (asked, ends)
            }
        }
        return found
    }

    /// How many times `needle` occurs in `text`.
    private static func count(_ needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }
}

/// The answer an exchange got.
@MainActor
private final class FlowExchange {
    /// The answer, once given.
    var answer: UIAAnswer?
}
