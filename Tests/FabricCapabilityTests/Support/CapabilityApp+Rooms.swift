import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricUI
import Foundation
import Testing

/// The rooms, spaces and directory controls of the composed app, driven as their user would (PLAN W15.2): the File
/// menu's commands through the window's command handler, then the sheet or page the command presented, typed into and
/// pressed through its own fields and buttons. A page's rows are drawn by its constraint pass, so the driver runs that
/// pass before it reads a row.
///
/// ```swift
/// let room = try await app.createRoom(NewRoomTyping(name: "Plans", people: [bob.user]))
/// try await app.leaveShownRoom()
/// ```
extension CapabilityApp {
    // MARK: Creating

    /// Creates a room (or, with `typing.isSpace`, a space) through File › New Group or Room (Create Space): step 1's
    /// name and topic, step 2's Anyone with its address when `typing.address` is set, step 3's people, then Create;
    /// returns the room once the sheet created it and the window shows it.
    func createRoom(_ typing: NewRoomTyping) async throws -> RoomId {
        let window = try window
        let session = try session
        await act { window.perform(typing.isSpace ? .createSpace : .newRoom) }
        try await settle("New Group or Room's sheet") { window.shownForm(CreateRoomSheetController.self) != nil }
        guard let sheet = window.shownForm(CreateRoomSheetController.self) else {
            throw CapabilityFailure.noForm("New Group or Room")
        }
        let fields = sheet.view.descendants(of: FormTextBox.self)
        guard fields.count == 2 else {
            throw CapabilityFailure.noForm("step 1's name and topic fields")
        }
        await act {
            Self.type(typing.name, into: fields[0])
            Self.type(typing.topic, into: fields[1])
            sheet.next()
        }
        if let address = typing.address {
            guard let anyone = sheet.view.descendants(of: FormChoiceRow.self).first(where: { $0.label.stringValue == FormsCopy.joinRuleLabel(.public, space: nil) }) else {
                throw CapabilityFailure.noForm("step 2's Anyone")
            }
            await act { Self.press(anyone.radio) }
            guard let box = sheet.addressBox else {
                throw CapabilityFailure.noForm("step 2's address field")
            }
            await act { Self.type(address, into: box) }
        }
        await act { sheet.next() }
        guard sheet.stepShown == 3, let picker = sheet.picker else {
            throw CapabilityFailure.noForm("step 3's people field (step \(sheet.stepShown) is shown)")
        }
        await act {
            picker.field.text = typing.people.map(\.rawValue).joined(separator: ", ")
            sheet.createPressed()
        }
        try await settle("the created room shown") {
            if case .created(let room) = sheet.model.state { session.shownRoom == room } else { false }
        }
        guard case .created(let room) = sheet.model.state else {
            throw CapabilityFailure.noForm("the created room (\(sheet.model.state))")
        }
        return room
    }

    /// Starts a direct conversation with `user` through File › New Message, as a person does: their Matrix ID typed into
    /// the To field and Return for the chip, then `text` typed into the composer under the pane and Return; returns the
    /// room once the pane became it.
    func startDirectMessage(with user: UserId, saying text: String = "Hello") async throws -> RoomId {
        let session = try session
        let window = try window
        let before = session.shownRoom
        let pane = try await openNewMessage()
        try await choose(user, in: pane)
        let composer = try await composerUnderNewMessage()
        await send(text, from: composer)
        try await settle("the chat shown") { window.newMessage == nil && session.shownRoom != nil && session.shownRoom != before }
        guard let room = session.shownRoom else {
            throw CapabilityFailure.notShown("the direct chat")
        }
        return room
    }

