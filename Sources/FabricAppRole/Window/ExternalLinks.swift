internal import AppKit
internal import FabricCore
package import Foundation
internal import os

/// Where the window sends a web link a person opened (a link in a message, a link preview card, a support page), and a
/// location's Apple Maps link (Open in Maps): the system's opener in the shipping app, a recorder in a test copy.
@MainActor
package protocol ExternalLinkOpening: AnyObject {
    /// Opens `url`.
    func open(_ url: URL)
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

    /// Opens `url` in the default browser.
    package func open(_ url: URL) {
        NSWorkspace.shared.open(url)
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

    /// Appends `url` and a line break.
    package func open(_ url: URL) {
        let line = Data((url.absoluteString + "\n").utf8)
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
