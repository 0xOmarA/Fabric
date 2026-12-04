import AppKit
import FabricTestScratchTesting
import Foundation
import Testing

/// Every view type of the app that may act on a first click from another app is on a list, so a new one is a decision
/// and not an accident (the lead's decision of 2026-11-13 21:44: a first click never does something other people see at
/// once, with the exceptions `FirstClick.swift` names).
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
        "AccessibleSecureFieldView": "a native password field: the click puts the caret in it",
        "AccessibleTextField": "a text field: the click puts the caret in it",
        "AccessibleTextFieldView": "a native text field: the click puts the caret in it",
        "AppKitConfirmationButton": "the confirmation supplies the action’s first-click policy",
        "ActionButtonView": "decides by the action's reach: local actions may take it and actions others see refuse",
        "AddReactionPill": "opens the emoji picker",
        "BandGlyphButton": "the toolbar band's back, forward and history",
        "BandSearchField": "the toolbar's token search field puts the caret in the query",
        "ToolbarSearchField": "places the caret in the native token field",
        "CallControlButton": "decides by its control: the lead's exception, a live call's Mute, Camera, Share Screen, More and Leave, the incoming call's Join and Not Now and the ended window's Close take it; Call Back and any control not yet decided refuse",
        "CallFlatButton": "decides (a CallControlButton): the incoming call's Join and Not Now, Leave, and the ended window's Close take it, its Call Back refuses",
        "CallPressableButton": "inside a live call (the lead's exception): a device chevron, the size button, a keypad key, the docked bar's Show Call Window",
        "ClearSplitView": "the window's split view, its dividers",
        "CommandSelectView": "opens a native command menu",
        "ComposerBarButton": "decides: the invitation bar's Accept, Decline, Block…, Ask Again and Join New Room refuse, Go To New Room takes it",
        "ComposerBoxContentView": "the message box: the click puts the caret in it",
        "ComposerPollChoiceField": "the poll choice field puts the caret in that choice",
        "ComposerPlaceholderLabel": "the message box's placeholder, inside the box",
        "ComposerTextView": "the message box's text: the click puts the caret in it",
        "CentredLineLabel": "a passive one-line label (a badge, a suggestion's words, a rail tile's initials): the click does nothing of its own",
        "DetailsSelectableLabel": "the profile card's name, ID, status and local time: the click starts a text selection on this Mac, nothing is sent",
        "SegmentedControlView": "chooses an available local section",
        "ContentButton": "a banner's or state's action that opens or reloads something here (Open Settings…, Sign In Again, Try Again, Clear search), a details row's Try Again on the shared conversations, a sheet's and a banner's close",
        "ContentButtonView": "decides by the action's reach: an action others see waits for the window to become key",
        "ContentLinkButton": "a link that opens or copies something here: a details row's Edit, Copy link and Show More, the thread card's room name, the set-up pages' and Settings' links",
        "DetailsFindField": "the members page's find field",
        "MonthDayButton": "a month calendar's day in Jump to Date or Custom Range: chooses the day in its own sheet, nothing is sent",
        "DetailsMemberCell": "a Members row's member: holds the row and opens the person's profile here on release",
        "DetailsHeaderIconButton": "the profile panel's back and close",
        "DetailsPillButton": "decides: Call and a request's Approve and Decline refuse, the other pills take it",
        "DetailsRowView": "decides by its command: a row that opens a page, a sheet, a prompt that asks first or a conversation takes it; Join Earlier Conversation, Verify, placing a conversation in a space and any command not yet decided refuse",
        "DetailsSectionTab": "opens an available details section",
        "DetailsSelectBox": "a details setting's menu, which opens",
        "DetailsSplitChevron": "a profile's call options chevron, which only opens the call menu",
        "DetailsTabButton": "the details sheet's tabs",
        "DetailsTopicLink": "a web link in a conversation's topic, opening it",
        "DirectoryRowButton": "decides (a FormButton): the directory's Join and Ask to Join refuse",
        "EmojiGridView": "the emoji picker's grid",
        "ReactionEmojiGrid": "the reaction picker's available emoji",
        "EmojiPickerView": "the emoji picker",
        "ReactionSearchField": "the emoji picker's search field",
        "FilesBarButton": "the Files tab's item bar: Save… asks where first, Forward… asks for a conversation, Show in Conversation and ⋯ only show",
        "FilesCollectionView": "the Files tab's grid, selecting a file",
        "FilesSegmentedControl": "the Files tab's switch between Photos & Videos and Documents",
        "FragmentLinkControl": "opens the measured fragments of a native link",
        "FormButton": "decides per use: Join, Join All, Ask to Join, Send Request, Send Location and Save Changes by their titles, and the verification sheet's answers the other side sees (Accept, Decline, Compare Emoji, They Match, They Don't Match, Yes, They Saw It, Cancel), Add People's Add and Try Again, Create Room's Create and Try Again and a prompt's confirm that others see by `refusesFirstClick`, refuse; Cancel, Back, Next, Done, Load More, Open, Edit, close and a local prompt's confirm take it",
        "FormToggle": "a form's switch",
        "AppKitNumberStepper": "the number prompt's stepper, changing the typed value on this Mac until the prompt is confirmed",
        "DatePillMenuButton": "a transcript date pill, opening the native Jump to Date menu on this Mac",
        "FormSwitchControl": "a form's switch (the base of FormToggle)",
        "PeopleTokenInput": "the New Message To field: the click puts the caret in it",
        "PrefsAreaField": "a wrapping Settings field: the click puts the caret in it",
        "MediaViewerPlayButton": "the media viewer's Play over a picture Reduce Motion keeps still, playing it here only (C71)",
        "MessagePicturePlayButton": "the play circle over a still animated picture (the base of PicturePlayButton), playing it here only (C42)",
        "MessageProfileAction": "a conversation intro's View Profile, opening the profile on this Mac",
        "SearchPageDocumentView": "decides (a SearchResultsDocumentView): the search page's results refuse",
        "SearchPageLink": "decides (a SearchResultLinkButton): a search page link's shared reach refuses",
        "SearchResultBadge": "a search result's passive status label: the click does nothing",
        "SearchResultLinkButton": "decides by its reach: a result link with shared reach refuses",
        "SearchResultsDocumentView": "decides: the results document refuses, so only a click in the active window selects",
        "StatusPlateButton": "the status footer's local actions: opens the status details or dismisses a line for this person",
        "HeaderFocusControl": "keeps the header action's first-click policy when drawing its focus ring",
        "HeaderShapedButton": "decides: the header's call button and its chevron refuse, the facepile takes it and opens the members",
        "HeaderTabButton": "the conversation header's tabs",
        "HeaderTitleButton": "the conversation header's title, opening the details",
        "HealthPlateButton": "opens the status details or dismisses a line for this person",
        "HidePreviewButton": "a link preview's Hide Preview, which hides it for this person only",
        "IconButton": "decides by the action's reach, as its kit view does: the composer's tools, the headers' and panes' icon buttons",
        "IconButtonView": "decides by the action's reach: local icon actions may take it and actions others see refuse",
        "IconButton": "decides by the action's reach, as its kit view does: the composer's tools, the headers' and panes' icon buttons",
        "IconButtonView": "decides by the action's reach: local icon actions may take it and actions others see refuse",
        "HoverCellButton": "decides: a quick reaction refuses; Add Reaction, Reply, Reply in Thread, Forward and More only open something and take it",
        "InlineEditorButton": "decides: an edit's Save refuses, its Cancel takes it",
        "IntroProfileButtonView": "a conversation intro's profile button",
        "KeyStopButton": "a window button that opens, closes, shows or loads something here: the side card's and the search card's close, the search tabs, the unread mentions capsule, a gap row's load, a window end's Show Older Messages and Show Newer Messages, an unsent message's Delete and fix menu, a notice's Show Message and Encryption Settings…, the Files tab's filter",
        "LinkButton": "decides: a link that changes the room for others at once (Unblock) refuses, the others take it",
        "LinkPreviewCardView": "a link preview card, opening its link",
        "ListScopeButton": "the list header's scope name, opening its menu",
        "MenuPickerView": "opens the native picker menu",
        "MemberLookupField": "places the editor in the members search field",
        "MemberPressTable": "a Members row, opening a profile only on release",
        "MentionsTable": "the Mentions list, selecting a row",
        "MessageTextView": "decides: a link or pill takes it, the words do not",
        "ModalCloseButton": "a modal's close",
        "PillAction": "uses the caller’s reach policy for compound button actions",
        "PicturePlayButton": "the play circle over an animated picture kept still by Auto-play animated images or Reduce Motion, playing it here only (C42)",
        "PrefsSelectButton": "a preference's menu, which opens",
        "PollFacesTarget": "refuses the activation click before opening Poll Details",
        "ProfileCardButton": "the profile card's Message and View Profile",
        "RailTileButton": "the rail's tiles",
        "RoomListRowView": "a conversation list row, opening it",
        "SwipeActionButton": "decides by the action: alerts and read state take it, Leave, which others see, refuses",
        "RoomListTableView": "the conversation list",
        "RoomPhotoEditButton": "decides (a FormButton titled Edit): Name and Photo's Edit, opening the photo's menu",
        "RowFixButton": "decides by its act: a failed message's Review Devices…, Learn More, Contact Administrator… and Dismiss take it; Try Again, Send as File and any act not yet decided (Send Now) refuse",
        "PersonDetailLine": "a Settings person row's passive line (a ban's reason): the click does nothing",
        "RowLabel": "a conversation list row's label",
        "SearchOutlinedButton": "a search result's button",
        "ReceiptReaderTable": "the Seen by sheet's list: a person opens their profile card on this Mac and reaches nobody",
        "SenderTargetView": "a sender's name or avatar, opening their profile",
        "SettingsPaneRowView": "a Settings pane list row, choosing the pane",
        "AppKitSettingsNavigationTable": "AppKit tracking for the Settings pane list",
        "SettingsPaneTable": "the Settings pane list",
        "SetupCheckboxButton": "a set-up page's checkbox",
        "SetupFormLabel": "the shared passive label on set-up pages",
        "SetupLabel": "a set-up page's label",
        "SetupLineLabel": "a set-up field's label",
        "SheetLineTextField": "a sheet's one-line text field: the click puts the caret in it",
        "SetupMethodButton": "a set-up page's sign-in method",
        "SetupPointerButton": "a set-up page's button",
        "SetupPrimaryButton": "a set-up page's Continue",
        "SetupQuietButton": "a set-up page's secondary button",
        "SetupRegionPopUp": "a set-up page's region menu",
        "SetupSecureInput": "a set-up page's password field",
        "SetupTextInput": "a set-up page's text field",
        "SidebarListTable": "the native conversation list viewport",
        "ShellSplitView": "the window's split view, its dividers",
        "ShortcutRecorderButton": "starts recording a shortcut for this Mac",
        "SidebarSectionHeaderView": "a list section's header, folding it",
        "SlackModalButton": "decides: Delete Message's Delete refuses, its Cancel takes it",
        "StickerDisclosureButton": "the sticker picker's encryption line, showing or hiding the text under it",
        "StickerTabButton": "a sticker picker tab, showing its pack's stickers",
        "StripTabButton": "selects and opens a tab here",
        "SuggestionCell": "an autocomplete suggestion, choosing it",
        "ThreadReplyRestButton": "a Threads card's reply box at rest, putting the thread's composer there (sends nothing)",
        "ThreadCardsTable": "the card field for a native Threads table",
        "ThreadsTabTable": "the Threads tab's cards, selecting a row (opens nothing)",
        "TimelineScroller": "the transcript's scroller: the click scrolls the transcript on this Mac (sends nothing)",
        "TimelineTableSurface": "the native transcript viewport",
        "TimelineTableView": "the conversation's messages",
        "TintedPushButton": "a state's action button",
        "TintedPushButtonView": "uses the reach supplied by the native state action",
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
        #expect(answers["KeyStopButton"] == .decides && answers["ReactionPill"] == .refuses && answers["FormButton"] == .decides)
        #expect(answers["ComposerSendButton"] == .refuses && answers["InlineEditorButton"] == .decides && answers["RoomListRowView"] == .takes)
        #expect(answers["CallFlatButton"] == .decides && answers["DetailsCheckbox"] == .refuses && answers["RowFixButton"] == .decides && answers["SlackModalButton"] == .decides && answers["HoverCellButton"] == .decides && answers["DetailsRowView"] == .decides)
        #expect(unlisted.isEmpty, "view types that take the first click and are not on the list: \(unlisted)")
    }

    /// The SwiftUI buttons of each file (`Button(` and `PrefsButton(` sites) and how many of them are marked as reaching
    /// others (`.firstClick(.others)`, `reach: .others`), with what the rest do. AppKit's `NSHostingView` lets a SwiftUI
    /// button act on the first click from another app (`FirstClickReachesOthersTests` measures it), so every button is a
    /// decision: a new one changes its file's count and fails here until the table says why it may take that click.
    static let swiftUIButtons: [String: (buttons: Int, refusing: Int, reason: String)] = [
        "AccountDepartureSheet.swift": (8, 2, "the guest's Continue and Create New refuse; Cancel Request, OK and Done take it; the consent's Cancel and its Sign Out of All Devices or Deactivate are the window's own dialog buttons (B-78), the destructive one refusing the first click"),
        "AccountForm.swift": (10, 5, "Sign Out or Remove Guest, Sign Out of All Devices, Deactivate, the password's Continue and Create Account refuse; Change Password…, Manage Account…, Try Again, Done and Cancel take it"),
        "AddContactSheet.swift": (5, 1, "the sheet's default button (send the code, verify the address others find you by) refuses; Add Email, Add Phone, Cancel and Resend take it"),
        "AgentActivitySheet.swift": (9, 0, "Show Activity, Remove (asks first), Clear History (asks first), Done, Show More (under the rows, and beside a search that matched nothing yet), Try Again and the system dialog's buttons: none acts for others"),
        "AgentStepsSection.swift": (2, 1, "the ask card's Allow, which lets a connected program take a step for the person, refuses; Don't Allow takes it"),
        "AgentsPane.swift": (7, 1, "Allow for a connected program refuses; Don't Allow, Copy Setup, Review, Forget All (asks first) and Try Again take it"),
        "ConversationActivitySheet.swift": (3, 0, "Reset to Settings, Cancel and Save Changes: a conversation's activity choices are the account's own data, which nobody else sees"),
        "FindMeRows.swift": (2, 1, "Continue, which makes the address findable, refuses; Cancel takes it"),
        "FormActivityTable.swift": (2, 0, "an activity row's Show in Conversation, in its Conversation cell and its menu, opens the account's own conversation on this Mac; nothing reaches others"),
        "FormFeedbackLine.swift": (1, 0, "Try Again reads preferences on this Mac"),
        "FormFileChoice.swift": (1, 0, "opens this Mac's file chooser for a key import or export; nothing reaches others"),
        "FormTitleBar.swift": (1, 0, "Closes the Settings window or uses the sheet caller’s dismissal reach"),
        "IdentityServerSection.swift": (6, 3, "Use, Accept Terms and the leave confirmation affect the address others can find. Retry reads the current addresses, and the two Cancels close."),
        "IdentityTermsSheet.swift": (2, 1, "Agree refuses; Not Now takes it"),
        "LocalPanes.swift": (2, 0, "Clear Media Cache and Open Privacy Settings act on this Mac only"),
        "LogExportView.swift": (4, 0, "Export Logs… and Save Report… ask where first; Done; a saved report's Email Report… only opens a draft the person sends, and Show in Finder acts on this Mac"),
        "NewTagSheet.swift": (2, 1, "Add refuses: it tags the conversation, which the account's other devices see; Cancel takes it"),
        "NotificationSettingsView.swift": (3, 0, "the delivery fix and Open Notification Settings open something on this Mac; Allow Notifications… asks macOS on this Mac"),
        "OwnDeviceRequestLineView.swift": (1, 0, "answers a request of the account's own device"),
        "PreferencesControlRows.swift": (5, 2, "the generic button row (each `PrefsButton` carries its own reach); a field's Save and the empty name's Remove write what everyone sees and refuse; both Cancels take it"),
        "PreferencesRows.swift": (2, 0, "the status line's and the list card's buttons: each `PrefsButton` carries its own reach"),
        "PrivacyPane.swift": (19, 7, "Try Again under an unreadable blocked list reads it again on this Mac and takes it; Block, every encryption control (Create Identity, Reset…), the repair's Confirm, Reset Without Key, the strip's Confirm and Reset Anyway refuse; Cancel, Not Now, Done, Block Someone… and the shown recovery key's Copy (it puts the key on this Mac's pasteboard), Later and I Saved It (they only tell this Mac whether to keep the key) take it; Save to File… of the shown key writes a file on this Mac"),
        "ProfilePhotoSheet.swift": (2, 1, "Save of the photo refuses; Cancel takes it"),
        "ReportView.swift": (1, 2, "Send Report and Don't Send (which removes a report) refuse; Cancel, Done and Close take it; while a report sends there is no button"),
        "VerificationSheetView.swift": (0, 7, "Accept, Decline, Compare Emoji, They Match, They Don't Match, Yes, They Saw It and both footer Cancel placements use the FormButton’s remote-action policy; Scan Their Code, Try Again and Done take the first click"),
        "SecurityInputSheetView.swift": (3, 2, "Confirm and Reset Without Key refuse; Not Now takes it; Choose File… is FormFileChoice's"),
        "ServerSupportSheet.swift": (5, 0, "Message opens a conversation or draft, Send Email and Open Support Page open their destination, and Done closes"),
        "SessionsView.swift": (10, 2, "the account page's link is drawn as a label button (not counted here) and takes the click, as it opens the browser; a session's Sign Out and its native confirmation refuse; Get Sign-In Code… (opens this account's code sheet), Rename, Not Now, the account page's link, Retry and Cancel take it; the unknown route's Sign Out is disabled; Stop Sign-Out takes it: it withdraws this Mac's own waiting sign-out (or answers its next prompt Cancel) and sends nothing, so no other person and no server sees the press, and the pane says what it did; the Rename sheet's Cancel takes it and Save refuses; Refresh of an empty list reads this account's own sessions again"),
        "SignInCodeSheet.swift": (3, 0, "Get New Code authenticates this account only; Copy and Done act on this Mac"),
        "StorageSettingsView.swift": (3, 0, "Recover and Remove… act on this Mac's files only, with the shared native removal confirmation; Try Again lists this Mac's damaged files again"),
        "ThemePane.swift": (11, 0, "Theme buttons act on this Mac's theme catalogue and files. Both retries repeat a local read or write."),
        "ShortcutSettingsView.swift": (6, 0, "opening, cancelling and confirming a shortcut change affect only this Mac"),
        "VerifyThisMacSheet.swift": (1, 0, "Cancel closes the sheet; the ways on are rows, and Use Another Device's request is sent only once the row is chosen"),
        "SyncPane.swift": (1, 0, "Try All Again asks this Mac's history sync to read the failed conversations again: GETs nobody else sees"),
    ]

    @Test func everySwiftUIButtonIsDecided() throws {
        // Arrange
        let sources = Self.root.appending(path: "Sources", directoryHint: .isDirectory)
        let button = try NSRegularExpression(pattern: #"(?<![A-Za-z])(?:Prefs)?Button\("#)
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && !$0.path.contains("/Gallery/") } ?? []

        // Act
        var found: [String: (buttons: Int, refusing: Int)] = [:]
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            guard lines.contains(where: { $0.range(of: #"^\s*(package |internal |public )?import SwiftUI"#, options: .regularExpression) != nil }) else {
                continue
            }
            let code = lines.filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            let buttons = code.map { button.numberOfMatches(in: $0, range: NSRange($0.startIndex..., in: $0)) }.reduce(0, +)
            let refusing = code.map { $0.components(separatedBy: ".firstClick(.others)").count - 1 + $0.components(separatedBy: "reach: .others").count - 1 }.reduce(0, +)
            if buttons > 0 || refusing > 0 {
                found[file.lastPathComponent] = (buttons, refusing)
            }
        }
        let differing = Set(found.keys).union(Self.swiftUIButtons.keys).sorted().filter { name in
            found[name]?.buttons != Self.swiftUIButtons[name]?.buttons || found[name]?.refusing != Self.swiftUIButtons[name]?.refusing
        }

        // Assert
        #expect(found.count > 20, "the scan found SwiftUI buttons in \(found.count) files")
        #expect(differing.isEmpty, "SwiftUI buttons not decided: \(differing.map { "\($0): \(found[$0].map { "\($0.buttons) buttons, \($0.refusing) refusing" } ?? "none")" })")
    }
}
