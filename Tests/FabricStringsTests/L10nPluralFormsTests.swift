import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

import FabricStrings

/// Strings that change with a count (ES 1.8.13): a count of one reads "1 conversation", never "1 conversations".
@Suite(.scratchDirectory)
struct L10nPluralFormsTests {
    /// A resolver with no translations, so every string renders from its base.
    private let base = L10nResolver(translations: [:])

    /// The base strings that take a count but read the same for every count in English, so they have no plural forms.
    /// A new string with a count argument fails `everyCountStringHasFormsOrReadsTheSameForEveryCount` until it has its
    /// forms in `Localization/en.stringsdict` or is listed here.
    private static let readTheSameForEveryCount: Set<L10nFormat> = [
        .a11yMentionCountAtLeast,  // "2+ mentions": at least, never singular
        .a11yReaction,  // "Party Popper, 2": the reaction and its count
        .accountSession,  // "Session 1" is an ordinal label
        .newMessagePeople,  // Group title and summary only when there are at least two people
        .newMessageGroupAudience,  // A single recipient gets a direct invitation by name
        .pollChooseUpTo,  // "Choose up to 3": a limit of at least two, never singular
        .mediaViewerPosition,  // "3 of 12": a picture's place among the pictures
        .mediaViewerZoomed,  // "zoomed to 200 percent": percent reads the same for every number
        .pollEditorChoice,  // "Choice 1": a field's position, never a count
        .draftsPageSelected,  // "Selected (3)": a count in brackets reads the same for every number
        .actionsMenuSeenBy,  // "Seen by 2"
        .actionsMenuSeenByShowAll,  // "Show All 21": shown only past twenty, never singular
        .seenByNewSince,  // "1 more since you opened this": "more" reads the same for every count
        .timelineNewMessagesSinceAtLeast,  // "1000+ new messages since 9:14 AM": only at the count's cap, never singular
        .actionsMenuUnreadableMore,  // two or more people; one has actionsMenuUnreadableMoreOne
        .actionsMenuUnreadableUnreachableMany,  // two or more devices; one has actionsMenuUnreadableUnreachableOne
        .actionsMenuUnreadableUnsignedMany,  // two or more devices; one has actionsMenuUnreadableUnsignedOne
        .composerTrustIdentityChangedMany,  // three or more people; one and two are named
        .composerTrustUnreadDevicesMany,  // three or more people; one and two are named
        .detailsUnverifiedPeople,  // two or more people; one has detailsUnverifiedPeopleOne
        .composerTrustUnsignedMany,  // four or more people: the first two named, then how many more
        .composerTrustUnsignedOneMany,  // two or more devices; one has composerTrustUnsignedOne
        .composerTrustWronglyListedMany,  // three or more people; one and two are named
        .composerTrustWronglyListedOneMany,  // two or more devices; one has composerTrustWronglyListedOne
        .actionsMenuUnreadableListedWronglyMany,  // two or more devices; one has actionsMenuUnreadableListedWronglyOne
        .detailsWronglyListedMany,  // two or more devices; one has detailsWronglyListedOne
        .actionsRepliesAtLeast,  // "2+ replies": at least, never singular
        .composerBlockBulletedItem,  // "item 2 of 3": an item's place in its list, never a count of things
        .composerBlockNumberedItem,  // "item 2 of 3"
        .composerBlockNestedBulletedItem,  // "level 2, item 1 of 2"
        .composerBlockNestedNumberedItem,  // "level 2, item 1 of 2"
        .detailsTabMembersRequests,  // "Members, 2, 1 asked to join"
        .locationConfirmDetail,  // "within 35 m": the unit's symbol
        .locationAccuracy,  // "within 1 m": the unit's symbol, the same for every count
        .activityFeedFilterCount,  // "Filters (2)": the count in brackets reads the same for every count
        .activityFeedFilteredUnread,  // "1 unread here · 2 on the Activity badge" uses the same words for either count.
        .activityFeedSelectPage,  // "Select 3"
        .activityFeedSelected,  // "2 selected"
        .activityFeedSelectAll,  // "Select all 40"
        .messageReceiptMoreReaders,  // "and 2 more"
        .healthAccountNotices,  // "Account notices (2)": the count in brackets
        .healthMoreNotices,  // "2 more…": "more" reads the same for every count
        .menuGoToPinned,  // "Favourite 2"
        .menuSpace,  // "Space 2"
        .recoveryEntryTooLong,  // "That paste was 5000000 characters…": a refused paste's length, always above the 512 a field takes, never one
        .roomAdminCustomLevel,  // "Custom (level 50)": a power level, not a count
        .roomSummary,  // "New messages in Ops: 2"
        .searchPageMoreFiles,  // "+3 more": the files beyond the two a result shows, the same for every count
        .searchShowAll,  // "Show All 2"
        .settingsDownloadUpTo,  // "Up to 2 MB"
        .stickerPickerEmojiCount,  // "1 emoji", "12 emoji": the word does not change
        .callNumberedCamera,  // "FaceTime HD Camera (2)": a second device of one name, never a count of things
        .unreadsGroupCount,  // "1 new", "3 new": "new" reads the same for every count
        .unreadsGroupAtLeast,  // "1+ new" and "20+ new" use the same adjective.
    ]

