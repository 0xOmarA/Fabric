import AppKit
import FabricTestScratchTesting
import Foundation
import Testing

/// Every view type of the app that may act on a first click from another app is on a list, so a new one is a decision
/// and not an accident (the lead's decision of 2026-11-13 21:44: a first click never does something other people see at
/// once, with one exception).
///
/// The test reads the class declarations under `Sources/`. A type answers `acceptsFirstMouse(for:)` as the nearest type
/// of its chain that overrides it says (`true`, `false`, or "it decides", for an override that does more than return a
/// constant; an override in an extension counts for the type it extends), and otherwise as a fresh instance of its
/// AppKit base class answers, asked here: `NSButton`, `NSPopUpButton`, the text and search fields and the table views
/// answer true; `NSView`, a custom `NSControl`, `NSImageView` and `NSTableRowView` answer false. A type whose base is not
/// an AppKit view is not a view and is left out. Views the app makes straight from AppKit's own classes (an `NSButton()`)
/// are not types of the app and are not listed; the real-window tests cover those it has.
@Suite(.scratchDirectory)
struct FirstClickInventoryTests {
    /// The repository root, derived from this file's location.
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// How a type answers the first click.
    enum Answer: Equatable, CustomStringConvertible {
        /// It takes the first click.
        case takes
        /// It refuses it.
        case refuses
        /// Its override decides by where the click lands or what the control does.
        case decides

        var description: String {
            switch self {
            case .takes: "takes"
            case .refuses: "refuses"
            case .decides: "decides"
            }
        }
    }

