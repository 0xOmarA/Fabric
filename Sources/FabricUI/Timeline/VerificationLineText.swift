package import FabricPresentation
internal import FabricStrings

/// The words of an in-room verification's one system line (DESIGN.md 3.14.7, C46): the request while it is open, then
/// its outcome in the past tense; the row, its VoiceOver label and the conversation's preview read the same sentence.
nonisolated package enum VerificationLineText {
    /// The sentence of `line`.
    package static func sentence(of line: VerificationRequestLine) -> String {
        let peer = line.peer
        switch (line.outcome, line.direction) {
        case (.open, .incoming): return L10n.verificationRequestUser(requester: peer)
        case (.open, .outgoing), (.notOnThisMac, .outgoing): return L10n.verificationLineAsked(name: peer)
        case (.notOnThisMac, .incoming): return L10n.verificationLineTheyAsked(name: peer)
        case (.verified, _): return L10n.verificationLineVerified(name: peer)
        case (.cancelledByThem, _): return L10n.verificationLineCancelledByThem(name: peer)
        case (.cancelledByYou, _): return L10n.verificationLineCancelledByYou(name: peer)
        case (.expired, .incoming): return L10n.verificationLineTheirsExpired(name: peer)
        case (.expired, .outgoing): return L10n.verificationLineYoursExpired(name: peer)
        case (.answeredElsewhere, _): return L10n.verificationLineAnsweredElsewhere(name: peer)
        case (.failed, _): return L10n.verificationLineFailed(name: peer)
        }
    }

    /// The line's 16 pt symbol in the avatar column (3.14.7): the seal once the person is verified, the request's
    /// `person.badge.shield.checkmark` otherwise, since the person has not earned the seal.
    package static func symbol(of line: VerificationRequestLine) -> SymbolName {
        line.outcome == .verified ? .checkmarkSealFill : .personBadgeShieldCheckmark
    }
}
