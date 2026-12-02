internal import FabricCore
package import FabricE2EE
internal import FabricProtocol

/// The sentences of the verification sheet (ES 1.8.11, EI 1.24): one per screen and one per typed end of a flow, each
/// chosen by an exhaustive switch, so a flow cannot end in a way the sheet has no words for.
///
/// ```swift
/// Text(VerificationCopy.end(result))
/// ```
nonisolated package enum VerificationCopy {
    /// Title of the sheet.
    package static let title = "Verify"
    /// The accept button.
    package static let accept = "Accept"
    /// The decline button.
    package static let decline = "Decline"
    /// The cancel button.
    package static let cancel = "Cancel"
    /// The done button.
    package static let done = "Done"
    /// The button that starts the emoji comparison.
    package static let compare = "Compare Emoji"
    /// The button that opens the camera.
    package static let scan = "Scan Their Code"
    /// The button that confirms the symbols match.
    package static let match = "They Match"
    /// The button that says the symbols differ.
    package static let mismatch = "They Don't Match"
    /// The button that confirms the other side scanned.
    package static let scanned = "Yes, They Saw It"
    /// The button that asks the account's other devices again after this device's request ended without verifying.
    package static let retry = "Try Again"
    /// Why the camera cannot scan.
    package static let cameraProblem = "The camera cannot be used. Check Fabric's camera access in System Settings, or compare emoji instead."
    /// What a screen reader says about the QR image.
    package static let qrLabel = "QR code to scan with the other device"

    /// The button of an answer to an incoming request.
    package static func label(of answer: RequestAnswer) -> String {
        switch answer {
        case .decline: decline
        case .accept: accept
        }
    }

    /// What the screen says.
    package static func text(of step: VerificationStep, subject: VerificationSubject? = nil) -> String {
        switch step {
        case .incomingRequest: subject.map { "\($0.displayName) wants to verify." } ?? "The other device wants to verify with you."
        case .incomingRequestWithoutSupportedMethod:
            "The other device asked to verify, but offers no method Fabric supports. You can decline, or verify from another device."
        case .waitingForPeer: "Waiting for \(subject?.nameInSentence ?? "the other device") to accept…"
        case .choosingMethod(let choices):
            methodPrompt(choices, subject: subject)
        case .negotiating: "Preparing the comparison…"
        case .comparing(let comparison):
            comparison.symbols.isEmpty ? "Check that these numbers are the same on the other device." : "Check that these symbols are the same, in the same order, on the other device."
        case .waitingForPeerToConfirm: "Waiting for \(subject?.nameInSentence ?? "the other device") to confirm…"
        case .peerScanned: "The other device scanned your code. Did it show that the scan worked?"
        case .finishing: "Finishing verification…"
        case .finished(let result): end(result)
        }
    }

    private static func methodPrompt(_ choices: VerificationChoices, subject: VerificationSubject?) -> String {
        let count = [choices.canCompare, choices.canScan, choices.shownCode != nil].filter { $0 }.count
        if count == 0 { return "The other device offers no way to verify that Fabric supports." }
        if count > 1 { return "Choose how to verify." }
        let name = subject?.displayName ?? "the other device"
        if choices.canCompare { return "Compare the emoji or numbers on this Mac with the ones on \(name)’s screen." }
        if choices.canScan { return "Scan the verification code on \(name)’s screen." }
        return "Scan this code with \(name)."
    }

    /// The instruction for the method currently visible in the sheet.
    static func instruction(of step: VerificationStep, subject: VerificationSubject?, camera: VerificationCamera, showsNumbers: Bool) -> String {
        let name = subject?.displayName ?? "the other device"
        switch step {
        case .comparing(let comparison):
            let numeric = comparison.symbols.isEmpty || (showsNumbers && !comparison.numbers.isEmpty)
            return "Check that these \(numeric ? "numbers" : "symbols") are the same on \(name)'s screen."
        case .choosingMethod where camera == .scanning:
            return "Point this Mac's camera at the code on \(name)'s screen."
        case .choosingMethod(let choices) where choices.shownCode != nil:
            if case .person = subject?.peer {
                return "Scan this code with \(name)'s device."
            }
            return "Scan this code with your other device."
        default:
            return text(of: step, subject: subject)
        }
    }

    /// How a flow ended.
    package static func end(_ result: VerificationResult) -> String {
        switch result {
        case .verified: "Verified."
        case .verifiedWithoutSecrets(let missing) where missing == [.megolmBackupV1]:
            "This Mac is verified. Your other device didn't send the key to your key backup, so to read older messages from the backup, enter your recovery key in Settings › Privacy & security."
        case .verifiedWithoutSecrets:
            "This Mac is verified, but your other device didn't send all of your security keys. To finish, enter your recovery key in Settings › Privacy & security."
        case .cancelled(.local(let cause), _): localCancel(cause)
        case .cancelled(.peer, .accepted): "This request was answered on another of your devices."
        case .cancelled(.peer, let code): "The other device cancelled: \(reason(code))"
        case .timedOut: "The verification took too long and was stopped."
        case .failed(let failure): failureText(failure)
        }
    }

    /// Why the buttons are off while an answer waits for the flow to move.
    package static let waiting = "Waiting for the other device to answer. The buttons come back when it does."

    /// What the sheet says beside the screen when the last action did not go through.
    package static func notice(_ notice: VerificationNotice) -> String {
        switch notice {
        case .submissionFailed(.storage(.full)): "Your disk is full, so this could not be saved."
        case .submissionFailed: "This could not be saved. Try again."
        case .noResponse: "The other device did not respond. Cancel and try again."
        }
    }

    /// Why this device stopped a flow: what the user did, or what it found (DESIGN 3.14.10); a found mismatch never
    /// reads as the user's own cancel.
    private static func localCancel(_ cause: LocalCancelCause) -> String {
        switch cause {
        case .user: "You cancelled the verification."
        case .codesDiffer: "You said the symbols didn't match, so nothing was verified. Don't trust the other device until you verify it again."
        case .scannedCodeIncorrect: "This code isn't the other device's. Nothing was verified."
        case .reciprocateSecretMismatch:
            "Verification Stopped. Someone may have tried to interfere with this verification. Don't trust the other device until you verify it again."
        case .sasMacMismatch, .commitmentMismatch: "The security keys didn't match. Don't trust the other device."
        case .repeatedAttempt: "The other device started more than one verification, so they were all stopped. Try again from one device."
        case .protocolViolation: "The other device sent something Fabric couldn't use, so the verification was stopped."
        }
    }

    /// Why the other side cancelled.
    private static func reason(_ code: VerificationCancelCode) -> String {
        switch code {
        case .user: "it was cancelled there."
        case .timeout: "it timed out."
        case .mismatchedSas: "the symbols did not match. Do not trust this device."
        case .keyMismatch, .mismatchedCommitment, .userMismatch: "the keys did not match. Do not trust this device."
        case .accepted: "it was answered on another device."
        case .unknownTransaction, .unknownMethod, .unexpectedMessage, .invalidMessage, .unknown: "something went wrong on the other side."
        }
    }

    /// Why a request to verify was refused before any flow began, as the window says it.
    package static func refusal(_ failure: VerificationFailure) -> String {
        failureText(failure)
    }

    /// Why a flow failed without a code of its own.
    private static func failureText(_ failure: VerificationFailure) -> String {
        switch failure {
        case .signatureRejected, .signatureNotVisible: "The server did not accept the verification. Try again."
        case .signingFailed: "Fabric could not sign the verification."
        case .noVerifierAvailable: "None of your devices can verify this one. Use your recovery key instead."
        case .crossSigningKeyCollision: "This user's keys look wrong, so verification was refused."
        case .peerDeviceUnknown: "Fabric does not know that device yet."
        case .homeserverTimeUnknown: "Fabric could not start because the server's time is not known yet."
        case .inRoomUnavailable: "Verifying with another person is not available yet."
        case .accountMissing: "This device is not set up for verification yet."
        case .notSent: "The verification could not be sent to your chat with them. Check that you are both still in it and try again."
        case .chatNotCreated: "Fabric could not start a chat with them to send the verification. Check their user ID and try again."
        }
    }
}

/// Whether a flow's end verified the device, which decides the ended sheet's buttons.
extension VerificationResult {
    /// Whether the flow verified this device, with or without every secret.
    var verifiedThisDevice: Bool {
        switch self {
        case .verified, .verifiedWithoutSecrets: true
        case .cancelled, .timedOut, .failed: false
        }
    }
}
