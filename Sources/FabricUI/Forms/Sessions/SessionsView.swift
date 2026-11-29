package import FabricPresentation
internal import FabricComponents
package import FabricAccount
internal import FabricAPI
package import FabricCore
package import Foundation
internal import SwiftUI
internal import AppKit

/// The sentences of Settings → Accounts → Sessions.
nonisolated package enum SessionsCopy {
    /// Title of the section.
    package static let title = "Devices"
    /// The rename button.
    package static let rename = "Rename…"
    /// The save button of a rename.
    package static let save = "Save"
    /// The sign-out button.
    package static let signOut = "Sign Out…"
    /// Marks an old session of this Mac offered for removal.
    package static let oldSession = "Old session of this Mac"
    /// The section of the old sessions of this Mac, under the devices (C-333).
    package static let oldSessionsTitle = "Old sessions of this Mac"
    /// What the old sessions' section is about.
    package static let oldSessionsDescription = "This Mac signed in with these sessions before. Remove them so their keys no longer reach new messages."
    /// Signs an old session of this Mac out.
    package static let remove = "Remove…"
    /// Declines the offer of the old sessions of this Mac.
    package static let notNow = "Not Now"
    /// The confirmation's button.
    package static let confirmSignOut = "Sign Out"
    /// The cancel button.
    package static let cancel = "Cancel"
    /// The retry button.
    package static let retry = "Try Again"
    /// Label of the new-name field.
    package static let nameField = "Device name"
    /// Shown for a session without a name in the sign-out confirmation.
    package static let unnamed = "Unnamed device"
    /// The rename sheet's title (3.24.3).
    package static let renameTitle = "Rename Device"
    /// The rename sheet's help line: a device's name reaches others (`device_management.md`, security considerations).
    package static let renameHelp = "Device names are visible to people you talk to."
    /// Progress while the list loads, in the pane's own word for what it lists (N28L-22: "sessions" was the one word the
    /// Devices pane used nowhere else).
    package static let loading = "Loading devices…"
    /// The server answered with no device at all, not even this Mac's.
    package static let noSessions = "The server lists no devices for this account."
    /// Reads the list again.
    package static let refresh = "Refresh"
    /// Progress while a change is made.
    package static let working = "Working…"
    /// The account page's link that signs another device out (`org.matrix.device_delete`).
    package static let signOutOnPage = "Sign Out…"
    /// The account page's link that shows one device (`org.matrix.device_view`).
    package static let showDevice = "Show Device…"
    /// The account page's link that lists the devices (`org.matrix.devices_list`).
    package static let showDevices = "Show Devices…"
    /// Under the list on an OAuth server whose page lists no device action.
    package static let useManageAccount = "To sign out this device, use Manage Account… in Account information."
    /// Under the list on an OAuth server without an account page.
    package static let serverSignsOutNoDevices = "Your server doesn't let apps sign out other devices."
    /// A sign-out past its limit, still going.
    package static let signOutStillWaiting = "Your server hasn't answered yet. Fabric keeps waiting for it."
    /// Stops a sign-out past its limit.
    package static let stopSignOut = "Stop Sign-Out"
    /// The server took a sign-out but its device list still names the session.
    package static let stillListed = "Your server accepted the sign-out but still lists the session. It may take a moment to go; look again later."

    /// What VoiceOver reads for the account page's link of `action` at `host`, the website it opens (DESIGN 3.24.3).
    package static func pageLinkSpoken(_ action: DevicePageAction, host: String) -> String {
        switch action {
        case .signOut: "Sign Out on \(host)"
        case .showDevice: "Show on \(host)"
        case .showDevices: "Show Devices on \(host)"
        }
    }

    /// The help line under the devices for the account page's link: where it leads.
    package static func pageLinkHelp(host: String) -> String {
        "Opens your account page on \(host) in your browser."
    }

    /// The title of the account page's link for `action`.
    package static func pageLink(_ action: DevicePageAction) -> String {
        switch action {
        case .signOut: signOutOnPage
        case .showDevice: showDevice
        case .showDevices: showDevices
        }
    }

    /// What signing out names: the device by its name and ID, as its row shows them, so the person confirms the device
    /// they meant; a count when there are several.
    package static func signOutWarning(_ devices: [DeviceId], in sessions: [DeviceSession]) -> String {
        guard devices.count == 1, let device = devices.first else {
            return "\(devices.count) sessions will be signed out and their keys will no longer reach new messages."
        }
        let name = sessions.first { $0.id == device }?.name?.revealForDisplay() ?? unnamed
        return "“\(name)” (\(device.rawValue)) will be signed out and its keys will no longer reach new messages."
    }

    /// The default-safe confirmation for the selected legacy session.
    static func signOutQuestion(_ devices: [DeviceId], in sessions: [DeviceSession]) -> PromptQuestion {
        PromptQuestion(title: "Sign out this device?", detail: signOutWarning(devices, in: sessions),
                       confirm: confirmSignOut, cancel: cancel, destructive: true, defaultButton: .cancel)
    }

    /// What an action ended with.
    package static func notice(_ notice: SessionsNotice) -> String {
        switch notice {
        case .renamed: "Renamed."
        case .renamedNotReadBack: "Renamed, but Fabric couldn't read the new name back. Reading the list again."
        case .signedOut(let count): count == 1 ? "Signed out 1 session." : "Signed out \(count) sessions."
        case .oldSessionsKept: "The old sessions of this Mac will not be offered for removal again."
        case .failed(let failure): AuthCopy.connection(failure)
        case .cancelled: "Cancelled. Nothing was changed."
        case .timedOut: "That is taking longer than expected. It may still go through; look again in a moment."
        case .needsFullAccount(let action): GuestCopy.needsFullAccount(action)
        case .signOutNotOffered(.unavailable(.noAccountManagementPage)): serverSignsOutNoDevices
        case .signOutNotOffered: useManageAccount
        case .stillListed: stillListed
        case .signOutStillWaiting: signOutStillWaiting
        case .signOutStopping: "Stopping the sign-out…"
        case .signOutStopped: "The sign-out was stopped before it reached your server. Nothing was changed."
        case .signOutUnanswered: "Fabric stopped waiting, but your server may still sign the session out. Look again in a moment."
        }
    }
}

