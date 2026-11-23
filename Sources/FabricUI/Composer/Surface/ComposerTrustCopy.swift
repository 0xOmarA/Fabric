package import FabricCore
package import FabricPresentation
internal import FabricStrings

/// The trust row's words for a conversation's statement, or nil where it says nothing.
nonisolated package struct ComposerTrustCopy: Sendable, Equatable {
    /// The sentence.
    package let sentence: String
    /// Whether Review Devices… is offered (someone's identity changed).
    package let offersReview: Bool
    /// Whether Verify This Mac… is offered (this Mac is not verified, so some people's clients hide what is sent here).
    package let offersVerifyThisMac: Bool

    /// Whether the sentence wraps instead of being cut: the line about this Mac, whose every word must show at every
    /// window width (the critic's A124).
    package var wraps: Bool { offersVerifyThisMac }
    /// Whether the person can close the row: the one line about devices their owners have not verified. A changed
    /// identity and devices Fabric could not get keep their rows.
    package let closable: Bool
    /// The tooltip and VoiceOver help, nil for none.
    package let help: String?
    /// The devices ("user|device") a close of the row records, so it comes back only when another joins them.
    package let covers: Set<String>
    /// The people Show Devices… lists: those with devices they have not verified; empty for the other rows.
    package let showsPeople: [UserId]

    /// What a close of the line about this Mac covers: no device of anyone's, this Mac's line itself.
    package static let thisMacCover = "this-mac"

    /// The words of `trust`: a changed identity first, since it holds the user's messages; then this Mac not verified, which
    /// keeps what is sent here from everyone whose client hides messages from unverified devices; then devices Fabric could not
    /// get, which may miss what is sent; then devices their owner has not verified; then devices whose keys failed the check,
    /// which only their owner can fix; nil when it is quiet.
    package init?(_ trust: ConversationTrust) {
        if let first = trust.changed.first {
            switch trust.changed.count {
            case 1: sentence = L10n.composerTrustIdentityChangedOne(person: first.name)
            case 2: sentence = L10n.composerTrustIdentityChangedTwo(first: first.name, second: trust.changed[1].name)
            default: sentence = L10n.composerTrustIdentityChangedMany(count: trust.changed.count)
            }
            offersReview = true
            offersVerifyThisMac = false
            closable = false
            help = nil
            covers = []
            showsPeople = []
            return
        }
        if trust.thisMacUnverified {
            // Every person here whose client follows the specification hides what is sent from this Mac until it is
            // verified (`end_to_end_encryption.md` lines 68 to 71). Closing it lasts until the next launch only, in every
            // conversation (the lead's decision of 2026-11-22).
            sentence = L10n.composerTrustThisMacUnverified()
            offersReview = false
            offersVerifyThisMac = true
            closable = true
            help = L10n.composerTrustThisMacUnverifiedHelp()
            covers = [Self.thisMacCover]
            showsPeople = []
            return
        }
        if let first = trust.unreadDevices.first {
            switch trust.unreadDevices.count {
            case 1: sentence = L10n.composerTrustUnreadDevicesOne(person: first.name)
            case 2: sentence = L10n.composerTrustUnreadDevicesTwo(first: first.name, second: trust.unreadDevices[1].name)
            default: sentence = L10n.composerTrustUnreadDevicesMany(count: trust.unreadDevices.count)
            }
            offersReview = false
            offersVerifyThisMac = false
            closable = false
            help = nil
            covers = []
            showsPeople = []
            return
        }
        guard let first = trust.unsigned.first else {
            guard let wrong = trust.wronglyListed.first else {
                return nil
            }
            switch trust.wronglyListed.count {
            case 1 where wrong.devices == 1: sentence = L10n.composerTrustWronglyListedOne(person: wrong.name)
            case 1: sentence = L10n.composerTrustWronglyListedOneMany(person: wrong.name, count: wrong.devices)
            case 2: sentence = L10n.composerTrustWronglyListedTwo(first: wrong.name, second: trust.wronglyListed[1].name)
            default: sentence = L10n.composerTrustWronglyListedMany(count: trust.wronglyListed.count)
            }
            // Only the other person can fix it (by signing in again on that device), and closing the line would hide devices
            // that cannot read.
            offersReview = false
            offersVerifyThisMac = false
            closable = false
            help = nil
            covers = []
            showsPeople = []
            return
        }
        switch trust.unsigned.count {
        case 1 where first.devices == 1: sentence = L10n.composerTrustUnsignedOne(person: first.name)
        case 1: sentence = L10n.composerTrustUnsignedOneMany(person: first.name, count: first.devices)
        case 2: sentence = L10n.composerTrustUnsignedTwo(first: first.name, second: trust.unsigned[1].name)
        case 3: sentence = L10n.composerTrustUnsignedThree(first: first.name, second: trust.unsigned[1].name, third: trust.unsigned[2].name)
        default: sentence = L10n.composerTrustUnsignedMany(first: first.name, second: trust.unsigned[1].name, count: trust.unsigned.count - 2)
        }
        offersReview = false
        offersVerifyThisMac = false
        closable = true
        help = L10n.composerTrustUnsignedHelp()
        covers = Set(trust.unsigned.flatMap { owner in owner.deviceIDs.map { "\(owner.user.rawValue)|\($0.rawValue)" } })
        showsPeople = trust.unsigned.map(\.user)
    }
}