    /// Types `user`'s Matrix ID into the To field of `pane` and presses Return, making their chip.
    func choose(_ user: UserId, in pane: NewMessagePaneController) async throws {
        try await typeTo(user.rawValue, in: pane)
        await pressInTo(#selector(NSResponder.insertNewline(_:)), in: pane)
    }

    /// The composer under the New Message pane once the window looked up the chosen people: the existing
    /// conversation's, or the one whose first send creates it.
    func composerUnderNewMessage() async throws -> ComposerController {
        let window = try window
        try await settle("the composer under New Message") { window.pane.newConversationComposer != nil || window.pane.composer != nil }
        guard let composer = window.pane.newConversationComposer ?? window.pane.composer else {
            throw CapabilityFailure.notShown("the composer under New Message")
        }
        return composer
    }

    /// Types `text` into `composer` as the keyboard does and presses Return.
    func send(_ text: String, from composer: ComposerController) async {
        await act {
            for character in text {
                composer.textView.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
            }
            composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        }
    }

    /// File › New Message: settles until its pane shows over the conversation card and returns it.
    func openNewMessage() async throws -> NewMessagePaneController {
        let window = try window
        await act { window.perform(.newMessage) }
        try await settle("the New Message pane") { window.newMessage != nil }
        guard let pane = window.newMessage?.pane else {
            throw CapabilityFailure.noForm("the New Message pane")
        }
        return pane
    }

    /// Types `text` into the To field of `pane`, as keystrokes do.
    func typeTo(_ text: String, in pane: NewMessagePaneController) async throws {
        await act {
            pane.field.text = text
            pane.field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: pane.field.input))
        }
    }

    /// Presses `key` in the To field of `pane`.
    func pressInTo(_ key: Selector, in pane: NewMessagePaneController) async {
        await act {
            _ = pane.field.control(pane.field.input, textView: NSTextView(), doCommandBy: key)
        }
    }

    // MARK: Settings

    /// Opens the shown room's details on their Settings tab; the tab.
    func openSettings() async throws -> RoomSettingsTabController {
        let window = try window
        await act { window.openConversationDetails(tab: .settings) }
        try await settle("the details' Settings tab") { window.details.sheet?.settings is RoomSettingsTabController }
        guard let tab = window.details.sheet?.settings as? RoomSettingsTabController else {
            throw CapabilityFailure.noForm("the details' Settings tab")
        }
        _ = tab.view
        return tab
    }

    /// Edits the Settings tab's `field` (the name or the topic) to `text` in its sheet and saves; returns once the save
    /// has a result for every change.
    func edit(_ field: SettingsField, to text: String, in tab: RoomSettingsTabController) async throws {
        let sheet = try await startEdit(field, typing: text, in: tab)
        try await saveEdit(sheet, of: field, in: tab)
    }

    /// Presses Edit on the Settings tab's `field` (the name or the topic) and types `text` into its sheet's field,
    /// leaving the sheet open and unsaved; the sheet.
    func startEdit(_ field: SettingsField, typing text: String, in tab: RoomSettingsTabController) async throws -> FormSheetController {
        await act {
            switch field {
            case .name: tab.editName()
            case .topic: tab.editTopic()
            }
        }
        guard let sheet = tab.editSheet else {
            throw CapabilityFailure.noForm("the \(field) sheet")
        }
        guard let box = sheet.view.descendants(of: FormTextBox.self).first else {
            throw CapabilityFailure.noForm("the \(field) sheet's field")
        }
        await act { Self.type(text, into: box) }
        return sheet
    }

    /// Presses Save Changes on the Settings tab's open `field` sheet; returns once the save has a result for every change.
    func saveEdit(_ sheet: FormSheetController, of field: SettingsField, in tab: RoomSettingsTabController) async throws {
        guard let save = sheet.sheet?.buttons.last else {
            throw CapabilityFailure.noForm("the \(field) sheet's Save Changes")
        }
        await act { Self.press(save) }
        try await settle("the \(field) saved") {
            if case .saved = tab.model.state { true } else { false }
        }
    }

    /// Chooses Choose Photo… in the open Name and Photo sheet's Edit menu, which asks the open panel (`files.picture`
    /// answers it) for a picture; returns once the sheet decoded it and shows it.
    func choosePhoto(in sheet: SettingsEditSheet) async throws {
        let menu = sheet.photoMenu()
        guard let index = menu.items.firstIndex(where: { $0.title == FormsCopy.choosePhoto }) else {
            throw CapabilityFailure.noForm("the photo's Choose Photo…")
        }
        await act { menu.performActionForItem(at: index) }
        try await settle("the chosen photo in the sheet") { sheet.photo != .unchanged || sheet.photoProblem != nil }
        if let problem = sheet.photoProblem {
            throw CapabilityFailure.rested("the chosen photo", report: problem)
        }
    }

    /// Presses the Settings tab's link or action titled `title` (Turn On Encryption…), as a click does.
    func pressSettingsLink(_ title: String, in tab: RoomSettingsTabController) async throws {
        guard let button = tab.view.descendants(of: LinkButton.self).first(where: { $0.title == title }) else {
            throw CapabilityFailure.noForm("the Settings tab's \(title)")
        }
        await act { Self.press(button) }
    }

    /// Chooses `title` in the Settings tab's `field` sheet (Who Can Join, Who Can Read History) and saves; returns once
    /// the save has a result for every change.
    func choose(_ title: String, for field: SettingsChoice, in tab: RoomSettingsTabController) async throws {
        await act {
            switch field {
            case .joinRule: tab.editJoinRule()
            case .history: tab.editHistory()
            }
        }
        guard let sheet = tab.editSheet else {
            throw CapabilityFailure.noForm("the \(field) sheet")
        }
        guard let choice = sheet.view.descendants(of: FormChoiceRow.self).first(where: { $0.label.stringValue == title }) else {
            throw CapabilityFailure.noForm("the \(field) sheet's \(title)")
        }
        await act { Self.press(choice.radio) }
        guard let save = sheet.sheet?.buttons.last else {
            throw CapabilityFailure.noForm("the \(field) sheet's Save Changes")
        }
        await act { Self.press(save) }
        try await settle("the \(field) saved") {
            if case .saved = tab.model.state { true } else { false }
        }
    }

    // MARK: Membership

    /// Leaves the shown room through Room › Leave, confirming the question; returns once the window no longer shows it.
    func leaveShownRoom() async throws {
        let window = try window
        let session = try session
        await act { window.perform(.leaveRoom) }
        try await settle("the left room no longer shown") { session.shownRoom == nil }
    }

    /// Opens the invite to `room` from the room list; returns once the standing bar offers Accept and Decline.
    func openInvite(_ room: RoomId) async throws -> RoomStandingBar {
        let window = try window
        let session = try session
        try await settle("the invite in the list") { session.listModel.content.items.contains { $0.id == room } }
        await act { session.open(room, origin: .keyboard) }
        try await settle("the invite's standing bar") {
            if session.shownRoom == room, case .bar(let content) = window.pane.standing { content.buttons.isSuperset(of: [.accept, .decline]) } else { false }
        }
        guard let bar = window.pane.standingBar else {
            throw CapabilityFailure.noForm("the standing bar")
        }
        return bar
    }

    /// Invites `people` to the shown room through its details' Invite People (Add People): typed into the people field,
    /// then Add; returns the sheet once every person has a result.
    func invite(_ people: [UserId]) async throws -> InviteSheetController {
        let window = try window
        await act { window.openConversationDetails() }
        try await settle("the details sheet") { window.details.sheet != nil }
        guard let details = window.details.sheet else {
            throw CapabilityFailure.noForm("the details sheet")
        }
        await act { details.handle(.invitePeople) }
        try await settle("Add People") { window.shownForm(InviteSheetController.self) != nil }
        guard let sheet = window.shownForm(InviteSheetController.self), let picker = sheet.picker else {
            throw CapabilityFailure.noForm("Add People's people field")
        }
        await act {
            picker.field.text = people.map(\.rawValue).joined(separator: ", ")
            sheet.add()
        }
        try await settle("every invite answered") {
            if case .finished = sheet.model.state { true } else { false }
        }
        return sheet
    }

    // MARK: Directory

    /// Opens File › Join Room, the directory in the conversation card (A91), once it listed the server's rooms.
    func openDirectory() async throws -> DirectoriesPageController {
        let window = try window
        await act { window.perform(.joinRoom) }
        try await settle("the directory listing") {
            window.directoryPage.map { $0.model.state.query != nil && $0.model.state.activity == .idle } == true
        }
        guard let page = window.directoryPage else {
            throw CapabilityFailure.noForm("the directory")
        }
        return page
    }

    /// Types `text` into the directory's Rooms field and presses Return; returns once the search answered.
    func search(_ text: String, in page: DirectoriesPageController) async throws {
        let box = page.roomsField
        await act {
            Self.type(text, into: box)
            box.onReturn?()
        }
        try await settle("the directory's search for \(text)") { page.model.state.query?.text == text && page.model.state.activity == .idle }
    }

    /// Types `address` into the directory's Rooms field and presses Return, which opens the room it names.
    func openAddress(_ address: String, in page: DirectoriesPageController) async {
        await act {
            Self.type(address, into: page.roomsField)
            page.roomsField.onReturn?()
        }
    }

    /// Clicks the directory's row of the room named `name`, which previews a room the account is not in.
    func pressRow(ofRoomNamed name: String, in page: DirectoriesPageController) async throws {
        var pressed = false
        await act { pressed = page.pressRow(named: name) }
        guard pressed else {
            throw CapabilityFailure.noForm("the directory's row of \(name)")
        }
    }

    /// Presses the button titled `title` on the row of the room named `name` that `page` draws now.
    func pressRowButton(_ title: String, ofRoomNamed name: String, in page: NSViewController) async throws {
        await act { page.view.layoutSubtreeIfNeeded() }
        let rows = page.view.descendants(of: RoomRowView.self).filter { ($0.accessibilityLabel() ?? "").hasPrefix("\(name), ") }
        guard rows.count == 1, let button = rows[0].descendants(of: NSButton.self).first(where: { $0.title == title }) else {
            throw CapabilityFailure.noForm("one row of \(name) with \(title) (\(rows.map(\.trailingTitles)))")
        }
        await act { Self.press(button) }
    }

    /// Opens the preview of the room named `name` from its row and returns it, in the conversation card, once it
    /// offers its action (B-88: an unjoined row previews; Join and Ask to Join are the preview's).
    func preview(ofRoomNamed name: String, in page: NSViewController) async throws -> RoomPreviewPageController {
        if let directory = page as? DirectoriesPageController {
            try await pressRow(ofRoomNamed: name, in: directory)
        } else {
            try await pressRowButton(FormsCopy.view, ofRoomNamed: name, in: page)
        }
        let window = try window
        try await settle("the preview of \(name) with its action") {
            window.roomPreviewPage.map { preview in
                preview.view.layoutSubtreeIfNeeded()
                return !preview.actionButton.isHidden
            } == true
        }
        guard let preview = window.roomPreviewPage else {
            throw CapabilityFailure.noForm("the preview of \(name)")
        }
        return preview
    }

    // MARK: Spaces

    /// Chooses `space`'s tile in the spaces rail, once the rail shows it; the list then shows the space's rooms.
    func chooseSpace(_ space: RoomId) async throws {
        let session = try session
        try await settle("the space's tile in the rail") { session.rail.displayed.contains { $0.id == space } }
        await act { session.rail.click(space) }
        try await settle("the space chosen") { session.rail.chosen == space }
    }

    /// Opens `space`'s Space Details… and its Browse Conversations; returns the space browser once it listed the
    /// space's rooms.
    func browse(_ space: RoomId) async throws -> SpaceBrowserPageController {
        let window = try window
        await act { window.showSpaceDetails(space) }
        try await settle("the space's details sheet") { window.details.sheet != nil && window.details.room == space }
        guard let details = window.details.sheet else {
            throw CapabilityFailure.noForm("the space's details sheet")
        }
        await act { details.handle(.browseConversations) }
        try await settle("the space browser's rooms") {
            window.spaceBrowserPage.map { !$0.model.state.children.isEmpty && $0.model.state.activity == .idle } == true
        }
        guard let page = window.spaceBrowserPage else {
            throw CapabilityFailure.noForm("the space browser")
        }
        return page
    }

    // MARK: Reading

    /// The title the room list draws for `room`; nil while the list does not list it.
    func listTitle(of room: RoomId) throws -> String? {
        try session.listModel.content.items.first { $0.id == room }.map { RoomListText.title($0.title, locale: Locale(identifier: "en_US_POSIX")) }
    }

    // MARK: Input

    /// Types `text` into `box` as the keyboard does: its field holds it, and its edit is reported.
    static func type(_ text: String, into box: FormTextBox) {
        box.text = text
        box.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: box.field))
    }

    /// Presses `button` as a click does (`performClick`: its action sent to its target with the button as the sender). A
    /// hidden or disabled button cannot be pressed.
    static func press(_ button: NSButton) {
        guard !button.isHidden, button.isEnabled else {
            Issue.record("the button \(button.title) cannot be pressed")
            return
        }
        button.performClick(nil)
    }
}