/// An account's Devices tab (DESIGN.md 3.24.3): the devices in a list card, This Mac first, the chosen row in the
/// system's selected-content fill; under the card Rename… and the chosen device's sign-out, as the server allows it.
///
/// ```swift
/// SessionsView(model: sessions, open: { url in NSWorkspace.shared.open(url) })
/// ```
struct SessionsView: View {
    /// The model whose state is shown.
    let model: SessionsModel
    /// Opens the server's account page.
    let open: (URL) -> Void
    /// Presents the C68 question above this pane.
    let confirm: PresentSettingsConfirmation
    /// The producer appears only when its account's issuer offers it.
    let signInCode: SignInCodePresentation?
    /// The person requested a result for this Devices pane.
    @State private var codeRequested = false
    /// A first authentication that was cancelled opens no sheet; a cancelled renewal returns to the result.
    @State private var codeHadResult = false
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast
    /// The name being typed.
    @State private var newName = ""
    /// Whether the rename sheet's Save was pressed and its answer is awaited.
    @State private var renameSent = false
    /// Why the last Save in the rename sheet did not rename the device.
    @State private var renameFailure: String?
    /// The devices list and the optional code producer for the account shown.
    init(
        model: SessionsModel, open: @escaping (URL) -> Void,
        confirm: @escaping PresentSettingsConfirmation = { _, answer in answer(false) }, signInCode: SignInCodePresentation? = nil
    ) {
        self.model = model
        self.open = open
        self.confirm = confirm
        self.signInCode = signInCode
    }

