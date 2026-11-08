internal import FabricCore
internal import FabricCrypto
package import FabricE2EE
internal import FabricProtocol

/// One symbol of the emoji comparison: the emoji and its name in the user's language from the spec's generated table
/// (EI 1.24, ES 1.8.11).
nonisolated package struct VerificationSymbol: Sendable, Equatable {
    /// The emoji.
    package let emoji: String
    /// Its name, in the first of the user's languages that has a translation, else English.
    package let name: String
}

/// What the two users compare.
nonisolated package struct VerificationComparison: Sendable, Equatable {
    /// The seven emoji, when both sides agreed on emoji.
    package let symbols: [VerificationSymbol]
    /// The three numbers, when both sides agreed on decimals; both are present when both ways were agreed, and the
    /// sheet lets the user choose (W14.11).
    package let numbers: [Int]
}

/// Which ways the user can continue a ready verification.
nonisolated package struct VerificationChoices: Sendable, Equatable {
    /// Whether both sides can compare emoji or numbers.
    package let canCompare: Bool
    /// The QR code to show, as the bytes it encodes, when both sides allow showing one.
    package let shownCode: [UInt8]?
    /// Whether the user can scan the other side's code with the camera.
    package let canScan: Bool
}

/// The screen a verification flow calls for, worked out from the flow's phase by one pure function so that every
/// phase has a screen and every screen has the buttons its phase allows (ES 1.8.11, EI 1.24).
nonisolated package enum VerificationStep: Sendable, Equatable {
    /// The other side asked; the user accepts or declines.
    case incomingRequest
    /// The other side asked, but offers no method Fabric supports: the user is told so and can only decline (spec "Key
    /// verification framework": tell the user "no supported method was found, and allow him to manually reject the
    /// request"). Nothing is sent until the user declines.
    case incomingRequestWithoutSupportedMethod
    /// This side asked; the other side has not answered.
    case waitingForPeer
    /// Both sides are ready; the user picks how to verify.
    case choosingMethod(VerificationChoices)
    /// The two sides are agreeing on the codes, or the other side's scan of this side's code waits for the other
    /// device's keys before the user is asked to confirm it.
    case negotiating
    /// The codes are shown for comparison.
    case comparing(VerificationComparison)
    /// This side confirmed; the other side has not.
    case waitingForPeerToConfirm
    /// The other side scanned this side's code; the user confirms their screen showed success.
    case peerScanned
    /// The comparison passed and signatures and secrets are being confirmed, or the user's scan of the other side's code
    /// waits for the other device's keys to be checked against.
    case finishing
    /// The flow ended, one of the typed results.
    case finished(VerificationResult)

    /// The screen of `phase`; names of emoji come from the first of `languages` with a translation.
    package init(phase: VerificationPhase, languages: [String]) {
        switch phase {
        case .requested(let info):
            switch info.origin {
            case .sentByUs, .awaitingOwnRequest: self = .waitingForPeer
            case .received: self = info.sharesAMethod ? .incomingRequest : .incomingRequestWithoutSupportedMethod
            case .legacyStart: self = .incomingRequest
            }
        case .ready(let info):
            self = .choosingMethod(
                VerificationChoices(
                    canCompare: info.ourMethods.contains(.sasV1) && info.theirMethods.contains(.sasV1),
                    shownCode: info.shownCode.map(\.encoded),
                    canScan: info.ourMethods.contains(.qrCodeScanV1) && info.theirMethods.contains(.qrCodeShowV1)))
        case .sasNegotiating: self = .negotiating
        case .sasComparing(let display):
            self = .comparing(
                VerificationComparison(
                    symbols: (display.codes.emoji?.emoji ?? []).map {
                        VerificationSymbol(emoji: $0.emoji, name: $0.name(preferring: languages))
                    },
                    numbers: display.codes.decimals.map { [$0.first, $0.second, $0.third] } ?? []))
        case .sasConfirmed: self = .waitingForPeerToConfirm
        case .qrExchanging: self = .peerScanned
        case .qrHeld(.scan): self = .finishing
        case .qrHeld(.reciprocate): self = .negotiating
        case .confirmingSignatures, .awaitingSecrets: self = .finishing
        case .done(let result): self = .finished(result)
        }
    }

    /// The answers the screen offers to an incoming request, in button order: Decline always, Accept only when the
    /// request offers a method Fabric supports; none on every other screen.
    package var requestAnswers: [RequestAnswer] {
        switch self {
        case .incomingRequest: [.decline, .accept]
        case .incomingRequestWithoutSupportedMethod: [.decline]
        case .waitingForPeer, .choosingMethod, .negotiating, .comparing, .waitingForPeerToConfirm, .peerScanned, .finishing, .finished: []
        }
    }
}

/// An answer to an incoming verification request.
nonisolated package enum RequestAnswer: Sendable, Equatable {
    /// Decline (`cancelVerification`, `m.user`): the spec's manual rejection.
    case decline
    /// Accept (`acceptVerification`).
    case accept

    /// The action the answer records.
    package var action: VerificationAction {
        switch self {
        case .decline: .cancel
        case .accept: .accept
        }
    }
}
