import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSearch
import FabricSync
import FabricTestTime
import FabricUI
import Foundation

/// The window's search, people, profile and Settings surfaces, driven as a user drives them (PLAN W15.2): the toolbar's
/// search field typed into and Return pressed, File › New Group or Room's People step typed into, a person's profile
/// opened as a user link opens it, Settings opened on the account's Account Information. Every surface is the one the
/// composition built; the helpers only type, press and read.
///
/// The forms Settings and File › New Group or Room open are windows of their own, which an offscreen composition never
/// puts on screen, so no display cycle of theirs runs by itself: `drawForm()` runs the constraint and layout pass AppKit
/// runs before each display of a form's window, in which the form applies its model.
extension CapabilityApp {
    // MARK: Search

    /// Types `text` into the toolbar's search field after ⌘F, as keystrokes do, and presses Return on the query row,
    /// which opens the results card; returns once the card shows a page for `text`.
    func searchMessages(for text: String) async throws {
        let window = try window
        await act { window.perform(.search) }
        let field = window.searchField
        await act {
            field.field.stringValue = text
            field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field.field))
        }
        try await settle("the query row under the field") {
            field.driver.panel.content.rows.contains(.query(text))
        }
        await act {
            _ = field.control(field.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        }
        try await settle("the results card for \(text)") {
            guard let search = window.search, search.isOpen, search.page.model.text.text == text else {
                return false
            }
            if case .shown = search.page.model.state { return true }
            return false
        }
    }

    /// Chooses the result of `event` in the results card, as a click on its row does (the row selected opens it beside
    /// the card), and returns the conversation's row of the event once the conversation shows it, as the table draws it
    /// (the row showing starts its jump flash).
    func openSearchResult(_ event: EventId) async throws -> TimelineRowView {
        let window = try window
        guard let search = window.search else {
            throw CapabilityFailure.rested("a search", report: "the window has no search")
        }
        await act { search.page.choose(event) }
        try await settle("the conversation of \(event.rawValue) beside the results, jumping to it") {
            window.timeline.searchJump?.event == event && TimelineItem.contains(row: .item(.event(event)), in: window.timeline.displayed)
        }
        return try rowView(of: event, in: .conversation)
    }

    /// The result cards from the composed results page.
    func searchResults() throws -> [SearchMessageResult] {
        guard let search = try window.search else {
            throw CapabilityFailure.rested("a search", report: "the window has no search")
        }
        return search.page.cards.map(\.result)
    }

    /// Starts the account's older-message search service through the lease, with the real account capability.
    func startServerResults(for text: String) async throws -> SearchModel {
        let session = try session
        let surface = session.surface
        let server: SearchServerSide =
            if case .offered = session.capabilities.availability(of: .serverSearch) {
                .available(ServerSearchSession(readers: surface.readers, source: surface.serverSearch, plaintext: DecryptedPayloadSearchSource()))
            } else {
                .localOnly
            }
        let model = SearchModel(session: surface.messageSearch.view(), server: server, support: session.serverSearchSupport,
                                census: ResourceCensus(activity: time.activity))
        await act { model.query(text, scope: .account) }
        try await settle("the first local page for server results") { Self.shownServerResults(of: model) != nil }
        return model
    }

    /// The page listed by the older-message search service.
    static func shownServerResults(of model: SearchModel) -> SearchResults? {
        if case .results(let results) = model.state { results } else { nil }
    }

    // MARK: Forms

    /// Runs the display pass of the form window the main window shows, if any: its constraint pass, in which the form
    /// applies its model, and its layout.
    func drawForm() throws {
        try window.form?.window.contentView?.layoutSubtreeIfNeeded()
    }

    /// File › New Group or Room: settles until its sheet shows and returns it with its model.
    func openNewGroup() async throws -> (sheet: CreateRoomSheetController, model: CreateRoomModel) {
        let window = try window
        await act { window.perform(.newRoom) }
        try await settle("the New Group or Room sheet") {
            if case .createRoom = window.form?.kind { window.form?.window.contentViewController is CreateRoomSheetController } else { false }
        }
        guard case .createRoom(let model)? = window.form?.kind, let sheet = window.form?.window.contentViewController as? CreateRoomSheetController else {
            throw CapabilityFailure.rested("the New Group or Room sheet", report: "no sheet")
        }
        return (sheet, model)
    }

    /// Types `text` into the People step's field of `sheet`, as keystrokes do.
    func typePeople(_ text: String, in sheet: CreateRoomSheetController) async throws {
        guard let field = sheet.picker?.field else {
            throw CapabilityFailure.rested("the People step", report: "the sheet shows step \(sheet.stepShown)")
        }
        await act {
            field.text = text
            field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field.input))
        }
    }

    /// Presses `key` in the People step's field of `sheet`.
    func pressInPeople(_ key: Selector, in sheet: CreateRoomSheetController) async throws {
        guard let field = sheet.picker?.field else {
            throw CapabilityFailure.rested("the People step", report: "the sheet shows step \(sheet.stepShown)")
        }
        await act {
            _ = field.control(field.input, textView: NSTextView(), doCommandBy: key)
        }
    }

    // MARK: Profiles

    /// Opens `user`'s person page in the profile panel, as a user link does, and settles until it names them as their
    /// profile lookup answered.
    func openProfile(of user: UserId) async throws -> ProfileContent {
        let window = try window
        let key = try session.surface.key
        await act { window.showProfile(user, of: key, click: nil) }
        try await settle("\(user.rawValue)'s person page with its lookup") {
            guard let content = window.details.panel?.content else {
                return false
            }
            return content.name != user.rawValue || !window.statistics.profilePhotos.isEmpty
        }
        guard let content = window.details.panel?.content else {
            throw CapabilityFailure.rested("the person page", report: "no panel")
        }
        return content
    }

    // MARK: Settings

    /// The shown account's on-demand presence reads in this process's lease (`PresenceReads`), which every read of the
    /// account's own presence goes through, whichever follower or surface asks.
    func presenceReads() async throws -> PresenceReads {
        let key = try session.surface.key
        guard let coordinator = composition.process?.runtime.coordinator, let runtime = await coordinator.runtime(of: key) else {
            throw CapabilityFailure.notSignedIn("the runtime does not own the account")
        }
        guard case .composed(let reads) = runtime.presenceReads else {
            throw CapabilityFailure.notSignedIn("the account's lease reads no presence")
        }
        return reads
    }

    /// Settings › the account's Account Information, as the account menu's Settings… opens it: settles until the pane
    /// draws its form and returns the form's model.
    func openAccountInformation() async throws -> AccountFormModel {
        let window = try window
        let key = try session.surface.key
        let pane = SettingsPane.account(key, tab: .accountInformation)
        await act { window.openSettings(pane) }
        try await settle("Account Information") {
            guard let panes = window.settings?.panes else {
                return false
            }
            _ = panes.view(for: pane)
            return panes.accountModels(key) != nil
        }
        guard let form = window.settings?.panes.accountModels(key)?.form else {
            throw CapabilityFailure.rested("Account Information", report: "no account models")
        }
        return form
    }

    /// Settings › Privacy & Security, as the app menu's Settings… opens it: settles until the pane shows the account's key
    /// sharing choice, read from the store, and returns the pane's model.
    func openPrivacyAndSecurity() async throws -> PrivacyPaneModel {
        let window = try window
        let key = try session.surface.key
        await act { window.openSettings(.privacyAndSecurity) }
        try await settle("Privacy & Security with its key sharing choice") {
            guard let panes = window.settings?.panes else {
                return false
            }
            _ = panes.view(for: .privacyAndSecurity)
            return panes.accountModels(key)?.privacy.facts.sharingPolicy != nil
        }
        guard let privacy = window.settings?.panes.accountModels(key)?.privacy else {
            throw CapabilityFailure.rested("Privacy & Security", report: "no account models")
        }
        return privacy
    }

    /// Carries out `action` on Privacy & Security, as its control does.
    func perform(_ action: PrivacyAction, on privacy: PrivacyPaneModel) async {
        await act { privacy.perform(action) }
    }

    /// Carries out `action` on `form`, as its control does.
    func perform(_ action: AccountFormAction, on form: AccountFormModel) async {
        await act { form.perform(action) }
    }

    // MARK: Timeline

    /// The header of the shown timeline's row of `event`, when the timeline draws one.
    func shownHeader(of event: EventId) throws -> EventHeader? {
        try window.timeline.displayed.lazy.compactMap { item -> EventHeader? in
            guard case .message(let message) = item.content, message.header.event == event else {
                return nil
            }
            return message.header
        }.first
    }
}
