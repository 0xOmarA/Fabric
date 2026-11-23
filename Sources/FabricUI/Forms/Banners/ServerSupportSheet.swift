package import AppKit
package import FabricAPI
package import FabricComponents
package import FabricCore
internal import FabricPresentation
package import FabricSync
internal import SwiftUI

/// The usable contact methods and safe page action resolved for a server's support document.
nonisolated package struct ServerSupportListing: Sendable, Equatable {
    /// The original eligible server contacts in document order.
    package let contacts: [SupportContact]
    /// The displayed page from the response, which may be visible as text only.
    package let page: String?
    /// The HTTPS page, when it can be opened.
    package let pageURL: URL?

    /// Resolves valid contacts and reserves an action only for a usable destination.
    package init(_ document: ServerSupport) {
        contacts = document.contacts.filter { $0.user != nil || $0.email.flatMap(Self.emailURL) != nil }
        page = document.page
        pageURL = document.page.flatMap { value in
            guard let address = URLComponents(string: value), address.scheme?.lowercased() == "https",
                let host = address.host, !host.isEmpty, address.user == nil, address.password == nil
            else {
                return nil
            }
            return address.url
        }
    }

    /// The restriction alert offers the sheet when there is something the person can contact.
    package var isOffered: Bool {
        !contacts.isEmpty || pageURL != nil
    }

    /// Makes an address-only mail link with no query or newline supplied by the document.
    package static func emailURL(_ value: String) -> URL? {
        guard !value.isEmpty, value.contains("@"), value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
            !value.contains("?"), !value.contains("#"), !value.contains("%")
        else {
            return nil
        }
        var address = URLComponents()
        address.scheme = "mailto"
        address.path = value
        return address.url
    }
}

/// What the account can publish from the last successful or failed support read.
nonisolated package enum ServerSupportDirectoryChange: Equatable, Sendable {
    /// A usable answer replaces the cache for this account.
    case known(ServerSupportListing)
    /// A 404 or an unusable answer clears the cache.
    case absent
    /// A temporary failure makes the offer unknown and keeps any offline copy.
    case unknown
}

