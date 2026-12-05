internal import AppKit
internal import FabricUI

/// The links atop the Home list (DESIGN.md 3.4.3), Slack's sidebar links to its account pages: each opens its page in
/// the conversation card, and the list marks the link of the page that shows.
extension MainWindowController {
    /// The links the Home list shows, in Slack's order.
    static let sidebarLinks: [SidebarLink] = [.directories]

    /// Opens `link`'s page: Directories shows the account's public directory, as File › Browse Public Rooms does.
    func openSidebarLink(_ link: SidebarLink) {
        switch link {
        case .directories: presentDirectory()
        case .threads, .draftsAndSent: break
        }
    }
}