/// What a test types into New Group or Room (Create Space).
struct NewRoomTyping {
    /// Step 1's name.
    var name: String
    /// Step 1's topic.
    var topic = ""
    /// Step 2's address, which chooses Anyone; nil keeps Only Invited People.
    var address: String?
    /// Step 3's people.
    var people: [UserId] = []
    /// Whether Create Space opened the sheet.
    var isSpace = false
}

/// A text field of a room's settings that has a sheet of its own.
enum SettingsField: CustomStringConvertible {
    /// Name and Photo.
    case name
    /// Edit Topic.
    case topic

    /// The sheet's subject.
    var description: String {
        switch self {
        case .name: "name"
        case .topic: "topic"
        }
    }
}

/// A setting of a room that is chosen from a list in a sheet of its own.
enum SettingsChoice: CustomStringConvertible {
    /// Who Can Join.
    case joinRule
    /// Who Can Read History.
    case history

    /// The sheet's subject.
    var description: String {
        switch self {
        case .joinRule: "join rule"
        case .history: "history visibility"
        }
    }
}

extension MainWindowController {
    /// The form the window shows in its own window, when it is a `Form`.
    func shownForm<Form: NSViewController>(_ form: Form.Type) -> Form? {
        self.form?.window.contentViewController as? Form
    }
}

extension NSView {
    /// Every view of type `View` under this one, depth first in subview order.
    func descendants<View: NSView>(of type: View.Type) -> [View] {
        subviews.flatMap { child in [child as? View].compactMap(\.self) + child.descendants(of: type) }
    }
}

extension CapabilityFailure {
    /// The form or control a step needs is missing.
    static func noForm(_ what: String) -> CapabilityFailure {
        .rested("finding \(what)", report: "the window does not show it")
    }

    /// The window does not show what a step should have shown.
    static func notShown(_ what: String) -> CapabilityFailure {
        .rested("showing \(what)", report: "the window does not show it")
    }
}