    /// The sidebar's section header as VoiceOver reads it, which the real bundle read as "Invitations, 1 conversations".
    @Test func sectionHeaderOfOneConversationIsSingular() {
        let section = "Invitations"

        let one = [
            L10n.a11yListSectionExpanded(section: section, count: 1, resolver: base),
            L10n.a11yListSectionCollapsed(section: section, count: 1, resolver: base),
        ]
        let others = [0, 2, 21].map { L10n.a11yListSectionExpanded(section: section, count: $0, resolver: base) }

        let invitations = StringsFixtures.isolated(section)
        #expect(one == ["\(invitations), 1 conversation, expanded", "\(invitations), 1 conversation, collapsed"])
        #expect(
            others == [
                "\(invitations), 0 conversations, expanded", "\(invitations), 2 conversations, expanded",
                "\(invitations), 21 conversations, expanded",
            ])
    }

    /// Counts in the timeline and the header that are often one: a reply, a person reacting, a member, a year.
    @Test func countsOfOneReadInTheSingularWhereverTheyAppear() {
        let reaction = "👍"

        let rendered = [
            L10n.actionsReplies(count: 1, resolver: base),
            L10n.a11yThreadReplies(count: 1, resolver: base),
            L10n.actionsPeopleReactedWith(count: 1, reaction: reaction, resolver: base),
            L10n.headerMemberCount(count: 1, resolver: base),
            L10n.headerMemberCountWithRequests(count: 1, asked: 3, resolver: base),
            L10n.actionsLastReplyYearsAgo(count: 1, resolver: base),
            L10n.roomTitleNamesAndOthers(names: UserText("Ada"), others: 1, resolver: base),
            L10n.a11yMentionCount(count: 1, resolver: base),
        ]

        #expect(
            rendered == [
                "1 reply", "1 reply in thread", "1 person reacted with \(StringsFixtures.isolated(reaction))", "1 member",
                "1 member, 3 asked to join", "1 year ago", "\(StringsFixtures.isolated("Ada")) and 1 other", "1 mention",
            ])
    }

    /// The counting argument chooses the form; the other arguments keep their positions in every form.
    @Test func countChoosesTheFormAndTheOtherArgumentsStay() {
        let sender = UserText("Ada")

        let one = L10n.announceNewMessagesFrom(sender: sender, count: 1, resolver: base)
        let five = L10n.announceNewMessagesFrom(sender: sender, count: 5, resolver: base)

        #expect(one == "1 new message from \(StringsFixtures.isolated("Ada"))")
        #expect(five == "5 new messages from \(StringsFixtures.isolated("Ada"))")
    }

    /// English's rule (CLDR: `one` for a count of exactly one) and Apple's explicit zero, which applies only when the
    /// string has a zero form; every other count takes the base template, the `other` form.
    @Test func formsFollowTheEnglishRuleAndTheExplicitZero() throws {
        let zero = try L10nTemplate(parsing: "no files")
        let one = try L10nTemplate(parsing: "%1$d file")
        let withZero = L10nPluralForms(selector: .p1, zero: zero, one: one)
        let withoutZero = L10nPluralForms(selector: .p1, zero: nil, one: one)
        let counts = [0, 1, -1, 2, 11, 21, 101, Int.max, Int.min]

        let chosen = counts.map { withZero.template(for: $0) }
        let chosenWithoutZero = counts.map { withoutZero.template(for: $0) }

        #expect(chosen == [zero, one, one, nil, nil, nil, nil, nil, nil])
        #expect(chosenWithoutZero == [nil, one, one, nil, nil, nil, nil, nil, nil])
    }

    /// Every base string with a count argument either has its forms or is known to read the same for every count, and
    /// a string's `one` form really differs from its `other` form.
    @Test func everyCountStringHasFormsOrReadsTheSameForEveryCount() {
        let counted = L10nFormat.allCases.filter { key in key.base.placeholders.contains { $0.kind == .integer } }

        let withForms = Set(counted.filter { $0.pluralForms != nil })
        let undecided = Set(counted).subtracting(withForms).subtracting(Self.readTheSameForEveryCount)

        #expect(undecided.map(\.rawValue).sorted() == [])
        #expect(withForms.isDisjoint(with: Self.readTheSameForEveryCount))
        #expect(Self.readTheSameForEveryCount.isSubset(of: Set(counted)))
        #expect(withForms.allSatisfy { $0.pluralForms?.one != $0.base })
    }

    /// A key with plural forms renders its `other` form, the base, for any count but one.
    @Test func countsOtherThanOneRenderTheBaseTemplate() {
        let keys = L10nFormat.allCases.filter { $0.pluralForms != nil }

        let mismatched = keys.filter { key in
            let arguments = StringsFixtures.sampleArguments(for: key)
            return base.render(key: key, arguments: arguments) != L10nFormatter.format(key.base, arguments: arguments)
        }

        #expect(keys.count >= 30)
        #expect(mismatched == [])
    }

    /// A translation is the translator's text for every count, so it is used in place of the base forms.
    @Test func translationIsUsedInPlaceOfTheBaseForms() {
        let resolver = L10nResolver(translations: ["actionsReplies": "Antworten: %1$d"])

        let one = L10n.actionsReplies(count: 1, resolver: resolver)

        #expect(one == "Antworten: 1")
    }

    /// The assembled app carries the base strings as its English table (`Contents/Resources/en.lproj`), without the
    /// forms; read as a translation, that table would put "1 replies" back, so the base language comes from the
    /// compiled base, forms included.
    @Test func bundleTableOfTheBaseLanguageDoesNotHideTheForms() throws {
        let directory = try TestScratch.newFolder(named: "strings")
        let english = StringsFixtures.stringsFileText([
            "actionsReplies": "%1$d replies", "a11yListSectionExpanded": "%1$@, %2$d conversations, expanded",
        ])
        let german = StringsFixtures.stringsFileText(["actionsReplies": "%1$d Antworten"])
        let bundle = try StringsFixtures.bundle(in: directory, tables: ["en": english, "de": german])

        let preferringEnglish = L10nResolver(bundle: bundle, preferredLanguages: ["en-GB"])
        let preferringGerman = L10nResolver(bundle: bundle, preferredLanguages: ["de"])

        #expect(L10n.actionsReplies(count: 1, resolver: preferringEnglish) == "1 reply")
        #expect(
            L10n.a11yListSectionExpanded(section: "Invitations", count: 1, resolver: preferringEnglish)
                == "\(StringsFixtures.isolated("Invitations")), 1 conversation, expanded")
        #expect(L10n.actionsReplies(count: 1, resolver: preferringGerman) == "1 Antworten")
    }
}