    /// The tab.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PrefsSection(SessionsCopy.title) {
                content
                if let notice = model.state.notice, notice != .signOutStillWaiting {
                    PrefsText(SessionsCopy.notice(notice), role: .prefsHelp, colour: .fixed(.metaText)).padding(.top, 8)
                }
            }
            oldSessions
        }
        .onAppear { model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refresh() }
        .sheet(isPresented: Binding(get: { model.renameSheetDevice.value != nil }, set: { if !$0 { closeRename() } })) {
            RenameDeviceSheet(
                name: $newName, busy: renameSent || model.state.activity != .idle, failure: renameFailure,
                save: { if let device = model.renameSheetDevice.value { sendRename(device) } }, close: { closeRename() })
        }
        .sheet(isPresented: codeSheetPresented) {
            if let signInCode {
                SignInCodeSheet(signInCode, close: closeCode)
            }
        }
        .onDisappear {
            closeRename()
            closeCode()
        }
        .onChange(of: codeActivity) { _, activity in
            if activity.hasCodeResult {
                codeHadResult = true
            } else if activity == .idle, !codeHadResult {
                codeRequested = false
            }
        }
        .onChange(of: model.renameSheetDevice.value) { _, device in
            guard let device, case .listed(let sessions) = model.state.listing else { return }
            newName = sessions.first { $0.id == device }?.name?.revealForDisplay() ?? ""
            renameFailure = nil
        }
        .onChange(of: model.state.activity) { _, activity in
            guard renameSent, activity == .idle else {
                return
            }
            renameSent = false
            if model.state.notice == .renamed {
                closeRename()
            } else {
                renameFailure = model.state.notice.map(SessionsCopy.notice)
            }
        }
    }

    /// Tracks the current request through authentication, issue, renewal and expiry.
    private var codeActivity: LoginTokenActivity { signInCode?.model.state.activity ?? .idle }

    /// A result sheet takes its turn after the account's existing authentication presenter.
    private var codeSheetPresented: Binding<Bool> {
        Binding(get: {
            codeRequested && (codeActivity.hasCodeResult || (codeHadResult && codeActivity == .idle))
        }, set: { shown in
            if !shown, codeActivity != .authenticating {
                closeCode()
            }
        })
    }

    /// The Devices action requests a code from the eligible account.
    private func requestCode() {
        guard let signInCode, signInCode.model.offered else { return }
        codeRequested = true
        codeHadResult = codeActivity.hasCodeResult
        signInCode.model.generate()
    }

    /// Clears the token after Done, Escape, leaving Devices or changing accounts.
    private func closeCode() {
        guard codeRequested else { return }
        codeRequested = false
        codeHadResult = false
        signInCode?.model.dismiss()
    }

    /// The card, its buttons, or the state that stands in for them.
    @ViewBuilder private var content: some View {
        switch (model.state.activity, model.state.listing) {
        case (_, .loading):
            devicesFrame {
                DeviceListFrame<EmptyView>.skeleton(deviceColour(.skeleton))
                DeviceListFrame<EmptyView>.separator(deviceColour(.hairline))
                DeviceListFrame<EmptyView>.skeleton(deviceColour(.skeleton))
            }
            .accessibilityHidden(true)
            PrefsStatusLine(SessionsCopy.loading)
        case (_, .failed(let notice)):
            devicesFrame {
                DeviceListFrame<EmptyView>.refusal {
                    PrefsStatusLine(AuthCopy.connection(notice), button: PrefsButton(SessionsCopy.retry) { model.load() })
                        .padding(.horizontal, SettingsListCardMetrics.rowInset)
                }
            }
        case (.confirmingSignOut, .listed(let sessions)):
            card(sessions.filter { !$0.isOldSessionOfThisMac }, among: sessions).disabled(true)
            buttons(sessions, old: false).padding(.top, PrefsListCard<EmptyView>.addGap).disabled(true)
        case (.signingOut, .listed(let sessions)) where model.state.notice == .signOutStillWaiting:
            card(sessions.filter { !$0.isOldSessionOfThisMac }, among: sessions).disabled(true)
            PrefsStatusLine(SessionsCopy.signOutStillWaiting, button: PrefsButton(SessionsCopy.stopSignOut) { model.stopSignOut() }).padding(.top, 8)
        case (.signingOut, .listed(let sessions)), (.renaming, .listed(let sessions)), (.decliningOldSessions, .listed(let sessions)):
            card(sessions.filter { !$0.isOldSessionOfThisMac }, among: sessions).disabled(true)
            PrefsStatusLine(SessionsCopy.working).padding(.top, 8)
        case (.idle, .listed(let sessions)):
            card(sessions.filter { !$0.isOldSessionOfThisMac }, among: sessions)
            buttons(sessions, old: false).padding(.top, PrefsListCard<EmptyView>.addGap)
            if signInCode?.model.offered == true {
                SettingsActionGroup {
                    Button(SignInCodeWords.open, action: requestCode).buttonStyle(PrefsButtonStyle()).fixedSize()
                        .accessibilityLabel(SignInCodeWords.open)
                }
                .disabled(codeActivity == .authenticating)
                .padding(.top, PrefsListCard<EmptyView>.addGap)
            }
        }
    }

    /// What the devices' card shows instead of rows for a finished read of `sessions`: the empty well's sentence and its
    /// Refresh when the server lists none (C-332), nil when there are rows.
    package static func emptyCard(for sessions: [DeviceSession]) -> (sentence: String, action: String)? {
        sessions.isEmpty ? (SessionsCopy.noSessions, SessionsCopy.refresh) : nil
    }

    /// The devices' card of `sessions`, the rows of one section out of `all` the list holds: a focusable list whose ↑ and ↓
    /// choose the device above or below in the whole list, so the keyboard reaches each device's sign-out as the pointer
    /// does, from one section into the next.
    private func card(_ sessions: [DeviceSession], among all: [DeviceSession]) -> some View {
        let ids = all.map(\.id)
        let current = DeviceChoice.current(model.chosenDevice.value, in: ids)
        return Group {
            if let empty = Self.emptyCard(for: all) {
                // A finished read with no session says so and offers to read again; loading has its own look (C-332).
                PrefsEmptyWell(empty.sentence)
                PrefsButtonRow([PrefsButton(empty.action) { model.load() }]).padding(.top, PrefsListCard<EmptyView>.addGap)
            } else {
                devicesFrame {
                    ForEach(sessions.indices, id: \.self) { index in
                        let session = sessions[index]
                        row(session, chosen: session.id == current)
                        if index + 1 < sessions.count {
                            DeviceListFrame<EmptyView>.separator(
                                deviceColour(.hairline), bySelection: session.id == current || sessions[index + 1].id == current)
                        }
                    }
                }
            }
        }
        .focusable()
        .onMoveCommand { direction in
            switch direction {
            case .up: model.chosenDevice.value = DeviceChoice.moved(from: current, in: ids, by: -1)
            case .down: model.chosenDevice.value = DeviceChoice.moved(from: current, in: ids, by: 1)
            default: break
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(SessionsCopy.title)
    }

    /// Draws the current read state in the shared device list card.
    private func devicesFrame<Content: View>(@ViewBuilder rows: () -> Content) -> some View {
        DeviceListFrame(fill: deviceColour(.cardBackground), border: deviceColour(.hairline), content: rows)
    }

    /// Resolves an ink for the Devices card in the current contrast.
    private func deviceColour(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }

    /// One device as 3.14.13 draws it (`DeviceRowLabel`): its tile, its name over "This Mac" or when it was last seen,
    /// and the seal for a device the account cross-signed, in a row of 52 pt; the chosen row filled, the row under the
    /// pointer in `rowHover` with the pointing hand (`PrefsCardRow`).
    private func row(_ session: DeviceSession, chosen isChosen: Bool) -> some View {
        let content = DeviceRowContent(session, verified: session.isVerified, now: model.now)
        return DeviceRowLabel(content, selected: isChosen)
            .prefsCardRow(chosen: isChosen, variant: .securityDevice)
            .onTapGesture { model.chosenDevice.value = session.id }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(content.isVerified ? "\(content.spokenName), \(content.detail), verified" : "\(content.spokenName), \(content.detail)")
            .accessibilityAddTraits(isChosen ? [.isSelected, .isButton] : .isButton)
            .accessibilityAction { model.chosenDevice.value = session.id }
    }

    /// The buttons under the card of the chosen device, when it is in that card (`old` for the old sessions' section):
    /// Rename… and its sign-out for a device of the account, Remove… and Not Now for an old session of this Mac, which the
    /// server may no longer list, so it is never renamed (C-333). Under the buttons, the line that says where the
    /// sign-out leads or why there is none (DESIGN 3.24.3; C-328, C-329).
    @ViewBuilder private func buttons(_ sessions: [DeviceSession], old: Bool) -> some View {
        if let session = sessions.first(where: { $0.id == DeviceChoice.current(model.chosenDevice.value, in: sessions.map(\.id)) }),
            session.isOldSessionOfThisMac == old
        {
            VStack(alignment: .leading, spacing: PrefsStatusLine.buttonGap) {
                HStack(spacing: PrefsButtonRow.spacing) {
                    if !old {
                        Button(SessionsCopy.rename) {
                            model.renameSheetDevice.value = session.id
                        }
                        .buttonStyle(PrefsButtonStyle()).fixedSize().accessibilityLabel(SessionsCopy.rename)
                    }
                    if !session.isCurrent {
                        signOut(session)
                    }
                    if old {
                        Button(SessionsCopy.notNow) { model.declineOldSessions() }.buttonStyle(PrefsButtonStyle()).fixedSize().accessibilityLabel(SessionsCopy.notNow)
                    }
                }
                if !session.isCurrent, let line = Self.signOutLine(model.signOutRoute(for: session.id)) {
                    PrefsText(line, role: .prefsHelp, colour: .fixed(.metaText))
                }
            }
        }
    }

    /// The line under the buttons for a sign-out that leads to `route`: the website the account page's link opens, or why
    /// no sign-out is offered; nil for Fabric's own sign-out and while the server's kind is not known.
    package static func signOutLine(_ route: DeviceSignOutRoute) -> String? {
        switch route {
        case .accountPage(let link): SessionsCopy.pageLinkHelp(host: link.url.host() ?? link.url.absoluteString)
        case .unavailable: SessionsCopy.notice(.signOutNotOffered(route))
        case .native, .unknown: nil
        }
    }

    /// The chosen device's sign-out: native on a legacy server (Remove… for an old session of this Mac), the account
    /// page's link on OAuth, carrying `arrow.up.forward.app` and read with the website's name, or nothing.
    @ViewBuilder private func signOut(_ session: DeviceSession) -> some View {
        let title = session.isOldSessionOfThisMac ? SessionsCopy.remove : SessionsCopy.signOut
        switch model.signOutRoute(for: session.id) {
        case .native:
            Button(title) { askToSignOut(session.id) }.buttonStyle(PrefsButtonStyle()).firstClick(.others).fixedSize().accessibilityLabel(title)
                .gated(model.availability(of: .removeOtherDevices), .removeOtherDevices)
        case .accountPage(let link):
            let host = link.url.host() ?? link.url.absoluteString
            Button {
                open(link.url)
            } label: {
                HStack(spacing: SettingsRowGlyphMetrics.gap) {
                    Text(SessionsCopy.pageLink(link.action))
                    Image(nsImage: FabricSymbol.image(SymbolUse(.arrowUpForwardApp, Self.websiteGlyphSize)) ?? NSImage())
                        .renderingMode(.template)
                }
            }
            .buttonStyle(PrefsButtonStyle()).fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(SessionsCopy.pageLinkSpoken(link.action, host: host))
            .gated(model.availability(of: .removeOtherDevices), .removeOtherDevices)
        case .unknown:
            Button(title) {}.buttonStyle(PrefsButtonStyle()).fixedSize().disabled(true).accessibilityLabel(title)
        case .unavailable:
            EmptyView()
        }
    }

    /// The point size of the account page link's website glyph, the size of the button's title.
    static let websiteGlyphSize = SettingsRowGlyphMetrics.size

    /// The old sessions of this Mac in a section of their own under the devices (C-333): a card of their rows, and under
    /// it Remove… and Not Now for the chosen one. Nothing while the list holds none.
    @ViewBuilder private var oldSessions: some View {
        if case .listed(let sessions) = model.state.listing, sessions.contains(where: \.isOldSessionOfThisMac) {
            PrefsSection(SessionsCopy.oldSessionsTitle, description: SessionsCopy.oldSessionsDescription) {
                card(sessions.filter(\.isOldSessionOfThisMac), among: sessions)
                if model.state.activity == .idle {
                    buttons(sessions, old: true).padding(.top, PrefsListCard<EmptyView>.addGap)
                }
            }
            .disabled(model.state.activity != .idle)
        }
    }

    /// Opens the confirmation for the same device as the keyboard route.
    private func askToSignOut(_ device: DeviceId) {
        model.askToSignOut(device, confirm: confirm)
    }

    /// Sends the typed name and keeps the sheet busy until the server answers.
    private func sendRename(_ device: DeviceId) {
        renameFailure = nil
        renameSent = true
        model.rename(device, to: newName)
        if model.state.activity == .idle {
            renameSent = false
            renameFailure = model.state.notice.map(SessionsCopy.notice)
        }
    }

    /// Closes the rename sheet; a name not saved is dropped with it.
    private func closeRename() {
        model.renameSheetDevice.value = nil
        renameSent = false
        renameFailure = nil
    }
}

/// Which request states belong in the code result shell.
extension LoginTokenActivity {
    /// Authentication uses the account's existing stage presenter.
    fileprivate var hasCodeResult: Bool {
        switch self {
        case .showing, .expired, .rateLimited, .failed: true
        case .idle, .authenticating: false
        }
    }
}

/// Adapts the selected Devices row to the Settings shortcut dispatcher.
extension SessionsModel {
    /// Opens the current device's confirmation when the model accepts the request.
    package func askToSignOut(_ device: DeviceId, confirm: PresentSettingsConfirmation) {
        requestSignOut(of: [device])
        guard case .confirmingSignOut(let devices) = state.activity, case .listed(let sessions) = state.listing else { return }
        confirm(SessionsCopy.signOutQuestion(devices, in: sessions)) { confirmed in
            if confirmed { self.confirmSignOut() } else { self.cancelSignOut() }
        }
    }

    /// The enabled Devices control, using the same selected row and confirmation as the pane.
    package func shortcutAction(
        _ shortcut: SessionSettingsShortcut, open: @escaping (URL) -> Void, confirm: @escaping PresentSettingsConfirmation
    ) -> (() -> Void)? {
        switch (shortcut, state.activity, state.listing) {
        case (.retry, _, .failed): return { [weak self] in self?.load() }
        case (.stopSignOut, .signingOut, .listed) where state.notice == .signOutStillWaiting:
            return { [weak self] in self?.stopSignOut() }
        case (_, .idle, .listed(let sessions)):
            return selectedDeviceShortcut(shortcut, in: sessions, open: open, confirm: confirm)
        default:
            return nil
        }
    }

    /// Resolves a control that acts on the selected row of an idle Devices card.
    private func selectedDeviceShortcut(
        _ shortcut: SessionSettingsShortcut, in sessions: [DeviceSession], open: @escaping (URL) -> Void, confirm: @escaping PresentSettingsConfirmation
    ) -> (() -> Void)? {
        let ids = sessions.map(\.id)
        let current = DeviceChoice.current(chosenDevice.value, in: ids)
        guard let session = sessions.first(where: { $0.id == current }) else { return nil }
        switch shortcut {
        case .previous, .next:
            let step = if case .previous = shortcut { -1 } else { 1 }
            return { [weak self] in self?.chosenDevice.value = DeviceChoice.moved(from: current, in: ids, by: step) }
        case .rename:
            guard renameSheetDevice.value == nil else { return nil }
            return { [weak self] in self?.renameSheetDevice.value = session.id }
        case .signOut:
            guard !session.isCurrent, availability(of: .removeOtherDevices) == .offered else { return nil }
            switch signOutRoute(for: session.id) {
            case .native: return { [weak self] in self?.askToSignOut(session.id, confirm: confirm) }
            case .accountPage(let link): return { open(link.url) }
            case .unknown, .unavailable: return nil
            }
        case .skipOld:
            guard case .oldSessionOfThisMac = session.origin else { return nil }
            return { [weak self] in self?.declineOldSessions() }
        default:
            return nil
        }
    }
}

/// Rename Device (3.24.3): a [C67] sheet with the name's field, focused and holding the device's name, the help line that
/// device names are visible to people you talk to, Cancel and Save. Save sends the name and the sheet stays, busy, until
/// the server answered: it closes once the name is saved and says why under the field when it was not, keeping what was
/// typed; while the pane runs anything else Save waits, never dropping the name (second audit S11).
struct RenameDeviceSheet: View {
    /// The name typed.
    @Binding var name: String
    /// Whether a rename or another device action runs.
    let busy: Bool
    /// Why the last Save did not rename the device.
    let failure: String?
    /// Save.
    let save: () -> Void
    /// Cancel and the close button.
    let close: () -> Void
    /// Whether the field has the focus, as the field says.
    @State private var focused = false

    /// The sheet.
    var body: some View {
        FormSheet(SessionsCopy.renameTitle, close: close, shortcuts: [
            SheetShortcutAction(SearchCallFileShortcuts.cancelDeviceRename, perform: close),
            SheetShortcutAction(SearchCallFileShortcuts.saveDeviceName, enabled: canSave, perform: save),
        ]) {
            LabeledSheetField(SessionsCopy.nameField) {
                PrefsTextField(
                    label: SessionsCopy.nameField, placeholder: SessionsCopy.nameField, text: $name, focused: $focused, takesFocus: true,
                    submit: { if canSave { save() } }, exit: close)
                .prefsField(focused: focused)
            }
            PrefsText(SessionsCopy.renameHelp, role: .prefsHelp, colour: .fixed(.metaText))
            if let failure {
                PrefsErrorLine(failure)
            }
        } footer: {
            if busy {
                SlackSpinner()
            }
            Button(SessionsCopy.cancel) { close() }.buttonStyle(PrefsButtonStyle()).fixedSize().keyboardShortcut(.cancelAction)
                .accessibilityLabel(SessionsCopy.cancel)
            Button(SessionsCopy.save) { save() }.buttonStyle(PrefsButtonStyle(.primary)).firstClick(.others).fixedSize()
                .keyboardShortcut(.defaultAction).accessibilityLabel(SessionsCopy.save).disabled(!canSave)
        }
    }

    /// Whether Save may send: a name is typed and nothing runs.
    private var canSave: Bool {
        !busy && !name.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

/// A Settings card row that takes selection and hover, using its own Settings row plate variant.
struct PrefsCardRow: ViewModifier {
    /// Whether the row is the chosen one.
    let chosen: Bool
    /// The measured plate for the list.
    let variant: SettingsRowPlate.Variant
    /// Whether the pointer is over the enabled row.
    @State private var hovered = false
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The kit paints behind the current row without changing its actions or hit area.
    func body(content: Content) -> some View {
        let state = SettingsRowPlate.State.pick(chosen: chosen, hovered: hovered)
        let palette = SettingsRowPlate.Palette(
            hover: FabricColor.color(.fixed(.rowHover), contrast: contrast),
            selected: FabricColor.color(.fixed(variant == .securityDevice ? .prefsNavSelected : .selectedCardTint), contrast: contrast))
        return content
            .background(SettingsRowPlateHost(variant: variant, state: state, palette: palette))
            .contentShape(Rectangle())
            .prefsPointer { hovered = $0 }
    }
}

/// Settings' list card rows take the pointer through `PrefsCardRow`.
extension View {
    /// This row on the plate a list card's row shows chosen, hovered or at rest, with the pointing hand (`PrefsCardRow`).
    func prefsCardRow(chosen: Bool, variant: SettingsRowPlate.Variant = .listCard) -> some View {
        modifier(PrefsCardRow(chosen: chosen, variant: variant))
    }
}

/// Which device the Devices card's arrow keys choose.
nonisolated package enum DeviceChoice {
    /// The device the card highlights and the buttons act on: the one chosen while it is still listed, else the first,
    /// so a chosen device that was signed out or renamed away from the list never leaves the card without a selection.
    package static func current(_ chosen: DeviceId?, in devices: [DeviceId]) -> DeviceId? {
        guard let chosen, devices.contains(chosen) else {
            return devices.first
        }
        return chosen
    }

    /// The device `step` rows from `current` among `devices`, kept inside the list; the first device when none is chosen.
    package static func moved(from current: DeviceId?, in devices: [DeviceId], by step: Int) -> DeviceId? {
        guard !devices.isEmpty else {
            return nil
        }
        guard let current, let index = devices.firstIndex(of: current) else {
            return devices.first
        }
        return devices[min(max(index + step, 0), devices.count - 1)]
    }
}

/// Where a session of the Devices tab is drawn.
extension DeviceSession {
    /// Whether it is an old session of this Mac, which the tab draws in its own section, never among the account's
    /// devices (C-333).
    fileprivate var isOldSessionOfThisMac: Bool {
        if case .oldSessionOfThisMac = origin { true } else { false }
    }
}