/// The support sheet asks the selected account's directory and publishes the state the kit can display.
@Observable
@MainActor
package final class ServerSupportSheetModel {
    /// The present state and available contacts.
    package private(set) var phase: SupportDirectoryPhase = .waiting
    /// The displayed answer, including a known copy while offline.
    package private(set) var listing: ServerSupportListing?
    /// The selected server's public hostname.
    package let server: String
    /// The current account restriction modifies the available actions.
    package let restriction: AccountRestriction?
    /// Guests have no Message action in this sheet.
    package let isGuest: Bool
    /// The current task generation, invalidated when the sheet closes or retries.
    private var generation = 0
    /// The most recent successful read this launch for this account.
    private var cached: ServerSupportListing?
    /// The owning account reads and remembers its own public document.
    private let read: @MainActor () async throws(NetworkFailure) -> ServerSupport
    /// The app supplies the appropriate route for each selected contact.
    private let open: (URL) -> Void
    /// The app opens the direct chat or a new message addressed to this person.
    private let message: (UserId) -> Void
    /// Receives the current offer and any change to the account's cache.
    private let report: (ServerSupportDirectoryChange) -> Void
    /// The injected clock supplies the initial loading delay.
    private let time: TimeSource
    /// The active read and skeleton timer.
    private let tasks: ModelTasks

    /// Supplies the current account and routes without exposing them to the gallery component.
    package init(
        server: String, restriction: AccountRestriction?, isGuest: Bool, cached: ServerSupportListing?, time: TimeSource,
        read: @escaping @MainActor () async throws(NetworkFailure) -> ServerSupport,
        report: @escaping (ServerSupportDirectoryChange) -> Void, open: @escaping (URL) -> Void, message: @escaping (UserId) -> Void
    ) {
        self.server = server
        self.restriction = restriction
        self.isGuest = isGuest
        self.cached = cached
        self.time = time
        tasks = ModelTasks(census: ResourceCensus(activity: time.activity))
        self.read = read
        self.report = report
        self.open = open
        self.message = message
    }

    /// The sheet's standard C67 title.
    package var title: String { "Support for \(server)" }

    /// Starts another read and shows C38's placeholder only after 150 ms.
    package func refresh() {
        cancel()
        let ticket = generation
        let clock = OpenedClock.continuous(of: time)
        let deadline = clock.now.advanced(by: .milliseconds(150))
        let read = read
        phase = .waiting
        listing = nil
        tasks.spawn { [weak self] in
            do {
                try await clock.sleep(until: deadline)
                if let self, self.generation == ticket, self.phase == .waiting {
                    self.phase = .loading
                }
            } catch {}
        }
        tasks.spawn { [weak self] in
            do throws(NetworkFailure) {
                let document = try await read()
                self?.apply(.success(ServerSupportListing(document)), ticket: ticket)
            } catch {
                self?.apply(.failure(error), ticket: ticket)
            }
        }
    }

    /// Stops the read on dismissal or account removal.
    package func cancel() {
        generation &+= 1
        tasks.cancelAll()
    }

    /// Applies a result only to the current read.
    private func apply(_ result: Result<ServerSupportListing, NetworkFailure>, ticket: Int) {
        guard ticket == generation else {
            return
        }
        switch result {
        case .success(let answer):
            cached = answer.isOffered ? answer : nil
            report(answer.isOffered ? .known(answer) : .absent)
            listing = answer.isOffered || answer.page != nil ? answer : nil
            phase = listing == nil ? .empty : .results
        case .failure(.rejected(_, status: 404)):
            cached = nil
            report(.absent)
            phase = .empty
        case .failure(.connectivity(.noPath)):
            report(.unknown)
            listing = cached
            phase = cached == nil ? .offlineEmpty : .offlineCached
        case .failure(.cancelled):
            break
        case .failure:
            report(.unknown)
            phase = .failed
        }
    }

    /// Opens the present HTTPS support page after explicit activation.
    package func openPage() {
        if let page = listing?.pageURL {
            open(page)
        }
    }

    /// Opens the chosen email address if it belongs to an available contact.
    package func email(_ value: String) {
        if listing?.contacts.contains(where: { $0.email == value }) == true, let url = ServerSupportListing.emailURL(value) {
            open(url)
        }
    }

    /// Sends only the selected valid contact through the account's usual Message route.
    package func contact(_ user: UserId) {
        if !isGuest, restriction != .locked, listing?.contacts.contains(where: { $0.user == user }) == true {
            message(user)
        }
    }
}

/// Resolves the content cards, native buttons and status wording for the C67 sheet.
@MainActor
private struct ServerSupportSheet: View {
    /// The selected account's read and offered actions.
    let model: ServerSupportSheetModel
    /// Closes the current sheet.
    let close: () -> Void
    /// The shell's current contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The title, seven body states and one default dismissal.
    var body: some View {
        FormSheet(model.title, size: .standard, close: close) {
            SupportDirectoryContent(
                phase: model.phase,
                loading: SupportDirectoryLoadingLook(
                    bars: FabricColor.color(.fixed(.skeleton), contrast: contrast), fill: tone(.cardBackground), edge: tone(.hairline)),
                notice: { notice }, cards: { cards })
        } footer: {
            Button("Done", action: close).buttonStyle(PrefsButtonStyle(.primary)).keyboardShortcut(.defaultAction)
        }
        .onExitCommand(perform: close)
    }

    /// The wording and one available retry for non-result states.
    @ViewBuilder private var notice: some View {
        switch model.phase {
        case .empty:
            PrefsText("\(model.server) doesn't list support contacts.", role: .emptyBody, colour: .fixed(.metaText))
        case .failed:
            PrefsErrorLine("\(model.server) isn't responding.", retry: model.refresh)
        case .offlineEmpty:
            PrefsErrorLine("You're offline. Connect to the internet to see \(model.server)'s support contacts.", retry: model.refresh)
        case .results, .offlineCached:
            if model.phase == .offlineCached {
                PrefsText("You're offline. These contacts may have changed since Fabric last checked.", role: .prefsDescription, colour: .fixed(.metaText))
            }
            if model.restriction == .suspended {
                PrefsText(
                    "While your account is suspended, \(model.server) may not let you start a conversation. You can still send email.",
                    role: .prefsDescription, colour: .fixed(.metaText))
            }
        case .waiting, .loading:
            EmptyView()
        }
    }

