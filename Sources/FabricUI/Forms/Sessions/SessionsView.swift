internal import FabricPresentation
package import FabricAccount
internal import FabricAPI
internal import FabricCore
internal import Foundation
internal import SwiftUI

/// The sentences of Settings → Accounts → Sessions.
nonisolated package enum SessionsCopy {
    /// Title of the section.
    package static let title = "Sessions"
    /// Marks the session this app runs as.
    package static let thisSession = "This Mac"
    /// Shown for a session without a name.
    package static let unnamed = "Unnamed session"
    /// The rename button.
    package static let rename = "Rename"
    /// The save button of a rename.
    package static let save = "Save"
    /// The sign-out button.
    package static let signOut = "Sign Out…"
    /// Marks an old session of this Mac offered for removal.
    package static let oldSession = "Old session of this Mac"
    /// Declines the offer of the old sessions of this Mac.
    package static let notNow = "Not Now"
    /// The confirmation's button.
    package static let confirmSignOut = "Sign Out Session"
    /// The cancel button.
    package static let cancel = "Cancel"
    /// The retry button.
    package static let retry = "Try Again"
    /// Label of the new-name field.
    package static let nameField = "Session name"
    /// Progress while the list loads.
    package static let loading = "Loading sessions…"
    /// Progress while a change is made.
    package static let working = "Working…"
    /// The account page's link that signs another device out (`org.matrix.device_delete`).
    package static let signOutOnPage = "Sign Out…"
    /// The account page's link that shows one device (`org.matrix.device_view`).
    package static let showDevice = "Show Device…"
    /// The account page's link that lists the devices (`org.matrix.devices_list`).
    package static let showDevices = "Show Devices…"
    /// Under the list on an OAuth server whose page lists no device action.
    package static let useManageAccount = "To sign out this device, use Manage Account… in Account Information."
    /// Under the list on an OAuth server without an account page.
    package static let serverSignsOutNoDevices = "Your server doesn't let apps sign out other devices."

    /// The title of the account page's link for `action`.
    package static func pageLink(_ action: DevicePageAction) -> String {
        switch action {
        case .signOut: signOutOnPage
        case .showDevice: showDevice
        case .showDevices: showDevices
        }
    }

    /// What signing out names.
    package static func signOutWarning(count: Int) -> String {
        count == 1 ? "This session will be signed out and its keys will no longer reach new messages." : "\(count) sessions will be signed out and their keys will no longer reach new messages."
    }

    /// What an action ended with.
    package static func notice(_ notice: SessionsNotice) -> String {
        switch notice {
        case .renamed: "Renamed."
        case .signedOut(let count): count == 1 ? "Signed out 1 session." : "Signed out \(count) sessions."
        case .oldSessionsKept: "The old sessions of this Mac will not be offered for removal again."
        case .failed(let failure): AuthCopy.connection(failure)
        case .cancelled: "Cancelled. Nothing was changed."
        case .timedOut: "That is taking longer than expected. It may still go through; look again in a moment."
        case .needsFullAccount(let action): GuestCopy.needsFullAccount(action)
        case .signOutNotOffered(.unavailable(.noAccountManagementPage)): serverSignsOutNoDevices
        case .signOutNotOffered: useManageAccount
        }
    }
}

/// Settings → Accounts → Sessions: the list with rename, and for another device its sign-out where the server allows it
/// (`SessionsModel.signOutRoute(for:)`): natively on a legacy server, the account page's link on an OAuth server, a
/// line where it allows neither. W14.9 redraws this pane (DESIGN 3.24.3).
///
/// ```swift
/// SessionsView(model: sessions, open: { NSWorkspace.shared.open($0) })
/// ```
struct SessionsView: View {
    /// The model whose state is shown.
    let model: SessionsModel
    /// Opens a link in the default browser.
    let open: (URL) -> Void
    /// The session being renamed and its new name.
    @State private var renaming: DeviceId?
    /// The new name.
    @State private var newName = ""

    /// The pane.
    var body: some View {
        Form {
            Section {
                content
                if let notice = model.state.notice {
                    NoticeRow(text: SessionsCopy.notice(notice))
                }
            } header: {
                Text(SessionsCopy.title)
            }
        }
        .formStyle(.grouped)
    }

    /// The list, the progress or the confirmation.
    @ViewBuilder private var content: some View {
        switch (model.state.activity, model.state.listing) {
        case (_, .loading):
            BusyRow(text: SessionsCopy.loading, cancelLabel: nil) {}
        case (_, .failed(let notice)):
            NoticeRow(text: AuthCopy.connection(notice))
            TextButton(title: SessionsCopy.retry) { model.load() }
        case (.confirmingSignOut(let devices), .listed):
            VStack(alignment: .leading, spacing: 8) {
                NoticeRow(text: SessionsCopy.signOutWarning(count: devices.count))
                HStack {
                    TextButton(title: SessionsCopy.cancel) { model.cancelSignOut() }
                    Spacer()
                    TextButton(title: SessionsCopy.confirmSignOut) { model.confirmSignOut() }
                }
            }
        case (.signingOut, .listed), (.renaming, .listed), (.decliningOldSessions, .listed):
            BusyRow(text: SessionsCopy.working, cancelLabel: nil) {}
        case (.idle, .listed(let sessions)):
            ForEach(sessions, id: \.id) { session in
                row(session)
            }
        }
    }

    /// Another device's sign-out as the server allows it.
    @ViewBuilder private func signOut(_ session: DeviceSession) -> some View {
        switch model.signOutRoute(for: session.id) {
        case .native:
            TextButton(title: SessionsCopy.signOut) { model.requestSignOut(of: [session.id]) }
                .gated(model.availability(of: .removeOtherDevices), .removeOtherDevices)
        case .accountPage(let link):
            TextButton(title: SessionsCopy.pageLink(link.action)) { open(link.url) }
                .gated(model.availability(of: .removeOtherDevices), .removeOtherDevices)
        case .unknown:
            TextButton(title: SessionsCopy.signOut) {}
                .disabled(true)
        case .unavailable:
            EmptyView()
        }
    }

    /// One session.
    private func row(_ session: DeviceSession) -> some View {
        HStack {
            VStack(alignment: .leading) {
                if renaming == session.id {
                    TextField(SessionsCopy.nameField, text: $newName)
                        .accessibilityLabel(SessionsCopy.nameField)
                        .onSubmit { commitRename(session.id) }
                } else {
                    Text(session.name?.revealForDisplay() ?? SessionsCopy.unnamed)
                }
                Text(caption(of: session))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if renaming == session.id {
                TextButton(title: SessionsCopy.save) { commitRename(session.id) }
            } else {
                TextButton(title: SessionsCopy.rename) {
                    newName = session.name?.revealForDisplay() ?? ""
                    renaming = session.id
                }
                if !session.isCurrent {
                    signOut(session)
                }
                if case .oldSessionOfThisMac = session.origin {
                    TextButton(title: SessionsCopy.notNow) { model.declineOldSessions() }
                }
            }
        }
    }

    /// The line under a session's name: this Mac, or the device ID (marked when it is an old session of this Mac).
    private func caption(of session: DeviceSession) -> String {
        if session.isCurrent {
            return SessionsCopy.thisSession
        }
        switch session.origin {
        case .listed: return session.id.rawValue
        case .oldSessionOfThisMac: return "\(session.id.rawValue) · \(SessionsCopy.oldSession)"
        }
    }

    /// Saves the new name.
    private func commitRename(_ device: DeviceId) {
        model.rename(device, to: newName)
        renaming = nil
    }
}