    /// The view types that may take the first click, each with what its first click does. A type joins this list only
    /// when its first click does nothing other people see at once, or is the exception.
    static let allowed: [String: String] = [
        "AccessibleSecureField": "a password field: the click puts the caret in it",
        "AccessibleTextField": "a text field: the click puts the caret in it",
        "AddReactionPill": "opens the emoji picker",
        "BandGlyphButton": "the toolbar band's back, forward and history",
        "BandSearchField": "the toolbar's search field",
        "CallControlButton": "a call window's control, in a call the person is already in",
        "CallFlatButton": "the exception: the incoming call's Join and Not Now",
        "CallPressableButton": "in a call the person is already in: a call window's control or device chevron, its size button, a keypad key, the docked bar's Show Call Window",
        "ComposerBarButton": "decides: the invitation bar's Accept, Decline, Ask Again and Join New Room refuse, Go To New Room takes it",
        "ComposerBoxContentView": "the message box: the click puts the caret in it",
        "ComposerPlaceholderLabel": "the message box's placeholder, inside the box",
        "ComposerSymbolButton": "the composer's emoji, mention and formatting toggles",
        "ComposerTextView": "the message box's text: the click puts the caret in it",
        "ContentButton": "a notice's or state's action, as its notice offers it",
        "ContentLinkButton": "a link inside content, opening it",
        "DetailsCheckbox": "a details setting's checkbox",
        "DetailsFindField": "the members page's find field",
        "DetailsHeaderIconButton": "the profile panel's back and close",
        "DetailsPillButton": "decides: Call and a request's Approve and Decline refuse, the other pills take it",
        "DetailsSelectBox": "a details setting's menu, which opens",
        "DetailsSplitChevron": "a profile's call options chevron, which only opens the call menu",
        "DetailsTabButton": "the details sheet's tabs",
        "DetailsTopicLink": "a web link in a conversation's topic, opening it",
        "DirectoryRowButton": "decides (a FormButton): the directory's Join and Ask to Join refuse",
        "EmojiGridView": "the emoji picker's grid",
        "EmojiPickerView": "the emoji picker",
        "FirstClickTextField": "the emoji picker's search field",
        "FilesBarButton": "the Files tab's item bar: Save… asks where first, Forward… asks for a conversation, Show in Conversation and ⋯ only show",
        "FilesCollectionView": "the Files tab's grid, selecting a file",
        "FilesSegmentedControl": "the Files tab's switch between Photos & Videos and Documents",
        "FormButton": "decides: Join, Join All, Ask to Join and Send Request refuse, the rest take it",
        "FormToggle": "a form's switch",
        "HeaderGlyphButton": "the conversation header's buttons",
        "HeaderShapedButton": "decides: the header's call button and its chevron refuse, the facepile takes it and opens the members",
        "HeaderTabButton": "the conversation header's tabs",
        "HeaderTitleButton": "the conversation header's title, opening the details",
        "HeaderFirstClickButton": "the thread card's ⋮ and close",
        "HealthLineDismissButton": "a footer line's close ✕, hiding the line for this person only",
        "HealthLineLink": "a footer line's link",
        "HealthPlateButton": "the footer's \"N more…\", opening the card of every line",
        "HidePreviewButton": "a link preview's Hide Preview, which hides it for this person only",
        "HoverCellButton": "the bar over a message",
        "InlineEditorButton": "decides: an edit's Save refuses, its Cancel takes it",
        "IntroProfileButtonView": "a conversation intro's profile button",
        "KeyStopButton": "the shell's buttons that take the keyboard",
        "LinkButton": "a text link",
        "LinkPreviewCardView": "a link preview card, opening its link",
        "ListHeaderButton": "the list header's Filter and New Message",
        "ListScopeButton": "the list header's scope name, opening its menu",
        "MentionsTable": "the Mentions list, selecting a row",
        "MessageTextView": "decides: a link or pill takes it, the words do not",
        "ModalCloseButton": "a modal's close",
        "PrefsSelectButton": "a preference's menu, which opens",
        "ProfileCardButton": "the profile card's Message and View Profile",
        "RailTileButton": "the rail's tiles",
        "RoomListRowView": "a conversation list row, opening it",
        "RoomListTableView": "the conversation list",
        "RowLabel": "a conversation list row's label",
        "SearchOutlinedButton": "a search result's button",
        "SearchResultsTableView": "the search results",
        "SearchScopeChip": "a search scope chip",
        "SenderTargetView": "a sender's name or avatar, opening their profile",
        "SettingsPaneRowView": "a Settings pane list row, choosing the pane",
        "SettingsPaneTable": "the Settings pane list",
        "SetupCheckboxButton": "a set-up page's checkbox",
        "SetupLabel": "a set-up page's label",
        "SetupLineLabel": "a set-up field's label",
        "SetupMethodButton": "a set-up page's sign-in method",
        "SetupPointerButton": "a set-up page's button",
        "SetupPrimaryButton": "a set-up page's Continue",
        "SetupQuietButton": "a set-up page's secondary button",
        "SetupRegionPopUp": "a set-up page's region menu",
        "SetupSecureInput": "a set-up page's password field",
        "SetupTextInput": "a set-up page's text field",
        "ShellSplitView": "the window's split view, its dividers",
        "SidebarSectionHeaderView": "a list section's header, folding it",
        "SlackModalButton": "a modal's buttons (Delete Message's Delete and Cancel)",
        "SpaceRowButton": "decides (a FormButton): the space browser's Join and Ask to Join refuse",
        "StickerDisclosureButton": "the sticker picker's encryption line, showing or hiding the text under it",
        "StickerTabButton": "a sticker picker tab, showing its pack's stickers",
        "SuggestionCell": "an autocomplete suggestion, choosing it",
        "TimelineTableView": "the conversation's messages",
        "TintedPushButton": "a state's action button",
        "UnreadMentionsCapsuleButton": "the Unread mentions capsule, scrolling the list to a mention",
    ]

    /// A class declaration: its name and the first name it inherits from.
    static let declaration =
        #"^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:package|public|internal|private|fileprivate|open|final)\s+)*class\s+(\w+)(?:<[^>{]*>)?\s*:\s*([\w.]+)"#
    /// A type or extension's header, with its indentation.
    static let header =
        #"^(\s*)(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:package|public|internal|private|fileprivate|open|final)\s+)*(?:class|extension|struct|enum)\s+([\w.]+)"#

