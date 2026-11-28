internal import AppKit
internal import FabricCore
package import Foundation
internal import os

/// Where the window sends a web link a person opened (a link in a message, a link preview card, a support page), a
/// location's Apple Maps link (Open in Maps), and a received file the media viewer opens in another app (Open in
/// Preview, C71): the system's opener in the shipping app, a recorder in a test copy.
@MainActor
package protocol ExternalLinkOpening: AnyObject {
    /// Shows the saved file selected in Finder.
    func selectInFinder(_ file: URL)
    /// Opens a new email in the person's mail app with `file` attached and no recipient; the person writes and sends it
    /// (Report a Problem's Email Report…, C-137).
    func composeEmail(attaching file: URL)
    /// Opens `url`.
    func open(_ url: URL)
    /// Opens the local `file` in the app whose bundle identifier is `application`, returning once the system answered.
    func open(_ file: URL, inApplication application: String) async
    /// Whether the app whose bundle identifier is `application` is on this Mac, so a control that opens a file in it is
    /// shown only where it can act.
    func hasApplication(_ application: String) -> Bool
}

/// The apps the media viewer's Open in Preview hands a file to (C71).
nonisolated package enum ViewerApplication {
    /// Preview, for a picture.
    package static let preview = "com.apple.Preview"
    /// QuickTime Player, for a video.
    package static let quickTimePlayer = "com.apple.QuickTimePlayerX"
}

/// Which link opener a process uses: the system's browser, or a test copy's recorder (`AppLaunchOptions.links`).
nonisolated package enum AppLinkOpening: Sendable, Equatable {
    /// The default browser.
    case system
    /// The test copy's stand-in browser: each link is appended to this file, one per line, and nothing opens.
    case recorded(URL)

    /// The name of a test copy's recorded links in its data root.
    package static let recordFileName = "opened-links.txt"

    /// The opener of the choice.
    @MainActor
    package func opener() -> any ExternalLinkOpening {
        switch self {
        case .system: SystemLinkOpener()
        case .recorded(let file): RecordedLinkOpener(file: file)
        }
    }
}

/// The system's opener: the default browser for a web link, the Maps app for a `maps:` link.
package final class SystemLinkOpener: ExternalLinkOpening {
    /// The system's opener.
    package init() {}

    /// Selects a saved diagnostic file in Finder.
    package func selectInFinder(_ file: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }

    /// Opens a new email with `file` attached through macOS's Compose Email service; where no mail app can take it, the
    /// file is shown in Finder instead, so it can still be attached by hand.
    package func composeEmail(attaching file: URL) {
        guard let service = NSSharingService(named: .composeEmail), service.canPerform(withItems: [file]) else {
            Log.ui.error("no mail app took the report; it is shown in Finder")
            selectInFinder(file)
            return
        }
        service.perform(withItems: [file])
    }

    /// Opens `url` in the default browser.
    package func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    /// Opens `file` in the app `application`, as Finder's Open With does; nothing when the app is not on this Mac. The
    /// system's answer is waited for as a wait outside the process (BB 3.7).
    package func open(_ file: URL, inApplication application: String) async {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: application) else {
            Log.ui.error("a file could not be opened: its app is not on this Mac")
            return
        }
        await ExternalWait.wait(on: "ui.openInApplication") { (resumer: TrackedResumer<Void, Never>) in
            NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                if error != nil {
                    Log.ui.error("a file could not be opened in its app")
                }
                _ = resumer.resume(returning: ())
            }
        }
    }

    /// Whether Launch Services knows the app.
    package func hasApplication(_ application: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: application) != nil
    }
}

/// A test copy's stand-in browser: a link a person (or a row's real click) opened is appended to a file in the copy's
/// data root, which a row reads from outside; the default browser of this Mac never opens. The file holds the test's
/// own links, never a log line.
package final class RecordedLinkOpener: ExternalLinkOpening {
    /// The file the links are appended to.
    package let file: URL

    /// A recorder appending to `file`.
    package init(file: URL) {
        self.file = file
    }

    /// Records the Finder selection without opening a window.
    package func selectInFinder(_ file: URL) {
        record("reveal " + file.absoluteString)
    }

    /// Records the email request without opening a mail app.
    package func composeEmail(attaching file: URL) {
        record("email " + file.absoluteString)
    }

    /// Appends `url` and a line break.
    package func open(_ url: URL) {
        record(url.absoluteString)
    }

    /// Appends the app's bundle identifier, a space, the file's URL and a line break; nothing opens.
    package func open(_ file: URL, inApplication application: String) {
        record(application + " " + file.absoluteString)
    }

    /// Every app is there: the stand-in opens none.
    package func hasApplication(_ application: String) -> Bool {
        true
    }

    /// Appends `text` and a line break to the file.
    private func record(_ text: String) {
        let line = Data((text + "\n").utf8)
        if !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
            guard FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: line) else {
                Log.ui.error("a test copy could not record an opened link")
                return
            }
            return
        }
        do {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } catch {
            Log.ui.error("a test copy could not record an opened link")
        }
    }
}