    /// Every eligible contact appears, followed by the supplied page.
    @ViewBuilder private var cards: some View {
        if let listing = model.listing {
            ForEach(Array(listing.contacts.enumerated()), id: \.offset) { _, contact in
                card(contact)
            }
            if let page = listing.page {
                pageCard(page, url: listing.pageURL)
            }
        }
    }

    /// A role, its selectable addresses, and only the currently supported operations.
    private func card(_ contact: SupportContact) -> some View {
        let role = Self.role(contact.role)
        let email = contact.email.flatMap { ServerSupportListing.emailURL($0) != nil ? $0 : nil }
        let user = contact.user
        return SupportDirectoryCard(
            title: role, titleInk: tone(.bodyText),
            spoken: ([role] + [user?.rawValue, email].compactMap { $0 }).joined(separator: ", "),
            fill: tone(.cardBackground), edge: tone(.hairline)
        ) {
            if let user {
                SupportDirectoryField {
                    PrefsText("Matrix ID", role: .prefsLabel, colour: .fixed(.bodyText))
                } value: {
                    PrefsText(user.rawValue, role: .prefsDescription, colour: .fixed(.metaText)).textSelection(.enabled)
                } action: {
                    if !model.isGuest {
                        Button("Message") { model.contact(user) }.buttonStyle(PrefsButtonStyle()).fixedSize()
                            .disabled(model.restriction == .locked).help(model.restriction == .locked ? "Your account is locked." : "")
                    }
                }
            }
            if let email {
                SupportDirectoryField {
                    PrefsText("Email", role: .prefsLabel, colour: .fixed(.bodyText))
                } value: {
                    PrefsQuietLink(email) { model.email(email) }
                } action: {
                    EmptyView()
                }
            }
        }
        .accessibilityActions {
            if let user, !model.isGuest, model.restriction != .locked {
                Button("Message") { model.contact(user) }
            }
            if let email {
                Button("Send Email") { model.email(email) }
            }
        }
    }

    /// A page that is HTML over HTTPS is an action. Other addresses remain selectable text.
    private func pageCard(_ page: String, url: URL?) -> some View {
        SupportDirectoryCard(
            title: "Support page", titleInk: tone(.bodyText), spoken: "Support page, \(url?.host ?? page)",
            fill: tone(.cardBackground), edge: tone(.hairline)
        ) {
            SupportDirectoryField {
                EmptyView()
            } value: {
                PrefsText(url?.host ?? page, role: .prefsDescription, colour: .fixed(.metaText)).textSelection(.enabled)
            } action: {
                if url != nil {
                    Button("Open Support Page", action: model.openPage).buttonStyle(PrefsButtonStyle()).fixedSize()
                }
            }
        }
    }

    /// Resolves existing card colours in the current contrast.
    private func tone(_ role: ColourRole) -> Color {
        Color(nsColor: FabricColor.color(.fixed(role), contrast: contrast))
    }

    /// Known role labels are stable and an unknown role uses the generic role name.
    private static func role(_ role: SupportRole) -> String {
        switch role {
        case .administrator: "Administrator"
        case .security: "Security"
        case .other: "Contact"
        }
    }
}

/// Native hosting for the server support sheet.
extension FormHosting {
    /// Mounts the kit in the C67 sheet and follows current display options.
    package static func serverSupport(_ model: ServerSupportSheetModel, options: DisplayOptionsSource, close: @escaping () -> Void) -> NSViewController {
        FormSheetHostingController(
            rootView: ServerSupportSheet(model: model, close: close).environment(\.fabricContrast, options.options.contrast),
            title: model.title)
    }
}
