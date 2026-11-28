import AppKit
import FabricAppRole

/// The browser and the apps a test window opens links and files in: each request is recorded, nothing opens, no app of
/// this Mac starts. Every app is taken as present.
@MainActor
final class StandInLinks: ExternalLinkOpening {
    /// The links opened, in order.
    private(set) var links: [URL] = []
    /// The files opened in an app, with the app's bundle identifier, in order.
    private(set) var files: [(file: URL, application: String)] = []

    /// The files selected in Finder, in order.
    private(set) var revealed: [URL] = []
    /// The files attached to a new email, in order.
    private(set) var emailed: [URL] = []

    /// A stand-in with nothing opened.
    init() {}

    /// Records a file selection.
    func selectInFinder(_ file: URL) {
        revealed.append(file)
    }

    /// Records an email request.
    func composeEmail(attaching file: URL) {
        emailed.append(file)
    }

    /// Records `url`.
    func open(_ url: URL) {
        links.append(url)
    }

    /// Records `file` and `application`.
    func open(_ file: URL, inApplication application: String) {
        files.append((file, application))
    }

    /// Every app is there.
    func hasApplication(_ application: String) -> Bool {
        true
    }
}
