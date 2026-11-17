package import FabricAPI
package import FabricAccount
package import FabricCore
internal import FabricPresentation
internal import Foundation

/// What the user-interactive-authentication sheet shows.
nonisolated package enum UIAStageState: Sendable, Equatable {
    /// No stage waits for the user.
    case idle
    /// A stage waits for the user's answer.
    case asking(UIAStageRequest)
    /// The terms stage waits for the user to tick every policy and accept them.
    case acceptingTerms(TermsAcceptance)
    /// The answer to this stage is on its way and the flow that asked tells the sheet when its exchange ended: the sheet
    /// stays, the stage busy ("Checking…"), until the next stage comes or the flow ends (fourth audit S-C1).
    case checking(UIAStageRequest)
    /// Checking took longer than `UIAStageModel.checkingLimit`: the sheet says it could not confirm the answer, with Try
    /// Again (check again) and Cancel (close the sheet; the flow goes on and its own surface says how it ends).
    case unconfirmed(UIAStageRequest)
}

/// A flow that asks for the user's authentication through the sheet, and whether it tells the sheet when its exchange
/// ended (fourth audit S-C1, the lead's conditions of 2026-11-17). A flow that does keeps the sheet open, saying
/// Checking…, from its answer until its next stage or its end; one that does not lets the sheet go at the answer, as
/// every flow did before. Every flow states it here, in a switch with no default, so a new flow cannot forget; a flow
/// asks only through `UIAStageModel.responder(for:)`, which names it.
nonisolated package enum StageFlow: Sendable, Hashable, CaseIterable {
    /// Settings › Privacy & Security's encryption actions (`SecurityActionModel`).
    case securityAction
    /// Devices' Sign Out… of other devices (`SessionsModel`).
    case signOutDevices
    /// Get Sign-In Code… (`LoginTokenModel`).
    case signInCode
    /// Change Password (Account Information).
    case changePassword
    /// Sign Out of All Devices.
    case signOutEverywhere
    /// Deactivate Account.
    case deactivateAccount
    /// Adding, binding or removing an email address or phone number, and Find Me.
    case contacts
    /// A guest account's Create Account.
    case guestUpgrade
    /// Registration in the sign-in window, which shows the stage busy on its own page and never closes for it.
    case registration

    /// Whether the flow tells the sheet when its exchange ended (`UIAStageModel.ended(_:)`).
    package var signalsEnd: Bool {
        switch self {
        case .securityAction, .signOutDevices, .signInCode, .changePassword, .signOutEverywhere, .deactivateAccount, .contacts, .guestUpgrade:
            true
        case .registration:
            false
        }
    }
}

/// The terms stage as the user works through it: the request, its policies and the ones ticked so far. The spec
/// asks for a checkbox per policy and an answer only once the user accepted each (`m.login.terms`), so the ticks
/// belong to this one request: a new request, a re-ask after a rejection included, starts with none ticked.
nonisolated package struct TermsAcceptance: Sendable, Equatable {
    /// The `acceptTerms` request shown.
    package let request: UIAStageRequest
    /// The policies of the request, in the server's order.
    package let policies: [TermsPolicy]
    /// The identifiers of the policies the user ticked.
    package let accepted: Set<String>

    /// The terms stage of `request` with `accepted` ticked; only the model builds it, from the request's own policies.
    fileprivate init(request: UIAStageRequest, policies: [TermsPolicy], accepted: Set<String>) {
        self.request = request
        self.policies = policies
        self.accepted = accepted
    }

    /// Whether every listed policy is ticked, so the stage may be answered.
    package var isComplete: Bool {
        policies.allSatisfy { accepted.contains($0.id) }
    }
}