    /// The groups of `regex`'s match of `line`, if it matches.
    static func groups(_ regex: NSRegularExpression, _ line: String) -> [String]? {
        let range = NSRange(line.startIndex..., in: line)
        guard let match = regex.firstMatch(in: line, range: range) else {
            return nil
        }
        return (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: line).map { String(line[$0]) } ?? "" }
    }

    /// Every type's superclass (its first inherited name, a protocol for some), and every type whose own body or
    /// extension overrides `acceptsFirstMouse(for:)`, with how.
    static func scan(_ sources: URL) throws -> (supers: [String: String], overrides: [String: Answer]) {
        let declaration = try NSRegularExpression(pattern: Self.declaration)
        let header = try NSRegularExpression(pattern: Self.header)
        var supers: [String: String] = [:]
        var overrides: [String: Answer] = [:]
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() {
                if let found = groups(declaration, line) {
                    supers[found[0]] = found[1].components(separatedBy: ".").last
                }
                guard line.contains("func acceptsFirstMouse(") else {
                    continue
                }
                let indent = line.prefix { $0 == " " }.count
                let owner = lines[..<index].reversed().lazy.compactMap { groups(header, $0) }.first { $0[0].count < indent }
                let body = index + 1 < lines.count ? lines[index + 1].trimmingCharacters(in: .whitespaces) : ""
                if let name = owner?[1].components(separatedBy: ".").last {
                    overrides[name] = body == "true" ? .takes : body == "false" ? .refuses : .decides
                }
            }
        }
        return (supers, overrides)
    }

    /// How a fresh instance of the AppKit class `name` answers, or nil when it is not an AppKit view.
    @MainActor
    static func appKitAnswer(_ name: String) -> Answer? {
        // Only a view class is made: a second `NSApplication`, say, stops the process.
        guard name.hasPrefix("NS"), let type = NSClassFromString(name) as? NSView.Type, let view = (type as NSObject.Type).init() as? NSView else {
            return nil
        }
        return view.acceptsFirstMouse(for: nil) ? .takes : .refuses
    }

    /// Every view type of the app and how it answers the first click.
    @MainActor
    static func answers(_ scan: (supers: [String: String], overrides: [String: Answer])) -> [String: Answer] {
        var answers: [String: Answer] = [:]
        var bases: [String: Answer?] = [:]
        for name in scan.supers.keys {
            var chain = [name]
            while let next = scan.supers[chain[chain.count - 1]], !chain.contains(next) {
                chain.append(next)
            }
            if let own = chain.lazy.compactMap({ scan.overrides[$0] }).first {
                answers[name] = own
                continue
            }
            let base = chain[chain.count - 1]
            if bases[base] == nil {
                bases[base] = appKitAnswer(base)
            }
            if let answer = bases[base] ?? nil {
                answers[name] = answer
            }
        }
        return answers
    }

    @Test @MainActor func everyViewTypeThatMayTakeTheFirstClickIsOnTheList() throws {
        // Arrange
        let scan = try Self.scan(Self.root.appending(path: "Sources", directoryHint: .isDirectory))

        // Act
        let answers = Self.answers(scan)
        let taking = Set(answers.filter { $0.value != .refuses }.keys)
        let unlisted = taking.subtracting(Self.allowed.keys).sorted().map { "\($0) (\(answers[$0] ?? .refuses))" }

        // Assert
        #expect(answers.count > 150, "the scan found \(answers.count) view types")
        #expect(answers["KeyStopButton"] == .takes && answers["ReactionPill"] == .refuses && answers["FormButton"] == .decides)
        #expect(answers["ComposerSendButton"] == .refuses && answers["InlineEditorButton"] == .decides && answers["SpaceRowButton"] == .decides && answers["CallFlatButton"] == .takes && answers["RoomListRowView"] == .takes)
        #expect(unlisted.isEmpty, "view types that take the first click and are not on the list: \(unlisted)")
    }
}
