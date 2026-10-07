package import FabricAPI
package import FabricCore
package import Foundation

/// The links into an OAuth server's account-management page (ES 1.4.5, MSC2965): the menu items and the sessions pane
/// open `account_management_uri?action=<action>[&device_id=<id>]` in the default browser, and the pane's own
/// rename and sign-out are replaced by them on servers that reserve those actions.
///
/// An action the server does not list among `account_management_actions_supported` is not sent as `action`; the link
/// then opens the page itself, which every server that publishes the address offers.
///
/// ```swift
/// if let links = AccountManagementLinks(metadata) { NSWorkspace.shared.open(links.url(for: .deviceDelete, device: device)) }
/// ```
nonisolated package struct AccountManagementLinks: Sendable, Equatable {
    /// The page the server published.
    private let base: URL
    /// The actions the server lists; none when it lists none.
    private let supported: [AccountManagementAction]

    /// Links of `metadata`, or `nil` when the server publishes no account-management page or an unusable one.
    package init?(_ metadata: AuthServerMetadata) {
        guard let text = metadata.accountManagementURI, let url = URL(string: text), ["https", "http"].contains(url.scheme?.lowercased() ?? "") else {
            return nil
        }
        base = url
        supported = metadata.accountManagementActionsSupported ?? []
    }

    /// Whether the server lists `action`.
    package func supports(_ action: AccountManagementAction) -> Bool {
        supported.contains(action)
    }

    /// The link for `action`, with the device when the action is about one.
    package func url(for action: AccountManagementAction, device: DeviceId? = nil) -> URL {
        guard supports(action), var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return base
        }
        var items = components.queryItems ?? []
        items.append(URLQueryItem(name: "action", value: action.wireValue))
        if let device {
            items.append(URLQueryItem(name: "device_id", value: device.rawValue))
        }
        components.queryItems = items
        return components.url ?? base
    }
}