/// The sheet that answers the user stages of an interactive exchange (EI 1.9, ES 1.4.5): the password, terms, a
/// registration token, an email address with its confirmation, and a phone number with the code of its text message
/// (or the confirmation that the user followed it) and Resend Code, and a parked operation's browser step (Continue in
/// Browser, then Done). It is the `UIAResponder` the sign-in executor and
/// the parked-intent flows call, so the exchange suspends here until the user answers or cancels.
///
/// A stage the server rejected is asked again with `previousAttempt` set, so the sheet names the rejection and keeps
/// the exchange; only `cancel()` ends it. The terms stage keeps a tick per policy and answers only once every policy
/// is ticked; its ticks start empty for each request. A second request while one waits cancels the first, so no caller
/// stays suspended without a sheet to answer it. The exchange waits for the user as an external wait on `ui.uiaStage`
/// (backbone 3.7, CR-W13-41), so a manual clock never waits for the answer.
///
/// ```swift
/// let sheet = UIAStageModel(time: environment.time)
/// let session = try await flows.register(username: "ada", password: password, on: options.validationHosts, deviceName: nil, responder: sheet)
/// ```
package final class UIAStageModel: StateModel<UIAStageState> {
    /// How long the sheet says Checking… before it says it could not confirm the answer.
    package static let checkingLimit = Duration.seconds(30)

    /// The suspended exchange, resumed by the user's answer.
    private var waiting: TrackedResumer<UIAAnswer, Never>?
    /// The flow of the stage asked last.
    private var askingFlow: StageFlow?
    /// Measures `checkingLimit`.
    private let clock: OpenedClock
    /// The activity the limit's task is counted in.
    private let activity: Activity
    /// The limit's task.
    private let checks = ModelTasks()

    /// A sheet with nothing to answer, its Checking… limit measured on `time`.
    package init(time: TimeSource) {
        clock = .continuous(of: time)
        activity = time.activity
        super.init(.idle)
    }

    /// The responder `flow` asks the sheet through: what `flow` states of its end decides whether the sheet stays,
    /// checking, after an answer (`StageFlow.signalsEnd`).
    nonisolated package func responder(for flow: StageFlow) -> any UIAResponder {
        StageFlowResponder(model: self, flow: flow)
    }

    /// `flow`'s exchange ended (its operation returned, however): a sheet still checking its answer, or saying it could
    /// not confirm it, closes. Another flow's end changes nothing.
    package func ended(_ flow: StageFlow) {
        guard askingFlow == flow else {
            return
        }
        switch state {
        case .checking, .unconfirmed:
            checks.cancelAll()
            askingFlow = nil
            move(to: .idle)
        case .idle, .asking, .acceptingTerms:
            break
        }
    }

    /// Try Again on the sheet that could not confirm its answer: it checks again for another `checkingLimit`.
    package func keepChecking() {
        guard case .unconfirmed(let request) = state else {
            return
        }
        move(to: .checking(request))
        startCheckingLimit(request)
    }

    /// Shows `request` for `flow` and suspends until the user answers it.
    fileprivate func respond(to request: UIAStageRequest, for flow: StageFlow) async -> UIAAnswer {
        await ask(request, flow: flow)
    }

    /// Answers the password stage.
    package func submitPassword(_ text: String) {
        answer(.password(Passphrase(text)))
    }

    /// Answers the registration-token stage.
    package func submitRegistrationToken(_ token: String) {
        answer(.registrationToken(token.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    /// The identifiers of the policies ticked in the terms stage shown; none when no terms stage is shown.
    package var acceptedPolicies: Set<String> {
        guard case .acceptingTerms(let terms) = state else {
            return []
        }
        return terms.accepted
    }

    /// Whether the terms stage shown has every policy ticked, so `acceptTerms()` answers it.
    package var canAcceptTerms: Bool {
        guard case .acceptingTerms(let terms) = state else {
            return false
        }
        return terms.isComplete
    }

    /// Ticks or unticks the policy `policyId` of the terms stage shown; an identifier the stage does not list, or no
    /// terms stage, changes nothing.
    package func setAccepted(_ policyId: String, _ accepted: Bool) {
        guard case .acceptingTerms(let terms) = state, terms.policies.contains(where: { $0.id == policyId }) else {
            return
        }
        let ticked = accepted ? terms.accepted.union([policyId]) : terms.accepted.subtracting([policyId])
        move(to: .acceptingTerms(TermsAcceptance(request: terms.request, policies: terms.policies, accepted: ticked)))
    }

    /// Accepts the listed terms once every policy is ticked; before that the stage stays shown and nothing is
    /// answered.
    package func acceptTerms() {
        guard canAcceptTerms else {
            return
        }
        answer(.acceptedTerms)
    }

    /// Answers the email stage with the address to validate.
    package func submitEmailAddress(_ address: String) {
        answer(.emailAddress(address.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    /// Reports that the user followed the validation link.
    package func confirmEmail() {
        answer(.emailConfirmed)
    }

    /// Answers the phone stage with the number to validate and the country it is dialled from. A number that
    /// cannot be sent (no two-letter country, nothing typed) throws and leaves the stage waiting.
    package func submitPhoneNumber(country: String, number: String) throws(PhoneNumberError) {
        answer(.phoneNumber(try PhoneNumber(country: country, number: number)))
    }

    /// Answers the phone stage with the code of the text message, passed on exactly as typed like every validation
    /// code (`ValidationCode`). An empty code, or one longer than 255 code points, throws and leaves the stage waiting.
    package func submitPhoneCode(_ code: String) throws(ValidationCodeError) {
        answer(.phoneCode(try ValidationCode(code)))
    }

    /// Reports that the user followed the text message (a server that validates the number on its own).
    package func confirmPhone() {
        answer(.phoneConfirmed)
    }

    /// Asks for another text message to the same number.
    package func resendPhoneCode() {
        answer(.resendPhoneCode)
    }

    /// Continue in Browser of a browser step: the operation opens the step's page in the default browser and asks
    /// again for Done (DESIGN 3.22.12).
    package func openBrowserPage() {
        answer(.openBrowserPage)
    }

    /// Done of a browser step whose page is open: the user finished there, so the request is resubmitted with the
    /// session alone and the server's answer decides.
    package func finishBrowserStep() {
        answer(.browserFinished)
    }

    /// Ends the exchange: the sheet was closed or the user chose not to continue. A sheet checking an answer, or saying it
    /// could not confirm one, closes; the flow goes on and its own surface says how it ends.
    package func cancel() {
        switch state {
        case .checking, .unconfirmed:
            checks.cancelAll()
            askingFlow = nil
            move(to: .idle)
        case .idle, .asking, .acceptingTerms:
            answer(.cancel)
        }
    }

    /// Shows `request` for `flow` and waits.
    private func ask(_ request: UIAStageRequest, flow: StageFlow) async -> UIAAnswer {
        answer(.cancel)
        checks.cancelAll()
        askingFlow = flow
        return await ExternalWait.wait(on: "ui.uiaStage") { (resumer: TrackedResumer<UIAAnswer, Never>) in
            waiting = resumer
            move(to: Self.shown(request))
        }
    }

    /// Says Checking… no longer than `checkingLimit` for `request`'s answer, then that it could not confirm it.
    private func startCheckingLimit(_ request: UIAStageRequest) {
        checks.cancelAll()
        let clock = clock
        let limit = Self.checkingLimit
        checks.spawn(tracked: activity, "ui.uiaStageChecking") { [weak self] in
            do throws(CancellationError) {
                try await clock.sleep(for: limit)
            } catch {
                return
            }
            guard let self, case .checking(let shown) = self.state, shown == request else {
                return
            }
            self.move(to: .unconfirmed(request))
        }
    }

    /// The state that shows `request`: the terms stage with nothing ticked, or the stage as asked.
    private static func shown(_ request: UIAStageRequest) -> UIAStageState {
        guard case .acceptTerms(let policies) = request.step else {
            return .asking(request)
        }
        return .acceptingTerms(TermsAcceptance(request: request, policies: policies, accepted: []))
    }

    /// Resumes the suspended exchange with `answer`: the sheet checks the answer while a flow that signals its end waits
    /// for the server, and clears otherwise (a cancel, Resend Code, a flow that does not signal).
    private func answer(_ answer: UIAAnswer) {
        guard let continuation = waiting else {
            return
        }
        waiting = nil
        if let request = Self.answered(state), let flow = askingFlow, flow.signalsEnd, Self.awaitsTheServer(answer) {
            move(to: .checking(request))
            startCheckingLimit(request)
        } else {
            askingFlow = nil
            move(to: .idle)
        }
        continuation.resume(returning: answer)
    }

    /// The stage `state` shows the user, if any.
    private static func answered(_ state: UIAStageState) -> UIAStageRequest? {
        switch state {
        case .asking(let request): request
        case .acceptingTerms(let terms): terms.request
        case .idle, .checking, .unconfirmed: nil
        }
    }

    /// Whether `answer` goes to the server for a verdict the sheet checks: not a cancel, and not Resend Code, which asks
    /// the same stage again.
    private static func awaitsTheServer(_ answer: UIAAnswer) -> Bool {
        switch answer {
        case .cancel, .resendPhoneCode: false
        default: true
        }
    }
}

/// The responder of one flow (`UIAStageModel.responder(for:)`): asks the sheet, naming the flow.
nonisolated private final class StageFlowResponder: UIAResponder, Sendable {
    /// The sheet.
    private let model: UIAStageModel
    /// The flow.
    private let flow: StageFlow

    /// The responder of `flow` over `model`.
    init(model: UIAStageModel, flow: StageFlow) {
        self.model = model
        self.flow = flow
    }

    /// Shows `request` on the sheet for the flow and returns the user's answer.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        await model.respond(to: request, for: flow)
    }
}

/// The responders the flows of one surface ask through, by flow, and where each tells the sheet its exchange ended
/// (fourth audit S-C1): the account's stage sheet in the app; one scripted responder for every flow in a test.
///
/// ```swift
/// let answer = await operations.run(operation, responder: stages(.changePassword))
/// await stages.ended(.changePassword)
/// ```
nonisolated package struct StageResponders: Sendable {
    /// The responder of a flow.
    private let make: @Sendable (StageFlow) -> any UIAResponder
    /// Tells the sheet a flow's exchange ended.
    private let end: @Sendable (StageFlow) async -> Void

    /// Responders over `model`, the account's sheet.
    package init(_ model: UIAStageModel) {
        make = { model.responder(for: $0) }
        end = { flow in await model.ended(flow) }
    }

    /// `responder` for every flow, with no sheet to tell of an end (a test's scripted answers).
    package init(answering responder: any UIAResponder) {
        make = { _ in responder }
        end = { _ in }
    }

    /// The responder `flow` asks through.
    package func callAsFunction(_ flow: StageFlow) -> any UIAResponder {
        make(flow)
    }

    /// `flow`'s exchange ended.
    package func ended(_ flow: StageFlow) async {
        await end(flow)
    }
}
